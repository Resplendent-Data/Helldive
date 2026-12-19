import AppKit
import CoreGraphics
import Foundation

/// Resplendent Data Tactile Skin (`data-rs-skin='tactile'`) hardware palette:
/// Indigo-tinted frame (#F3F3F9), crisp white standing keys (#FFFFFF) with physical walls (#D9D9E5),
/// sunk wells (#ECECF6), deep indigo ink (#15152C), Brand Violet (#7A4CF2), and Brand Gold (#FAC951).
private enum ResplendentPalette {
    static let surfaceKey = NSColor(calibratedRed: 1.000, green: 1.000, blue: 1.000, alpha: 1.0)      // #FFFFFF
    static let surfaceCard = NSColor(calibratedRed: 1.000, green: 1.000, blue: 1.000, alpha: 0.985)   // #FFFFFF
    static let chassisFrame = NSColor(calibratedRed: 0.953, green: 0.953, blue: 0.976, alpha: 1.0)    // #F3F3F9
    static let sunkWell = NSColor(calibratedRed: 0.925, green: 0.925, blue: 0.965, alpha: 1.0)        // #ECECF6
    static let sunkWellDeep = NSColor(calibratedRed: 0.878, green: 0.878, blue: 0.937, alpha: 1.0)    // #E0E0EF
    static let keyWallNeutral = NSColor(calibratedRed: 0.851, green: 0.851, blue: 0.898, alpha: 1.0)  // #D9D9E5
    static let hairline = NSColor(calibratedRed: 0.784, green: 0.784, blue: 0.871, alpha: 1.0)        // #C8C8DE
    static let inkMuted = NSColor(calibratedRed: 0.459, green: 0.459, blue: 0.604, alpha: 1.0)        // #75759A
    static let inkSecondary = NSColor(calibratedRed: 0.227, green: 0.227, blue: 0.369, alpha: 1.0)    // #3A3A5E
    static let inkPrimary = NSColor(calibratedRed: 0.082, green: 0.082, blue: 0.173, alpha: 1.0)      // #15152C

    // Brand Violet primary scale
    static let violetLift = NSColor(calibratedRed: 0.635, green: 0.498, blue: 0.969, alpha: 1.0)      // #A27FF7 (matrix lit)
    static let violet = NSColor(calibratedRed: 0.478, green: 0.298, blue: 0.949, alpha: 1.0)          // #7A4CF2
    static let violetDeep = NSColor(calibratedRed: 0.396, green: 0.224, blue: 0.847, alpha: 1.0)      // #6539D8
    static let violetWall = NSColor(calibratedRed: 0.310, green: 0.169, blue: 0.702, alpha: 1.0)      // #4F2BB3

    // Brand Gold (completed answers, news, reply badge, checkmark matrix)
    static let brandGold = NSColor(calibratedRed: 0.980, green: 0.788, blue: 0.318, alpha: 1.0)       // #FAC951
    static let brandGoldDeep = NSColor(calibratedRed: 0.788, green: 0.592, blue: 0.000, alpha: 1.0)   // #C99700

    // Semantic status colors (Resplendent themes.scss)
    static let statusSuccess = NSColor(calibratedRed: 0.000, green: 0.839, blue: 0.561, alpha: 1.0)   // #00D68F
    static let statusSuccessInk = NSColor(calibratedRed: 0.000, green: 0.659, blue: 0.443, alpha: 1.0)// #00A871
    static let statusInfo = NSColor(calibratedRed: 0.000, green: 0.584, blue: 1.000, alpha: 1.0)      // #0095FF
    static let statusWarning = NSColor(calibratedRed: 1.000, green: 0.667, blue: 0.000, alpha: 1.0)   // #FFAA00
    static let statusDanger = NSColor(calibratedRed: 1.000, green: 0.239, blue: 0.443, alpha: 1.0)    // #FF3D71

    // Voxel Matrix screen & lifted brick colors
    static let matrixTube = NSColor(calibratedRed: 0.016, green: 0.024, blue: 0.047, alpha: 1.0)      // #04060C
    static let matrixIdleSilver = NSColor(calibratedRed: 0.706, green: 0.710, blue: 0.722, alpha: 1.0)// #B4B5B8
    static let matrixSuccessLift = NSColor(calibratedRed: 0.173, green: 0.902, blue: 0.608, alpha: 1.0)// #2CE69B
    static let matrixDangerLift = NSColor(calibratedRed: 1.000, green: 0.365, blue: 0.541, alpha: 1.0) // #FF5D8A

    // Tactile chart / drawing series ($tactile-default-series)
    static let seriesOrange = NSColor(calibratedRed: 0.949, green: 0.443, blue: 0.110, alpha: 1.0)    // #F2711C
    static let seriesTeal = NSColor(calibratedRed: 0.055, green: 0.624, blue: 0.557, alpha: 1.0)      // #0E9F8E
    static let seriesRose = NSColor(calibratedRed: 0.878, green: 0.271, blue: 0.482, alpha: 1.0)      // #E0457B
    static let seriesGreen = NSColor(calibratedRed: 0.310, green: 0.604, blue: 0.114, alpha: 1.0)     // #4F9A1D

    // Indigo-tinted shadow & specular bevel
    static let shadowBase = NSColor(calibratedRed: 0.082, green: 0.082, blue: 0.173, alpha: 1.0)      // rgb(21, 21, 44)
    static let bevelHighlight = NSColor.white.withAlphaComponent(0.92)

    static func resolveDrawingColor(_ name: String) -> (accent: NSColor, halo: NSColor) {
        let key = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .replacingOccurrences(of: "-", with: "_")
            .replacingOccurrences(of: " ", with: "_")
        switch key {
        case "", "violet", "purple", "primary", "accent", "resplendent":
            return (violet, surfaceKey)
        case "gold", "brand_gold", "amber", "yellow", "caution":
            return (brandGold, inkPrimary)
        case "orange", "coral", "signal", "signal_orange":
            return (seriesOrange, surfaceKey)
        case "teal", "cyan", "aqua":
            return (seriesTeal, surfaceKey)
        case "red", "rose", "crimson", "danger", "record":
            return (statusDanger, surfaceKey)
        case "blue", "info":
            return (statusInfo, surfaceKey)
        case "green", "live", "emerald", "mint", "success":
            return (seriesGreen, surfaceKey)
        case "charcoal", "ink", "indigo", "black", "dark":
            return (inkPrimary, surfaceKey)
        case "gray", "grey", "slate", "warm_gray", "muted":
            return (inkMuted, surfaceKey)
        case "white", "offwhite", "off_white", "chalk", "light":
            return (surfaceKey, inkPrimary)
        default:
            if key.hasPrefix("#"), key.count == 7,
               let hex = UInt32(key.dropFirst(), radix: 16) {
                let r = CGFloat((hex >> 16) & 0xFF) / 255.0
                let g = CGFloat((hex >> 8) & 0xFF) / 255.0
                let b = CGFloat(hex & 0xFF) / 255.0
                let col = NSColor(calibratedRed: r, green: g, blue: b, alpha: 1.0)
                let luma = 0.299 * r + 0.587 * g + 0.114 * b
                return (col, luma > 0.72 ? inkPrimary : surfaceKey)
            }
            return (violet, surfaceKey)
        }
    }
}

/// 60 Hz active-only flipped CoreGraphics canvas rendering Helldive's Resplendent Data Tactile HUD:
/// - Standing pure-white precision pointer with indigo outline, Brand Violet core dot, and tactile key tag
/// - Resplendent Violet viewfinder corner brackets and tactile drafting primitives
/// - Spring-animated non-occluding standing white spec cards with Brand Gold reply badges & upright status ticks
/// - Top-center fixed-size floating Helldive pill with recessed 5x5 3D Voxel Matrix throbber & separate fixed readout tray
@MainActor
public final class OverlayCanvasView: NSView {
    public override var isFlipped: Bool { true }

    public var screenQuartzOrigin: CGPoint = .zero
    public var showHUD: Bool = true
    public var showDebugMask: Bool = false {
        didSet { needsDisplay = true }
    }
    public var onAnnotationsChanged: (() -> Void)?
    public var onClearAllRequested: (() -> Void)?
    public var onOpenSettingsRequested: (() -> Void)?
    public var onQuitRequested: (() -> Void)?
    public var onToggleCommandBarRequested: (() -> Void)?
    public var onToggleVoiceRequested: (() -> Void)?
    public var onTogglePauseRequested: (() -> Void)?
    public var onEmergencyAbortRequested: (() -> Void)?

    // AI Cursor spring state (local view coordinates)
    private var cursorVisible: Bool = false
    private var cursorPos: CGPoint = CGPoint(x: 400, y: 300)
    private var cursorVelocity: CGPoint = .zero
    private var cursorTarget: CGPoint = CGPoint(x: 400, y: 300)
    private var cursorBadgeText: String = ""
    private var cursorAlpha: CGFloat = 0.0
    private var trailPoints: [(point: CGPoint, time: CFAbsoluteTime)] = []

    // Active mechanical switch click rings
    private struct Ripple {
        let center: CGPoint
        let startTime: CFAbsoluteTime
        let color: NSColor
    }
    private var ripples: [Ripple] = []

    // Active highlight box (static, cleared by one-shot timer so idle CPU stays near 0%)
    private var highlightRect: CGRect?
    private var highlightExpiry: CFAbsoluteTime = 0
    private var highlightClearTimer: Timer?

    // Programmatic vector drawings (circles, ellipses, rects, highlights, arrows, lines, freehand paths)
    private var drawings: [OverlayDrawing] = []
    private var drawingWakeTimer: Timer?
    private static let drawingRevealSeconds: CFAbsoluteTime = 0.28
    private static let drawingFadeOutSeconds: CFAbsoluteTime = 0.75

    private struct CardMetrics {
        let size: CGSize
        let pad: CGFloat
        let headerHeight: CGFloat
        let bodyHeight: CGFloat
        let bodyGap: CGFloat
        let cornerRadius: CGFloat
        let wallHeight: CGFloat
        let titleFontSize: CGFloat
        let badgeFontSize: CGFloat
        let bodyFontSize: CGFloat
        let lineSpacing: CGFloat
        let paragraphSpacing: CGFloat
    }

    // Spring-animated non-occluding spec cards (with pause-on-hover countdown timer & interactive X close)
    private struct AnimatedCard {
        var annotation: OverlayAnnotation
        var metrics: CardMetrics
        var size: CGSize { metrics.size }
        var currentOrigin: CGPoint
        var velocity: CGPoint
        var targetOrigin: CGPoint
        var alpha: CGFloat
        var targetAlpha: CGFloat
        var isRetreating: Bool
        var hasPlacedInitial: Bool
        var totalDuration: TimeInterval?
        var remainingDuration: TimeInterval?
        var isDismissing: Bool
    }
    private var cards: [AnimatedCard] = []
    private var hoveredCardID: UUID?
    private var hoveredCloseCardID: UUID?
    private enum HUDControl: Equatable {
        case settings
        case quit
        case hotkey(HUDHotkeyAction)
    }
    private enum HUDHotkeyAction: Equatable {
        case commandBar
        case toggleVoice
        case togglePause
        case clearOverlays
        case emergencyAbort
    }
    private struct HUDHotkeyItem: Equatable {
        let action: HUDHotkeyAction
        let key: String
        let label: String
        let accent: NSColor
        let emphasize: Bool
    }
    private var hoveredHUDControl: HUDControl?
    private var cardCountdownTimer: Timer?
    private var lastCountdownTick: CFAbsoluteTime = 0

    // Optional live debug grid from NonOccludingLayoutEngine
    private var debugGrid: LayoutDebugGrid?

    // Telemetry strip state + 5x5 3D Voxel "Eric Matrix" throbber physics
    private var telemetry = TelemetryState()

    private enum MatrixMode: Equatable {
        case idle
        case thinking
        case search
        case write
        case note
        case landing
    }

    private struct ResolvedMatrixState {
        let mode: MatrixMode
        let liftColor: NSColor
        let colorKey: String
        let isStill: Bool
        let centerLevel: CGFloat
    }

    private var matrixLevels: [CGFloat] = {
        var arr = Array(repeating: CGFloat(0.0), count: 25)
        arr[12] = 0.42 // Center standby voxel (2, 2) pre-lit on launch
        return arr
    }()
    private var matrixClock: CFAbsoluteTime = 0
    private var lastMatrixMode: MatrixMode = .idle
    private var lastMatrixColorKey: String = "rdy"

    // 60 Hz animation timer (runs ONLY during active spring glides, click switches, or animated matrix states)
    private var animTimer: Timer?
    private var lastTickTime: CFAbsoluteTime = 0
    private var lastDynamicDirtyRect: CGRect = .zero

    private var hudDirtyRect: CGRect {
        let w = min(bounds.width, 550)
        return CGRect(x: (bounds.width - w) * 0.5, y: 12, width: w, height: 124)
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Public Controls

    public var hasAnnotations: Bool { !cards.isEmpty }
    public var hasDrawings: Bool { !drawings.isEmpty }

    public func currentAnnotations() -> [OverlayAnnotation] {
        cards.map(\.annotation)
    }

    public func currentDrawings() -> [OverlayDrawing] {
        drawings
    }

    public func currentDrawingBoundsQuartz() -> [CGRect] {
        drawings.map(\.boundingQuartzRect).filter { $0.width > 1 && $0.height > 1 }
    }

    public func addDrawings(_ items: [OverlayDrawing], replaceExisting: Bool = false) {
        if replaceExisting {
            drawings.removeAll()
        } else {
            let explicitTags = Set(items.map { $0.tag.lowercased() }.filter { !$0.hasPrefix("d") || $0.count > 4 })
            if !explicitTags.isEmpty {
                drawings.removeAll { explicitTags.contains($0.tag.lowercased()) }
            }
        }
        drawings.append(contentsOf: items)
        if drawings.count > 48 {
            drawings.removeFirst(drawings.count - 48)
        }
        needsDisplay = true
        if !drawings.isEmpty {
            ensureAnimating()
        }
    }

    public func dismissDrawings(tags: [String], fadeOut: Bool = false) {
        let lowered = Set(tags.map { $0.lowercased() })
        let clearAll = lowered.isEmpty || lowered.contains("all") || lowered.contains("*") || lowered.contains("drawings")
        if !fadeOut {
            if clearAll {
                clearDrawings()
            } else {
                drawings.removeAll { lowered.contains($0.tag.lowercased()) }
                scheduleNextDrawingWake(now: CFAbsoluteTimeGetCurrent())
                needsDisplay = true
            }
            return
        }
        let now = CFAbsoluteTimeGetCurrent()
        var changed = false
        drawings = drawings.map { d in
            guard clearAll || lowered.contains(d.tag.lowercased()) else { return d }
            changed = true
            let elapsed = max(0, now - d.createdAt)
            return OverlayDrawing(
                id: d.id,
                tag: d.tag,
                kind: d.kind,
                quartzRect: d.quartzRect,
                centerQuartz: d.centerQuartz,
                radiusX: d.radiusX,
                radiusY: d.radiusY,
                startQuartz: d.startQuartz,
                endQuartz: d.endQuartz,
                pointsQuartz: d.pointsQuartz,
                colorName: d.colorName,
                strokeWidth: d.strokeWidth,
                cornerRadius: d.cornerRadius,
                filled: d.filled,
                dashed: d.dashed,
                closed: d.closed,
                brackets: d.brackets,
                label: d.label,
                sourceBundleID: d.sourceBundleID,
                createdAt: d.createdAt,
                duration: elapsed + 0.35
            )
        }
        if changed {
            ensureAnimating()
        }
    }

    public func clearDrawings() {
        drawingWakeTimer?.invalidate()
        drawingWakeTimer = nil
        if !drawings.isEmpty {
            drawings.removeAll()
            needsDisplay = true
        }
    }

    public func pruneDrawingsNotMatching(bundleID: String) -> Int {
        let before = drawings.count
        drawings.removeAll { d in
            guard let src = d.sourceBundleID, !src.isEmpty else { return false }
            return src != bundleID
        }
        let removed = before - drawings.count
        if removed > 0 {
            scheduleNextDrawingWake(now: CFAbsoluteTimeGetCurrent())
            needsDisplay = true
        }
        return removed
    }

    public func dismissAnnotations(tags: [String]) {
        let tagSet = Set(tags.map { $0.lowercased() })
        if tagSet.contains("all") || tagSet.contains("*") {
            clearAnnotations()
            clearDrawings()
            return
        }
        if tagSet.contains("drawings") {
            clearDrawings()
        }
        cards.removeAll { tagSet.contains($0.annotation.tag.lowercased()) }
        let beforeDrawings = drawings.count
        drawings.removeAll { tagSet.contains($0.tag.lowercased()) }
        if drawings.count != beforeDrawings {
            scheduleNextDrawingWake(now: CFAbsoluteTimeGetCurrent())
        }
        if cards.isEmpty {
            highlightRect = nil
            hoveredCardID = nil
            hoveredCloseCardID = nil
            stopCardCountdownTimer()
        } else {
            syncCardCountdownTimer()
        }
        needsDisplay = true
    }

    public func pruneAnnotationsNotMatching(bundleID: String) -> Int {
        let before = cards.count
        cards.removeAll { card in
            guard let src = card.annotation.sourceBundleID, !src.isEmpty else { return false }
            return src != bundleID
        }
        let removed = before - cards.count
        if removed > 0 {
            if cards.isEmpty {
                highlightRect = nil
                hoveredCardID = nil
                hoveredCloseCardID = nil
                stopCardCountdownTimer()
            } else {
                syncCardCountdownTimer()
            }
            needsDisplay = true
        }
        return removed
    }

    public func updateTelemetry(_ state: TelemetryState) {
        telemetry = state
        guard showHUD else { return }
        let resolved = resolveMatrixState()
        let stateChanged = resolved.mode != lastMatrixMode || resolved.colorKey != lastMatrixColorKey
        lastMatrixMode = resolved.mode
        lastMatrixColorKey = resolved.colorKey
        setNeedsDisplay(hudDirtyRect)
        if !resolved.isStill || stateChanged || !isMatrixSettled(for: resolved) {
            ensureAnimating()
        }
    }

    public func updateDebugGrid(_ grid: LayoutDebugGrid?) {
        debugGrid = grid
        if showDebugMask {
            needsDisplay = true
        }
    }

    public func moveCursor(toQuartz point: CGPoint, badge: String = "", instant: Bool = false) {
        let local = toLocal(point)
        if instant {
            cursorPos = local
            cursorVelocity = .zero
        } else if !cursorVisible {
            if let mouseLoc = CGEvent(source: nil)?.location {
                let startLocal = toLocal(mouseLoc)
                cursorPos = CGPoint(x: startLocal.x + 24, y: startLocal.y + 18)
            } else {
                cursorPos = CGPoint(x: bounds.midX, y: 100)
            }
            cursorVelocity = .zero
        }
        cursorTarget = local
        cursorBadgeText = badge
        cursorVisible = true
        ensureAnimating()
    }

    public func hideCursor() {
        cursorVisible = false
        cursorBadgeText = ""
        ensureAnimating()
    }

    public func triggerClickRipple(atQuartz point: CGPoint, isDryRun: Bool = false) {
        let local = toLocal(point)
        let color = isDryRun ? ResplendentPalette.statusWarning : ResplendentPalette.violet
        ripples.append(Ripple(center: local, startTime: CFAbsoluteTimeGetCurrent(), color: color))
        ensureAnimating()
    }

    public func showHighlight(quartzRect: CGRect, duration: TimeInterval = 3.0) {
        if let prev = highlightRect {
            setNeedsDisplay(prev.insetBy(dx: -28, dy: -28))
        }
        let local = CGRect(
            x: quartzRect.origin.x - screenQuartzOrigin.x,
            y: quartzRect.origin.y - screenQuartzOrigin.y,
            width: quartzRect.width,
            height: quartzRect.height
        )
        highlightRect = local
        highlightExpiry = CFAbsoluteTimeGetCurrent() + duration
        setNeedsDisplay(local.insetBy(dx: -28, dy: -28))

        highlightClearTimer?.invalidate()
        highlightClearTimer = Timer.scheduledTimer(withTimeInterval: duration, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let r = self.highlightRect {
                    self.highlightRect = nil
                    self.setNeedsDisplay(r.insetBy(dx: -28, dy: -28))
                }
                self.highlightClearTimer = nil
            }
        }
    }

