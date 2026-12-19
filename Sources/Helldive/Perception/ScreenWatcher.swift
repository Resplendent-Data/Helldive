import AppKit
import CoreGraphics
import CoreImage
import CoreMedia
import CoreText
import CoreVideo
import Foundation
@preconcurrency import ScreenCaptureKit
import Vision

/// Watches the active display via ScreenCaptureKit, excludes all of Helldive's own windows,
/// debounces screen changes via dirtyRects + luma diffing, and emits compact 1280x720 JPEG snapshots.
public final class ScreenWatcher: NSObject, @unchecked Sendable {
    public var onSettledFrame: (@Sendable (ScreenFrameSnapshot) -> Void)?
    public var onVisionAnalysis: (@Sendable (VisionAnalysis) -> Void)?
    public var onError: (@Sendable (String) -> Void)?
    /// In Pure-Vision Active-Window mode, disable wasteful background full-screen JPEG/OCR/oMLX prewarm emissions
    /// so Helldive stays <2% idle CPU and never pollutes oMLX's KV cache or competes with active inference!
    public var backgroundPrewarmEnabled: Bool = false

    private let captureQueue = DispatchQueue(label: "com.helldive.screenwatcher", qos: .userInitiated)
    private let visionQueue = DispatchQueue(label: "com.helldive.visionane", qos: .userInitiated)
    private let visionAnalyzer = VisionAnalyzer()
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private let colorSpace = CGColorSpaceCreateDeviceRGB()

    private var stream: SCStream?
    private var currentDisplay: DisplayGeometry?
    private var frameCounter: UInt64 = 0
    private var lastFrameReceivedAt: CFAbsoluteTime = 0
    private var isRestartingStream: Bool = false
    private var screenChangeObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?

    // Protected strictly by captureQueue
    private var latestPixelBuffer: CVPixelBuffer?
    private var latestDisplay: DisplayGeometry?
    private var latestSnapshot: ScreenFrameSnapshot?
    private var latestAnalysis: VisionAnalysis?
    private var lastEncodedLuma: [UInt8]?
    private var lastSampleLuma: [UInt8]?
    private var rawChangeCounter: UInt64 = 0
    private var lastMotionDate: Date = .distantPast
    private var hasUnemittedChange: Bool = false
    private var settleWorkItem: DispatchWorkItem?
    private var lastEmitDate: Date = .distantPast
    private var isVisionBusy = false
    private var isRunning = false

    // Capture at crisp 1:1 logical 3200px on 6K displays so floating app windows have razor-sharp native pixels;
    // Inkling-2-Mini uses 40x40 pixel vision tokens with NO internal resizer (pads non-multiples of 40 with black!).
    // Active app windows snap to <=1280px exact multiples of 40 with ZERO outside bleed and ZERO grid/OCR clutter.
    private let captureMaxWidth: CGFloat = 3200
    private let llmVisionMaxWidth: CGFloat = 1280
    private let activeWindowLLMMaxWidth: CGFloat = 1280
    private let regionZoomTargetWidth: CGFloat = 1040
    private let patchAlign: CGFloat = 40
    private let jpegQuality: CGFloat = 0.80
    private let settleDelaySeconds: TimeInterval = 0.45
    private let minPrewarmIntervalSeconds: TimeInterval = 4.5
    private let maxStaleDuringMotionSeconds: TimeInterval = 5.0
    private let minChangeThreshold: Double = 0.045 // ignores small video players / meeting timers, catches real screen switches!
    private let frameMotionThreshold: Double = 0.008