    public func setAnnotations(_ items: [OverlayAnnotation]) {
        let existingByID = Dictionary(uniqueKeysWithValues: cards.map { ($0.annotation.id, $0) })
        var updated: [AnimatedCard] = []

        for item in items {
            let measured = measureCard(title: item.title, body: item.body)
            let effDur: TimeInterval? = item.isThinkingPlaceholder ? nil : item.duration
            if var prev = existingByID[item.id] {
                prev.annotation = item
                prev.metrics = measured
                prev.isDismissing = false
                if prev.totalDuration != effDur {
                    prev.totalDuration = effDur
                    prev.remainingDuration = effDur
                }
                updated.append(prev)
            } else {
                let anchor = toLocal(item.anchorQuartzPoint)
                let initialOrigin = CGPoint(
                    x: min(max(anchor.x + 36, 20), max(20, bounds.width - measured.size.width - 20)),
                    y: min(max(anchor.y - measured.size.height * 0.5, 124), max(124, bounds.height - measured.size.height - 24))
                )
                updated.append(AnimatedCard(
                    annotation: item,
                    metrics: measured,
                    currentOrigin: initialOrigin,
                    velocity: .zero,
                    targetOrigin: initialOrigin,
                    alpha: 0.0,
                    targetAlpha: 1.0,
                    isRetreating: false,
                    hasPlacedInitial: false,
                    totalDuration: effDur,
                    remainingDuration: effDur,
                    isDismissing: false
                ))
            }
        }
        cards = updated
        if cards.isEmpty {
            hoveredCardID = nil
            hoveredCloseCardID = nil
            stopCardCountdownTimer()
        } else {
            ensureAnimating()
            syncCardCountdownTimer()
        }
        needsDisplay = true
    }

    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    public override func mouseDown(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        if showHUD {
            if hudSettingsButtonRect().insetBy(dx: -3, dy: -5).contains(local) {
                TactileSoundEngine.shared.play(.switchClick)
                hoveredHUDControl = nil
                setNeedsDisplay(hudDirtyRect)
                onOpenSettingsRequested?()
                return
            }
            if hudQuitButtonRect().insetBy(dx: -3, dy: -5).contains(local) {
                TactileSoundEngine.shared.play(.softDismiss)
                hoveredHUDControl = nil
                setNeedsDisplay(hudDirtyRect)
                onQuitRequested?()
                return
            }
            for slot in hudHotkeySlots() where slot.rect.insetBy(dx: -2, dy: -3).contains(local) {
                hoveredHUDControl = nil
                setNeedsDisplay(hudDirtyRect)
                switch slot.item.action {
                case .commandBar:
                    TactileSoundEngine.shared.play(.switchClick)
                    onToggleCommandBarRequested?()
                case .toggleVoice:
                    onToggleVoiceRequested?()
                case .togglePause:
                    onTogglePauseRequested?()
                case .clearOverlays:
                    onClearAllRequested?()
                case .emergencyAbort:
                    onEmergencyAbortRequested?()
                }
                return
            }
        }
        for i in cards.indices.reversed() {
            let card = cards[i]
            guard !card.isDismissing else { continue }
            let closeHit = closeButtonRect(for: card).insetBy(dx: -8, dy: -8)
            if closeHit.contains(local) {
                if event.modifierFlags.contains(.option) {
                    onClearAllRequested?()
                } else {
                    TactileSoundEngine.shared.play(.softDismiss)
                    cards[i].isDismissing = true
                    cards[i].targetAlpha = 0.0
                    if hoveredCloseCardID == card.annotation.id { hoveredCloseCardID = nil }
                    if hoveredCardID == card.annotation.id { hoveredCardID = nil }
                    onAnnotationsChanged?()
                    ensureAnimating()
                }
                return
            }
        }
        super.mouseDown(with: event)
    }

    /// Updates HUD control and card hover state from global Quartz mouse coordinates.
    /// Returns `true` ONLY when the pointer sits directly over a clickable overlay control (top pill `⚙`/`×`
    /// or an annotation card's `×` close button) so the panel stays 100% click-through everywhere else.
    @discardableResult
    public func updatePointer(quartzPoint: CGPoint?) -> Bool {
        guard let qPt = quartzPoint else {
            let hudChanged = hoveredHUDControl != nil
            let cardChanged = (hoveredCardID != nil || hoveredCloseCardID != nil)
            hoveredHUDControl = nil
            hoveredCardID = nil
            hoveredCloseCardID = nil
            if hudChanged { setNeedsDisplay(hudDirtyRect) }
            if cardChanged { needsDisplay = true }
            return false
        }

        let local = toLocal(qPt)
        var newHoveredHUD: HUDControl?
        if showHUD {
            if hudSettingsButtonRect().insetBy(dx: -2, dy: -4).contains(local) {
                newHoveredHUD = .settings
            } else if hudQuitButtonRect().insetBy(dx: -2, dy: -4).contains(local) {
                newHoveredHUD = .quit
            } else {
                for slot in hudHotkeySlots() where slot.rect.insetBy(dx: -2, dy: -3).contains(local) {
                    newHoveredHUD = .hotkey(slot.item.action)
                    break
                }
            }
        }

        var newHoveredCard: UUID?
        var newHoveredClose: UUID?
        if newHoveredHUD == nil && !cards.isEmpty {
            for card in cards.reversed() where !card.isDismissing && card.alpha > 0.1 {
                let cardRect = CGRect(origin: card.currentOrigin, size: card.size)
                let closeHit = closeButtonRect(for: card).insetBy(dx: -6, dy: -6)
                if closeHit.contains(local) {
                    newHoveredCard = card.annotation.id
                    newHoveredClose = card.annotation.id
                    break
                }
                if cardRect.contains(local) {
                    newHoveredCard = card.annotation.id
                    break
                }
            }
        }

        if newHoveredHUD != hoveredHUDControl {
            hoveredHUDControl = newHoveredHUD
            setNeedsDisplay(hudDirtyRect)
        }
        if newHoveredCard != hoveredCardID || newHoveredClose != hoveredCloseCardID {
            hoveredCardID = newHoveredCard
            hoveredCloseCardID = newHoveredClose
            needsDisplay = true
        }
        return newHoveredHUD != nil || newHoveredClose != nil
    }

    private func hudPillRect() -> CGRect {
        let pillW: CGFloat = min(bounds.width - 40.0, 448.0)
        let pillH: CGFloat = 36.0
        return CGRect(x: (bounds.width - pillW) * 0.5, y: 30.0, width: pillW, height: pillH)
    }

    private func hudSettingsButtonRect() -> CGRect {
        let pill = hudPillRect()
        let btnSize: CGFloat = 22.0
        return CGRect(x: pill.maxX - 52.0, y: pill.midY - btnSize * 0.5, width: btnSize, height: btnSize)
    }

    private func hudQuitButtonRect() -> CGRect {
        let pill = hudPillRect()
        let btnSize: CGFloat = 22.0
        return CGRect(x: pill.maxX - 27.0, y: pill.midY - btnSize * 0.5, width: btnSize, height: btnSize)
    }

    private func hudHotkeysBayRect() -> CGRect {
        let pill = hudPillRect()
        let leftX = pill.minX + 154.0
        let rightX = pill.maxX - 59.0
        return CGRect(x: leftX, y: pill.minY + 5.0, width: max(40.0, rightX - leftX), height: pill.height - 10.0)
    }

    /// Context-aware hotkeys currently actionable for Helldive's live state, rendered inline inside the main pill.
    private func activeHUDHotkeys() -> [HUDHotkeyItem] {
        let voiceLabel = telemetry.voiceActive ? "Mute" : "Voice"
        let hasOverlays = !cards.isEmpty || !drawings.isEmpty

        switch telemetry.mode {
        case .thinkingFast, .acting, .thinkingDeep, .multiStep, .prewarming:
            return [
                HUDHotkeyItem(action: .togglePause, key: "⌥⇧P", label: "Pause", accent: ResplendentPalette.brandGoldDeep, emphasize: true),
                HUDHotkeyItem(action: .toggleVoice, key: "⌥⇧V", label: telemetry.voiceActive ? "Mute" : "Talk", accent: ResplendentPalette.statusSuccessInk, emphasize: false),
                HUDHotkeyItem(action: .emergencyAbort, key: "Esc×2", label: "Abort", accent: ResplendentPalette.statusDanger, emphasize: false),
            ]
        case .paused, .humanOverride:
            return [
                HUDHotkeyItem(action: .togglePause, key: "⌥⇧P", label: "Resume", accent: ResplendentPalette.violet, emphasize: true),
                HUDHotkeyItem(action: .toggleVoice, key: "⌥⇧V", label: telemetry.voiceActive ? "Mute" : "Steer", accent: ResplendentPalette.statusSuccessInk, emphasize: false),
                HUDHotkeyItem(action: .emergencyAbort, key: "Esc×2", label: "Abort", accent: ResplendentPalette.statusDanger, emphasize: false),
            ]
        case .aborted, .error:
            return [
                HUDHotkeyItem(action: .commandBar, key: "⌥Space", label: "Type", accent: ResplendentPalette.violet, emphasize: false),
                HUDHotkeyItem(action: .toggleVoice, key: "⌥⇧V", label: voiceLabel, accent: ResplendentPalette.statusSuccessInk, emphasize: false),
                HUDHotkeyItem(action: .clearOverlays, key: "⌥⇧X", label: "Clear", accent: ResplendentPalette.inkSecondary, emphasize: false),
            ]
        case .idle:
            return [
                HUDHotkeyItem(action: .commandBar, key: "⌥Space", label: "Type", accent: ResplendentPalette.violet, emphasize: false),
                HUDHotkeyItem(action: .toggleVoice, key: "⌥⇧V", label: voiceLabel, accent: ResplendentPalette.statusSuccessInk, emphasize: telemetry.voiceActive),
                HUDHotkeyItem(action: .clearOverlays, key: "⌥⇧X", label: "Clear", accent: hasOverlays ? ResplendentPalette.violet : ResplendentPalette.inkMuted, emphasize: hasOverlays),
            ]
        }
    }

    private func hudHotkeySlots() -> [(item: HUDHotkeyItem, rect: CGRect)] {
        let items = activeHUDHotkeys()
        guard !items.isEmpty else { return [] }
        let bay = hudHotkeysBayRect()
        let keyFont = NSFont.monospacedSystemFont(ofSize: 8.8, weight: .bold)
        let labelFont = NSFont.systemFont(ofSize: 9.6, weight: .semibold)
        let keyAttrs: [NSAttributedString.Key: Any] = [.font: keyFont]
        let labelAttrs: [NSAttributedString.Key: Any] = [.font: labelFont]

        let naturalWidths: [CGFloat] = items.map { item in
            let kw = ceil((item.key as NSString).size(withAttributes: keyAttrs).width)
            let lw = ceil((item.label as NSString).size(withAttributes: labelAttrs).width)
            return kw + 4.0 + lw + 10.0 // subtle hover padding
        }
        let dotGap: CGFloat = 6.0
        let totalW = naturalWidths.reduce(0, +) + dotGap * CGFloat(max(0, items.count - 1))
        let scale = totalW > bay.width ? (bay.width / totalW) : 1.0
        var cursorX = bay.midX - (totalW * scale) * 0.5
        var result: [(HUDHotkeyItem, CGRect)] = []
        for (idx, item) in items.enumerated() {
            let w = naturalWidths[idx] * scale
            result.append((item, CGRect(x: cursorX, y: bay.minY, width: w, height: bay.height)))
            cursorX += w + dotGap * scale
        }
        return result
    }

    private func closeButtonRect(for card: AnimatedCard) -> CGRect {
        let cardRect = CGRect(origin: card.currentOrigin, size: card.size)
        let m = card.metrics
        let scaleRatio = m.headerHeight / 31.0
        let btnSize = round(20.0 * scaleRatio)
        let headerMidY = cardRect.minY + m.headerHeight * 0.5 + 0.5
        return CGRect(
            x: cardRect.maxX - m.pad - btnSize,
            y: headerMidY - btnSize * 0.5,
            width: btnSize,
            height: btnSize
        )
    }

    private func syncCardCountdownTimer() {
        let hasTimedCard = cards.contains { !$0.isDismissing && $0.remainingDuration != nil }
        if !hasTimedCard {
            stopCardCountdownTimer()
            return
        }
        if cardCountdownTimer != nil { return }
        lastCountdownTick = CFAbsoluteTimeGetCurrent()
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.stepCardCountdownOnly()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        cardCountdownTimer = timer
    }

    private func stopCardCountdownTimer() {
        cardCountdownTimer?.invalidate()
        cardCountdownTimer = nil
    }

    private func stepCardCountdownOnly() {
        // When the 60 Hz animTimer is running, stepAnimation() already ticks card timers.
        guard animTimer == nil else {
            lastCountdownTick = CFAbsoluteTimeGetCurrent()
            return
        }
        let now = CFAbsoluteTimeGetCurrent()
        let dt = min(max(now - lastCountdownTick, 0.01), 0.5)
        lastCountdownTick = now
        let (anyTicked, anyExpired) = tickCardTimers(dt: dt)
        if anyExpired {
            ensureAnimating()
        } else if anyTicked {
            needsDisplay = true
        }
        if !cards.contains(where: { !$0.isDismissing && $0.remainingDuration != nil }) {
            stopCardCountdownTimer()
        }
    }

    /// Decrements remaining timers on unhovered timed cards; pauses automatically while the user hovers over a card.
    @discardableResult
    private func tickCardTimers(dt: TimeInterval) -> (anyTicked: Bool, anyExpired: Bool) {
        var anyTicked = false
        var anyExpired = false
        for i in cards.indices {
            guard !cards[i].isDismissing,
                  !cards[i].annotation.isThinkingPlaceholder,
                  var rem = cards[i].remainingDuration else {
                continue
            }
            if hoveredCardID == cards[i].annotation.id {
                continue
            }
            rem -= dt
            anyTicked = true
            if rem <= 0 {
                cards[i].remainingDuration = 0
                cards[i].isDismissing = true
                cards[i].targetAlpha = 0.0
                if hoveredCloseCardID == cards[i].annotation.id { hoveredCloseCardID = nil }
                if hoveredCardID == cards[i].annotation.id { hoveredCardID = nil }
                anyExpired = true
            } else {
                cards[i].remainingDuration = rem
            }
        }
        return (anyTicked, anyExpired)
    }

    /// Build layout requests in global Quartz coordinates for NonOccludingLayoutEngine.
    public func currentLayoutRequests() -> [LayoutCardRequest] {
        cards.map { c in
            let prevQuartz: CGRect? = c.hasPlacedInitial
                ? CGRect(
                    x: c.targetOrigin.x + screenQuartzOrigin.x,
                    y: c.targetOrigin.y + screenQuartzOrigin.y,
                    width: c.size.width,
                    height: c.size.height
                )
                : nil
            return LayoutCardRequest(
                id: c.annotation.id,
                anchorQuartzPoint: c.annotation.anchorQuartzPoint,
                highlightQuartzRect: c.annotation.highlightQuartzRect,
                cardSize: c.size,
                previousQuartzRect: prevQuartz
            )
        }
    }