    public override init() {
        super.init()
        screenChangeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            DiagnosticsLog.log("ScreenWatcher display configuration changed -> refreshing SCStream")
            Task { await self.restartStream(targetDisplayID: nil, reason: "display_changed") }
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            DiagnosticsLog.log("ScreenWatcher system woke from sleep -> refreshing SCStream")
            Task { await self.restartStream(targetDisplayID: nil, reason: "system_wake") }
        }
    }

    deinit {
        if let obs = screenChangeObserver { NotificationCenter.default.removeObserver(obs) }
        if let obs = wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(obs) }
    }

    public static func hasScreenRecordingPermission() -> Bool {
        CGPreflightScreenCaptureAccess()
    }

    public static func requestScreenRecordingPermission() {
        _ = CGRequestScreenCaptureAccess()
    }

    public func start(displayID: CGDirectDisplayID? = nil) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let targetID = displayID ?? CGMainDisplayID()
        guard let scDisplay = content.displays.first(where: { $0.displayID == targetID }) ?? content.displays.first else {
            throw NSError(domain: "Helldive.ScreenWatcher", code: 1, userInfo: [NSLocalizedDescriptionKey: "No captureable display found"])
        }

        // Exclude our entire process (overlay NSPanels, AI cursor, HUD, command bar) so Qwen4 never sees its own UI!
        let myPID = ProcessInfo.processInfo.processIdentifier
        let excludedApps = content.applications.filter { $0.processID == myPID }

        let filter = SCContentFilter(
            display: scDisplay,
            excludingApplications: excludedApps,
            exceptingWindows: []
        )

        let quartzBounds = CGDisplayBounds(scDisplay.displayID)
        let scale: CGFloat = quartzBounds.width > 0 ? CGFloat(scDisplay.width) / quartzBounds.width : 2.0
        let geometry = DisplayGeometry(
            displayID: scDisplay.displayID,
            quartzBounds: quartzBounds,
            scaleFactor: scale
        )

        // Capture at 1920px for crisp ANE Vision OCR; we downscale to 1280px for Qwen4 in encodeSnapshotLocked!
        let aspect = CGFloat(scDisplay.height) / max(CGFloat(scDisplay.width), 1)
        let captureW = Int(min(CGFloat(scDisplay.width), captureMaxWidth))
        let captureH = Int((CGFloat(captureW) * aspect).rounded()) & ~1 // even height

        let config = SCStreamConfiguration()
        config.width = captureW
        config.height = captureH
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.minimumFrameInterval = CMTime(value: 1, timescale: 8) // up to 8 FPS watch rate
        config.queueDepth = 2 // strict frame dropping — never build latency queues
        config.showsCursor = true // let the model see the user's physical cursor for context!

        let newStream = SCStream(filter: filter, configuration: config, delegate: self)
        try newStream.addStreamOutput(self, type: .screen, sampleHandlerQueue: captureQueue)

        // Stop any prior stream cleanly before opening the new one
        let oldStream: SCStream? = captureQueue.sync {
            let s = self.stream
            self.stream = nil
            return s
        }
        if let oldStream {
            try? await oldStream.stopCapture()
        }

        captureQueue.sync {
            self.currentDisplay = geometry
            self.latestDisplay = geometry
            self.latestPixelBuffer = nil
            self.latestSnapshot = nil
            self.lastFrameReceivedAt = 0
            self.isRunning = true
            self.lastEncodedLuma = nil
            self.lastSampleLuma = nil
            self.hasUnemittedChange = false
        }

        try await newStream.startCapture()
        captureQueue.sync {
            self.stream = newStream
        }
        DiagnosticsLog.log("ScreenWatcher started on display \(scDisplay.displayID) quartzBounds=\(quartzBounds) capture=\(captureW)x\(captureH) excludedApps=\(excludedApps.count)")
    }

    /// Restarts ScreenCaptureKit cleanly on `targetDisplayID` (defaulting to current main display)
    /// and waits up to 450 ms for the first live pixel buffer to arrive.
    public func restartStream(targetDisplayID: CGDirectDisplayID?, reason: String) async {
        let shouldProceed: Bool = captureQueue.sync {
            if self.isRestartingStream { return false }
            self.isRestartingStream = true
            return true
        }
        guard shouldProceed else { return }
        defer { captureQueue.sync { self.isRestartingStream = false } }

        do {
            try await start(displayID: targetDisplayID)
            let deadline = CFAbsoluteTimeGetCurrent() + 0.45
            while CFAbsoluteTimeGetCurrent() < deadline {
                let hasFrame = captureQueue.sync { self.latestPixelBuffer != nil }
                if hasFrame { break }
                try? await Task.sleep(nanoseconds: 25_000_000)
            }
        } catch {
            DiagnosticsLog.log("ScreenWatcher restart(\(reason)) failed: \(error.localizedDescription)")
        }
    }

    /// Zero-overhead (<0.1ms fast-path) display & stream health guard called before each command step:
    /// 1) If the active window sits on a DIFFERENT display than `currentDisplay`, switches `SCStream` to that display.
    /// 2) If `SCStream` stopped, the captured display was unplugged/resized, or no pixel buffer exists,
    ///    auto-restarts the stream cleanly (without false restarts on a static idle screen!).
    public func ensureFreshStream(forWindowFrame windowFrame: CGRect?) async {
        var count: UInt32 = 0
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        let activeDisplays: [CGDirectDisplayID] = (CGGetActiveDisplayList(16, &ids, &count) == .success && count > 0)
            ? Array(ids.prefix(Int(count)))
            : []

        let desiredDisplayID: CGDirectDisplayID? = {
            guard let wf = windowFrame, wf.width > 40, wf.height > 40, !activeDisplays.isEmpty else { return nil }
            let center = CGPoint(x: wf.midX, y: wf.midY)
            return activeDisplays.first(where: { CGDisplayBounds($0).contains(center) })
        }()

        let status: (needsRestart: Bool, targetID: CGDirectDisplayID?, reason: String) = captureQueue.sync {
            if !self.isRunning || self.stream == nil || self.latestPixelBuffer == nil {
                return (true, desiredDisplayID ?? CGMainDisplayID(), "stream_inactive")
            }
            if let cur = self.currentDisplay {
                if !activeDisplays.isEmpty && !activeDisplays.contains(cur.displayID) {
                    return (true, desiredDisplayID ?? CGMainDisplayID(), "display_disconnected")
                }
                if let want = desiredDisplayID, want != cur.displayID {
                    return (true, want, "window_moved_display(\(cur.displayID)->\(want))")
                }
                let liveBounds = CGDisplayBounds(cur.displayID)
                if liveBounds.width < 100 || liveBounds != cur.quartzBounds {
                    return (true, desiredDisplayID ?? CGMainDisplayID(), "display_bounds_changed")
                }
            }
            return (false, nil, "")
        }

        if status.needsRestart {
            DiagnosticsLog.log("ScreenWatcher auto-recovering stream reason=\(status.reason)")
            await restartStream(targetDisplayID: status.targetID, reason: status.reason)
        }
    }

    public func stop() async {
        let activeStream: SCStream? = captureQueue.sync {
            self.isRunning = false
            self.settleWorkItem?.cancel()
            self.settleWorkItem = nil
            let s = self.stream
            self.stream = nil
            return s
        }
        if let activeStream {
            try? await activeStream.stopCapture()
        }
    }

    /// Returns the most recently encoded snapshot, OR immediately re-encodes the freshest live pixel buffer
    /// whenever the screen has changed since the last emitted frame (guarantees Qwen4 NEVER sees stale screens!).
    public func latestOrFreshSnapshot(forceReencode: Bool = false) -> (snapshot: ScreenFrameSnapshot, wasFreshlyEncoded: Bool)? {
        captureQueue.sync {
            let needsFresh = forceReencode || self.hasUnemittedChange || self.latestSnapshot == nil
            if !needsFresh, let snap = self.latestSnapshot {
                return (snap, false)
            }
            guard let pb = self.latestPixelBuffer, let disp = self.latestDisplay else {
                if let snap = self.latestSnapshot { return (snap, false) }
                return nil
            }
            if let encoded = self.encodeSnapshotLocked(pixelBuffer: pb, display: disp, changedFraction: 1.0) {
                self.latestSnapshot = encoded.snapshot
                self.lastEncodedLuma = self.computeTinyLumaGrid(pixelBuffer: pb)
                self.hasUnemittedChange = false
                self.lastEmitDate = Date()
                // Also refresh Vision OCR immediately for this fresh frame!
                let ocrJpeg = encoded.ocrJpegData
                let fid = encoded.snapshot.id
                self.visionQueue.async { [weak self] in
                    guard let self else { return }
                    let analysis = self.visionAnalyzer.analyze(jpegData: ocrJpeg, frameID: fid, display: disp)
                    self.captureQueue.async { self.latestAnalysis = analysis }
                    self.onVisionAnalysis?(analysis)
                }
                return (encoded.snapshot, true)
            }
            if let snap = self.latestSnapshot { return (snap, false) }
            return nil
        }
    }

    /// Synchronously capture a guaranteed fresh frame (~15ms). Only runs blocking ANE Vision OCR when `includeVisionOCR == true`
    /// (avoids 20+ second cold macOS Vision daemon stalls on pure-vision command starts!).
    public func freshSnapshotAndVisionIfNeeded(includeVisionOCR: Bool = false) async -> (snapshot: ScreenFrameSnapshot?, vision: VisionAnalysis?, wasFresh: Bool) {
        let result: (snap: ScreenFrameSnapshot?, ocrData: Data?, display: DisplayGeometry?, fresh: Bool) = captureQueue.sync {
            let needsFresh = !self.backgroundPrewarmEnabled || self.hasUnemittedChange || self.latestSnapshot == nil
            if !needsFresh, let snap = self.latestSnapshot {
                return (snap, nil, snap.display, false)
            }
            guard let pb = self.latestPixelBuffer, let disp = self.latestDisplay else {
                return (self.latestSnapshot, nil, self.latestDisplay, false)
            }
            if let encoded = self.encodeSnapshotLocked(pixelBuffer: pb, display: disp, changedFraction: 1.0) {
                self.latestSnapshot = encoded.snapshot
                self.lastEncodedLuma = self.computeTinyLumaGrid(pixelBuffer: pb)
                self.hasUnemittedChange = false
                self.lastEmitDate = Date()
                DiagnosticsLog.log("ScreenWatcher ON-DEMAND fresh frame #\(encoded.snapshot.id) LLM=\(encoded.snapshot.width)x\(encoded.snapshot.height) encode=\(Int(encoded.snapshot.encodeLatencyMs))ms ocr=\(includeVisionOCR)")
                return (encoded.snapshot, includeVisionOCR ? encoded.ocrJpegData : nil, disp, true)
            }
            return (self.latestSnapshot, nil, self.latestDisplay, false)
        }

        if includeVisionOCR, result.fresh, let snap = result.snap, let ocrData = result.ocrData, let disp = result.display {
            let analysis = await withCheckedContinuation { cont in
                visionQueue.async { [weak self] in
                    guard let self else {
                        cont.resume(returning: nil as VisionAnalysis?)
                        return
                    }
                    let a = self.visionAnalyzer.analyze(jpegData: ocrData, frameID: snap.id, display: disp)
                    self.captureQueue.async { self.latestAnalysis = a }
                    self.onVisionAnalysis?(a)
                    cont.resume(returning: a)
                }
            }
            return (snap, analysis, true)
        }
        return (result.snap, latestVisionAnalysis(), false)
    }

    public func currentChangeMarker() -> UInt64 {
        captureQueue.sync { self.rawChangeCounter }
    }

    /// Reactively waits until ScreenCaptureKit sees an actual visual change (or `maxWaitMs` elapses),
    /// avoiding slow hardcoded 550ms sleeps after fast app switches and clicks!
    public func waitForScreenUpdate(after marker: UInt64, minWaitMs: Int = 85, maxWaitMs: Int = 340) async {
        let start = CFAbsoluteTimeGetCurrent()
        let minSec = Double(minWaitMs) / 1000.0
        let maxSec = Double(maxWaitMs) / 1000.0
        while true {
            let elapsed = CFAbsoluteTimeGetCurrent() - start
            let changed = captureQueue.sync { self.rawChangeCounter > marker }
            if elapsed >= minSec && changed {
                // Give one tiny 35ms tick for the rendered frame to finish compositing
                try? await Task.sleep(nanoseconds: 35_000_000)
                return
            }
            if elapsed >= maxSec {
                return
            }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
    }

    private static func stripTransientBrowserSuffixes(_ title: String) -> String {
        var t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        // Chrome inserts status badges like `" - Audio playing"` BEFORE `" - Google Chrome - Profile"` (middle of title!),
        // so strip occurrences anywhere in the title rather than only at the tail.
        let transientTokens = [
            " - Audio playing",
            " - Audio muted",
            " - High memory usage",
            " - Picture in picture",
            " - Sharing this tab",
            " - Recording",
        ]
        for token in transientTokens {
            t = t.replacingOccurrences(of: token, with: "")
        }
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Ultra-fast (<0.3ms, ZERO Accessibility API) snapshot of visible normal-layer desktop windows via `CGWindowListCopyWindowInfo`.
    /// Lets the harness objectively notice when an action (e.g. clicking an external link) opens or updates a window *behind* the active app!
    public static func visibleDesktopWindowsSummary(maxWindows: Int = 6) -> [(app: String, title: String)] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        var seenApps = Set<String>()
        var result: [(app: String, title: String)] = []
        for win in list {
            let layer = (win[kCGWindowLayer as String] as? Int) ?? -1
            guard layer == 0 else { continue }
            guard let owner = win[kCGWindowOwnerName as String] as? String,
                  !owner.isEmpty,
                  owner != "Helldive",
                  owner != "Window Server" else { continue }
            let rawTitle = (win[kCGWindowName as String] as? String) ?? ""
            let cleanTitle = stripTransientBrowserSuffixes(rawTitle)
            if let boundsDict = win[kCGWindowBounds as String] as? [String: Any],
               let w = boundsDict["Width"] as? CGFloat,
               let h = boundsDict["Height"] as? CGFloat,
               (w < 120 || h < 80) {
                continue
            }
            let dedupKey = "\(owner)|\(cleanTitle)"
            if seenApps.contains(dedupKey) { continue }
            seenApps.insert(dedupKey)
            result.append((app: owner, title: String(cleanTitle.prefix(80))))
            if result.count >= maxWindows { break }
        }
        return result
    }

    /// Detects any background window (other than `activeApp`) whose title changed or newly appeared between two snapshots.
    public static func detectBackgroundWindowChanges(
        before: [(app: String, title: String)],
        after: [(app: String, title: String)],
        activeApp: String
    ) -> [String] {
        let beforeMap = Dictionary(grouping: before, by: \.app).mapValues { Set($0.map(\.title)) }
        var changes: [String] = []
        for item in after where item.app.lowercased() != activeApp.lowercased() {
            guard !item.title.isEmpty else { continue }
            let prevTitles = beforeMap[item.app] ?? []
            if !prevTitles.contains(item.title) {
                changes.append("\(item.app) → \"\(item.title)\"")
            }
        }
        return changes
    }

    public static func isAppSwitch(from pre: String, to cur: String) -> Bool {
        guard !pre.isEmpty, !cur.isEmpty else { return false }
        let preApp = pre.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false).first.map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
        let curApp = cur.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false).first.map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
        return !preApp.isEmpty && !curApp.isEmpty && preApp != curApp
    }

    /// True ONLY when the active app genuinely switched OR both old & new window titles are non-empty and meaningfully different
    /// (strips transient Chrome status suffixes like `" - Audio playing"` caused by chess piece sound effects!).
    public static func isMeaningfulWindowIdentityChange(from pre: String, to cur: String) -> Bool {
        guard !pre.isEmpty, !cur.isEmpty else { return false }
        let preParts = pre.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
        let curParts = cur.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
        let preApp = preParts.first.map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
        let curApp = curParts.first.map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
        guard !curApp.isEmpty else { return false }
        if !preApp.isEmpty && curApp != preApp {
            return true
        }
        let preTitle = preParts.count > 1 ? stripTransientBrowserSuffixes(String(preParts[1])) : ""
        let curTitle = curParts.count > 1 ? stripTransientBrowserSuffixes(String(curParts[1])) : ""
        guard !preTitle.isEmpty, !curTitle.isEmpty else { return false }
        return curTitle != preTitle
    }

    /// Human-style reactive visual settle (NO dumb fixed sleeps!):
    /// Watches BOTH the active window's 24x24 RGB signature AND an optional 16x16 local RGB patch centered on the click point
    /// (~0.3ms/sample, 0% GPU — detects even 1 colored chess square highlight!) + sanitized window identity (`app|title`):
    /// 1) If window identity changes (real navigation/app switch) before pixels finish painting, waits for the new page to paint!
    /// 2) Once global OR local click-patch pixels change, waits until motion stops for `quietPeriodMs` (~190ms local / ~250ms nav)!
    /// 3) If nothing changed at all (missed click / static screen), returns promptly after `initialWaitMs`!
    public func waitForWindowToSettle(
        regionQuartz: CGRect?,
        preActionSignature: [UInt8]?,
        localRegionQuartz: CGRect? = nil,
        preLocalSignature: [UInt8]? = nil,
        preWindowIdentity: String,
        currentWindowIdentity: @MainActor @Sendable () -> String,
        initialWaitMs: Int = 320,
        maxSettleMs: Int = 2600,
        quietPeriodMs: Int = 190,
        shouldCancel: @Sendable () -> Bool
    ) async -> (diffFromPre: Double, localDiffFromPre: Double, waitedMs: Int, titleChanged: Bool, newIdentity: String) {
        let start = CFAbsoluteTimeGetCurrent()
        let initialSec = Double(initialWaitMs) / 1000.0
        let maxSec = Double(maxSettleMs) / 1000.0
        let baseQuietSec = Double(quietPeriodMs) / 1000.0

        var prevSig = preActionSignature ?? captureRegionLumaSignature(regionQuartz: regionQuartz)
        var prevLocalSig = preLocalSignature ?? (localRegionQuartz.flatMap { captureRegionLumaSignature(regionQuartz: $0, cols: 16, rows: 16) })
        var lastMotionAt: CFAbsoluteTime?
        var hasVisualChange = false
        var sawTitleChange = false
        var changedIdentity = ""
        var latestDiffFromPre = 0.0
        var latestLocalDiffFromPre = 0.0

        // Tiny initial yield (35ms) so OS delivers our synthetic click/keystroke to the app before first check
        try? await Task.sleep(nanoseconds: 35_000_000)

        while true {
            if Task.isCancelled || shouldCancel() {
                let ms = Int((CFAbsoluteTimeGetCurrent() - start) * 1000.0)
                return (latestDiffFromPre, latestLocalDiffFromPre, ms, sawTitleChange, changedIdentity)
            }

            let now = CFAbsoluteTimeGetCurrent()
            let elapsed = now - start
            let curSig = captureRegionLumaSignature(regionQuartz: regionQuartz)
            let curLocalSig = localRegionQuartz.flatMap { captureRegionLumaSignature(regionQuartz: $0, cols: 16, rows: 16) }

            if let base = preActionSignature, let cur = curSig {
                latestDiffFromPre = Self.lumaSignatureDiff(base, cur)
            }
            if let baseL = preLocalSignature, let curL = curLocalSig {
                latestLocalDiffFromPre = Self.lumaSignatureDiff(baseL, curL)
            }
            let frameDelta = Self.lumaSignatureDiff(prevSig, curSig)
            let localDelta = (prevLocalSig != nil && curLocalSig != nil) ? Self.lumaSignatureDiff(prevLocalSig, curLocalSig) : 0.0
            prevSig = curSig
            prevLocalSig = curLocalSig

            if !sawTitleChange && !preWindowIdentity.isEmpty {
                let curId = await currentWindowIdentity()
                if Self.isMeaningfulWindowIdentityChange(from: preWindowIdentity, to: curId) {
                    sawTitleChange = true
                    changedIdentity = curId
                    lastMotionAt = now
                }
            }

            if latestDiffFromPre >= 0.006 || latestLocalDiffFromPre >= 0.018 {
                if !hasVisualChange {
                    hasVisualChange = true
                    lastMotionAt = now
                } else if frameDelta >= 0.004 || localDelta >= 0.012 {
                    // Page / animation is still actively painting — push back settle timestamp!
                    lastMotionAt = now
                }
            } else if frameDelta >= 0.005 {
                lastMotionAt = now
            }

            // Hard safety ceiling (never block forever on a live video / animated spinner)
            if elapsed >= maxSec {
                let ms = Int(elapsed * 1000.0)
                return (latestDiffFromPre, latestLocalDiffFromPre, ms, sawTitleChange, changedIdentity)
            }

            let quietSec = sawTitleChange ? max(baseQuietSec, 0.25) : baseQuietSec

            if hasVisualChange {
                // Screen actually changed: return the instant pixels stay quiet for `quietSec` (AND if title changed, ensure real paint landed!)
                let quietEnough = (lastMotionAt.map { (now - $0) >= quietSec } ?? true)
                let paintLanded = !sawTitleChange || latestDiffFromPre >= 0.015 || latestLocalDiffFromPre >= 0.035 || elapsed >= 1.6
                if quietEnough && paintLanded {
                    let ms = Int(elapsed * 1000.0)
                    return (latestDiffFromPre, latestLocalDiffFromPre, ms, sawTitleChange, changedIdentity)
                }
            } else if sawTitleChange {
                // Window title/app ALREADY changed (e.g. Chrome started navigating to Login page!),
                // so keep waiting up to 1.8s for the new page's pixels to actually paint!
                if elapsed >= 1.8 {
                    let ms = Int(elapsed * 1000.0)
                    return (latestDiffFromPre, latestLocalDiffFromPre, ms, sawTitleChange, changedIdentity)
                }
            } else if elapsed >= initialSec {
                // Neither pixels nor window identity reacted within `initialWaitMs` — exit promptly!
                let ms = Int(elapsed * 1000.0)
                return (latestDiffFromPre, latestLocalDiffFromPre, ms, sawTitleChange, changedIdentity)
            }

            try? await Task.sleep(nanoseconds: 30_000_000)
        }
    }

    /// Pure-Vision Active-App Capture (~15 ms, ZERO blocking OCR wait!):
    /// Crops the EXACT active window bounds (`windowFrame.intersection(bounds)` — ZERO outside bleed so clicking near
    /// the top edge can NEVER hit another app behind it!), snaps output to exact multiples of 40px (`<=1280px` wide)
    /// for Inkling-2-Mini's 40x40 vision tokens (zero black padding!), and writes a debug snapshot to
    /// `~/Library/Logs/Helldive-last-frame.jpg` so you can always inspect literally what Helldive saw.
    public func captureActiveWindowSnapshot(
        windowFrame: CGRect?,
        overrideRegionQuartz: CGRect? = nil,
        maxWidthOverride: CGFloat? = nil,
        maxHeightOverride: CGFloat? = nil,
        patchAlignOverride: CGFloat? = nil
    ) -> ScreenFrameSnapshot? {
        captureQueue.sync {
            guard let pb = self.latestPixelBuffer, let fullDisp = self.latestDisplay else {
                return self.latestSnapshot
            }
            let fullW = CGFloat(CVPixelBufferGetWidth(pb))
            let fullH = CGFloat(CVPixelBufferGetHeight(pb))
            let bounds = fullDisp.quartzBounds
            guard fullW > 0, fullH > 0, bounds.width > 0, bounds.height > 0 else { return self.latestSnapshot }

            var useCropQuartz: CGRect?
            var cropLabel = "winCrop"
            var isZoomedRegion = false
            if let region = overrideRegionQuartz {
                // Ensure zoomed crops never collapse into blind single-square 100x100 tunnels (floor to >=220x220 around center)
                var expanded = region
                if expanded.width < 220 {
                    let pad = (220 - expanded.width) * 0.5
                    expanded = expanded.insetBy(dx: -pad, dy: 0)
                }
                if expanded.height < 220 {
                    let pad = (220 - expanded.height) * 0.5
                    expanded = expanded.insetBy(dx: 0, dy: -pad)
                }
                let clamped = expanded.intersection(bounds)
                if clamped.width >= 40, clamped.height >= 40 {
                    useCropQuartz = clamped
                    cropLabel = "regionCrop"
                    isZoomedRegion = true
                }
            }
            if useCropQuartz == nil, let wf = windowFrame {
                // ZERO outside padding — exact active window rectangle only!
                let exactWin = wf.intersection(bounds)
                let areaFrac = (exactWin.width * exactWin.height) / max(bounds.width * bounds.height, 1)
                if exactWin.width >= 240, exactWin.height >= 160, areaFrac < 0.94 {
                    useCropQuartz = exactWin
                }
            }

            if let cropQ = useCropQuartz {
                let t0 = CFAbsoluteTimeGetCurrent()
                let nx1 = (cropQ.minX - bounds.minX) / bounds.width
                let ny1 = (cropQ.minY - bounds.minY) / bounds.height
                let nx2 = (cropQ.maxX - bounds.minX) / bounds.width
                let ny2 = (cropQ.maxY - bounds.minY) / bounds.height

                let pxLeft = max(0, (nx1 * fullW).rounded(.down))
                let pxTop = max(0, (ny1 * fullH).rounded(.down))
                let pxRight = min(fullW, (nx2 * fullW).rounded(.up))
                let pxBottom = min(fullH, (ny2 * fullH).rounded(.up))
                let pxW = max(2, pxRight - pxLeft)
                let pxH = max(2, pxBottom - pxTop)

                // Exact Quartz rect corresponding to pixel crop (zero rounding drift!)
                let exactQuartz = CGRect(
                    x: bounds.minX + (pxLeft / fullW) * bounds.width,
                    y: bounds.minY + (pxTop / fullH) * bounds.height,
                    width: (pxW / fullW) * bounds.width,
                    height: (pxH / fullH) * bounds.height
                )
                let cropDisplay = DisplayGeometry(
                    displayID: fullDisp.displayID,
                    quartzBounds: exactQuartz,
                    scaleFactor: fullDisp.scaleFactor
                )

                // CoreImage bottom-left Y origin
                let ciRect = CGRect(x: pxLeft, y: fullH - pxTop - pxH, width: pxW, height: pxH).integral
                let croppedCI = CIImage(cvPixelBuffer: pb)
                    .cropped(to: ciRect)
                    .transformed(by: CGAffineTransform(translationX: -ciRect.origin.x, y: -ciRect.origin.y))

                let opts: [CIImageRepresentationOption: Any] = [
                    CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): 0.85
                ]

                // Compute target dimensions:
                // - Cloud VLMs use exact aspect-preserving even dimensions up to `maxWidthOverride` (e.g. 1680px)
                //   AND `maxHeightOverride` (e.g. 1000px so DeepSeek v4.1 Flash never clamps vertical Y to <=1000!).
                // - Zoomed crops (`inspect_region`) cap BOTH width AND height to `<= min(1040, maxHeightOverride)` so tall
                //   narrow sidebars never exceed the model's vertical coordinate ceiling.
                // - Local Inkling-2-Mini keeps 40px-aligned 1280px targets for zero black padding in Inkling2ImageProcessor.
                let align = max(2.0, patchAlignOverride ?? patchAlign)
                let baseMaxW = maxWidthOverride ?? activeWindowLLMMaxWidth
                let baseMaxH = maxHeightOverride ?? .greatestFiniteMagnitude
                let rawScale: CGFloat = {
                    if isZoomedRegion {
                        let maxZoomDim: CGFloat = min(1040.0, baseMaxH)
                        let longest = max(pxW, pxH, 1.0)
                        if longest > maxZoomDim {
                            return maxZoomDim / longest
                        }
                        if longest < 760 {
                            return min(1.6, maxZoomDim / longest)
                        }
                        return 1.0
                    }
                    var scale: CGFloat = 1.0
                    if pxW > baseMaxW {
                        scale = min(scale, baseMaxW / pxW)
                    }
                    if pxH > baseMaxH {
                        scale = min(scale, baseMaxH / pxH)
                    }
                    return scale
                }()
                let alignInt = Int(align)
                var llmW = max(alignInt, Int(((pxW * rawScale) / align).rounded()) * alignInt)
                var llmH = max(alignInt, Int(((pxH * rawScale) / align).rounded()) * alignInt)
                if let maxW = maxWidthOverride {
                    let capW = max(alignInt, Int((maxW / align).rounded(.down)) * alignInt)
                    llmW = min(llmW, capW)
                }
                if let maxH = maxHeightOverride {
                    let capH = max(alignInt, Int((maxH / align).rounded(.down)) * alignInt)
                    llmH = min(llmH, capH)
                }
                let sx = CGFloat(llmW) / pxW
                let sy = CGFloat(llmH) / pxH
                let llmCI = croppedCI
                    .transformed(by: CGAffineTransform(scaleX: sx, y: sy))
                    .cropped(to: CGRect(x: 0, y: 0, width: llmW, height: llmH))

                guard let llmJpeg = ciContext.jpegRepresentation(of: llmCI, colorSpace: colorSpace, options: opts) else {
                    return self.latestSnapshot
                }

                let exactCropDisplay = DisplayGeometry(
                    displayID: cropDisplay.displayID,
                    quartzBounds: cropDisplay.quartzBounds,
                    scaleFactor: cropDisplay.scaleFactor,
                    imagePixelSize: CGSize(width: llmW, height: llmH)
                )

                // Write rolling latest VLM screenshot for instant visual inspection/debugging
                let debugURL = FileManager.default.homeDirectoryForCurrentUser
                    .appendingPathComponent("Library/Logs/Helldive-last-frame.jpg")
                try? llmJpeg.write(to: debugURL)

                let clefScale = min(1.0, 512.0 / max(pxW, 1.0))
                let clefCI = croppedCI.transformed(by: CGAffineTransform(scaleX: clefScale, y: clefScale))
                let clefCG = ciContext.createCGImage(clefCI, from: clefCI.extent)

                let elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
                frameCounter += 1
                let snap = ScreenFrameSnapshot(
                    id: frameCounter,
                    timestamp: Date(),
                    display: exactCropDisplay,
                    jpegBase64: llmJpeg.base64EncodedString(),
                    cgImage: clefCG,
                    width: llmW,
                    height: llmH,
                    byteCount: llmJpeg.count,
                    encodeLatencyMs: elapsedMs,
                    changedFraction: 1.0
                )
                DiagnosticsLog.log(String(
                    format: "PureVision frame #%llu %@=(%d,%d %dx%d) llm=%dx%d (%dKB) encode=%.0fms",
                    snap.id, cropLabel, Int(exactQuartz.minX), Int(exactQuartz.minY),
                    Int(exactQuartz.width), Int(exactQuartz.height), llmW, llmH, llmJpeg.count / 1024, elapsedMs
                ))
                return snap
            }

            // Full-screen fallback (uses crisp `maxWidthOverride` + `maxHeightOverride` on Cloud, 1280x720 40-aligned on Local!)
            if let maxW = maxWidthOverride, maxW > 1280 {
                let t0 = CFAbsoluteTimeGetCurrent()
                let fullCI = CIImage(cvPixelBuffer: pb)
                let align = max(2.0, patchAlignOverride ?? 2.0)
                let alignInt = Int(align)
                let scaleW = maxW / max(fullW, 1.0)
                let scaleH = maxHeightOverride.map { $0 / max(fullH, 1.0) } ?? 1.0
                let scale = min(1.0, min(scaleW, scaleH))
                var llmW = max(alignInt, Int(((fullW * scale) / align).rounded()) * alignInt)
                var llmH = max(alignInt, Int(((fullH * scale) / align).rounded()) * alignInt)
                let capW = max(alignInt, Int((maxW / align).rounded(.down)) * alignInt)
                llmW = min(llmW, capW)
                if let maxH = maxHeightOverride {
                    let capH = max(alignInt, Int((maxH / align).rounded(.down)) * alignInt)
                    llmH = min(llmH, capH)
                }
                let sx = CGFloat(llmW) / fullW
                let sy = CGFloat(llmH) / fullH
                let scaledCI = fullCI
                    .transformed(by: CGAffineTransform(scaleX: sx, y: sy))
                    .cropped(to: CGRect(x: 0, y: 0, width: llmW, height: llmH))
                let opts: [CIImageRepresentationOption: Any] = [
                    CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): 0.85
                ]
                if let llmJpeg = ciContext.jpegRepresentation(of: scaledCI, colorSpace: colorSpace, options: opts) {
                    let exactFullDisplay = DisplayGeometry(
                        displayID: fullDisp.displayID,
                        quartzBounds: fullDisp.quartzBounds,
                        scaleFactor: fullDisp.scaleFactor,
                        imagePixelSize: CGSize(width: llmW, height: llmH)
                    )
                    let debugURL = FileManager.default.homeDirectoryForCurrentUser
                        .appendingPathComponent("Library/Logs/Helldive-last-frame.jpg")
                    try? llmJpeg.write(to: debugURL)
                    let elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
                    frameCounter += 1
                    let snap = ScreenFrameSnapshot(
                        id: frameCounter,
                        timestamp: Date(),
                        display: exactFullDisplay,
                        jpegBase64: llmJpeg.base64EncodedString(),
                        cgImage: nil,
                        width: llmW,
                        height: llmH,
                        byteCount: llmJpeg.count,
                        encodeLatencyMs: elapsedMs,
                        changedFraction: 1.0
                    )
                    DiagnosticsLog.log(String(
                        format: "PureVision frame #%llu fullScreen llm=%dx%d (%dKB) encode=%.0fms",
                        snap.id, llmW, llmH, llmJpeg.count / 1024, elapsedMs
                    ))
                    return snap
                }
            }
            if let full = self.encodeSnapshotLocked(pixelBuffer: pb, display: fullDisp, changedFraction: 1.0, drawCoordinateGrid: false) {
                self.latestSnapshot = full.snapshot
                self.lastEncodedLuma = self.computeTinyLumaGrid(pixelBuffer: pb)
                self.hasUnemittedChange = false
                self.lastEmitDate = Date()
                if let rawData = Data(base64Encoded: full.snapshot.jpegBase64) {
                    let debugURL = FileManager.default.homeDirectoryForCurrentUser
                        .appendingPathComponent("Library/Logs/Helldive-last-frame.jpg")
                    try? rawData.write(to: debugURL)
                }
                DiagnosticsLog.log(String(
                    format: "PureVision frame #%llu fullScreen llm=%dx%d (%dKB) encode=%.0fms",
                    full.snapshot.id, full.snapshot.width, full.snapshot.height, full.snapshot.byteCount / 1024, full.snapshot.encodeLatencyMs
                ))
                return full.snapshot
            }
            return self.latestSnapshot
        }
    }

    /// Captures a guaranteed-fresh, crystal-clear view of the ACTIVE WINDOW (or an explicit zoomed `overrideRegionQuartz`)
    /// cropped from the 3200px native buffer + synchronous ANE Vision OCR (used for visual `explain` overlays).
    public func captureActiveWindowSnapshotAndVision(
        windowFrame: CGRect?,
        overrideRegionQuartz: CGRect? = nil,
        drawCoordinateGrid: Bool = false
    ) async -> (snapshot: ScreenFrameSnapshot?, vision: VisionAnalysis?) {
        let encoded: (snap: ScreenFrameSnapshot, ocrData: Data, cropDesc: String)? = captureQueue.sync {
            guard let pb = self.latestPixelBuffer, let fullDisp = self.latestDisplay else {
                return nil
            }
            let fullW = CGFloat(CVPixelBufferGetWidth(pb))
            let fullH = CGFloat(CVPixelBufferGetHeight(pb))
            let bounds = fullDisp.quartzBounds
            guard fullW > 0, fullH > 0, bounds.width > 0, bounds.height > 0 else { return nil }

            // Decide crop rect: explicit zoomed region (`inspect_region`) takes priority, else tight active window crop!
            var useCropQuartz: CGRect?
            var cropLabel = "winCrop"
            var isZoomedRegion = false
            if let region = overrideRegionQuartz {
                // Ensure zoomed crops never collapse into blind single-square 100x100 tunnels (floor to >=220x220 around center)
                var expanded = region
                if expanded.width < 220 {
                    let pad = (220 - expanded.width) * 0.5
                    expanded = expanded.insetBy(dx: -pad, dy: 0)
                }
                if expanded.height < 220 {
                    let pad = (220 - expanded.height) * 0.5
                    expanded = expanded.insetBy(dx: 0, dy: -pad)
                }
                let clamped = expanded.intersection(bounds)
                if clamped.width >= 40, clamped.height >= 40 {
                    useCropQuartz = clamped
                    cropLabel = "regionCrop"
                    isZoomedRegion = true
                }
            }
            if useCropQuartz == nil, let wf = windowFrame {
                let padded = wf.insetBy(dx: -8, dy: -8).intersection(bounds)
                let areaFrac = (padded.width * padded.height) / max(bounds.width * bounds.height, 1)
                if padded.width >= 260, padded.height >= 180, areaFrac < 0.90 {
                    useCropQuartz = padded
                }
            }

            if let cropQ = useCropQuartz {
                let t0 = CFAbsoluteTimeGetCurrent()
                let nx1 = (cropQ.minX - bounds.minX) / bounds.width
                let ny1 = (cropQ.minY - bounds.minY) / bounds.height
                let nx2 = (cropQ.maxX - bounds.minX) / bounds.width
                let ny2 = (cropQ.maxY - bounds.minY) / bounds.height

                let pxLeft = max(0, (nx1 * fullW).rounded(.down))
                let pxTop = max(0, (ny1 * fullH).rounded(.down))
                let pxRight = min(fullW, (nx2 * fullW).rounded(.up))
                let pxBottom = min(fullH, (ny2 * fullH).rounded(.up))
                let pxW = max(2, pxRight - pxLeft)
                let pxH = max(2, pxBottom - pxTop)

                // Exact Quartz rect corresponding to pixel crop (zero rounding drift!)
                let exactQuartz = CGRect(
                    x: bounds.minX + (pxLeft / fullW) * bounds.width,
                    y: bounds.minY + (pxTop / fullH) * bounds.height,
                    width: (pxW / fullW) * bounds.width,
                    height: (pxH / fullH) * bounds.height
                )
                let cropDisplay = DisplayGeometry(
                    displayID: fullDisp.displayID,
                    quartzBounds: exactQuartz,
                    scaleFactor: fullDisp.scaleFactor
                )

                // CoreImage bottom-left Y origin
                let ciRect = CGRect(x: pxLeft, y: fullH - pxTop - pxH, width: pxW, height: pxH).integral
                let croppedCI = CIImage(cvPixelBuffer: pb)
                    .cropped(to: ciRect)
                    .transformed(by: CGAffineTransform(translationX: -ciRect.origin.x, y: -ciRect.origin.y))

                let opts: [CIImageRepresentationOption: Any] = [
                    CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): 0.85
                ]
                guard let ocrJpeg = ciContext.jpegRepresentation(of: croppedCI, colorSpace: colorSpace, options: opts) else {
                    return nil
                }

                // Compute crisp 40px-aligned target dimensions (ZERO black padding in Inkling2ImageProcessor!).
                // For zoomed regions (e.g. chessboard), allow modest upscaling up to 1040px so small crops gain full patch detail!
                let maxTargetW = isZoomedRegion ? regionZoomTargetWidth : activeWindowLLMMaxWidth
                let rawScale: CGFloat = {
                    if pxW > maxTargetW {
                        return maxTargetW / pxW
                    }
                    if isZoomedRegion && pxW < 880 {
                        return min(1.8, maxTargetW / max(pxW, 1))
                    }
                    return 1.0
                }()
                let llmW = max(Int(patchAlign), Int(((pxW * rawScale) / patchAlign).rounded()) * Int(patchAlign))
                let llmH = max(Int(patchAlign), Int(((pxH * rawScale) / patchAlign).rounded()) * Int(patchAlign))
                let sx = CGFloat(llmW) / pxW
                let sy = CGFloat(llmH) / pxH
                let llmCI = croppedCI
                    .transformed(by: CGAffineTransform(scaleX: sx, y: sy))
                    .cropped(to: CGRect(x: 0, y: 0, width: llmW, height: llmH))

                let llmJpeg: Data
                if drawCoordinateGrid,
                   let baseCG = ciContext.createCGImage(llmCI, from: llmCI.extent),
                   let griddedJpeg = self.encodeJPEGWithCoordinateGrid(baseCG, quality: 0.85) {
                    llmJpeg = griddedJpeg
                } else {
                    llmJpeg = ciContext.jpegRepresentation(of: llmCI, colorSpace: colorSpace, options: opts) ?? ocrJpeg
                }

                let clefScale = min(1.0, 512.0 / max(pxW, 1.0))
                let clefCI = croppedCI.transformed(by: CGAffineTransform(scaleX: clefScale, y: clefScale))
                let clefCG = ciContext.createCGImage(clefCI, from: clefCI.extent)

                frameCounter += 1
                let snap = ScreenFrameSnapshot(
                    id: frameCounter,
                    timestamp: Date(),
                    display: cropDisplay,
                    jpegBase64: llmJpeg.base64EncodedString(),
                    cgImage: clefCG,
                    width: llmW,
                    height: llmH,
                    byteCount: llmJpeg.count,
                    encodeLatencyMs: (CFAbsoluteTimeGetCurrent() - t0) * 1000.0,
                    changedFraction: 1.0
                )
                let desc = "\(cropLabel)=(\(Int(exactQuartz.minX)),\(Int(exactQuartz.minY)) \(Int(exactQuartz.width))x\(Int(exactQuartz.height))) llm=\(llmW)x\(llmH)"
                return (snap, ocrJpeg, desc)
            }

            // Full-screen fallback (1280x720 = exact 32x18 multiple of 40!)
            if let full = self.encodeSnapshotLocked(pixelBuffer: pb, display: fullDisp, changedFraction: 1.0, drawCoordinateGrid: drawCoordinateGrid) {
                self.latestSnapshot = full.snapshot
                self.lastEncodedLuma = self.computeTinyLumaGrid(pixelBuffer: pb)
                self.hasUnemittedChange = false
                self.lastEmitDate = Date()
                return (full.snapshot, full.ocrJpegData, "fullScreen llm=\(full.snapshot.width)x\(full.snapshot.height)")
            }
            return nil
        }

        guard let encoded else { return (latestSnapshot, latestVisionAnalysis()) }
        let snap = encoded.snap
        let ocrData = encoded.ocrData
        let cropDesc = encoded.cropDesc

        let analysis = await withCheckedContinuation { cont in
            visionQueue.async { [weak self] in
                guard let self else {
                    cont.resume(returning: nil as VisionAnalysis?)
                    return
                }
                let a = self.visionAnalyzer.analyze(jpegData: ocrData, frameID: snap.id, display: snap.display)
                let sample = a.ocrBoxes.prefix(6).map(\.text).joined(separator: " | ")
                DiagnosticsLog.log("ActiveVision frame #\(snap.id) \(cropDesc) ocrBoxes=\(a.ocrBoxes.count) latency=\(Int(a.latencyMs))ms sample=[\(sample)]")
                cont.resume(returning: a)
            }
        }
        return (snap, analysis)
    }

    /// Captures a fast (<0.4 ms, 0% GPU) RGB-chrominance grid signature of a Quartz region (or the whole screen if `nil`)
    /// so AgentHarness accurately detects both full-page paints AND colored UI highlights (like yellow chess square selections!).
    public func captureRegionLumaSignature(regionQuartz: CGRect?, cols: Int = 24, rows: Int = 24) -> [UInt8]? {
        captureQueue.sync {
            guard let pb = self.latestPixelBuffer, let disp = self.latestDisplay else { return nil }
            return self.computeRegionRGBGrid(pixelBuffer: pb, display: disp, regionQuartz: regionQuartz, cols: cols, rows: rows)
        }
    }

    /// Computes normalized mean max-channel RGB delta (`0.0...1.0`) between two signatures captured with `captureRegionLumaSignature`.
    /// Using max(|dR|,|dG|,|dB|) catches yellow/green/blue selection highlights that grayscale luma completely missed!
    public static func lumaSignatureDiff(_ a: [UInt8]?, _ b: [UInt8]?) -> Double {
        guard let a, let b, a.count == b.count, a.count >= 3, a.count % 3 == 0 else { return 1.0 }
        let pixels = a.count / 3
        var diffSum = 0
        var idx = 0
        while idx < a.count {
            let dr = abs(Int(a[idx]) - Int(b[idx]))
            let dg = abs(Int(a[idx + 1]) - Int(b[idx + 1]))
            let db = abs(Int(a[idx + 2]) - Int(b[idx + 2]))
            let d = max(dr, max(dg, db))
            if d > 10 {
                diffSum += d
            }
            idx += 3
        }
        return Double(diffSum) / Double(pixels * 255)
    }

    public enum PassiveWaitReason: String, Sendable {
        case timeout
        case pixelChange = "pixel_change"
        case titleChanged = "title_changed"
        case interrupted
    }

    /// Passive 0%-GPU wake-up timer and optional visual-change watcher (supports up to 600s).
    /// - When `wakeOnChange == false`: pure countdown timer (0% GPU, ~0% CPU), wakes on timer expiry or `shouldCancel()` (user voice / abort).
    /// - When `wakeOnChange == true`: polls `SCStream`'s latest pixel buffer at ~10 Hz (<0.5% CPU, 0% GPU) and wakes early
    ///   as soon as the watched region changes and settles OR the active window identity changes.
    public func waitPassively(
        seconds: Double,
        wakeOnChange: Bool,
        regionQuartz: CGRect? = nil,
        baselineSignature: [UInt8]? = nil,
        initialWindowIdentity: String? = nil,
        currentWindowIdentity: (@Sendable () -> String)? = nil,
        minDiff: Double = 0.006,
        settleMs: Int = 300,
        onTick: (@Sendable (Int, Int) -> Void)? = nil,
        shouldCancel: @Sendable () -> Bool
    ) async -> (reason: PassiveWaitReason, diff: Double, waitedMs: Int) {
        let clampedTimeout = min(max(seconds, 0.5), 600.0)
        let totalSec = max(1, Int(clampedTimeout.rounded()))
        let start = CFAbsoluteTimeGetCurrent()
        var lastReportedRem = -1

        func emitTickIfNeeded(elapsed: CFAbsoluteTime) {
            let rem = max(0, Int(ceil(clampedTimeout - elapsed)))
            if rem != lastReportedRem {
                lastReportedRem = rem
                onTick?(rem, totalSec)
            }
        }
        emitTickIfNeeded(elapsed: 0)

        // Pure wake-up timer mode: zero pixel reads, zero GPU, instant wakeup on user speech or abort.
        if !wakeOnChange {
            while true {
                if Task.isCancelled || shouldCancel() {
                    let ms = Int((CFAbsoluteTimeGetCurrent() - start) * 1000.0)
                    return (.interrupted, 0.0, ms)
                }
                let elapsed = CFAbsoluteTimeGetCurrent() - start
                if elapsed >= clampedTimeout {
                    let ms = Int(elapsed * 1000.0)
                    return (.timeout, 0.0, ms)
                }
                emitTickIfNeeded(elapsed: elapsed)
                let remainingNs = UInt64(min(0.10, max(0.01, clampedTimeout - elapsed)) * 1_000_000_000)
                try? await Task.sleep(nanoseconds: remainingNs)
            }
        }

        // Visual-change watch mode: wakes early if watched region changes and settles OR window title changes.
        let baseline = baselineSignature ?? captureRegionLumaSignature(regionQuartz: regionQuartz)
        var maxObservedDiff = 0.0
        var changeDetectedAt: CFAbsoluteTime?
        var lastChangedGrid: [UInt8]?

        if let base = baseline, baselineSignature != nil,
           let immediate = captureRegionLumaSignature(regionQuartz: regionQuartz) {
            let d = Self.lumaSignatureDiff(base, immediate)
            if d >= minDiff {
                maxObservedDiff = d
                changeDetectedAt = start
                lastChangedGrid = immediate
            }
        }

        while true {
            if Task.isCancelled || shouldCancel() {
                let ms = Int((CFAbsoluteTimeGetCurrent() - start) * 1000.0)
                return (.interrupted, maxObservedDiff, ms)
            }
            let elapsed = CFAbsoluteTimeGetCurrent() - start
            if elapsed >= clampedTimeout {
                let ms = Int(elapsed * 1000.0)
                return (changeDetectedAt != nil ? .pixelChange : .timeout, maxObservedDiff, ms)
            }
            emitTickIfNeeded(elapsed: elapsed)

            try? await Task.sleep(nanoseconds: 100_000_000)
            if Task.isCancelled || shouldCancel() {
                let ms = Int((CFAbsoluteTimeGetCurrent() - start) * 1000.0)
                return (.interrupted, maxObservedDiff, ms)
            }

            if let initId = initialWindowIdentity, let getCurId = currentWindowIdentity {
                let curId = getCurId()
                if !curId.isEmpty && curId != initId {
                    try? await Task.sleep(nanoseconds: 220_000_000)
                    let ms = Int((CFAbsoluteTimeGetCurrent() - start) * 1000.0)
                    return (.titleChanged, maxObservedDiff, ms)
                }
            }

            guard let base = baseline, let current = captureRegionLumaSignature(regionQuartz: regionQuartz) else { continue }
            let diffFromBase = Self.lumaSignatureDiff(base, current)
            if diffFromBase > maxObservedDiff {
                maxObservedDiff = diffFromBase
            }

            if diffFromBase >= minDiff {
                if let prev = lastChangedGrid {
                    let motion = Self.lumaSignatureDiff(prev, current)
                    if motion >= 0.004 {
                        changeDetectedAt = CFAbsoluteTimeGetCurrent()
                    }
                } else {
                    changeDetectedAt = CFAbsoluteTimeGetCurrent()
                }
                lastChangedGrid = current

                if let detected = changeDetectedAt,
                   (CFAbsoluteTimeGetCurrent() - detected) * 1000.0 >= Double(settleMs) {
                    let ms = Int((CFAbsoluteTimeGetCurrent() - start) * 1000.0)
                    return (.pixelChange, maxObservedDiff, ms)
                }
            }
        }
    }

    /// Zero-GPU pixel-change watcher for `wait_for_change` (forwards to `waitPassively` with `wakeOnChange: true`).
    public func waitForPixelChange(
        regionQuartz: CGRect?,
        baselineSignature: [UInt8]? = nil,
        timeoutSeconds: Double = 12.0,
        minDiff: Double = 0.006,
        settleMs: Int = 260,
        shouldCancel: @Sendable () -> Bool
    ) async -> (changed: Bool, diff: Double, waitedMs: Int) {
        let res = await waitPassively(
            seconds: timeoutSeconds,
            wakeOnChange: true,
            regionQuartz: regionQuartz,
            baselineSignature: baselineSignature,
            minDiff: minDiff,
            settleMs: settleMs,
            shouldCancel: shouldCancel
        )
        return (res.reason == .pixelChange || res.reason == .titleChanged, res.diff, res.waitedMs)
    }

    public func currentDisplayGeometry() -> DisplayGeometry {
        captureQueue.sync {
            if let d = self.currentDisplay {
                return d
            }
            let mainID = CGMainDisplayID()
            return DisplayGeometry(displayID: mainID, quartzBounds: CGDisplayBounds(mainID), scaleFactor: 2.0)
        }
    }

    public func latestVisionAnalysis() -> VisionAnalysis? {
        captureQueue.sync { self.latestAnalysis }
    }

    /// Crops a crisp native 1:1 patch (default 480x480 px from the 1920x1080 capture) centered around `quartzCenter`
    /// so Qwen4 can refine tiny UI targets (like tab close buttons or Blender icons) to sub-2-pixel accuracy!
    public func captureFoveatedCrop(
        aroundQuartz quartzCenter: CGPoint,
        cropSizePx: CGFloat = 480
    ) -> (jpegBase64: String, cropQuartzBounds: CGRect)? {
        captureQueue.sync {
            guard let pb = self.latestPixelBuffer, let disp = self.latestDisplay else { return nil }
            let fullW = CGFloat(CVPixelBufferGetWidth(pb))
            let fullH = CGFloat(CVPixelBufferGetHeight(pb))
            guard fullW > 0, fullH > 0, disp.quartzBounds.width > 0, disp.quartzBounds.height > 0 else { return nil }

            // Convert Quartz top-left point -> pixel top-left -> CoreImage bottom-left origin
            let normX = (quartzCenter.x - disp.quartzBounds.origin.x) / disp.quartzBounds.width
            let normY = (quartzCenter.y - disp.quartzBounds.origin.y) / disp.quartzBounds.height
            let pxX = normX * fullW
            let pxYTop = normY * fullH

            let w = min(cropSizePx, fullW)
            let h = min(cropSizePx, fullH)
            let left = min(max(pxX - w * 0.5, 0), fullW - w)
            let top = min(max(pxYTop - h * 0.5, 0), fullH - h)

            // CoreImage uses bottom-left Y origin; derive exact Quartz bounds from the integral pixel rect (0px drift!)
            let ciRect = CGRect(x: left, y: fullH - top - h, width: w, height: h).integral
            let exactLeft = ciRect.origin.x
            let exactTop = fullH - ciRect.origin.y - ciRect.height
            let exactW = ciRect.width
            let exactH = ciRect.height
            let cropped = CIImage(cvPixelBuffer: pb)
                .cropped(to: ciRect)
                .transformed(by: CGAffineTransform(translationX: -ciRect.origin.x, y: -ciRect.origin.y))

            let options: [CIImageRepresentationOption: Any] = [
                CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): 0.85
            ]
            guard let jpeg = ciContext.jpegRepresentation(of: cropped, colorSpace: colorSpace, options: options) else {
                return nil
            }

            let qRect = CGRect(
                x: disp.quartzBounds.origin.x + (exactLeft / fullW) * disp.quartzBounds.width,
                y: disp.quartzBounds.origin.y + (exactTop / fullH) * disp.quartzBounds.height,
                width: (exactW / fullW) * disp.quartzBounds.width,
                height: (exactH / fullH) * disp.quartzBounds.height
            )
            return (jpeg.base64EncodedString(), qRect)
        }
    }

    /// Candidate OCR box inside a local crop, expressed in Quartz screen coordinates (used by `selectBestTextTargetMatch`).
    public struct OCRTargetCandidate: Sendable {
        public let text: String
        public let quartzRect: CGRect
        public init(text: String, quartzRect: CGRect) {
            self.text = text
            self.quartzRect = quartzRect
        }
    }

    // Strictly non-label UI grammar/descriptor words (always safe to drop from descriptive targets)
    private static let ocrHardFillerWords: Set<String> = [
        "the", "a", "an", "in", "on", "at", "of", "to", "for", "from", "with", "and", "or",
        "button", "btn", "icon", "link", "tab", "box", "field", "input", "bar", "menu", "item",
        "option", "entry", "row", "panel", "dialog", "modal", "window", "sidebar", "list",
        "area", "text", "label", "card", "dropdown", "selector", "popover", "tooltip", "popup",
        "widget", "pill", "chip", "badge", "checkmark", "placeholder",
        "blue", "green", "red", "purple", "gray", "grey", "white", "black", "orange", "dark", "light",
        "top", "bottom", "left", "right", "upper", "lower", "actual", "main", "unread", "selected",
        "avoiding", "switcher", "org", "organization", "account", "compose", "composer",
        "hubspot", "clickup", "chrome", "safari", "gmail",
    ]
    // Context nouns that act as descriptors when stronger literal tokens exist (e.g. "COMPLETE status option"),
    // but are preserved when they ARE the sole target (e.g. "Status dropdown" or "Reply button").
    private static let ocrSoftContextWords: Set<String> = [
        "status", "task", "description", "section", "header", "title", "body",
        "chat", "conversation", "message", "form", "page", "view", "group",
        "column", "cell", "tag", "email", "reply", "draft",
    ]
    private static let ocrLocationContainerWords: Set<String> = [
        "dropdown", "menu", "sidebar", "list", "panel", "dialog", "modal", "window",
        "section", "header", "footer", "bar", "column", "row", "table", "card",
        "form", "page", "view", "description", "popover", "tooltip", "popup",
        "status", "task", "top", "bottom", "left", "right", "upper", "lower",
        "chrome", "safari", "gmail", "clickup", "hubspot",
    ]

    private static func parseOCRTargetQuery(_ target: String) -> (cleanTarget: String, tokens: [String], phrase: String, hasQuotedLiteral: Bool) {
        // 1. Prefer quoted literal phrase inside target if the model wrote e.g. `"Local OpenAI Skydive"`
        var hasQuotedLiteral = false
        var cleanTarget: String = {
            if let qStart = target.firstIndex(of: "\""),
               let qEnd = target[target.index(after: qStart)...].firstIndex(of: "\"") {
                let inner = String(target[target.index(after: qStart)..<qEnd]).trimmingCharacters(in: .whitespacesAndNewlines)
                if inner.count >= 2 {
                    hasQuotedLiteral = true
                    return inner
                }
            }
            if let qStart = target.firstIndex(of: "'"),
               let qEnd = target[target.index(after: qStart)...].firstIndex(of: "'") {
                let inner = String(target[target.index(after: qStart)..<qEnd]).trimmingCharacters(in: .whitespacesAndNewlines)
                if inner.count >= 2 {
                    hasQuotedLiteral = true
                    return inner
                }
            }
            return target
        }()

        // 2. For unquoted descriptive targets, strip trailing UI location phrases like
        //    `"COMPLETE option in the status dropdown"` -> `"COMPLETE option"` or
        //    `"invoice INV-101652 link in the task description"` -> `"invoice INV-101652 link"`.
        if !hasQuotedLiteral {
            let locationSeparators = [
                " in the ", " on the ", " inside the ", " under the ", " below the ",
                " above the ", " near the ", " next to the ", " next to ", " at the ",
                " from the ", " within the ", " inside ", " in ", " on ",
            ]
            let lowerClean = cleanTarget.lowercased()
            for sep in locationSeparators {
                if let sepRange = lowerClean.range(of: sep) {
                    let prefixStr = String(cleanTarget[..<sepRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                    let suffixStr = String(cleanTarget[sepRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                    let prefixMeaningful = prefixStr
                        .lowercased()
                        .components(separatedBy: CharacterSet.alphanumerics.inverted)
                        .filter { $0.count >= 2 && !ocrHardFillerWords.contains($0) }
                    let suffixWords = Set(
                        suffixStr
                            .lowercased()
                            .components(separatedBy: CharacterSet.alphanumerics.inverted)
                            .filter { !$0.isEmpty }
                    )
                    if !prefixMeaningful.isEmpty && !suffixWords.isDisjoint(with: ocrLocationContainerWords) {
                        cleanTarget = prefixStr
                        break
                    }
                }
            }
        }

        let hardStrippedTokens = cleanTarget
            .lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 2 && !ocrHardFillerWords.contains($0) }
        let softStrippedTokens = hardStrippedTokens.filter { !ocrSoftContextWords.contains($0) }
        let targetTokens = softStrippedTokens.isEmpty ? hardStrippedTokens : softStrippedTokens
        return (cleanTarget, targetTokens, targetTokens.joined(separator: " "), hasQuotedLiteral)
    }

    public static func normalizedTargetPhrase(for target: String) -> String {
        parseOCRTargetQuery(target).phrase
    }

    /// Pure, deterministic target-matching scorer for `VISION_TEXT_LOCK` (separated from Vision I/O for fast unit testing).
    /// Handles verbose prepositional target descriptions (e.g. `"COMPLETE option in the status dropdown"`,
    /// `"invoice INV-101652 link in the task description"`), two-tier filler stripping, and prevents form-control clicks
    /// from snapping upward onto external field labels above an input box (e.g. `"Security code"` above the CVC input).
    public static func selectBestTextTargetMatch(
        target: String,
        quartzCenter: CGPoint,
        candidates: [OCRTargetCandidate],
        maxShiftPt: CGFloat = 88
    ) -> (point: CGPoint, quartzRect: CGRect, matchedText: String)? {
        let formControlWords: Set<String> = [
            "field", "input", "dropdown", "select", "box", "textarea",
            "checkbox", "toggle", "switch", "slider", "composer", "picker", "combobox",
        ]
        let insideInputPlaceholderWords: Set<String> = [
            "search", "filter", "type", "ask", "enter", "write", "cvc", "cvv",
            "mm", "yy", "zip", "postal", "placeholder", "message", "comment",
            "find", "http", "https", "www", "url", "example",
        ]

        let parsed = parseOCRTargetQuery(target)
        let targetTokens = parsed.tokens
        let targetPhrase = parsed.phrase
        let hasQuotedLiteral = parsed.hasQuotedLiteral
        guard !targetTokens.isEmpty else { return nil }

        // Classify form controls from `cleanTarget` (AFTER stripping location suffixes like `"in the status dropdown"`)
        // so menu items inside a dropdown aren't falsely restricted to a 20pt vertical lock window!
        let cleanTargetTokens = Set(
            parsed.cleanTarget.lowercased()
                .components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { !$0.isEmpty }
        )
        let isFormControlTarget = !cleanTargetTokens.isDisjoint(with: formControlWords)
        let effectiveMaxShiftPt: CGFloat = isFormControlTarget ? 72.0 : min(maxShiftPt, 88.0)
        let effectiveMaxShiftY: CGFloat = isFormControlTarget ? 20.0 : 65.0
        let exactSameRowMaxShiftX: CGFloat = isFormControlTarget ? effectiveMaxShiftPt : max(effectiveMaxShiftPt, 145.0)
        let exactSameRowMaxShiftY: CGFloat = 28.0

        var bestCombined: Double = -Double.infinity
        var bestPoint: CGPoint?
        var bestRect: CGRect?
        var bestText: String = ""

        for cand in candidates {
            let rawText = cand.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawText.isEmpty else { continue }
            let candTokens = rawText
                .lowercased()
                .components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { $0.count >= 2 }
            guard !candTokens.isEmpty else { continue }
            let candPhrase = candTokens.joined(separator: " ")

            let qRect = cand.quartzRect
            let pt = CGPoint(x: qRect.midX, y: qRect.midY)
            let signedShiftY = pt.y - quartzCenter.y
            let dx = abs(pt.x - quartzCenter.x)
            let dy = abs(signedShiftY)
            let dist = hypot(dx, dy)
            let isExactSameRowMatch = !isFormControlTarget
                && candPhrase == targetPhrase
                && dx <= exactSameRowMaxShiftX
                && dy <= exactSameRowMaxShiftY
            guard (dist <= effectiveMaxShiftPt && dy <= effectiveMaxShiftY) || isExactSameRowMatch else { continue }

            // Guard against snapping UPWARD out of an input box onto an external field label positioned above it
            // (e.g. clicking inside the CVC box with target="Security code CVC field" and snapping -8pt up to "Security code").
            if isFormControlTarget && !hasQuotedLiteral && signedShiftY < -4.0 {
                let candWordSet = Set(candTokens)
                let looksLikePlaceholder = !candWordSet.isDisjoint(with: insideInputPlaceholderWords)
                    || rawText.contains("@")
                    || rawText.contains("...")
                    || rawText.contains("/")
                if !looksLikePlaceholder {
                    continue
                }
            }

            let candSet = Set(candTokens)
            let matchedCount = targetTokens.filter { tok in
                candSet.contains(tok) || candTokens.contains(where: { ($0.hasPrefix(tok) || tok.hasPrefix($0)) && min($0.count, tok.count) >= 4 })
            }.count
            let recall = Double(matchedCount) / Double(targetTokens.count)
            let precision = Double(matchedCount) / Double(max(candTokens.count, 1))
            let firstTok = targetTokens[0]
            let matchesFirstToken = candSet.contains(firstTok) || candTokens.contains(where: { ($0.hasPrefix(firstTok) || firstTok.hasPrefix($0)) && min($0.count, firstTok.count) >= 4 })

            // Compute exact or proximity-aware token-overlap match score
            let score: Double
            if candPhrase == targetPhrase {
                score = 1.0
            } else if candPhrase.contains(targetPhrase) && targetPhrase.count >= 3 {
                score = 0.95
            } else if dist <= 28.0 && dy <= 16.0 && precision >= 0.5 && matchedCount >= 1 && matchesFirstToken {
                // Model pointed right at a concise button label (e.g. "Manage" for "Manage Grand Avenue Software")
                score = 0.94
            } else if dist <= 40.0 && dy <= 34.0 && precision >= 0.75 && matchedCount >= 1 && matchesFirstToken {
                // Model aimed close to an exact-prefix option/button (e.g. "COMPLETE" with minor vertical offset)
                score = 0.90
            } else if targetPhrase.contains(candPhrase) && candTokens.count >= 2 {
                // Only allow a partial phrase jump when close OR covering most of the target tokens
                guard dist <= 45.0 || recall >= 0.75 else { continue }
                score = 0.86
            } else {
                score = (recall * 0.72) + (precision * 0.28)
            }

            let minScore: Double = dist > 45.0 ? 0.78 : 0.72
            if dist > 45.0 && recall < 0.75 && candPhrase != targetPhrase && !candPhrase.contains(targetPhrase) {
                continue
            }
            guard score >= minScore else { continue }

            // Strong proximity preference so nearby buttons always beat distant card titles
            let combined = score - Double(dist) * 0.0030
            if combined > bestCombined {
                bestCombined = combined
                bestPoint = pt
                bestRect = qRect
                bestText = rawText
            }
        }

        guard let finalPt = bestPoint, let finalRect = bestRect else { return nil }
        return (finalPt, finalRect, bestText)
    }

    /// Ultra-fast (~10-18ms, 0% GPU, 100% pure pixels on Apple Neural Engine) Vision OCR target lock-on
    /// inside a tight native crop around the model's rough click point.
    /// Returns the exact Quartz center + matched text ONLY when a high-confidence text match is found
    /// within strict proximity bounds of `quartzCenter` (otherwise returns `nil` so the model's original point is untouched!).
    public func locateTextTargetInCrop(
        aroundQuartz quartzCenter: CGPoint,
        target: String,
        cropWidthPx: CGFloat = 460,
        cropHeightPx: CGFloat = 220,
        maxShiftPt: CGFloat = 88
    ) -> (point: CGPoint, quartzRect: CGRect, matchedText: String, latencyMs: Double)? {
        let t0 = CFAbsoluteTimeGetCurrent()
        let extracted: (cgImage: CGImage, cropQuartz: CGRect)? = captureQueue.sync {
            guard let pb = self.latestPixelBuffer, let disp = self.latestDisplay else { return nil }
            let fullW = CGFloat(CVPixelBufferGetWidth(pb))
            let fullH = CGFloat(CVPixelBufferGetHeight(pb))
            guard fullW > 0, fullH > 0, disp.quartzBounds.width > 0, disp.quartzBounds.height > 0 else { return nil }

            let scaleX = fullW / disp.quartzBounds.width
            let scaleY = fullH / disp.quartzBounds.height
            let normX = (quartzCenter.x - disp.quartzBounds.origin.x) / disp.quartzBounds.width
            let normY = (quartzCenter.y - disp.quartzBounds.origin.y) / disp.quartzBounds.height
            let pxX = normX * fullW
            let pxYTop = normY * fullH

            // Guarantee at least +-165pt horizontal and +-105pt vertical search coverage on both 1x and 2x Retina displays
            let w = min(max(cropWidthPx, ceil(330.0 * scaleX)), fullW)
            let h = min(max(cropHeightPx, ceil(210.0 * scaleY)), fullH)
            let left = min(max(pxX - w * 0.5, 0), fullW - w)
            let top = min(max(pxYTop - h * 0.5, 0), fullH - h)

            let ciRect = CGRect(x: left, y: fullH - top - h, width: w, height: h).integral
            let exactLeft = ciRect.origin.x
            let exactTop = fullH - ciRect.origin.y - ciRect.height
            let cropped = CIImage(cvPixelBuffer: pb)
                .cropped(to: ciRect)
                .transformed(by: CGAffineTransform(translationX: -ciRect.origin.x, y: -ciRect.origin.y))

            guard let cgImg = ciContext.createCGImage(cropped, from: cropped.extent) else { return nil }
            let qRect = CGRect(
                x: disp.quartzBounds.origin.x + (exactLeft / fullW) * disp.quartzBounds.width,
                y: disp.quartzBounds.origin.y + (exactTop / fullH) * disp.quartzBounds.height,
                width: (ciRect.width / fullW) * disp.quartzBounds.width,
                height: (ciRect.height / fullH) * disp.quartzBounds.height
            )
            return (cgImg, qRect)
        }
        guard let (cgImage, cropQuartz) = extracted else { return nil }

        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.minimumTextHeight = 0.025
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return nil
        }
        guard let observations = request.results, !observations.isEmpty else { return nil }

        // Extract clean target phrase for sub-box tightening when an OCR line contains multiple labels
        let cleanQuery = Self.normalizedTargetPhrase(for: target)
        var candidates: [OCRTargetCandidate] = []
        candidates.reserveCapacity(observations.count)
        for obs in observations {
            guard let cand = obs.topCandidates(1).first else { continue }
            let rawText = cand.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawText.isEmpty else { continue }

            var normBox = obs.boundingBox
            if cleanQuery.count >= 3,
               rawText.lowercased() != cleanQuery,
               let range = rawText.lowercased().range(of: cleanQuery),
               let subBox = try? cand.boundingBox(for: range)?.boundingBox {
                normBox = subBox
            }

            // Vision normalized coordinates have bottom-left origin; convert to Quartz top-left
            let qRect = CGRect(
                x: cropQuartz.origin.x + normBox.minX * cropQuartz.width,
                y: cropQuartz.origin.y + (1.0 - normBox.maxY) * cropQuartz.height,
                width: normBox.width * cropQuartz.width,
                height: normBox.height * cropQuartz.height
            )
            candidates.append(OCRTargetCandidate(text: rawText, quartzRect: qRect))
        }

        guard let match = Self.selectBestTextTargetMatch(
            target: target,
            quartzCenter: quartzCenter,
            candidates: candidates,
            maxShiftPt: maxShiftPt
        ) else {
            return nil
        }
        let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
        return (match.point, match.quartzRect, match.matchedText, ms)
    }

    // MARK: - Private (captureQueue only)

    private func computeTinyLumaGrid(pixelBuffer: CVPixelBuffer, cols: Int = 32, rows: Int = 18) -> [UInt8]? {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        guard width >= cols, height >= rows else { return nil }

        let ptr = base.assumingMemoryBound(to: UInt8.self)
        var grid = [UInt8](repeating: 0, count: cols * rows)
        for r in 0..<rows {
            let y = (r * height) / rows
            let rowPtr = ptr + y * bytesPerRow
            for c in 0..<cols {
                let x = (c * width) / cols
                let px = rowPtr + x * 4
                // BGRA -> fast integer luma
                let b = Int(px[0])
                let g = Int(px[1])
                let red = Int(px[2])
                grid[r * cols + c] = UInt8((red * 77 + g * 150 + b * 29) >> 8)
            }
        }
        return grid
    }

    private func gridDifference(_ a: [UInt8], _ b: [UInt8]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 1.0 }
        var diffSum = 0
        for i in 0..<a.count {
            let d = abs(Int(a[i]) - Int(b[i]))
            if d > 8 { // ignore subtle subpixel/noise jitter
                diffSum += d
            }
        }
        return Double(diffSum) / Double(a.count * 255)
    }

    private func computeRegionRGBGrid(
        pixelBuffer: CVPixelBuffer,
        display: DisplayGeometry,
        regionQuartz: CGRect?,
        cols: Int = 24,
        rows: Int = 24
    ) -> [UInt8]? {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        guard width >= cols, height >= rows else { return nil }

        var pxLeft = 0
        var pxTop = 0
        var pxW = width
        var pxH = height
        if let rq = regionQuartz, display.quartzBounds.width > 0, display.quartzBounds.height > 0 {
            let clamped = rq.intersection(display.quartzBounds)
            if clamped.width >= 16, clamped.height >= 16 {
                let nx1 = (clamped.minX - display.quartzBounds.minX) / display.quartzBounds.width
                let ny1 = (clamped.minY - display.quartzBounds.minY) / display.quartzBounds.height
                let nx2 = (clamped.maxX - display.quartzBounds.minX) / display.quartzBounds.width
                let ny2 = (clamped.maxY - display.quartzBounds.minY) / display.quartzBounds.height
                pxLeft = max(0, min(width - 1, Int((nx1 * CGFloat(width)).rounded(.down))))
                pxTop = max(0, min(height - 1, Int((ny1 * CGFloat(height)).rounded(.down))))
                let pxRight = max(pxLeft + 1, min(width, Int((nx2 * CGFloat(width)).rounded(.up))))
                let pxBottom = max(pxTop + 1, min(height, Int((ny2 * CGFloat(height)).rounded(.up))))
                pxW = max(1, pxRight - pxLeft)
                pxH = max(1, pxBottom - pxTop)
            }
        }

        let ptr = base.assumingMemoryBound(to: UInt8.self)
        var grid = [UInt8](repeating: 0, count: cols * rows * 3)
        var out = 0
        for r in 0..<rows {
            let y = min(height - 1, pxTop + ((r * 2 + 1) * pxH) / (rows * 2))
            let rowPtr = ptr + y * bytesPerRow
            for c in 0..<cols {
                let x = min(width - 1, pxLeft + ((c * 2 + 1) * pxW) / (cols * 2))
                let px = rowPtr + x * 4
                // BGRA -> R, G, B
                grid[out] = px[2]
                grid[out + 1] = px[1]
                grid[out + 2] = px[0]
                out += 3
            }
        }
        return grid
    }

    /// Renders a subtle 0..1000 coordinate ruler & 10x10 hairlines onto an offscreen VLM-only image copy.
    /// Never displayed to the user; dramatically improves spatial accuracy for chessboards, Blender, sliders, and tiny web buttons.
    private func encodeJPEGWithCoordinateGrid(_ image: CGImage, quality: CGFloat) -> Data? {
        let w = image.width
        let h = image.height
        guard w >= 120, h >= 120,
              let ctx = CGContext(
                  data: nil,
                  width: w,
                  height: h,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return nil
        }

        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))

        // Flip to top-left origin so Y=0 is top and Y=1000 is bottom (matching Helldive's 0..1000 coord space!)
        ctx.saveGState()
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)

        // Subtle dual-tone hairlines (dark shadow + bright cyan) readable over BOTH dark and light UIs
        for step in stride(from: 100, through: 900, by: 100) {
            let frac = CGFloat(step) / 1000.0
            let gx = (frac * CGFloat(w)).rounded() + 0.5
            let gy = (frac * CGFloat(h)).rounded() + 0.5

            ctx.setLineWidth(1.5)
            ctx.setStrokeColor(CGColor(red: 0, green: 0, blue: 0, alpha: 0.20))
            ctx.move(to: CGPoint(x: gx, y: 0)); ctx.addLine(to: CGPoint(x: gx, y: CGFloat(h)))
            ctx.move(to: CGPoint(x: 0, y: gy)); ctx.addLine(to: CGPoint(x: CGFloat(w), y: gy))
            ctx.strokePath()

            ctx.setLineWidth(0.75)
            ctx.setStrokeColor(CGColor(red: 0.20, green: 0.92, blue: 1.0, alpha: 0.30))
            ctx.move(to: CGPoint(x: gx, y: 0)); ctx.addLine(to: CGPoint(x: gx, y: CGFloat(h)))
            ctx.move(to: CGPoint(x: 0, y: gy)); ctx.addLine(to: CGPoint(x: CGFloat(w), y: gy))
            ctx.strokePath()
        }

        // Crisp miniature coordinate labels along top & left edges (thread-safe pure CoreText on captureQueue)
        let ctFont = CTFontCreateWithName("Menlo-Bold" as CFString, 9.5, nil)
        let ctColor = CGColor(srgbRed: 0.45, green: 0.96, blue: 1.0, alpha: 0.95)
        let ctAttrs: [CFString: Any] = [
            kCTFontAttributeName: ctFont,
            kCTForegroundColorAttributeName: ctColor,
        ]
        let ascent = CTFontGetAscent(ctFont)
        let lineH = ceil(ascent + CTFontGetDescent(ctFont))
        for step in stride(from: 100, through: 900, by: 100) {
            let label = "\(step)"
            guard let attrStr = CFAttributedStringCreate(kCFAllocatorDefault, label as CFString, ctAttrs as CFDictionary) else {
                continue
            }
            let line = CTLineCreateWithAttributedString(attrStr)
            let width = ceil(CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)))
            let frac = CGFloat(step) / 1000.0

            // Top X-axis pill
            let tx = min(max(frac * CGFloat(w) - width * 0.5, 2), CGFloat(w) - width - 4)
            let topBg = CGRect(x: tx - 2, y: 2, width: width + 4, height: lineH + 1)
            ctx.setFillColor(CGColor(red: 0.04, green: 0.06, blue: 0.10, alpha: 0.72))
            ctx.fill(topBg)
            ctx.saveGState()
            ctx.textMatrix = CGAffineTransform(scaleX: 1.0, y: -1.0)
            ctx.textPosition = CGPoint(x: tx, y: 2 + ascent)
            CTLineDraw(line, ctx)
            ctx.restoreGState()

            // Left Y-axis pill
            let ty = min(max(frac * CGFloat(h) - lineH * 0.5, 16), CGFloat(h) - lineH - 3)
            let leftBg = CGRect(x: 2, y: ty - 1, width: width + 4, height: lineH + 1)
            ctx.setFillColor(CGColor(red: 0.04, green: 0.06, blue: 0.10, alpha: 0.72))
            ctx.fill(leftBg)
            ctx.saveGState()
            ctx.textMatrix = CGAffineTransform(scaleX: 1.0, y: -1.0)
            ctx.textPosition = CGPoint(x: 4, y: ty - 1 + ascent)
            CTLineDraw(line, ctx)
            ctx.restoreGState()
        }
        ctx.restoreGState()

        guard let outCG = ctx.makeImage() else { return nil }
        let outCI = CIImage(cgImage: outCG)
        let opts: [CIImageRepresentationOption: Any] = [
            CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): quality
        ]
        return ciContext.jpegRepresentation(of: outCI, colorSpace: colorSpace, options: opts)
    }

    private func encodeSnapshotLocked(
        pixelBuffer: CVPixelBuffer,
        display: DisplayGeometry,
        changedFraction: Double,
        drawCoordinateGrid: Bool = false
    ) -> (snapshot: ScreenFrameSnapshot, ocrJpegData: Data)? {
        let t0 = CFAbsoluteTimeGetCurrent()
        let fullCI = CIImage(cvPixelBuffer: pixelBuffer)
        let srcW = CGFloat(CVPixelBufferGetWidth(pixelBuffer))
        let srcH = CGFloat(CVPixelBufferGetHeight(pixelBuffer))

        let options: [CIImageRepresentationOption: Any] = [
            CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): jpegQuality
        ]

        // 1. Crisp 2560px JPEG for ANE Vision OCR (never gridded!)
        guard let ocrJpeg = ciContext.jpegRepresentation(of: fullCI, colorSpace: colorSpace, options: options) else {
            return nil
        }

        // 2. Fast 1280x720 JPEG for Inkling vision KV prefix cache
        let llmW: Int
        let llmH: Int
        let scaledForLLM: CIImage
        if srcW > llmVisionMaxWidth {
            let scale = llmVisionMaxWidth / srcW
            scaledForLLM = fullCI.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            llmW = Int((srcW * scale).rounded())
            llmH = Int((srcH * scale).rounded())
        } else {
            scaledForLLM = fullCI
            llmW = Int(srcW)
            llmH = Int(srcH)
        }

        let llmJpeg: Data
        if drawCoordinateGrid,
           let baseCG = ciContext.createCGImage(scaledForLLM, from: scaledForLLM.extent),
           let gridded = encodeJPEGWithCoordinateGrid(baseCG, quality: jpegQuality) {
            llmJpeg = gridded
        } else {
            llmJpeg = ciContext.jpegRepresentation(of: scaledForLLM, colorSpace: colorSpace, options: options) ?? ocrJpeg
        }

        // Render compact 512px-wide CGImage directly for ClefVisionManager (Vision_P784 uses ~448x252 anyway!)
        let clefScale = min(1.0, 512.0 / max(srcW, 1.0))
        let clefCI = fullCI.transformed(by: CGAffineTransform(scaleX: clefScale, y: clefScale))
        let clefCGImage = ciContext.createCGImage(clefCI, from: clefCI.extent)

        let elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
        frameCounter += 1
        let sizedDisplay = DisplayGeometry(
            displayID: display.displayID,
            quartzBounds: display.quartzBounds,
            scaleFactor: display.scaleFactor,
            imagePixelSize: CGSize(width: llmW, height: llmH)
        )
        let snap = ScreenFrameSnapshot(
            id: frameCounter,
            timestamp: Date(),
            display: sizedDisplay,
            jpegBase64: llmJpeg.base64EncodedString(),
            cgImage: clefCGImage,
            width: llmW,
            height: llmH,
            byteCount: llmJpeg.count,
            encodeLatencyMs: elapsedMs,
            changedFraction: changedFraction
        )
        return (snap, ocrJpeg)
    }

    private func scheduleSettleEmitLocked(changedFraction: Double) {
        let now = Date()
        // Escape hatch: never starve during continuous motion (e.g. scrolling/video)
        if now.timeIntervalSince(lastEmitDate) >= maxStaleDuringMotionSeconds {
            settleWorkItem?.cancel()
            settleWorkItem = nil
            emitCurrentLocked(changedFraction: changedFraction)
            return
        }

        // If a timer is already scheduled and the screen is NOT actively moving frame-to-frame, let it fire!
        if settleWorkItem != nil {
            return
        }

        let elapsedSinceLast = now.timeIntervalSince(lastEmitDate)
        let delay = max(settleDelaySeconds, minPrewarmIntervalSeconds - elapsedSinceLast)

        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isRunning else { return }
            self.settleWorkItem = nil
            self.emitCurrentLocked(changedFraction: changedFraction)
        }
        settleWorkItem = work
        captureQueue.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func emitCurrentLocked(changedFraction: Double) {
        guard let pb = latestPixelBuffer, let disp = latestDisplay else { return }
        if let grid = computeTinyLumaGrid(pixelBuffer: pb) {
            if let prev = lastEncodedLuma {
                let diff = gridDifference(prev, grid)
                if diff < minChangeThreshold {
                    hasUnemittedChange = false
                    return
                }
            }
            lastEncodedLuma = grid
        }
        guard let encoded = encodeSnapshotLocked(pixelBuffer: pb, display: disp, changedFraction: changedFraction) else {
            return
        }
        let snapshot = encoded.snapshot
        let ocrJpeg = encoded.ocrJpegData
        latestSnapshot = snapshot
        hasUnemittedChange = false
        lastEmitDate = Date()
        DiagnosticsLog.log("ScreenWatcher emitted frame #\(snapshot.id) LLM=\(snapshot.width)x\(snapshot.height) (\(snapshot.byteCount/1024)KB) OCR=\(ocrJpeg.count/1024)KB encode=\(Int(snapshot.encodeLatencyMs))ms diff=\(String(format: "%.3f", changedFraction))")
        let callback = onSettledFrame
        callback?(snapshot)

        // Dispatch ANE Vision OCR + Saliency (drop background frame if ANE is still finishing a prior one so queue never backs up!)
        if !isVisionBusy {
            isVisionBusy = true
            let frameID = snapshot.id
            visionQueue.async { [weak self] in
                guard let self else { return }
                let analysis = self.visionAnalyzer.analyze(jpegData: ocrJpeg, frameID: frameID, display: disp)
                self.captureQueue.async {
                    self.latestAnalysis = analysis
                    self.isVisionBusy = false
                }
                let sampleTexts = analysis.ocrBoxes.prefix(5).map(\.text).joined(separator: " | ")
                DiagnosticsLog.log("VisionANE frame #\(frameID) ocrBoxes=\(analysis.ocrBoxes.count) latency=\(Int(analysis.latencyMs))ms sample=[\(sampleTexts)]")
                self.onVisionAnalysis?(analysis)
            }
        }
    }
}