    /// Apply solved non-occluding card targets, triggering smooth spring glides for retreats.
    public func applyLayoutPlacements(_ placements: [UUID: LayoutCardPlacement]) {
        var changed = false
        for i in cards.indices {
            let id = cards[i].annotation.id
            guard let p = placements[id] else { continue }
            let localOrigin = toLocal(p.targetQuartzRect.origin)
            if !cards[i].hasPlacedInitial {
                let anchor = toLocal(cards[i].annotation.anchorQuartzPoint)
                cards[i].currentOrigin = CGPoint(
                    x: localOrigin.x + (anchor.x - (localOrigin.x + cards[i].size.width * 0.5)) * 0.06,
                    y: localOrigin.y + (anchor.y - (localOrigin.y + cards[i].size.height * 0.5)) * 0.06
                )
                cards[i].hasPlacedInitial = true
                changed = true
            }
            if hypot(cards[i].targetOrigin.x - localOrigin.x, cards[i].targetOrigin.y - localOrigin.y) > 1.0 {
                cards[i].targetOrigin = localOrigin
                changed = true
            }
            cards[i].isRetreating = p.isRetreating
            if !cards[i].isDismissing {
                let desiredAlpha: CGFloat = p.occlusionScore > 14.0 ? 0.38 : 1.0
                if abs(cards[i].targetAlpha - desiredAlpha) > 0.01 {
                    cards[i].targetAlpha = desiredAlpha
                    changed = true
                }
            }
        }
        if changed {
            ensureAnimating()
        }
    }

    public func clearAnnotations() {
        cards.removeAll()
        highlightRect = nil
        hoveredCardID = nil
        hoveredCloseCardID = nil
        stopCardCountdownTimer()
        needsDisplay = true
    }

    // MARK: - Screen-Responsive Card Metrics (Zero Cutoff)

    /// Scales annotation typography to the active display so callouts immediately draw attention:
    /// - Small / compact laptop displays (<=1520 pt wide) use bold ~15 pt body copy (1.08x)
    /// - High-resolution / large logical displays (2560..3840 pt wide) scale cleanly up to ~1.58x (~19-21 pt)
    private func annotationScale() -> CGFloat {
        let w = max(bounds.width, 1024)
        let h = max(bounds.height, 640)
        if w <= 1520 {
            return 1.08
        }
        let t = (w - 1520.0) / (3200.0 - 1520.0)
        let widthScale = 1.08 + min(max(t, 0.0), 1.25) * 0.40
        let heightFactor = min(max(h / 1080.0, 0.94), 1.65)
        return min(max(widthScale * 0.75 + heightFactor * 0.25, 1.08), 1.58)
    }

    private static func cardBodyAttributes(
        fontSize: CGFloat,
        lineSpacing: CGFloat,
        paragraphSpacing: CGFloat,
        alpha: CGFloat
    ) -> [NSAttributedString.Key: Any] {
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byWordWrapping
        para.lineSpacing = lineSpacing
        para.paragraphSpacing = paragraphSpacing
        return [
            .font: NSFont.systemFont(ofSize: fontSize, weight: .regular),
            .foregroundColor: ResplendentPalette.inkPrimary.withAlphaComponent(0.92 * alpha),
            .paragraphStyle: para,
        ]
    }

    private static func exactWrappedHeight(for text: String, width: CGFloat, attributes: [NSAttributedString.Key: Any]) -> CGFloat {
        guard !text.isEmpty, width > 10 else { return 18 }
        let storage = NSTextStorage(string: text, attributes: attributes)
        let container = NSTextContainer(containerSize: CGSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        let layout = NSLayoutManager()
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        layout.ensureLayout(for: container)
        let used = layout.usedRect(for: container)
        return ceil(max(18.0, used.height))
    }

    private func measureCard(title: String, body: String) -> CardMetrics {
        let screenW = max(bounds.width, 1024)
        let screenH = max(bounds.height, 640)
        let scale = annotationScale()

        let pad = round(14.0 * scale)
        let headerH = round(31.0 * scale)
        let bodyGap = round(10.0 * scale)
        let cornerR = round(10.5 * scale)
        let wallH = min(3.5, max(2.2, round(2.5 * scale * 2.0) / 2.0))
        let titleFontSize = round(10.2 * scale * 2.0) / 2.0
        let badgeFontSize = round(8.8 * scale * 2.0) / 2.0
        var bodyFontSize = round(14.0 * scale * 2.0) / 2.0

        // Choose a generous width scaled to the screen, widening gracefully for longer multi-point responses
        let baseW = min(max(round(screenW * 0.18), 360.0), 560.0)
        let expandedW = min(max(round(screenW * 0.30), 460.0), 760.0)
        let maxWideW = min(max(round(screenW * 0.44), 540.0), 920.0)
        let maxCardH = max(280.0, screenH - 170.0)

        let newlineCount = body.filter { $0 == "\n" }.count
        var cardW: CGFloat
        if body.count > 260 || newlineCount >= 3 {
            cardW = expandedW
        } else if body.count > 130 || newlineCount >= 2 {
            cardW = round((baseW + expandedW) * 0.5)
        } else {
            cardW = baseW
        }

        var lineSpacing = round(bodyFontSize * 0.22)
        var paraSpacing = round(bodyFontSize * 0.28)
        var bodyH = Self.exactWrappedHeight(
            for: body,
            width: cardW - pad * 2,
            attributes: Self.cardBodyAttributes(
                fontSize: bodyFontSize,
                lineSpacing: lineSpacing,
                paragraphSpacing: paraSpacing,
                alpha: 1.0
            )
        )
        let bottomBarReserve = round(8.0 * scale)
        var totalH = ceil(headerH + 2.0 + bodyGap + bodyH + pad + bottomBarReserve)

        // If a very long response exceeds viewport height, widen first before gently reducing font size
        if totalH > maxCardH && cardW < maxWideW {
            cardW = maxWideW
            bodyH = Self.exactWrappedHeight(
                for: body,
                width: cardW - pad * 2,
                attributes: Self.cardBodyAttributes(
                    fontSize: bodyFontSize,
                    lineSpacing: lineSpacing,
                    paragraphSpacing: paraSpacing,
                    alpha: 1.0
                )
            )
            totalH = ceil(headerH + 2.0 + bodyGap + bodyH + pad + bottomBarReserve)
        }

        let minBodyFont: CGFloat = 12.5
        while totalH > maxCardH && bodyFontSize > minBodyFont {
            bodyFontSize = max(minBodyFont, bodyFontSize - 0.5)
            lineSpacing = round(bodyFontSize * 0.18)
            paraSpacing = round(bodyFontSize * 0.22)
            bodyH = Self.exactWrappedHeight(
                for: body,
                width: cardW - pad * 2,
                attributes: Self.cardBodyAttributes(
                    fontSize: bodyFontSize,
                    lineSpacing: lineSpacing,
                    paragraphSpacing: paraSpacing,
                    alpha: 1.0
                )
            )
            totalH = ceil(headerH + 2.0 + bodyGap + bodyH + pad + bottomBarReserve)
        }

        return CardMetrics(
            size: CGSize(width: cardW, height: max(round(78.0 * scale), totalH)),
            pad: pad,
            headerHeight: headerH,
            bodyHeight: bodyH,
            bodyGap: bodyGap,
            cornerRadius: cornerR,
            wallHeight: wallH,
            titleFontSize: titleFontSize,
            badgeFontSize: badgeFontSize,
            bodyFontSize: bodyFontSize,
            lineSpacing: lineSpacing,
            paragraphSpacing: paraSpacing
        )
    }

    // MARK: - Animation Loop (60 Hz On-Demand)

    private func toLocal(_ quartzPoint: CGPoint) -> CGPoint {
        CGPoint(x: quartzPoint.x - screenQuartzOrigin.x, y: quartzPoint.y - screenQuartzOrigin.y)
    }

    private func ensureAnimating() {
        if animTimer != nil { return }
        lastTickTime = CFAbsoluteTimeGetCurrent()
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.stepAnimation()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        animTimer = timer
    }

    private func resolveMatrixState() -> ResolvedMatrixState {
        if telemetry.voiceListening {
            return ResolvedMatrixState(
                mode: .note,
                liftColor: ResplendentPalette.matrixDangerLift,
                colorKey: "rec",
                isStill: false,
                centerLevel: 0.42
            )
        }
        let status = telemetry.statusMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        switch telemetry.mode {
        case .error:
            return ResolvedMatrixState(
                mode: .idle,
                liftColor: ResplendentPalette.statusDanger,
                colorKey: "err",
                isStill: true,
                centerLevel: 0.80
            )
        case .paused, .humanOverride, .aborted:
            return ResolvedMatrixState(
                mode: .idle,
                liftColor: ResplendentPalette.statusWarning,
                colorKey: "hld",
                isStill: true,
                centerLevel: 0.62
            )
        case .prewarming:
            return ResolvedMatrixState(
                mode: .search,
                liftColor: ResplendentPalette.violetLift,
                colorKey: "wrm",
                isStill: false,
                centerLevel: 0.42
            )
        case .thinkingFast, .thinkingDeep, .multiStep, .acting:
            if status.contains("Waiting ") || status.contains("Watching ") {
                return ResolvedMatrixState(
                    mode: .search,
                    liftColor: ResplendentPalette.violetLift,
                    colorKey: "wait",
                    isStill: false,
                    centerLevel: 0.42
                )
            }
            if telemetry.mode == .acting {
                return ResolvedMatrixState(
                    mode: .write,
                    liftColor: ResplendentPalette.violetLift,
                    colorKey: "act",
                    isStill: false,
                    centerLevel: 0.42
                )
            }
            return ResolvedMatrixState(
                mode: .thinking,
                liftColor: ResplendentPalette.violetLift,
                colorKey: "think",
                isStill: false,
                centerLevel: 0.42
            )
        case .idle:
            if status.hasPrefix("✓") {
                return ResolvedMatrixState(
                    mode: .landing,
                    liftColor: ResplendentPalette.brandGold,
                    colorKey: "done",
                    isStill: true,
                    centerLevel: 0.42
                )
            }
            if telemetry.voiceActive {
                return ResolvedMatrixState(
                    mode: .idle,
                    liftColor: ResplendentPalette.matrixSuccessLift,
                    colorKey: "mic",
                    isStill: true,
                    centerLevel: 0.56
                )
            }
            return ResolvedMatrixState(
                mode: .idle,
                liftColor: ResplendentPalette.matrixIdleSilver,
                colorKey: "rdy",
                isStill: true,
                centerLevel: 0.42
            )
        }
    }

    private static func matrixTargetLevel(
        mode: MatrixMode,
        col: Int,
        row: Int,
        t: CFAbsoluteTime,
        centerLevel: CGFloat
    ) -> CGFloat {
        let middle = 2.0
        let dx = Double(col) - middle
        let dy = Double(row) - middle
        let ring = max(abs(dx), abs(dy))

        switch mode {
        case .idle:
            return ring == 0 ? centerLevel : 0.0
        case .landing:
            let isCheck = (col == 0 && row == 3)
                || (col == 1 && row == 4)
                || (col == 2 && row == 3)
                || (col == 3 && row == 2)
                || (col == 4 && row == 1)
            return isCheck ? 1.0 : 0.0
        case .search:
            let modVal = (t * 1.4).truncatingRemainder(dividingBy: 2.0)
            let sweepPos = 4.0 * (1.0 - abs(modVal - 1.0))
            let dist = Double(col) - sweepPos
            return CGFloat(exp(-(dist * dist) / 0.30))
        case .write:
            let cursor = Int(floor(t * 10.0)) % 30
            let idx = row * 5 + col
            if idx == cursor { return 1.0 }
            return (idx < cursor && idx > cursor - 5) ? 0.5 : 0.0
        case .note:
            let wave = (t * 2.0).truncatingRemainder(dividingBy: 3.2)
            let dist = ring - wave
            return CGFloat(exp(-(dist * dist) / 0.25))
        case .thinking:
            let edge = 16.0
            let along = ((t * 5.0).truncatingRemainder(dividingBy: edge) + edge).truncatingRemainder(dividingBy: edge)
            let side = Int(floor(along / 4.0))
            let step = along.truncatingRemainder(dividingBy: 4.0)
            let rx: Double
            let ry: Double
            switch side {
            case 0: rx = -middle + step; ry = -middle
            case 1: rx = middle; ry = -middle + step
            case 2: rx = middle - step; ry = middle
            default: rx = -middle; ry = middle - step
            }
            let dist = hypot(dx - rx, dy - ry)
            return CGFloat(min(1.0, 1.3 * exp(-(dist * dist) / 0.35)))
        }
    }

    private func isMatrixSettled(for state: ResolvedMatrixState) -> Bool {
        for i in 0..<25 {
            let goal = Self.matrixTargetLevel(
                mode: state.mode,
                col: i % 5,
                row: i / 5,
                t: matrixClock,
                centerLevel: state.centerLevel
            )
            if abs(goal - matrixLevels[i]) >= 0.002 {
                return false
            }
        }
        return true
    }

    private func stepAnimation() {
        let now = CFAbsoluteTimeGetCurrent()
        let dt = CGFloat(min(max(now - lastTickTime, 1.0 / 240.0), 1.0 / 24.0))
        lastTickTime = now

        var stillNeedsAnim = false
        var cursorOrRippleMoved = false

        // 1. AI Cursor spring
        let stiffness: CGFloat = 460.0
        let damping: CGFloat = 36.0
        let dx = cursorTarget.x - cursorPos.x
        let dy = cursorTarget.y - cursorPos.y
        cursorVelocity.x += (stiffness * dx - damping * cursorVelocity.x) * dt
        cursorVelocity.y += (stiffness * dy - damping * cursorVelocity.y) * dt
        cursorPos.x += cursorVelocity.x * dt
        cursorPos.y += cursorVelocity.y * dt

        if dx * dx + dy * dy > 0.25 || cursorVelocity.x * cursorVelocity.x + cursorVelocity.y * cursorVelocity.y > 1.0 {
            stillNeedsAnim = true
            cursorOrRippleMoved = true
            if let last = trailPoints.last {
                if hypot(cursorPos.x - last.point.x, cursorPos.y - last.point.y) >= 14.0 {
                    trailPoints.append((cursorPos, now))
                }
            } else {
                trailPoints.append((cursorPos, now))
            }
        } else {
            cursorPos = cursorTarget
            cursorVelocity = .zero
        }

        let hadTrail = !trailPoints.isEmpty
        trailPoints.removeAll { now - $0.time > 0.13 }
        if trailPoints.count > 4 {
            trailPoints.removeFirst(trailPoints.count - 4)
        }
        if !trailPoints.isEmpty || hadTrail {
            if !trailPoints.isEmpty { stillNeedsAnim = true }
            cursorOrRippleMoved = true
        }

        let targetAlpha: CGFloat = cursorVisible ? 1.0 : 0.0
        if abs(targetAlpha - cursorAlpha) > 0.01 {
            cursorAlpha += (targetAlpha - cursorAlpha) * min(1.0, dt * 15.0)
            stillNeedsAnim = true
            cursorOrRippleMoved = true
        } else if cursorAlpha != targetAlpha {
            cursorAlpha = targetAlpha
            cursorOrRippleMoved = true
        }

        // 2. Callout cards spring-retreat physics + pause-on-hover auto-dismiss countdown
        let cardStiff: CGFloat = 280.0
        let cardDamp: CGFloat = 28.0
        var cardsAnimating = false
        let (timerTicked, timerExpired) = tickCardTimers(dt: TimeInterval(dt))
        if timerTicked || timerExpired {
            cardsAnimating = true
        }
        for i in cards.indices {
            let cdx = cards[i].targetOrigin.x - cards[i].currentOrigin.x
            let cdy = cards[i].targetOrigin.y - cards[i].currentOrigin.y
            cards[i].velocity.x += (cardStiff * cdx - cardDamp * cards[i].velocity.x) * dt
            cards[i].velocity.y += (cardStiff * cdy - cardDamp * cards[i].velocity.y) * dt
            cards[i].currentOrigin.x += cards[i].velocity.x * dt
            cards[i].currentOrigin.y += cards[i].velocity.y * dt

            if cdx * cdx + cdy * cdy > 0.5 || cards[i].velocity.x * cards[i].velocity.x + cards[i].velocity.y * cards[i].velocity.y > 1.5 {
                stillNeedsAnim = true
                cardsAnimating = true
            } else {
                cards[i].currentOrigin = cards[i].targetOrigin
                cards[i].velocity = .zero
            }

            let ad = cards[i].targetAlpha - cards[i].alpha
            let fadeRate: CGFloat = cards[i].isDismissing ? 14.0 : 11.0
            if abs(ad) > 0.01 {
                cards[i].alpha += ad * min(1.0, dt * fadeRate)
                stillNeedsAnim = true
                cardsAnimating = true
            } else {
                cards[i].alpha = cards[i].targetAlpha
            }

            if cards[i].annotation.isThinkingPlaceholder {
                stillNeedsAnim = true
                cardsAnimating = true
            }
        }

        let beforeCardCount = cards.count
        cards.removeAll { $0.isDismissing && $0.alpha <= 0.02 }
        if cards.count != beforeCardCount {
            cardsAnimating = true
            if cards.isEmpty {
                highlightRect = nil
                hoveredCardID = nil
                hoveredCloseCardID = nil
                stopCardCountdownTimer()
            } else {
                syncCardCountdownTimer()
            }
            onAnnotationsChanged?()
        }

        // 3. Click shutter rings
        let hadRipples = !ripples.isEmpty
        ripples.removeAll { now - $0.startTime > 0.32 }
        if !ripples.isEmpty || hadRipples {
            if !ripples.isEmpty { stillNeedsAnim = true }
            cursorOrRippleMoved = true
        }

        // 4. Programmatic drawings draw-in and smooth fade-out lifecycle
        var drawingsAnimating = false
        if !drawings.isEmpty {
            let beforeCount = drawings.count
            drawings.removeAll { d in
                guard let dur = d.duration else { return false }
                return (now - d.createdAt) >= dur
            }
            if drawings.count != beforeCount {
                drawingsAnimating = true
            }
            for d in drawings {
                let age = now - d.createdAt
                if age < Self.drawingRevealSeconds + 0.04 {
                    drawingsAnimating = true
                    if age < Self.drawingRevealSeconds {
                        stillNeedsAnim = true
                    }
                    break
                }
                if let dur = d.duration {
                    let fadeLen = min(Self.drawingFadeOutSeconds, dur * 0.35)
                    let remaining = dur - age
                    if remaining <= fadeLen + 0.04 {
                        drawingsAnimating = true
                        stillNeedsAnim = true
                        break
                    }
                }
            }
        }

        // 5. Resplendent 5x5 3D Voxel Matrix throbber physics (zero CPU when settled on STILL patterns)
        var hudMatrixAnimating = false
        if showHUD {
            let mState = resolveMatrixState()
            if !mState.isStill {
                matrixClock += Double(dt)
            }
            let climb = CGFloat(1.0 - exp(-18.0 * Double(dt)))
            let sinkRate: Double = (mState.mode == .thinking || mState.mode == .search) ? 4.5 : 6.0
            let sink = CGFloat(exp(-sinkRate * Double(dt)))
            var allSettled = true
            var anyLevelChanged = false
            for i in 0..<25 {
                let goal = Self.matrixTargetLevel(
                    mode: mState.mode,
                    col: i % 5,
                    row: i / 5,
                    t: matrixClock,
                    centerLevel: mState.centerLevel
                )
                let was = matrixLevels[i]
                let next = goal > was ? was + (goal - was) * climb : max(goal, was * sink)
                let arrived = abs(goal - next) < 0.002
                let finalVal = arrived ? goal : next
                if abs(finalVal - was) > 0.0001 {
                    anyLevelChanged = true
                }
                matrixLevels[i] = finalVal
                if !arrived { allSettled = false }
            }
            if !mState.isStill || !allSettled {
                stillNeedsAnim = true
                hudMatrixAnimating = true
            } else if anyLevelChanged {
                hudMatrixAnimating = true
            }
        }

        if highlightRect != nil && now > highlightExpiry {
            let expired = highlightRect!
            highlightRect = nil
            setNeedsDisplay(expired.insetBy(dx: -28, dy: -28))
        }

        // Tight dirty-rect invalidation so animating the 24x24 HUD matrix never repaints a full 6K screen
        if cardsAnimating || showDebugMask || drawingsAnimating {
            needsDisplay = true
        } else {
            if cursorOrRippleMoved {
                var dirty = CGRect(x: cursorPos.x - 80, y: cursorPos.y - 50, width: 320, height: 120)
                for tp in trailPoints {
                    dirty = dirty.union(CGRect(x: tp.point.x - 12, y: tp.point.y - 12, width: 24, height: 24))
                }
                for rp in ripples {
                    dirty = dirty.union(CGRect(x: rp.center.x - 46, y: rp.center.y - 46, width: 92, height: 92))
                }
                let combined = lastDynamicDirtyRect.isEmpty ? dirty : dirty.union(lastDynamicDirtyRect)
                lastDynamicDirtyRect = dirty
                setNeedsDisplay(combined.intersection(bounds))
            }
            if hudMatrixAnimating {
                setNeedsDisplay(hudDirtyRect.intersection(bounds))
            }
        }

        if !stillNeedsAnim {
            animTimer?.invalidate()
            animTimer = nil
            scheduleNextDrawingWake(now: now)
            syncCardCountdownTimer()
        }
    }

    /// Schedules a single zero-idle-CPU one-shot wake timer right when the earliest active drawing begins fading out.
    private func scheduleNextDrawingWake(now: CFAbsoluteTime) {
        drawingWakeTimer?.invalidate()
        drawingWakeTimer = nil

        var earliestWake: CFAbsoluteTime?
        for d in drawings {
            guard let dur = d.duration else { continue }
            let fadeLen = min(Self.drawingFadeOutSeconds, dur * 0.35)
            let wakeAt = d.createdAt + max(0, dur - fadeLen)
            if earliestWake == nil || wakeAt < earliestWake! {
                earliestWake = wakeAt
            }
        }
        guard let wake = earliestWake else { return }
        let delay = max(0.02, wake - now)
        drawingWakeTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.drawingWakeTimer = nil
                if !self.drawings.isEmpty {
                    self.ensureAnimating()
                }
            }
        }
    }

    // MARK: - Drawing

    public override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.clear(dirtyRect)
        let now = CFAbsoluteTimeGetCurrent()

        if showDebugMask, let dg = debugGrid {
            drawDebugMask(dg, in: ctx)
        }
        if !drawings.isEmpty {
            drawDrawings(in: ctx, now: now)
        }
        if highlightRect != nil {
            drawHighlight(in: ctx, now: now)
        }
        if !cards.isEmpty {
            drawCards(in: ctx, now: now)
        }
        if !ripples.isEmpty {
            drawRipples(in: ctx, now: now)
        }
        if cursorAlpha > 0.01 || !trailPoints.isEmpty {
            drawCursorAndTrail(in: ctx, now: now)
        }
        if showHUD && dirtyRect.intersects(hudDirtyRect) {
            drawTelemetryPill(in: ctx)
        }
    }

    private func drawDebugMask(_ dg: LayoutDebugGrid, in ctx: CGContext) {
        ctx.saveGState()
        let cellW = bounds.width / CGFloat(dg.cols)
        let cellH = bounds.height / CGFloat(dg.rows)

        for r in 0..<dg.rows {
            for c in 0..<dg.cols {
                let h = dg.heat[r * dg.cols + c]
                guard h > 0.04 else { continue }
                let rect = CGRect(x: CGFloat(c) * cellW, y: CGFloat(r) * cellH, width: cellW, height: cellH)
                let color: NSColor
                if h > 0.65 {
                    color = ResplendentPalette.violet.withAlphaComponent(CGFloat(min(0.24, h * 0.26)))
                } else if h > 0.22 {
                    color = ResplendentPalette.statusWarning.withAlphaComponent(CGFloat(h * 0.20))
                } else {
                    color = ResplendentPalette.statusSuccess.withAlphaComponent(CGFloat(h * 0.16))
                }
                ctx.setFillColor(color.cgColor)
                ctx.fill(rect)
            }
        }

        ctx.setStrokeColor(ResplendentPalette.inkPrimary.withAlphaComponent(0.28).cgColor)
        ctx.setLineWidth(1.0)
        for qRect in dg.ocrRects {
            let lr = CGRect(
                x: qRect.origin.x - screenQuartzOrigin.x,
                y: qRect.origin.y - screenQuartzOrigin.y,
                width: qRect.width,
                height: qRect.height
            )
            ctx.stroke(lr)
        }

        if let rz = dg.readingZoneRect {
            let lr = CGRect(
                x: rz.origin.x - screenQuartzOrigin.x,
                y: rz.origin.y - screenQuartzOrigin.y,
                width: rz.width,
                height: rz.height
            )
            ctx.setStrokeColor(ResplendentPalette.violet.withAlphaComponent(0.80).cgColor)
            ctx.setLineWidth(1.5)
            ctx.setLineDash(phase: 0, lengths: [5, 4])
            ctx.stroke(lr)
        }

        let mc = toLocal(dg.mouseBubbleCenter)
        let mr = dg.mouseBubbleRadius
        ctx.setStrokeColor(ResplendentPalette.inkPrimary.withAlphaComponent(0.55).cgColor)
        ctx.setLineWidth(1.25)
        ctx.setLineDash(phase: 0, lengths: [4, 4])
        ctx.strokeEllipse(in: CGRect(x: mc.x - mr, y: mc.y - mr, width: mr * 2, height: mr * 2))

        ctx.restoreGState()
    }

    /// Industrial viewfinder corner brackets around target elements (replaces glowing cyan box).
    private func drawViewfinderBrackets(around rect: CGRect, color: NSColor, alpha: CGFloat, in ctx: CGContext) {
        let padded = rect.insetBy(dx: -4, dy: -4)
        let arm = min(14.0, min(padded.width, padded.height) * 0.38)

        ctx.saveGState()
        let fillPath = CGPath(roundedRect: padded, cornerWidth: 4, cornerHeight: 4, transform: nil)
        ctx.setFillColor(color.withAlphaComponent(0.055 * alpha).cgColor)
        ctx.addPath(fillPath)
        ctx.fillPath()

        ctx.setStrokeColor(color.withAlphaComponent(0.92 * alpha).cgColor)
        ctx.setLineWidth(2.0)
        ctx.setLineCap(.square)
        ctx.setLineJoin(.miter)

        let corners: [(CGPoint, CGPoint, CGPoint)] = [
            // Top-left
            (CGPoint(x: padded.minX, y: padded.minY + arm), CGPoint(x: padded.minX, y: padded.minY), CGPoint(x: padded.minX + arm, y: padded.minY)),
            // Top-right
            (CGPoint(x: padded.maxX - arm, y: padded.minY), CGPoint(x: padded.maxX, y: padded.minY), CGPoint(x: padded.maxX, y: padded.minY + arm)),
            // Bottom-right
            (CGPoint(x: padded.maxX, y: padded.maxY - arm), CGPoint(x: padded.maxX, y: padded.maxY), CGPoint(x: padded.maxX - arm, y: padded.maxY)),
            // Bottom-left
            (CGPoint(x: padded.minX + arm, y: padded.maxY), CGPoint(x: padded.minX, y: padded.maxY), CGPoint(x: padded.minX, y: padded.maxY - arm)),
        ]
        for (p0, p1, p2) in corners {
            ctx.beginPath()
            ctx.move(to: p0)
            ctx.addLine(to: p1)
            ctx.addLine(to: p2)
            ctx.strokePath()
        }
        ctx.restoreGState()
    }

    private func drawHighlight(in ctx: CGContext, now: CFAbsoluteTime) {
        guard let rect = highlightRect else { return }
        let remaining = max(0, highlightExpiry - now)
        let alpha = CGFloat(min(1.0, remaining * 2.5))
        drawViewfinderBrackets(around: rect, color: ResplendentPalette.violet, alpha: alpha, in: ctx)
    }

    // MARK: - Programmatic Screen Drawing Primitives (Resplendent Tactile Drafting Style)

    private func toLocalRect(_ quartzRect: CGRect) -> CGRect {
        CGRect(
            x: quartzRect.origin.x - screenQuartzOrigin.x,
            y: quartzRect.origin.y - screenQuartzOrigin.y,
            width: quartzRect.width,
            height: quartzRect.height
        )
    }

    private func drawDrawings(in ctx: CGContext, now: CFAbsoluteTime) {
        for d in drawings {
            let age = max(0.0, now - d.createdAt)
            let rawReveal = CGFloat(min(age / Self.drawingRevealSeconds, 1.0))
            let reveal = 1.0 - pow(1.0 - rawReveal, 3.0)
            let enterAlpha = CGFloat(min(age / 0.09, 1.0))

            var fadeAlpha: CGFloat = 1.0
            if let dur = d.duration {
                let remaining = dur - age
                guard remaining > 0 else { continue }
                let fadeLen = min(Self.drawingFadeOutSeconds, dur * 0.35)
                if remaining < fadeLen {
                    let t = CGFloat(max(0, remaining / max(fadeLen, 0.001)))
                    fadeAlpha = t * t * (3.0 - 2.0 * t)
                }
            }
            let alpha = enterAlpha * fadeAlpha
            guard alpha > 0.01 else { continue }

            let (accent, halo) = ResplendentPalette.resolveDrawingColor(d.colorName)
            let lineW = max(1.2, min(d.strokeWidth, 14.0))

            switch d.kind {
            case .circle, .ellipse:
                drawEllipsePrimitive(d, accent: accent, halo: halo, lineW: lineW, reveal: reveal, alpha: alpha, in: ctx)
            case .rect:
                drawRectPrimitive(d, accent: accent, halo: halo, lineW: lineW, reveal: reveal, alpha: alpha, in: ctx)
            case .highlight:
                drawHighlightPrimitive(d, accent: accent, halo: halo, reveal: reveal, alpha: alpha, in: ctx)
            case .arrow:
                drawArrowPrimitive(d, accent: accent, halo: halo, lineW: lineW, reveal: reveal, alpha: alpha, in: ctx)
            case .line:
                drawLinePrimitive(d, accent: accent, halo: halo, lineW: lineW, reveal: reveal, alpha: alpha, in: ctx)
            case .path:
                drawFreehandPathPrimitive(d, accent: accent, halo: halo, lineW: lineW, reveal: reveal, alpha: alpha, in: ctx)
            }
        }
    }

    private func drawEllipsePrimitive(
        _ d: OverlayDrawing,
        accent: NSColor,
        halo: NSColor,
        lineW: CGFloat,
        reveal: CGFloat,
        alpha: CGFloat,
        in ctx: CGContext
    ) {
        let localRect: CGRect
        if let qr = d.quartzRect, qr.width > 2, qr.height > 2 {
            localRect = toLocalRect(qr)
        } else if let c = d.centerQuartz {
            let lc = toLocal(c)
            let rx = max(d.radiusX, 6.0)
            let ry = max(d.radiusY > 0 ? d.radiusY : d.radiusX, 6.0)
            localRect = CGRect(x: lc.x - rx, y: lc.y - ry, width: rx * 2, height: ry * 2)
        } else {
            return
        }

        ctx.saveGState()

        // Subtle translucent tint wash
        let fillOpacity: CGFloat = d.filled ? 0.17 : 0.06
        ctx.setFillColor(accent.withAlphaComponent(fillOpacity * alpha * reveal).cgColor)
        ctx.fillEllipse(in: localRect)

        // Progressive clockwise radial sweep starting at 12 o'clock (-pi/2)
        let cx = localRect.midX
        let cy = localRect.midY
        let rx = max(localRect.width * 0.5, 1.0)
        let ry = max(localRect.height * 0.5, 1.0)
        let sweep = CGFloat.pi * 2.0 * min(max(reveal, 0.02), 1.0)
        let steps = max(24, Int(ceil(72.0 * reveal)))

        let path = CGMutablePath()
        for i in 0...steps {
            let frac = CGFloat(i) / CGFloat(steps)
            let theta = -CGFloat.pi * 0.5 + sweep * frac
            let pt = CGPoint(x: cx + cos(theta) * rx, y: cy + sin(theta) * ry)
            if i == 0 {
                path.move(to: pt)
            } else {
                path.addLine(to: pt)
            }
        }
        if reveal >= 0.999 {
            path.closeSubpath()
        }

        strokeWithIndustrialHalo(path: path, accent: accent, halo: halo, lineW: lineW, dashed: d.dashed, alpha: alpha, in: ctx)
        ctx.restoreGState()

        if let label = d.label, !label.isEmpty {
            drawDrawingLabel(label, aboveRect: localRect, accent: accent, alpha: alpha * reveal, in: ctx)
        }
    }

    private func drawRectPrimitive(
        _ d: OverlayDrawing,
        accent: NSColor,
        halo: NSColor,
        lineW: CGFloat,
        reveal: CGFloat,
        alpha: CGFloat,
        in ctx: CGContext
    ) {
        guard let qr = d.quartzRect, qr.width > 2, qr.height > 2 else { return }
        let localRect = toLocalRect(qr)

        if d.brackets {
            drawViewfinderBrackets(around: localRect, color: accent, alpha: alpha * reveal, in: ctx)
            if let label = d.label, !label.isEmpty {
                drawDrawingLabel(label, aboveRect: localRect.insetBy(dx: -4, dy: -4), accent: accent, alpha: alpha * reveal, in: ctx)
            }
            return
        }

        // Subtle crisp settle-in scale from 1.025 -> 1.0
        let scale = 1.0 + (1.0 - reveal) * 0.025
        let w = localRect.width * scale
        let h = localRect.height * scale
        let animRect = CGRect(x: localRect.midX - w * 0.5, y: localRect.midY - h * 0.5, width: w, height: h)
        let cr = min(max(0, d.cornerRadius), min(animRect.width, animRect.height) * 0.45)
        let rectPath = CGPath(roundedRect: animRect, cornerWidth: cr, cornerHeight: cr, transform: nil)

        ctx.saveGState()
        let fillOpacity: CGFloat = d.filled ? 0.17 : 0.055
        ctx.addPath(rectPath)
        ctx.setFillColor(accent.withAlphaComponent(fillOpacity * alpha * reveal).cgColor)
        ctx.fillPath()

        strokeWithIndustrialHalo(path: rectPath, accent: accent, halo: halo, lineW: lineW, dashed: d.dashed, alpha: alpha * reveal, in: ctx)
        ctx.restoreGState()

        if let label = d.label, !label.isEmpty {
            drawDrawingLabel(label, aboveRect: animRect, accent: accent, alpha: alpha * reveal, in: ctx)
        }
    }

    private func drawHighlightPrimitive(
        _ d: OverlayDrawing,
        accent: NSColor,
        halo: NSColor,
        reveal: CGFloat,
        alpha: CGFloat,
        in ctx: CGContext
    ) {
        guard let qr = d.quartzRect, qr.width > 2, qr.height > 2 else { return }
        let padded = toLocalRect(qr).insetBy(dx: -3.0, dy: -2.0)
        let cr = min(4.5, min(padded.width, padded.height) * 0.35)

        ctx.saveGState()
        // Smooth left-to-right highlighter wipe-in
        let wipeW = max(2.0, padded.width * reveal)
        let clipRect = CGRect(x: padded.minX - 2, y: padded.minY - 3, width: wipeW + 4, height: padded.height + 8)
        ctx.clip(to: clipRect)

        let bandPath = CGPath(roundedRect: padded, cornerWidth: cr, cornerHeight: cr, transform: nil)
        let fillOpacity: CGFloat = d.filled ? 0.30 : 0.22
        ctx.addPath(bandPath)
        ctx.setFillColor(accent.withAlphaComponent(fillOpacity * alpha).cgColor)
        ctx.fillPath()

        // Delicate perimeter frame so highlight remains clear on white & dark surfaces
        ctx.addPath(bandPath)
        ctx.setStrokeColor(accent.withAlphaComponent(0.34 * alpha).cgColor)
        ctx.setLineWidth(0.95)
        ctx.strokePath()

        // Crisp drafting marker underline along the bottom edge
        let ulY = padded.maxY + 0.5
        let ulPath = CGMutablePath()
        ulPath.move(to: CGPoint(x: padded.minX + 1.5, y: ulY))
        ulPath.addLine(to: CGPoint(x: padded.maxX - 1.5, y: ulY))

        ctx.addPath(ulPath)
        ctx.setStrokeColor(halo.withAlphaComponent(0.68 * alpha).cgColor)
        ctx.setLineWidth(3.6)
        ctx.setLineCap(.round)
        ctx.strokePath()

        ctx.addPath(ulPath)
        ctx.setStrokeColor(accent.withAlphaComponent(0.96 * alpha).cgColor)
        ctx.setLineWidth(1.9)
        ctx.setLineCap(.round)
        ctx.strokePath()

        ctx.restoreGState()

        if let label = d.label, !label.isEmpty {
            drawDrawingLabel(label, aboveRect: padded, accent: accent, alpha: alpha * reveal, in: ctx)
        }
    }

    private func drawArrowPrimitive(
        _ d: OverlayDrawing,
        accent: NSColor,
        halo: NSColor,
        lineW: CGFloat,
        reveal: CGFloat,
        alpha: CGFloat,
        in ctx: CGContext
    ) {
        let localPts: [CGPoint]
        if d.pointsQuartz.count >= 2 {
            localPts = d.pointsQuartz.map(toLocal)
        } else if let s = d.startQuartz, let e = d.endQuartz {
            localPts = [toLocal(s), toLocal(e)]
        } else {
            return
        }
        guard localPts.count >= 2 else { return }

        let sampled = localPts.count >= 3 ? Self.sampleSmoothedPolyline(localPts, closed: false) : localPts
        let trimmed = Self.trimPolyline(sampled, fraction: reveal)
        guard trimmed.count >= 2, let startPt = trimmed.first, let tipPt = trimmed.last else { return }

        // Compute final tangent angle over last few points
        let prevPt = trimmed[trimmed.count - 2]
        let vx = tipPt.x - prevPt.x
        let vy = tipPt.y - prevPt.y
        let segLen = hypot(vx, vy)
        guard segLen > 0.5 else { return }
        let angle = atan2(vy, vx)

        let headLen = max(12.0, lineW * 4.4)
        let headHalfAngle: CGFloat = 0.44 // ~25 deg crisp geometric chevron
        let notchLen = headLen * 0.72

        // Shorten shaft slightly before tip so line cap doesn't poke through sharp arrowhead
        let ux = cos(angle)
        let uy = sin(angle)
        var shaftPts = trimmed
        let pullBack = min(notchLen * 0.85, segLen * 0.65)
        shaftPts[shaftPts.count - 1] = CGPoint(x: tipPt.x - ux * pullBack, y: tipPt.y - uy * pullBack)

        let shaftPath = CGMutablePath()
        shaftPath.move(to: shaftPts[0])
        for p in shaftPts.dropFirst() {
            shaftPath.addLine(to: p)
        }

        // Geometric drafting chevron arrowhead
        let leftWing = CGPoint(
            x: tipPt.x - headLen * cos(angle - headHalfAngle),
            y: tipPt.y - headLen * sin(angle - headHalfAngle)
        )
        let rightWing = CGPoint(
            x: tipPt.x - headLen * cos(angle + headHalfAngle),
            y: tipPt.y - headLen * sin(angle + headHalfAngle)
        )
        let notchPt = CGPoint(
            x: tipPt.x - notchLen * ux,
            y: tipPt.y - notchLen * uy
        )
        let headPath = CGMutablePath()
        headPath.move(to: tipPt)
        headPath.addLine(to: leftWing)
        headPath.addLine(to: notchPt)
        headPath.addLine(to: rightWing)
        headPath.closeSubpath()

        ctx.saveGState()
        strokeWithIndustrialHalo(path: shaftPath, accent: accent, halo: halo, lineW: lineW, dashed: d.dashed, alpha: alpha, in: ctx)

        // Arrowhead halo + crisp fill
        ctx.addPath(headPath)
        ctx.setStrokeColor(halo.withAlphaComponent(0.76 * alpha).cgColor)
        ctx.setLineWidth(2.6)
        ctx.setLineJoin(.round)
        ctx.strokePath()

        ctx.addPath(headPath)
        ctx.setFillColor(accent.withAlphaComponent(0.98 * alpha).cgColor)
        ctx.fillPath()

        // Machined origin anchor pin at tail (matching Resplendent spec card pins)
        let pinOuter = CGRect(x: startPt.x - 4.4, y: startPt.y - 4.4, width: 8.8, height: 8.8)
        ctx.setFillColor(ResplendentPalette.surfaceKey.withAlphaComponent(0.98 * alpha).cgColor)
        ctx.fillEllipse(in: pinOuter)
        ctx.setStrokeColor(ResplendentPalette.inkPrimary.withAlphaComponent(0.76 * alpha).cgColor)
        ctx.setLineWidth(1.15)
        ctx.strokeEllipse(in: pinOuter)
        ctx.setFillColor(accent.withAlphaComponent(0.98 * alpha).cgColor)
        ctx.fillEllipse(in: CGRect(x: startPt.x - 2.0, y: startPt.y - 2.0, width: 4.0, height: 4.0))

        ctx.restoreGState()

        if let label = d.label, !label.isEmpty {
            let tailBox = CGRect(x: startPt.x - 6, y: startPt.y - 6, width: 12, height: 12)
            drawDrawingLabel(label, aboveRect: tailBox, accent: accent, alpha: alpha * reveal, in: ctx)
        }
    }

    private func drawLinePrimitive(
        _ d: OverlayDrawing,
        accent: NSColor,
        halo: NSColor,
        lineW: CGFloat,
        reveal: CGFloat,
        alpha: CGFloat,
        in ctx: CGContext
    ) {
        let localPts: [CGPoint]
        if d.pointsQuartz.count >= 2 {
            localPts = d.pointsQuartz.map(toLocal)
        } else if let s = d.startQuartz, let e = d.endQuartz {
            localPts = [toLocal(s), toLocal(e)]
        } else {
            return
        }
        let trimmed = Self.trimPolyline(localPts, fraction: reveal)
        guard trimmed.count >= 2 else { return }

        let path = CGMutablePath()
        path.move(to: trimmed[0])
        for p in trimmed.dropFirst() {
            path.addLine(to: p)
        }

        ctx.saveGState()
        strokeWithIndustrialHalo(path: path, accent: accent, halo: halo, lineW: lineW, dashed: d.dashed, alpha: alpha, in: ctx)

        // Subtle crisp endpoint pins
        for endPt in [trimmed.first!, trimmed.last!] {
            let r: CGFloat = max(2.8, lineW * 1.05)
            ctx.setFillColor(halo.withAlphaComponent(0.85 * alpha).cgColor)
            ctx.fillEllipse(in: CGRect(x: endPt.x - r - 1.1, y: endPt.y - r - 1.1, width: (r + 1.1) * 2, height: (r + 1.1) * 2))
            ctx.setFillColor(accent.withAlphaComponent(0.96 * alpha).cgColor)
            ctx.fillEllipse(in: CGRect(x: endPt.x - r, y: endPt.y - r, width: r * 2, height: r * 2))
        }
        ctx.restoreGState()

        if let label = d.label, !label.isEmpty, let first = localPts.first, let last = localPts.last {
            let midRect = CGRect(x: (first.x + last.x) * 0.5 - 6, y: min(first.y, last.y) - 4, width: 12, height: 12)
            drawDrawingLabel(label, aboveRect: midRect, accent: accent, alpha: alpha * reveal, in: ctx)
        }
    }

    private func drawFreehandPathPrimitive(
        _ d: OverlayDrawing,
        accent: NSColor,
        halo: NSColor,
        lineW: CGFloat,
        reveal: CGFloat,
        alpha: CGFloat,
        in ctx: CGContext
    ) {
        let localPts = d.pointsQuartz.map(toLocal)
        guard localPts.count >= 2 else { return }

        let smoothed = Self.sampleSmoothedPolyline(localPts, closed: d.closed)
        let trimmed = Self.trimPolyline(smoothed, fraction: reveal)
        guard trimmed.count >= 2 else { return }

        let path = CGMutablePath()
        path.move(to: trimmed[0])
        for p in trimmed.dropFirst() {
            path.addLine(to: p)
        }
        if d.closed && reveal >= 0.999 {
            path.closeSubpath()
        }

        ctx.saveGState()
        if d.closed && d.filled {
            ctx.addPath(path)
            ctx.setFillColor(accent.withAlphaComponent(0.14 * alpha * reveal).cgColor)
            ctx.fillPath()
        }
        strokeWithIndustrialHalo(path: path, accent: accent, halo: halo, lineW: lineW, dashed: d.dashed, alpha: alpha, in: ctx)
        ctx.restoreGState()

        if let label = d.label, !label.isEmpty, let first = localPts.first {
            var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
            for p in localPts.dropFirst() {
                minX = min(minX, p.x); maxX = max(maxX, p.x)
                minY = min(minY, p.y); maxY = max(maxY, p.y)
            }
            let exactRect = CGRect(x: minX, y: minY, width: max(maxX - minX, 8), height: max(maxY - minY, 8))
            drawDrawingLabel(label, aboveRect: exactRect, accent: accent, alpha: alpha * reveal, in: ctx)
        }
    }

    /// Dual-contrast industrial drafting stroke: subtle grounded shadow + matte halo + crisp accent ink (zero neon glow).
    private func strokeWithIndustrialHalo(
        path: CGPath,
        accent: NSColor,
        halo: NSColor,
        lineW: CGFloat,
        dashed: Bool,
        alpha: CGFloat,
        in ctx: CGContext
    ) {
        ctx.saveGState()
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        if dashed {
            ctx.setLineDash(phase: 0, lengths: [max(6, lineW * 2.6), max(4, lineW * 1.9)])
        }

        // Crisp matte under-halo with soft indigo physical shadow (readable on both light and dark apps)
        ctx.setShadow(
            offset: CGSize(width: 0, height: -1.5),
            blur: 3.5,
            color: ResplendentPalette.shadowBase.withAlphaComponent(0.18 * alpha).cgColor
        )
        ctx.addPath(path)
        ctx.setStrokeColor(halo.withAlphaComponent(0.76 * alpha).cgColor)
        ctx.setLineWidth(lineW + 2.5)
        ctx.strokePath()

        // Crisp foreground stroke
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        ctx.addPath(path)
        ctx.setStrokeColor(accent.withAlphaComponent(0.97 * alpha).cgColor)
        ctx.setLineWidth(lineW)
        ctx.strokePath()
        ctx.restoreGState()
    }

    /// Compact Resplendent tactile standing micro-key pill tag attached cleanly beside a drawn primitive.
    private func drawDrawingLabel(_ text: String, aboveRect rect: CGRect, accent: NSColor, alpha: CGFloat, in ctx: CGContext) {
        let clean = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(34)).uppercased()
        guard !clean.isEmpty else { return }

        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 9.5, weight: .semibold),
            .foregroundColor: ResplendentPalette.inkPrimary.withAlphaComponent(0.94 * alpha),
            .kern: 0.45,
        ]
        let nsStr = clean as NSString
        let sz = nsStr.size(withAttributes: attrs)
        let tagW = sz.width + 21.0
        let tagH = sz.height + 7.5

        var tagX = min(max(rect.midX - tagW * 0.5, 16.0), max(16.0, bounds.width - tagW - 16.0))
        var tagY = rect.minY - tagH - 9.0
        if tagY < 118.0 {
            tagY = min(rect.maxY + 8.0, bounds.height - tagH - 16.0)
        }
        if tagX + tagW > bounds.width - 12.0 {
            tagX = max(12.0, bounds.width - tagW - 12.0)
        }

        let tagRect = CGRect(x: tagX, y: tagY, width: tagW, height: tagH)
        ctx.saveGState()
        drawStandingKeyRect(
            tagRect,
            radius: 5.5,
            faceColor: ResplendentPalette.surfaceKey,
            wallColor: ResplendentPalette.keyWallNeutral,
            wallHeight: 1.5,
            borderColor: ResplendentPalette.inkPrimary.withAlphaComponent(0.14),
            alpha: alpha,
            shadowBlur: 7.0,
            in: ctx
        )

        // Resplendent upright 3x9 status tick
        drawUprightStatusTick(
            at: CGPoint(x: tagRect.minX + 6.5, y: tagRect.midY - 4.5),
            width: 3.0,
            height: 9.0,
            color: accent,
            isWorking: false,
            phase: 0,
            alpha: alpha,
            in: ctx
        )

        nsStr.draw(at: CGPoint(x: tagRect.minX + 13.5, y: tagRect.minY + 3.4), withAttributes: attrs)
        ctx.restoreGState()
    }

    /// Quadratic-midpoint Bezier smoothing so even sparse model-emitted paths read as fluid hand-drawn pen strokes.
    private static func sampleSmoothedPolyline(_ pts: [CGPoint], closed: Bool) -> [CGPoint] {
        guard pts.count >= 3 else { return pts }
        var out: [CGPoint] = []
        let subSteps = 8

        func appendQuad(from p0: CGPoint, control c: CGPoint, to p1: CGPoint) {
            for s in 1...subSteps {
                let t = CGFloat(s) / CGFloat(subSteps)
                let mt = 1.0 - t
                let x = mt * mt * p0.x + 2.0 * mt * t * c.x + t * t * p1.x
                let y = mt * mt * p0.y + 2.0 * mt * t * c.y + t * t * p1.y
                out.append(CGPoint(x: x, y: y))
            }
        }

        if closed {
            let firstMid = CGPoint(x: (pts.last!.x + pts[0].x) * 0.5, y: (pts.last!.y + pts[0].y) * 0.5)
            out.append(firstMid)
            var prevMid = firstMid
            for i in 0..<pts.count {
                let curr = pts[i]
                let next = pts[(i + 1) % pts.count]
                let nextMid = CGPoint(x: (curr.x + next.x) * 0.5, y: (curr.y + next.y) * 0.5)
                appendQuad(from: prevMid, control: curr, to: nextMid)
                prevMid = nextMid
            }
        } else {
            out.append(pts[0])
            var prev = pts[0]
            for i in 1..<(pts.count - 1) {
                let curr = pts[i]
                let next = pts[i + 1]
                let mid = CGPoint(x: (curr.x + next.x) * 0.5, y: (curr.y + next.y) * 0.5)
                appendQuad(from: prev, control: curr, to: mid)
                prev = mid
            }
            out.append(pts.last!)
        }
        return out
    }

    /// Arclength-parameterized polyline prefix trim for silky progressive stroke draw-in animations.
    private static func trimPolyline(_ pts: [CGPoint], fraction: CGFloat) -> [CGPoint] {
        guard pts.count >= 2 else { return pts }
        if fraction >= 0.999 { return pts }
        let clamped = max(0.02, min(fraction, 1.0))

        var totalLen: CGFloat = 0
        var segLens: [CGFloat] = []
        segLens.reserveCapacity(pts.count - 1)
        for i in 0..<(pts.count - 1) {
            let d = hypot(pts[i + 1].x - pts[i].x, pts[i + 1].y - pts[i].y)
            segLens.append(d)
            totalLen += d
        }
        guard totalLen > 0.5 else { return pts }

        let targetLen = totalLen * clamped
        var accum: CGFloat = 0
        var result: [CGPoint] = [pts[0]]
        for i in 0..<segLens.count {
            let seg = segLens[i]
            if accum + seg >= targetLen {
                let t = seg > 0.0001 ? (targetLen - accum) / seg : 1.0
                let p0 = pts[i]
                let p1 = pts[i + 1]
                result.append(CGPoint(x: p0.x + (p1.x - p0.x) * t, y: p0.y + (p1.y - p0.y) * t))
                break
            }
            accum += seg
            result.append(pts[i + 1])
        }
        return result
    }

    /// Tactile mechanical click reticle: crisp expanding ring + 4 micro tick marks (no neon blur).
    private func drawRipples(in ctx: CGContext, now: CFAbsoluteTime) {
        for r in ripples {
            let t = CGFloat((now - r.startTime) / 0.32)
            guard t >= 0, t <= 1 else { continue }
            let eased = 1.0 - pow(1.0 - t, 3)
            let radius = 5.0 + eased * 21.0
            let alpha = (1.0 - t) * 0.90
            let rect = CGRect(x: r.center.x - radius, y: r.center.y - radius, width: radius * 2, height: radius * 2)

            ctx.saveGState()
            ctx.setStrokeColor(r.color.withAlphaComponent(alpha).cgColor)
            ctx.setLineWidth(1.8 * (1.0 - t * 0.35))
            ctx.strokeEllipse(in: rect)

            // 4 crisp drafting tick marks at N/E/S/W
            let tickLen: CGFloat = 4.5
            let inner = radius + 2.0
            let outer = inner + tickLen
            ctx.setLineWidth(1.4)
            ctx.setLineCap(.round)
            let dirs: [(CGFloat, CGFloat)] = [(0, -1), (1, 0), (0, 1), (-1, 0)]
            for (dx, dy) in dirs {
                ctx.beginPath()
                ctx.move(to: CGPoint(x: r.center.x + dx * inner, y: r.center.y + dy * inner))
                ctx.addLine(to: CGPoint(x: r.center.x + dx * outer, y: r.center.y + dy * outer))
                ctx.strokePath()
            }
            ctx.restoreGState()
        }
    }

    /// Resplendent Data tactile pointer: standing pure-white sculpted arrow, deep indigo ink outline,
    /// Brand Violet core dot, indigo shadow, and standing tactile micro-key action tag.
    private func drawCursorAndTrail(in ctx: CGContext, now: CFAbsoluteTime) {
        guard cursorAlpha > 0.01 else { return }
        ctx.saveGState()

        // Crisp violet dot breadcrumbs while gliding
        for tp in trailPoints {
            let age = CGFloat(now - tp.time) / 0.13
            guard age >= 0, age <= 1 else { continue }
            let a = (1.0 - age) * 0.44 * cursorAlpha
            let r = max(1.1, 2.4 * (1.0 - age * 0.6))
            ctx.setFillColor(ResplendentPalette.violet.withAlphaComponent(a).cgColor)
            ctx.fillEllipse(in: CGRect(x: tp.point.x - r, y: tp.point.y - r, width: r * 2, height: r * 2))
        }

        ctx.translateBy(x: cursorPos.x, y: cursorPos.y)

        // Crisp, balanced industrial arrow silhouette (20 pt tall)
        let arrow = CGMutablePath()
        arrow.move(to: CGPoint(x: 0.5, y: 0.5))
        arrow.addLine(to: CGPoint(x: 0.5, y: 19.5))
        arrow.addLine(to: CGPoint(x: 5.4, y: 15.1))
        arrow.addLine(to: CGPoint(x: 9.0, y: 22.0))
        arrow.addLine(to: CGPoint(x: 11.8, y: 20.6))
        arrow.addLine(to: CGPoint(x: 8.2, y: 13.7))
        arrow.addLine(to: CGPoint(x: 14.6, y: 13.4))
        arrow.closeSubpath()

        // Grounded indigo physical shadow
        ctx.setShadow(
            offset: CGSize(width: 0, height: -2.5),
            blur: 5.5,
            color: ResplendentPalette.shadowBase.withAlphaComponent(0.28 * cursorAlpha).cgColor
        )
        ctx.addPath(arrow)
        ctx.setFillColor(ResplendentPalette.surfaceKey.withAlphaComponent(0.99 * cursorAlpha).cgColor)
        ctx.fillPath()

        // Sharp deep-indigo outline
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        ctx.addPath(arrow)
        ctx.setStrokeColor(ResplendentPalette.inkPrimary.withAlphaComponent(0.94 * cursorAlpha).cgColor)
        ctx.setLineWidth(1.45)
        ctx.setLineJoin(.round)
        ctx.strokePath()

        // Brand Violet precision core dot on pointer body
        let dotRect = CGRect(x: 3.1, y: 8.6, width: 3.8, height: 3.8)
        ctx.setFillColor(ResplendentPalette.violet.withAlphaComponent(0.98 * cursorAlpha).cgColor)
        ctx.fillEllipse(in: dotRect)

        // Compact standing tactile micro-key action tag
        if !cursorBadgeText.isEmpty {
            let cleanLabel = String(cursorBadgeText.prefix(24)).uppercased()
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedSystemFont(ofSize: 9.5, weight: .semibold),
                .foregroundColor: ResplendentPalette.inkPrimary.withAlphaComponent(0.94 * cursorAlpha),
                .kern: 0.4,
            ]
            let nsStr = cleanLabel as NSString
            let sz = nsStr.size(withAttributes: attrs)
            let tagRect = CGRect(x: 17, y: 17, width: sz.width + 21, height: sz.height + 7)

            drawStandingKeyRect(
                tagRect,
                radius: 5.5,
                faceColor: ResplendentPalette.surfaceKey,
                wallColor: ResplendentPalette.keyWallNeutral,
                wallHeight: 1.5,
                borderColor: ResplendentPalette.inkPrimary.withAlphaComponent(0.14),
                alpha: cursorAlpha,
                shadowBlur: 7.5,
                in: ctx
            )

            // Upright 3x9 Brand Violet status tick
            drawUprightStatusTick(
                at: CGPoint(x: tagRect.minX + 6.5, y: tagRect.midY - 4.5),
                width: 3.0,
                height: 9.0,
                color: ResplendentPalette.violet,
                isWorking: false,
                phase: 0,
                alpha: cursorAlpha,
                in: ctx
            )

            nsStr.draw(at: CGPoint(x: tagRect.minX + 13.5, y: tagRect.minY + 3.2), withAttributes: attrs)
        }

        ctx.restoreGState()
    }

    /// Standing white Resplendent tactile spec cards with physical 2.5 pt walls, Brand Gold reply badges,
    /// Brand Violet numbered badges, upright 3x12 status ticks, engraved seams, and drafting leader lines.
    private func drawCards(in ctx: CGContext, now: CFAbsoluteTime) {
        for (idx, card) in cards.enumerated() {
            guard card.alpha > 0.02 else { continue }
            let item = card.annotation
            let anchor = toLocal(item.anchorQuartzPoint)
            let cardRect = CGRect(origin: card.currentOrigin, size: card.size)
            let isReplyCard = item.tag == "reply"

            ctx.saveGState()

            // Target highlight viewfinder brackets if attached
            var tetherTarget = anchor
            if let qRect = item.highlightQuartzRect {
                let localRect = CGRect(
                    x: qRect.origin.x - screenQuartzOrigin.x,
                    y: qRect.origin.y - screenQuartzOrigin.y,
                    width: qRect.width,
                    height: qRect.height
                )
                drawViewfinderBrackets(
                    around: localRect,
                    color: isReplyCard ? ResplendentPalette.brandGoldDeep : ResplendentPalette.violet,
                    alpha: card.alpha,
                    in: ctx
                )
                let padded = localRect.insetBy(dx: -4, dy: -4)
                tetherTarget = CGPoint(
                    x: min(max(cardRect.midX, padded.minX), padded.maxX),
                    y: min(max(cardRect.midY, padded.minY), padded.maxY)
                )
            }

            // Pick cleanest attachment edge on card facing anchor
            let attachPt: CGPoint
            let c1: CGPoint
            let c2: CGPoint
            let dx = tetherTarget.x - cardRect.midX
            let dy = tetherTarget.y - cardRect.midY
            if abs(dx) >= abs(dy) {
                let edgeX = dx >= 0 ? cardRect.maxX : cardRect.minX
                let edgeY = min(max(tetherTarget.y, cardRect.minY + 16), cardRect.maxY - 16)
                attachPt = CGPoint(x: edgeX, y: edgeY)
                let midX = (tetherTarget.x + attachPt.x) * 0.5
                c1 = CGPoint(x: midX, y: tetherTarget.y)
                c2 = CGPoint(x: midX, y: attachPt.y)
            } else {
                let edgeY = dy >= 0 ? cardRect.maxY : cardRect.minY
                let edgeX = min(max(tetherTarget.x, cardRect.minX + 18), cardRect.maxX - 18)
                attachPt = CGPoint(x: edgeX, y: edgeY)
                let midY = (tetherTarget.y + attachPt.y) * 0.5
                c1 = CGPoint(x: tetherTarget.x, y: midY)
                c2 = CGPoint(x: attachPt.x, y: midY)
            }

            // Drafting-style technical leader line (white halo underneath for crisp legibility on dark apps)
            ctx.setStrokeColor(ResplendentPalette.surfaceKey.withAlphaComponent(0.78 * card.alpha).cgColor)
            ctx.setLineWidth(3.0)
            ctx.beginPath()
            ctx.move(to: tetherTarget)
            ctx.addCurve(to: attachPt, control1: c1, control2: c2)
            ctx.strokePath()

            ctx.setStrokeColor(ResplendentPalette.inkPrimary.withAlphaComponent(0.55 * card.alpha).cgColor)
            ctx.setLineWidth(1.25)
            ctx.beginPath()
            ctx.move(to: tetherTarget)
            ctx.addCurve(to: attachPt, control1: c1, control2: c2)
            ctx.strokePath()

            // Machined target pin at anchor (white bezel + indigo rim + violet/gold core dot)
            let pinOuter = CGRect(x: tetherTarget.x - 5.5, y: tetherTarget.y - 5.5, width: 11, height: 11)
            ctx.setFillColor(ResplendentPalette.surfaceKey.withAlphaComponent(0.98 * card.alpha).cgColor)
            ctx.fillEllipse(in: pinOuter)
            ctx.setStrokeColor(ResplendentPalette.inkPrimary.withAlphaComponent(0.80 * card.alpha).cgColor)
            ctx.setLineWidth(1.3)
            ctx.strokeEllipse(in: pinOuter)

            let pinCore = CGRect(x: tetherTarget.x - 2.25, y: tetherTarget.y - 2.25, width: 4.5, height: 4.5)
            let pinAccent = isReplyCard ? ResplendentPalette.brandGold : ResplendentPalette.violet
            ctx.setFillColor(pinAccent.withAlphaComponent(0.98 * card.alpha).cgColor)
            ctx.fillEllipse(in: pinCore)

            // Standing pure-white Resplendent tactile card with physical bottom wall
            let cardBorderColor: NSColor
            if card.isRetreating {
                cardBorderColor = ResplendentPalette.statusWarning.withAlphaComponent(0.75)
            } else if item.isThinkingPlaceholder {
                let pulse = CGFloat(0.45 + 0.45 * sin(now * 5.0))
                cardBorderColor = ResplendentPalette.violet.withAlphaComponent(pulse)
            } else {
                cardBorderColor = ResplendentPalette.inkPrimary.withAlphaComponent(0.14)
            }

            let m = card.metrics
            drawStandingKeyRect(
                cardRect,
                radius: m.cornerRadius,
                faceColor: ResplendentPalette.surfaceCard,
                wallColor: ResplendentPalette.keyWallNeutral,
                wallHeight: m.wallHeight,
                borderColor: cardBorderColor,
                alpha: card.alpha,
                shadowBlur: 15.0 * (m.pad / 14.0),
                in: ctx
            )

            // Header band: Resplendent Gold "HD" reply key badge OR Violet numbered badge + scaled title + upright tick
            let pad = m.pad
            let headerMidY = cardRect.minY + m.headerHeight * 0.5 + 0.5
            let scaleRatio = m.headerHeight / 31.0
            let badgeCode = isReplyCard ? "HD" : String(format: "%02d", idx + 1)
            let badgeFace = isReplyCard ? ResplendentPalette.brandGold : ResplendentPalette.violet
            let badgeWall = isReplyCard ? ResplendentPalette.brandGoldDeep : ResplendentPalette.violetWall
            let badgeInk = isReplyCard ? ResplendentPalette.inkPrimary : NSColor.white

            let badgeW = round(25.0 * scaleRatio)
            let badgeH = round(16.0 * scaleRatio)
            let badgeR = round(4.0 * scaleRatio)
            let badgeRect = CGRect(x: cardRect.minX + pad, y: headerMidY - badgeH * 0.5, width: badgeW, height: badgeH)
            let badgeWallPath = CGPath(roundedRect: badgeRect.offsetBy(dx: 0, dy: max(1.2, 1.3 * scaleRatio)), cornerWidth: badgeR, cornerHeight: badgeR, transform: nil)
            ctx.addPath(badgeWallPath)
            ctx.setFillColor(badgeWall.withAlphaComponent(0.95 * card.alpha).cgColor)
            ctx.fillPath()

            let badgePath = CGPath(roundedRect: badgeRect, cornerWidth: badgeR, cornerHeight: badgeR, transform: nil)
            ctx.addPath(badgePath)
            ctx.setFillColor(badgeFace.withAlphaComponent(0.98 * card.alpha).cgColor)
            ctx.fillPath()

            let badgeAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedSystemFont(ofSize: m.badgeFontSize, weight: .bold),
                .foregroundColor: badgeInk.withAlphaComponent(card.alpha),
                .kern: 0.4 * scaleRatio,
            ]
            let badgeStr = badgeCode as NSString
            let bSz = badgeStr.size(withAttributes: badgeAttrs)
            badgeStr.draw(
                at: CGPoint(x: badgeRect.midX - bSz.width * 0.5, y: badgeRect.midY - bSz.height * 0.5),
                withAttributes: badgeAttrs
            )

            // Header right controls: subtle remaining seconds readout + interactive tactile X close button
            let closeRect = closeButtonRect(for: card)
            let isCardHovered = (hoveredCardID == item.id)
            let isCloseHovered = (hoveredCloseCardID == item.id)

            var timerLeftX = closeRect.minX
            if let rem = card.remainingDuration, !card.isDismissing {
                let secs = max(1, Int(ceil(rem)))
                let timerText = "\(secs)s" as NSString
                let timerAttrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.monospacedSystemFont(ofSize: m.badgeFontSize, weight: .semibold),
                    .foregroundColor: (isCardHovered ? ResplendentPalette.violet : ResplendentPalette.inkMuted).withAlphaComponent(card.alpha),
                    .kern: 0.3,
                ]
                let tSz = timerText.size(withAttributes: timerAttrs)
                timerLeftX = closeRect.minX - tSz.width - round(8.0 * scaleRatio)
                timerText.draw(
                    at: CGPoint(x: timerLeftX, y: headerMidY - tSz.height * 0.5),
                    withAttributes: timerAttrs
                )
            }

            // Uppercase monospace title
            let titlePara = NSMutableParagraphStyle()
            titlePara.lineBreakMode = .byTruncatingTail
            let tAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedSystemFont(ofSize: m.titleFontSize, weight: .bold),
                .foregroundColor: ResplendentPalette.inkPrimary.withAlphaComponent(card.alpha),
                .kern: 0.6 * scaleRatio,
                .paragraphStyle: titlePara,
            ]
            let upperTitle = item.title.uppercased() as NSString
            let titleLineH = ceil(("Ag" as NSString).size(withAttributes: tAttrs).height)
            let titleX = badgeRect.maxX + round(8.5 * scaleRatio)
            let titleW = max(40, timerLeftX - titleX - round(8.0 * scaleRatio))
            upperTitle.draw(
                in: CGRect(x: titleX, y: headerMidY - titleLineH * 0.5, width: titleW, height: titleLineH),
                withAttributes: tAttrs
            )

            // Tactile X close button (recessed resting well -> standing white keycap on card hover -> Danger Rose on X hover)
            let closeR = round(5.0 * scaleRatio)
            let closePath = CGPath(roundedRect: closeRect, cornerWidth: closeR, cornerHeight: closeR, transform: nil)
            if isCloseHovered {
                let closeWallPath = CGPath(roundedRect: closeRect.offsetBy(dx: 0, dy: 1.3), cornerWidth: closeR, cornerHeight: closeR, transform: nil)
                ctx.addPath(closeWallPath)
                ctx.setFillColor(NSColor(calibratedRed: 0.78, green: 0.14, blue: 0.31, alpha: 0.95 * card.alpha).cgColor)
                ctx.fillPath()
                ctx.addPath(closePath)
                ctx.setFillColor(ResplendentPalette.statusDanger.withAlphaComponent(0.98 * card.alpha).cgColor)
                ctx.fillPath()
            } else if isCardHovered {
                let closeWallPath = CGPath(roundedRect: closeRect.offsetBy(dx: 0, dy: 1.2), cornerWidth: closeR, cornerHeight: closeR, transform: nil)
                ctx.addPath(closeWallPath)
                ctx.setFillColor(ResplendentPalette.keyWallNeutral.withAlphaComponent(card.alpha).cgColor)
                ctx.fillPath()
                ctx.addPath(closePath)
                ctx.setFillColor(ResplendentPalette.surfaceKey.withAlphaComponent(0.98 * card.alpha).cgColor)
                ctx.fillPath()
                ctx.addPath(closePath)
                ctx.setStrokeColor(ResplendentPalette.inkPrimary.withAlphaComponent(0.16 * card.alpha).cgColor)
                ctx.setLineWidth(0.9)
                ctx.strokePath()
            } else {
                ctx.addPath(closePath)
                ctx.setFillColor(ResplendentPalette.sunkWell.withAlphaComponent(0.70 * card.alpha).cgColor)
                ctx.fillPath()
            }

            let xInset = closeRect.width * 0.31
            let xStrokeColor = isCloseHovered
                ? NSColor.white.withAlphaComponent(card.alpha)
                : (isCardHovered ? ResplendentPalette.inkPrimary.withAlphaComponent(0.90 * card.alpha) : ResplendentPalette.inkMuted.withAlphaComponent(0.85 * card.alpha))
            ctx.setStrokeColor(xStrokeColor.cgColor)
            ctx.setLineWidth(max(1.4, 1.55 * scaleRatio))
            ctx.setLineCap(.round)
            ctx.beginPath()
            ctx.move(to: CGPoint(x: closeRect.minX + xInset, y: closeRect.minY + xInset))
            ctx.addLine(to: CGPoint(x: closeRect.maxX - xInset, y: closeRect.maxY - xInset))
            ctx.move(to: CGPoint(x: closeRect.maxX - xInset, y: closeRect.minY + xInset))
            ctx.addLine(to: CGPoint(x: closeRect.minX + xInset, y: closeRect.maxY - xInset))
            ctx.strokePath()

            // Engraved horizontal seam under header (indigo groove + white lit lip)
            let divY = cardRect.minY + m.headerHeight + 2.0
            ctx.setStrokeColor(ResplendentPalette.inkPrimary.withAlphaComponent(0.12 * card.alpha).cgColor)
            ctx.setLineWidth(0.9)
            ctx.beginPath()
            ctx.move(to: CGPoint(x: cardRect.minX + pad, y: divY))
            ctx.addLine(to: CGPoint(x: cardRect.maxX - pad, y: divY))
            ctx.strokePath()

            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.85 * card.alpha).cgColor)
            ctx.setLineWidth(0.9)
            ctx.beginPath()
            ctx.move(to: CGPoint(x: cardRect.minX + pad, y: divY + 0.9))
            ctx.addLine(to: CGPoint(x: cardRect.maxX - pad, y: divY + 0.9))
            ctx.strokePath()

            // Crisp screen-scaled deep-indigo body text (exact NSTextStorage/NSLayoutManager fit, zero cutoff)
            let bAttrs = Self.cardBodyAttributes(
                fontSize: m.bodyFontSize,
                lineSpacing: m.lineSpacing,
                paragraphSpacing: m.paragraphSpacing,
                alpha: card.alpha
            )
            let bodyRect = CGRect(
                x: cardRect.minX + pad,
                y: divY + m.bodyGap,
                width: cardRect.width - pad * 2,
                height: m.bodyHeight + 6.0
            )
            NSAttributedString(string: item.body, attributes: bAttrs).draw(in: bodyRect)

            // Bottom countdown progress track (smoothly shrinks as timer runs; dims softly while paused on hover)
            if let total = card.totalDuration, total > 0, let rem = card.remainingDuration, !card.isDismissing {
                let frac = CGFloat(min(max(rem / total, 0.0), 1.0))
                let trackH = max(2.5, round(2.6 * scaleRatio))
                let trackRect = CGRect(
                    x: cardRect.minX + pad,
                    y: cardRect.maxY - trackH - round(4.5 * scaleRatio),
                    width: cardRect.width - pad * 2,
                    height: trackH
                )
                let trackR = trackH * 0.5
                ctx.addPath(CGPath(roundedRect: trackRect, cornerWidth: trackR, cornerHeight: trackR, transform: nil))
                ctx.setFillColor(ResplendentPalette.sunkWell.withAlphaComponent(0.95 * card.alpha).cgColor)
                ctx.fillPath()

                if frac > 0.005 {
                    let fillW = max(trackH, trackRect.width * frac)
                    let fillRect = CGRect(x: trackRect.minX, y: trackRect.minY, width: fillW, height: trackH)
                    let fillColor = isReplyCard ? ResplendentPalette.brandGold : ResplendentPalette.violet
                    let hoverDim: CGFloat = isCardHovered ? 0.52 : 0.95
                    ctx.addPath(CGPath(roundedRect: fillRect, cornerWidth: trackR, cornerHeight: trackR, transform: nil))
                    ctx.setFillColor(fillColor.withAlphaComponent(hoverDim * card.alpha).cgColor)
                    ctx.fillPath()
                }
            }

            ctx.restoreGState()
        }
    }

    /// Fixed-size floating Resplendent Helldive tactile pill at top-center (constant 152x36 pt, never resizes)
    /// housing the recessed 5x5 3D Voxel "Eric Matrix" throbber, engraved HELLDIVE mark, and 3-char status code,
    /// paired with a separate clean fixed-width (468x32 pt) content readout tray underneath.
    private func drawTelemetryPill(in ctx: CGContext) {
        let isVoiceSpeakingNow = telemetry.voiceListening
        let rawStatus = telemetry.statusMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        let matrixState = resolveMatrixState()
        let isDoneStatus = !isVoiceSpeakingNow && telemetry.mode == .idle && rawStatus.hasPrefix("✓")
        let isWaitingStatus = !isVoiceSpeakingNow && (rawStatus.contains("Waiting ") || rawStatus.contains("Watching "))

        let isActiveWork: Bool
        let modeTextColor: NSColor
        let modeCode: String

        if isVoiceSpeakingNow {
            modeTextColor = ResplendentPalette.statusDanger
            modeCode = "REC"
            isActiveWork = true
        } else {
            switch telemetry.mode {
            case .idle:
                if isDoneStatus {
                    modeTextColor = ResplendentPalette.brandGoldDeep
                    modeCode = "DON"
                } else if telemetry.voiceActive {
                    modeTextColor = ResplendentPalette.statusSuccessInk
                    modeCode = "MIC"
                } else {
                    modeTextColor = ResplendentPalette.inkMuted
                    modeCode = "RDY"
                }
                isActiveWork = false
            case .prewarming:
                modeTextColor = ResplendentPalette.violet
                modeCode = "WRM"
                isActiveWork = true
            case .thinkingFast, .acting, .thinkingDeep, .multiStep:
                modeTextColor = ResplendentPalette.violet
                modeCode = isWaitingStatus ? "WAT" : "ACT"
                isActiveWork = true
            case .paused, .humanOverride, .aborted:
                modeTextColor = ResplendentPalette.brandGoldDeep
                modeCode = "HLD"
                isActiveWork = false
            case .error:
                modeTextColor = ResplendentPalette.statusDanger
                modeCode = "ERR"
                isActiveWork = false
            }
        }

        // MARK: 1. Top Fixed-Size Floating Helldive Tactile Pill (ALWAYS 208 x 36 pt, never resizes)
        let pillRect = hudPillRect()
        let pillRadius: CGFloat = 11.0

        ctx.saveGState()

        let pillBorderColor: NSColor
        if isVoiceSpeakingNow {
            pillBorderColor = ResplendentPalette.statusDanger.withAlphaComponent(0.55)
        } else if isActiveWork {
            pillBorderColor = ResplendentPalette.violet.withAlphaComponent(0.42)
        } else if isDoneStatus {
            pillBorderColor = ResplendentPalette.brandGoldDeep.withAlphaComponent(0.45)
        } else {
            pillBorderColor = ResplendentPalette.inkPrimary.withAlphaComponent(0.14)
        }

        drawStandingKeyRect(
            pillRect,
            radius: pillRadius,
            faceColor: ResplendentPalette.surfaceKey,
            wallColor: ResplendentPalette.keyWallNeutral,
            wallHeight: 2.5,
            borderColor: pillBorderColor,
            alpha: 0.985,
            shadowBlur: isActiveWork ? 14.0 : 10.0,
            in: ctx
        )

        // Recessed 24x24 obsidian 5x5 3D Voxel "Eric Matrix" screen on the left (concentric 5 pt radius inside 11 pt pill)
        let matrixSize: CGFloat = 24.0
        let matrixRect = CGRect(
            x: pillRect.minX + 6.0,
            y: pillRect.midY - matrixSize * 0.5,
            width: matrixSize,
            height: matrixSize
        )
        drawResplendentMatrix(in: matrixRect, liftColor: matrixState.liftColor, alpha: 1.0, in: ctx)

        // Engraved HELLDIVE brand wordmark (fixed position & width)
        let brandFont = NSFont.monospacedSystemFont(ofSize: 10.2, weight: .bold)
        let brandEngravedAttrs: [NSAttributedString.Key: Any] = [
            .font: brandFont,
            .foregroundColor: NSColor.white.withAlphaComponent(0.88),
            .kern: 1.05,
        ]
        let brandAttrs: [NSAttributedString.Key: Any] = [
            .font: brandFont,
            .foregroundColor: ResplendentPalette.inkPrimary,
            .kern: 1.05,
        ]
        let nsBrand = "HELLDIVE" as NSString
        let brandSize = nsBrand.size(withAttributes: brandAttrs)
        let brandX = matrixRect.maxX + 10.0
        let brandY = pillRect.midY - brandSize.height * 0.5 + 0.2
        nsBrand.draw(at: CGPoint(x: brandX, y: brandY + 0.85), withAttributes: brandEngravedAttrs)
        nsBrand.draw(at: CGPoint(x: brandX, y: brandY), withAttributes: brandAttrs)

        // Vertical engraved tactile seam #1 (brand -> status code)
        let divX = pillRect.minX + 109.5
        ctx.setStrokeColor(ResplendentPalette.inkPrimary.withAlphaComponent(0.14).cgColor)
        ctx.setLineWidth(1.0)
        ctx.beginPath()
        ctx.move(to: CGPoint(x: divX, y: pillRect.minY + 8.5))
        ctx.addLine(to: CGPoint(x: divX, y: pillRect.maxY - 8.5))
        ctx.strokePath()

        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.90).cgColor)
        ctx.setLineWidth(1.0)
        ctx.beginPath()
        ctx.move(to: CGPoint(x: divX + 1.0, y: pillRect.minY + 8.5))
        ctx.addLine(to: CGPoint(x: divX + 1.0, y: pillRect.maxY - 8.5))
        ctx.strokePath()

        // Vertical engraved tactile seam #2 (status code -> integrated hotkeys bay)
        let div2X = pillRect.minX + 150.5
        ctx.setStrokeColor(ResplendentPalette.inkPrimary.withAlphaComponent(0.14).cgColor)
        ctx.setLineWidth(1.0)
        ctx.beginPath()
        ctx.move(to: CGPoint(x: div2X, y: pillRect.minY + 8.5))
        ctx.addLine(to: CGPoint(x: div2X, y: pillRect.maxY - 8.5))
        ctx.strokePath()

        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.90).cgColor)
        ctx.setLineWidth(1.0)
        ctx.beginPath()
        ctx.move(to: CGPoint(x: div2X + 1.0, y: pillRect.minY + 8.5))
        ctx.addLine(to: CGPoint(x: div2X + 1.0, y: pillRect.maxY - 8.5))
        ctx.strokePath()

        // Vertical engraved tactile seam #3 (hotkeys bay -> Settings + Quit micro-keys)
        let div3X = pillRect.maxX - 57.5
        ctx.setStrokeColor(ResplendentPalette.inkPrimary.withAlphaComponent(0.14).cgColor)
        ctx.setLineWidth(1.0)
        ctx.beginPath()
        ctx.move(to: CGPoint(x: div3X, y: pillRect.minY + 8.5))
        ctx.addLine(to: CGPoint(x: div3X, y: pillRect.maxY - 8.5))
        ctx.strokePath()

        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.90).cgColor)
        ctx.setLineWidth(1.0)
        ctx.beginPath()
        ctx.move(to: CGPoint(x: div3X + 1.0, y: pillRect.minY + 8.5))
        ctx.addLine(to: CGPoint(x: div3X + 1.0, y: pillRect.maxY - 8.5))
        ctx.strokePath()

        // Fixed 3-character uppercase monospace status code centered symmetrically between seams #1 and #2
        let modeAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 9.4, weight: .bold),
            .foregroundColor: modeTextColor,
            .kern: 0.65,
        ]
        let nsMode = modeCode as NSString
        let modeSize = nsMode.size(withAttributes: modeAttrs)
        let statusBayMidX = (divX + 1.5 + div2X) * 0.5
        nsMode.draw(
            at: CGPoint(x: statusBayMidX - modeSize.width * 0.5, y: pillRect.midY - modeSize.height * 0.5 + 0.2),
            withAttributes: modeAttrs
        )

        // Inline contextual hotkeys directly inside the main pill (clean, flat typography; soft highlight on hover)
        drawInlineHUDHotkeys(in: ctx)

        // Tactile Settings (gear) and Quit (X) micro-keys on the right bay of the fixed pill
        drawHUDMicroKey(
            rect: hudSettingsButtonRect(),
            isHovered: hoveredHUDControl == .settings,
            hoverAccent: ResplendentPalette.violet,
            in: ctx
        ) { iconRect, iconColor, c in
            drawSettingsGearIcon(in: iconRect, color: iconColor, in: c)
        }

        drawHUDMicroKey(
            rect: hudQuitButtonRect(),
            isHovered: hoveredHUDControl == .quit,
            hoverAccent: ResplendentPalette.statusDanger,
            in: ctx
        ) { iconRect, iconColor, c in
            drawQuitCrossIcon(in: iconRect, color: iconColor, in: c)
        }

        ctx.restoreGState()

        // MARK: 2. Separate Fixed-Size Content Readout Tray Underneath (ALWAYS 468 x 32 pt, shown only when active)
        let isPassiveIdleCopy = !isVoiceSpeakingNow && !isActiveWork && telemetry.mode == .idle && !showDebugMask && !telemetry.dryRunMode && (
            rawStatus.isEmpty
                || rawStatus.hasPrefix("Ready")
                || rawStatus.hasPrefix("Watching screen")
                || rawStatus.hasPrefix("Voice off")
                || rawStatus.hasPrefix("Mic muted · ⌥")
                || rawStatus.hasPrefix("Listening ·")
                || rawStatus.hasPrefix("Cleared")
                || rawStatus.hasPrefix("Context cleared")
        )
        guard !isPassiveIdleCopy else { return }

        var contentText: String
        var truncateHead = false

        if isVoiceSpeakingNow {
            if !telemetry.voiceTranscript.isEmpty {
                contentText = "“\(telemetry.voiceTranscript)”"
                truncateHead = true
            } else {
                contentText = "Listening…"
            }
        } else {
            contentText = rawStatus.isEmpty ? (telemetry.voiceActive ? "Listening · just talk" : "Ready") : rawStatus
        }

        if telemetry.dryRunMode {
            contentText = "[DRY] " + contentText
        }
        if showDebugMask {
            var dbg: [String] = [telemetry.cacheStatus]
            if telemetry.lastOCRCount > 0 { dbg.append("OCR:\(telemetry.lastOCRCount)") }
            if let s1 = telemetry.lastSys1 {
                dbg.append(String(format: "LLM:%.0fms", s1.totalMs))
            }
            contentText += "  |  " + dbg.joined(separator: " · ")
        }

        // Constant readout tray geometry: fixed 468 x 32 pt (clamped only on ultra-narrow displays)
        let trayW: CGFloat = min(bounds.width - 80.0, 468.0)
        let trayH: CGFloat = 32.0
        let trayRect = CGRect(x: (bounds.width - trayW) * 0.5, y: pillRect.maxY + 8.0, width: trayW, height: trayH)
        let trayR: CGFloat = 9.5

        ctx.saveGState()

        drawStandingKeyRect(
            trayRect,
            radius: trayR,
            faceColor: ResplendentPalette.surfaceKey,
            wallColor: ResplendentPalette.keyWallNeutral,
            wallHeight: 2.0,
            borderColor: ResplendentPalette.inkPrimary.withAlphaComponent(0.13),
            alpha: 0.975,
            shadowBlur: 11.0,
            in: ctx
        )

        // Full-width recessed sunk well (#ECECF6) with inset top shadow + lit white bottom lip (no duplicate status badges)
        let wellRect = CGRect(
            x: trayRect.minX + 4.5,
            y: trayRect.minY + 4.0,
            width: max(40.0, trayRect.width - 9.0),
            height: trayRect.height - 8.0
        )
        drawSunkWellRect(wellRect, radius: 5.5, fillColor: ResplendentPalette.sunkWell, alpha: 1.0, in: ctx)

        // Single-line clipped text with clean ellipsis (head-truncate for live voice, tail-truncate for status/thoughts)
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = truncateHead ? .byTruncatingHead : .byTruncatingTail
        para.alignment = .left

        let contentAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11.8, weight: isVoiceSpeakingNow ? .medium : .regular),
            .foregroundColor: ResplendentPalette.inkPrimary.withAlphaComponent(0.94),
            .paragraphStyle: para,
        ]
        let singleLineH = ceil(("Ag" as NSString).size(withAttributes: contentAttrs).height)
        let textInsetRect = CGRect(
            x: wellRect.minX + 10.0,
            y: wellRect.midY - singleLineH * 0.5,
            width: max(20.0, wellRect.width - 20.0),
            height: singleLineH
        )
        ctx.clip(to: wellRect.insetBy(dx: 4.0, dy: 1.0))
        (contentText as NSString).draw(in: textInsetRect, withAttributes: contentAttrs)

        ctx.restoreGState()
    }

    // MARK: - Resplendent Tactile Hardware Primitives & 5x5 Voxel Matrix Renderer

    /// Clean inline contextual hotkeys integrated directly into the main pill face (zero stacked extra bars
    /// and zero noisy nested boxes; subtle pill highlight appears cleanly on hover and supports 1-click triggering).
    private func drawInlineHUDHotkeys(in ctx: CGContext) {
        let slots = hudHotkeySlots()
        guard !slots.isEmpty else { return }

        let keyFont = NSFont.monospacedSystemFont(ofSize: 8.8, weight: .bold)
        let labelFont = NSFont.systemFont(ofSize: 9.6, weight: .semibold)

        ctx.saveGState()
        for (idx, slot) in slots.enumerated() {
            let isHovered = hoveredHUDControl == .hotkey(slot.item.action)
            let rect = slot.rect

            // Soft recessed pill highlight ONLY on hover (or subtle tint when emphasized)
            if isHovered {
                let hoverPath = CGPath(roundedRect: rect, cornerWidth: 6.0, cornerHeight: 6.0, transform: nil)
                ctx.addPath(hoverPath)
                ctx.setFillColor(slot.item.accent.withAlphaComponent(0.11).cgColor)
                ctx.fillPath()
                ctx.addPath(hoverPath)
                ctx.setStrokeColor(slot.item.accent.withAlphaComponent(0.38).cgColor)
                ctx.setLineWidth(0.8)
                ctx.strokePath()
            } else if slot.item.emphasize {
                let emphPath = CGPath(roundedRect: rect, cornerWidth: 6.0, cornerHeight: 6.0, transform: nil)
                ctx.addPath(emphPath)
                ctx.setFillColor(slot.item.accent.withAlphaComponent(0.065).cgColor)
                ctx.fillPath()
            }

            let keyColor: NSColor = isHovered
                ? slot.item.accent
                : (slot.item.emphasize ? slot.item.accent : ResplendentPalette.inkPrimary)
            let labelColor: NSColor = isHovered
                ? slot.item.accent
                : (slot.item.emphasize ? slot.item.accent.withAlphaComponent(0.92) : ResplendentPalette.inkMuted)

            let keyAttrs: [NSAttributedString.Key: Any] = [
                .font: keyFont,
                .foregroundColor: keyColor,
            ]
            let labelAttrs: [NSAttributedString.Key: Any] = [
                .font: labelFont,
                .foregroundColor: labelColor,
            ]

            let nsKey = slot.item.key as NSString
            let nsLabel = slot.item.label as NSString
            let keySize = nsKey.size(withAttributes: keyAttrs)
            let labelSize = nsLabel.size(withAttributes: labelAttrs)
            let gap: CGFloat = 3.5
            let contentW = keySize.width + gap + labelSize.width
            let startX = rect.midX - contentW * 0.5

            nsKey.draw(
                at: CGPoint(x: startX, y: rect.midY - keySize.height * 0.5 + 0.2),
                withAttributes: keyAttrs
            )
            nsLabel.draw(
                at: CGPoint(x: startX + keySize.width + gap, y: rect.midY - labelSize.height * 0.5 + 0.1),
                withAttributes: labelAttrs
            )

            // Quiet middle dot separator between hotkey pairs
            if idx < slots.count - 1 {
                let nextRect = slots[idx + 1].rect
                let dotX = (rect.maxX + nextRect.minX) * 0.5
                let dotR: CGFloat = 1.15
                ctx.setFillColor(ResplendentPalette.hairline.cgColor)
                ctx.fillEllipse(in: CGRect(x: dotX - dotR, y: rect.midY - dotR, width: dotR * 2, height: dotR * 2))
            }
        }
        ctx.restoreGState()
    }

    /// Compact tactile micro-keycap for the top HUD pill's Settings (gear) and Quit (X) controls.
    private func drawHUDMicroKey(
        rect: CGRect,
        isHovered: Bool,
        hoverAccent: NSColor,
        in ctx: CGContext,
        drawIcon: (CGRect, NSColor, CGContext) -> Void
    ) {
        let radius: CGFloat = 6.0
        ctx.saveGState()
        if isHovered {
            drawStandingKeyRect(
                rect.offsetBy(dx: 0, dy: -0.5),
                radius: radius,
                faceColor: ResplendentPalette.surfaceKey,
                wallColor: ResplendentPalette.keyWallNeutral,
                wallHeight: 1.6,
                borderColor: hoverAccent.withAlphaComponent(0.55),
                alpha: 1.0,
                shadowBlur: 5.0,
                in: ctx
            )
            drawIcon(rect.offsetBy(dx: 0, dy: -0.5), hoverAccent, ctx)
        } else {
            let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
            ctx.addPath(path)
            ctx.setFillColor(ResplendentPalette.sunkWell.withAlphaComponent(0.70).cgColor)
            ctx.fillPath()
            ctx.addPath(path)
            ctx.setStrokeColor(ResplendentPalette.inkPrimary.withAlphaComponent(0.08).cgColor)
            ctx.setLineWidth(0.8)
            ctx.strokePath()
            drawIcon(rect, ResplendentPalette.inkMuted, ctx)
        }
        ctx.restoreGState()
    }

    /// Crisp 8-tooth hardware gear vector icon for the HUD Settings button.
    private func drawSettingsGearIcon(in rect: CGRect, color: NSColor, in ctx: CGContext) {
        let cx = rect.midX
        let cy = rect.midY
        let outerR: CGFloat = 5.4
        let ringR: CGFloat = 3.7
        let boreR: CGFloat = 1.65

        ctx.saveGState()
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineCap(.round)

        // 8 radial teeth
        ctx.setLineWidth(1.55)
        for i in 0..<8 {
            let angle = CGFloat(i) * (.pi / 4.0)
            let x1 = cx + cos(angle) * (ringR - 0.3)
            let y1 = cy + sin(angle) * (ringR - 0.3)
            let x2 = cx + cos(angle) * outerR
            let y2 = cy + sin(angle) * outerR
            ctx.move(to: CGPoint(x: x1, y: y1))
            ctx.addLine(to: CGPoint(x: x2, y: y2))
        }
        ctx.strokePath()

        // Main gear body ring
        ctx.setLineWidth(1.65)
        ctx.strokeEllipse(in: CGRect(x: cx - ringR, y: cy - ringR, width: ringR * 2, height: ringR * 2))

        // Clear center bore dot
        ctx.setFillColor(ResplendentPalette.surfaceKey.withAlphaComponent(0.92).cgColor)
        ctx.fillEllipse(in: CGRect(x: cx - boreR, y: cy - boreR, width: boreR * 2, height: boreR * 2))
        ctx.restoreGState()
    }

    /// Crisp rounded-cap X vector icon for the HUD Quit button.
    private func drawQuitCrossIcon(in rect: CGRect, color: NSColor, in ctx: CGContext) {
        let cx = rect.midX
        let cy = rect.midY
        let half: CGFloat = 3.8
        ctx.saveGState()
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineWidth(1.65)
        ctx.setLineCap(.round)
        ctx.move(to: CGPoint(x: cx - half, y: cy - half))
        ctx.addLine(to: CGPoint(x: cx + half, y: cy + half))
        ctx.move(to: CGPoint(x: cx + half, y: cy - half))
        ctx.addLine(to: CGPoint(x: cx - half, y: cy + half))
        ctx.strokePath()
        ctx.restoreGState()
    }

    /// Standing Resplendent tactile key/card (`@mixin key`): physical bottom wall + indigo shadow + white top sheen.
    private func drawStandingKeyRect(
        _ rect: CGRect,
        radius: CGFloat,
        faceColor: NSColor,
        wallColor: NSColor,
        wallHeight: CGFloat,
        borderColor: NSColor,
        alpha: CGFloat,
        shadowBlur: CGFloat,
        in ctx: CGContext
    ) {
        let facePath = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        let wallRect = rect.offsetBy(dx: 0, dy: wallHeight)
        let wallPath = CGPath(roundedRect: wallRect, cornerWidth: radius, cornerHeight: radius, transform: nil)

        ctx.saveGState()

        // 1. Soft indigo drop shadow + physical bottom wall
        ctx.setShadow(
            offset: CGSize(width: 0, height: -max(2.0, wallHeight + 1.5)),
            blur: shadowBlur,
            color: ResplendentPalette.shadowBase.withAlphaComponent(0.22 * alpha).cgColor
        )
        ctx.addPath(wallPath)
        ctx.setFillColor(wallColor.withAlphaComponent(alpha).cgColor)
        ctx.fillPath()

        // 2. Standing face with subtle top-to-bottom Resplendent tactile sheen
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        ctx.saveGState()
        ctx.addPath(facePath)
        ctx.clip()
        ctx.setFillColor(faceColor.withAlphaComponent(alpha).cgColor)
        ctx.fill(rect)

        let cs = CGColorSpaceCreateDeviceRGB()
        let sheenColors = [
            NSColor.white.withAlphaComponent(0.08 * alpha).cgColor,
            ResplendentPalette.shadowBase.withAlphaComponent(0.03 * alpha).cgColor,
        ] as CFArray
        if let grad = CGGradient(colorsSpace: cs, colors: sheenColors, locations: [0.0, 1.0]) {
            ctx.drawLinearGradient(
                grad,
                start: CGPoint(x: rect.midX, y: rect.minY),
                end: CGPoint(x: rect.midX, y: rect.maxY),
                options: []
            )
        }
        ctx.restoreGState()

        // 3. Top inner specular edge
        let insetRect = rect.insetBy(dx: 0.75, dy: 0.75)
        let insetR = max(1.0, radius - 0.75)
        let bevelPath = CGPath(roundedRect: insetRect, cornerWidth: insetR, cornerHeight: insetR, transform: nil)
        ctx.addPath(bevelPath)
        ctx.setStrokeColor(ResplendentPalette.bevelHighlight.withAlphaComponent(0.90 * alpha).cgColor)
        ctx.setLineWidth(0.95)
        ctx.strokePath()

        // 4. Crisp outer hairline
        ctx.addPath(facePath)
        ctx.setStrokeColor(borderColor.withAlphaComponent(borderColor.alphaComponent * alpha).cgColor)
        ctx.setLineWidth(0.95)
        ctx.strokePath()

        ctx.restoreGState()
    }

    /// Recessed Resplendent sunk well (`@mixin well-shadow`): lit white bottom lip + indigo top inset shadow.
    private func drawSunkWellRect(
        _ rect: CGRect,
        radius: CGFloat,
        fillColor: NSColor,
        alpha: CGFloat,
        in ctx: CGContext
    ) {
        let wellPath = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        let lipPath = CGPath(roundedRect: rect.offsetBy(dx: 0, dy: 1.0), cornerWidth: radius, cornerHeight: radius, transform: nil)

        ctx.saveGState()

        // Lit white bottom lip catching overhead light
        ctx.addPath(lipPath)
        ctx.setFillColor(NSColor.white.withAlphaComponent(0.82 * alpha).cgColor)
        ctx.fillPath()

        // Recessed well floor + soft top inset shadow gradient
        ctx.saveGState()
        ctx.addPath(wellPath)
        ctx.clip()
        ctx.setFillColor(fillColor.withAlphaComponent(alpha).cgColor)
        ctx.fill(rect)

        let cs = CGColorSpaceCreateDeviceRGB()
        let insetColors = [
            ResplendentPalette.shadowBase.withAlphaComponent(0.11 * alpha).cgColor,
            ResplendentPalette.shadowBase.withAlphaComponent(0.0).cgColor,
        ] as CFArray
        if let grad = CGGradient(colorsSpace: cs, colors: insetColors, locations: [0.0, 1.0]) {
            ctx.drawLinearGradient(
                grad,
                start: CGPoint(x: rect.midX, y: rect.minY),
                end: CGPoint(x: rect.midX, y: rect.minY + 4.0),
                options: []
            )
        }
        ctx.restoreGState()

        // Subtle recessed inner rim hairline
        ctx.addPath(wellPath)
        ctx.setStrokeColor(ResplendentPalette.shadowBase.withAlphaComponent(0.09 * alpha).cgColor)
        ctx.setLineWidth(0.85)
        ctx.strokePath()

        ctx.restoreGState()
    }

    /// Crisp Resplendent upright status tick (`@mixin status-tick` / `status-tick-working`):
    /// 3x12 vertical bar with zero glow/bezel; rises & falls smoothly while active.
    private func drawUprightStatusTick(
        at origin: CGPoint,
        width: CGFloat,
        height: CGFloat,
        color: NSColor,
        isWorking: Bool,
        phase: CGFloat,
        alpha: CGFloat,
        in ctx: CGContext
    ) {
        let rect = CGRect(x: origin.x, y: origin.y, width: width, height: height)
        let r = width * 0.5
        let fullPath = CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil)

        ctx.saveGState()
        if isWorking {
            // Muted track + animated rising/falling fill (matching 1.1s ease-in-out alternate)
            ctx.addPath(fullPath)
            ctx.setFillColor(color.withAlphaComponent(0.24 * alpha).cgColor)
            ctx.fillPath()

            let wave = 0.5 + 0.5 * sin(phase * 2.85)
            let fillFrac: CGFloat = 0.38 + 0.62 * wave
            let fillH = max(width, height * fillFrac)
            let fillRect = CGRect(x: rect.minX, y: rect.maxY - fillH, width: width, height: fillH)
            let fillPath = CGPath(roundedRect: fillRect, cornerWidth: r, cornerHeight: r, transform: nil)
            ctx.addPath(fillPath)
            ctx.setFillColor(color.withAlphaComponent(0.98 * alpha).cgColor)
            ctx.fillPath()
        } else {
            ctx.addPath(fullPath)
            ctx.setFillColor(color.withAlphaComponent(0.95 * alpha).cgColor)
            ctx.fillPath()
        }
        ctx.restoreGState()
    }

    /// Renders Resplendent Data's signature 5x5 3D Voxel "Eric Matrix" inside a recessed obsidian glass tube.
    private func drawResplendentMatrix(in screenRect: CGRect, liftColor: NSColor, alpha: CGFloat, in ctx: CGContext) {
        let screenR: CGFloat = 5.0
        let screenPath = CGPath(roundedRect: screenRect, cornerWidth: screenR, cornerHeight: screenR, transform: nil)

        ctx.saveGState()

        // Lit white bottom lip under the flush recessed tube (@mixin matrix-flush)
        let lipPath = CGPath(
            roundedRect: screenRect.offsetBy(dx: 0, dy: 1.0),
            cornerWidth: screenR,
            cornerHeight: screenR,
            transform: nil
        )
        ctx.addPath(lipPath)
        ctx.setFillColor(NSColor.white.withAlphaComponent(0.92 * alpha).cgColor)
        ctx.fillPath()

        // Clip to obsidian screen interior
        ctx.saveGState()
        ctx.addPath(screenPath)
        ctx.clip()

        // Deep #04060C obsidian tube background
        ctx.setFillColor(ResplendentPalette.matrixTube.withAlphaComponent(alpha).cgColor)
        ctx.fill(screenRect)

        // Extract RGB components once per paint for fast exact brick shading
        let tubeRGB = Self.rgbComponents(ResplendentPalette.matrixTube)
        let liftRGB = Self.rgbComponents(liftColor)
        let baseRGB = (
            r: tubeRGB.r * 0.90 + liftRGB.r * 0.10,
            g: tubeRGB.g * 0.90 + liftRGB.g * 0.10,
            b: tubeRGB.b * 0.90 + liftRGB.b * 0.10
        )

        // Normalized 28x28 Resplendent screen geometry scaled into screenRect
        let scale = screenRect.width / 28.0
        let pitch: CGFloat = 28.0 / 6.0
        let brick: CGFloat = pitch * 0.74
        let riseMax: CGFloat = pitch * 0.60
        let drop: CGFloat = pitch * 0.25
        let brickRadius = brick * 0.12
        let edgeHeight = brick * 0.10

        ctx.translateBy(x: screenRect.minX, y: screenRect.minY)
        ctx.scaleBy(x: scale, y: scale)

        // Draw back row first (row 0..4, col 0..4) so front bricks naturally occlude back brick walls
        for row in 0..<5 {
            let dy = CGFloat(row) - 2.0
            for col in 0..<5 {
                let dx = CGFloat(col) - 2.0
                let level = max(0.0, min(1.0, matrixLevels[row * 5 + col]))

                let x = 14.0 + dx * pitch - brick * 0.5
                let y = 14.0 + drop + dy * pitch - brick * 0.5
                let rise = level * riseMax
                let top = y - rise

                // 1. Shaded front wall (45% wall shade toward #000)
                if rise > 0.02 {
                    let wallCol = Self.brickFaceColor(base: baseRGB, lift: liftRGB, tint: level, shade: 0.45, alpha: alpha)
                    ctx.setShadow(offset: .zero, blur: 0, color: nil)
                    ctx.setFillColor(wallCol)
                    ctx.fill(CGRect(x: x, y: top + brick, width: brick, height: rise))
                }

                // 2. Rounded top face with subtle lift glow
                let topCol = Self.brickFaceColor(base: baseRGB, lift: liftRGB, tint: level, shade: 0.0, alpha: alpha)
                if level > 0.06 {
                    ctx.setShadow(
                        offset: .zero,
                        blur: 1.5 * level * scale,
                        color: liftColor.withAlphaComponent(0.90 * alpha).cgColor
                    )
                } else {
                    ctx.setShadow(offset: .zero, blur: 0, color: nil)
                }
                let topPath = CGPath(
                    roundedRect: CGRect(x: x, y: top, width: brick, height: brick),
                    cornerWidth: brickRadius,
                    cornerHeight: brickRadius,
                    transform: nil
                )
                ctx.addPath(topPath)
                ctx.setFillColor(topCol)
                ctx.fillPath()

                // 3. Lit top edge strip catching overhead light
                ctx.setShadow(offset: .zero, blur: 0, color: nil)
                let edgeAlpha = 0.50 * (0.12 + 0.88 * level) * alpha
                ctx.setFillColor(NSColor.white.withAlphaComponent(edgeAlpha).cgColor)
                ctx.fill(CGRect(x: x + brickRadius, y: top, width: brick - 2.0 * brickRadius, height: edgeHeight))
            }
        }

        // Undo normalized scale to paint glass reflection over the full screenRect
        ctx.restoreGState()

        // 160-degree diagonal glass sheen (--rs-tactile-matrix-glass)
        ctx.saveGState()
        ctx.addPath(screenPath)
        ctx.clip()
        let cs = CGColorSpaceCreateDeviceRGB()
        let glassColors = [
            NSColor.white.withAlphaComponent(0.14 * alpha).cgColor,
            NSColor.white.withAlphaComponent(0.0).cgColor,
        ] as CFArray
        if let grad = CGGradient(colorsSpace: cs, colors: glassColors, locations: [0.0, 0.46]) {
            ctx.drawLinearGradient(
                grad,
                start: CGPoint(x: screenRect.minX + screenRect.width * 0.15, y: screenRect.minY),
                end: CGPoint(x: screenRect.maxX - screenRect.width * 0.10, y: screenRect.maxY),
                options: []
            )
        }
        ctx.restoreGState()

        // Recessed dark inner rim so the screen sits sunk behind glass
        ctx.addPath(screenPath)
        ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.85 * alpha).cgColor)
        ctx.setLineWidth(1.1)
        ctx.strokePath()

        ctx.restoreGState()
    }

    private static func rgbComponents(_ color: NSColor) -> (r: CGFloat, g: CGFloat, b: CGFloat) {
        let s = color.usingColorSpace(.sRGB) ?? color
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        s.getRed(&r, green: &g, blue: &b, alpha: &a)
        return (r, g, b)
    }

    private static func brickFaceColor(
        base: (r: CGFloat, g: CGFloat, b: CGFloat),
        lift: (r: CGFloat, g: CGFloat, b: CGFloat),
        tint: CGFloat,
        shade: CGFloat,
        alpha: CGFloat
    ) -> CGColor {
        let r1 = base.r * (1.0 - tint) + lift.r * tint
        let g1 = base.g * (1.0 - tint) + lift.g * tint
        let b1 = base.b * (1.0 - tint) + lift.b * tint
        let dark = shade * tint
        let r = r1 * (1.0 - dark)
        let g = g1 * (1.0 - dark)
        let b = b1 * (1.0 - dark)
        return NSColor(calibratedRed: r, green: g, blue: b, alpha: alpha).cgColor
    }
}