extension ScreenWatcher: SCStreamOutput, SCStreamDelegate {
    public func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, isRunning else { return }
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let first = attachments.first,
              let statusRaw = first[.status] as? Int,
              let status = SCFrameStatus(rawValue: statusRaw),
              status == .complete else {
            return
        }
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        // Always keep latest frame available on demand (zero-overhead pointer retain!)
        latestPixelBuffer = pixelBuffer
        lastFrameReceivedAt = CFAbsoluteTimeGetCurrent()

        // In Pure-Vision mode (`backgroundPrewarmEnabled == false`), skip idle JPEG/OCR/oMLX spam completely!
        guard backgroundPrewarmEnabled else {
            if latestSnapshot == nil, let disp = latestDisplay,
               let encoded = encodeSnapshotLocked(pixelBuffer: pixelBuffer, display: disp, changedFraction: 1.0) {
                latestSnapshot = encoded.snapshot
                lastEmitDate = Date()
            }
            return
        }

        guard let grid = computeTinyLumaGrid(pixelBuffer: pixelBuffer) else { return }

        // First frame ever -> emit right away so Qwen4 warms immediately on startup!
        if lastEncodedLuma == nil {
            lastSampleLuma = grid
            emitCurrentLocked(changedFraction: 1.0)
            return
        }

        // 1. Check frame-to-frame motion (only reset settle debounce when pixels are actively moving!)
        let frameDelta = lastSampleLuma.map { gridDifference($0, grid) } ?? 0.0
        lastSampleLuma = grid
        if frameDelta >= frameMotionThreshold {
            rawChangeCounter &+= 1
            lastMotionDate = Date()
            // Reset settle timer while actively scrolling/dragging, up to maxStaleDuringMotionSeconds
            if Date().timeIntervalSince(lastEmitDate) < maxStaleDuringMotionSeconds {
                settleWorkItem?.cancel()
                settleWorkItem = nil
            }
        }

        // 2. Check cumulative change vs last emitted frame
        if let prevEncoded = lastEncodedLuma {
            let diffFromEncoded = gridDifference(prevEncoded, grid)
            if diffFromEncoded >= minChangeThreshold {
                hasUnemittedChange = true
                scheduleSettleEmitLocked(changedFraction: diffFromEncoded)
            }
        }
    }

    public func stream(_ stream: SCStream, didStopWithError error: any Error) {
        DiagnosticsLog.log("ScreenCaptureKit stopped with error: \(error.localizedDescription) -> auto-restarting")
        captureQueue.async {
            if self.stream === stream {
                self.stream = nil
                self.isRunning = false
            }
        }
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 350_000_000)
            await self?.restartStream(targetDisplayID: nil, reason: "stream_error_recovery")
        }
    }
}
