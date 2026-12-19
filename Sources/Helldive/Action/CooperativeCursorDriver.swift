import AppKit
import Carbon.HIToolbox
import CoreGraphics
import Foundation

/// Implements Skydive's Cooperative Takeover model:
/// - Smoothly glides the dedicated AI visual cursor before acting
/// - Prefers zero-hijack AXPress when available, falls back to tagged synthetic CGEventPost
/// - Runs a listen-only CGEventTap watchdog that detects physical human mouse moves/clicks
///   (immediately yielding control!) plus double-Escape emergency stop and Option+Space toggle.
public final class CooperativeCursorDriver: @unchecked Sendable {
    /// Magic marker tagged onto all synthetic Helldive CGEvents so our own watchdog ignores them.
    public static let helldiveEventMagic: Int64 = 0x48454C4C // "HELL"

    public var onHumanTakeover: (@Sendable () -> Void)?
    public var onEmergencyStop: (@Sendable () -> Void)?
    public var onToggleCommandBar: (@Sendable () -> Void)?
    public var onToggleVoiceMode: (@Sendable () -> Void)?
    public var onClearOverlays: (@Sendable () -> Void)?
    public var onTogglePause: (@Sendable () -> Void)?

    private let stateLock = NSLock()
    private var _isCommandSessionActive: Bool = false
    private var _isAIActing: Bool = false
    private var _abortRequested: Bool = false
    private var _accumulatedHumanMove: CGFloat = 0
    private var _lastPhysicalMousePos: CGPoint?
    private var _lastEscapePressTime: CFAbsoluteTime = 0
    private var _suppressWarpUntil: CFAbsoluteTime = 0

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var hotKeyRef: EventHotKeyRef?
    private var voiceHotKeyRef: EventHotKeyRef?
    private var clearHotKeyRef: EventHotKeyRef?
    private var pauseHotKeyRef: EventHotKeyRef?
    private var hotKeyHandlerRef: EventHandlerRef?

    public init() {}

    public var isAbortRequested: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _abortRequested
    }

    public func beginCommandSession() {
        stateLock.lock()
        _isCommandSessionActive = true
        _abortRequested = false
        stateLock.unlock()
    }

    public func endCommandSession() {
        stateLock.lock()
        _isCommandSessionActive = false
        _isAIActing = false
        _accumulatedHumanMove = 0
        _lastPhysicalMousePos = nil
        stateLock.unlock()
    }

    public func beginActionWindow() {
        stateLock.lock()
        _isAIActing = true
        _accumulatedHumanMove = 0
        _lastPhysicalMousePos = nil
        stateLock.unlock()
    }

    public func endActionWindow() {
        stateLock.lock()
        _isAIActing = false
        _accumulatedHumanMove = 0
        _lastPhysicalMousePos = nil
        stateLock.unlock()
    }

    public func requestAbort() {
        stateLock.lock()
        _abortRequested = true
        _isCommandSessionActive = false
        _isAIActing = false
        stateLock.unlock()
    }

    public func clearAbort() {
        stateLock.lock()
        _abortRequested = false
        stateLock.unlock()
    }

    // MARK: - Listen-Only Global Event Tap (Zero Input Lag)

    @discardableResult
    public func startWatchdog() -> Bool {
        if eventTap != nil { return true }

        let mask: CGEventMask =
            (1 << CGEventType.mouseMoved.rawValue) |
            (1 << CGEventType.leftMouseDown.rawValue) |
            (1 << CGEventType.rightMouseDown.rawValue) |
            (1 << CGEventType.scrollWheel.rawValue) |
            (1 << CGEventType.keyDown.rawValue)

        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: { _, type, event, userInfo in
                guard let userInfo else { return Unmanaged.passUnretained(event) }
                let driver = Unmanaged<CooperativeCursorDriver>.fromOpaque(userInfo).takeUnretainedValue()
                driver.handleTapEvent(type: type, event: event)
                return Unmanaged.passUnretained(event)
            },
            userInfo: refcon
        ) else {
            return false
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        eventTap = tap
        runLoopSource = source
        return true
    }

    /// Register Carbon global hotkeys:
    /// - Option+Space (`id=1`): toggle text Command Bar
    /// - Option+Shift+V (`id=2`): toggle Voice / Mute Mic (commits in-progress speech on mute while task keeps running)
    /// - Option+Shift+X (`id=3`): clear Overlays & Drawings
    /// - Option+Shift+P (`id=4`): instant Pause / Resume Actions (<1ms synchronous abort when running)
    public func registerGlobalHotkey() {
        if hotKeyRef != nil { return }
        var eventSpec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userData in
                guard let userData, let event else { return noErr }
                let driver = Unmanaged<CooperativeCursorDriver>.fromOpaque(userData).takeUnretainedValue()
                var hkID = EventHotKeyID()
                let status = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hkID
                )
                if status == noErr && hkID.id == 2 {
                    driver.onToggleVoiceMode?()
                } else if status == noErr && hkID.id == 3 {
                    driver.onClearOverlays?()
                } else if status == noErr && hkID.id == 4 {
                    // Synchronously halt any in-flight cursor glide or click before MainActor even ticks (<1ms!)
                    driver.stateLock.lock()
                    if driver._isCommandSessionActive || driver._isAIActing {
                        driver._abortRequested = true
                        driver._isCommandSessionActive = false
                        driver._isAIActing = false
                    }
                    driver.stateLock.unlock()
                    driver.onTogglePause?()
                } else {
                    driver.onToggleCommandBar?()
                }
                return noErr
            },
            1,
            &eventSpec,
            refcon,
            &hotKeyHandlerRef
        )
        let cmdHotKeyID = EventHotKeyID(signature: OSType(0x48445645), id: 1) // 'HDVE' #1
        RegisterEventHotKey(
            UInt32(kVK_Space),
            UInt32(optionKey),
            cmdHotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
        let voiceHotKeyID = EventHotKeyID(signature: OSType(0x48445645), id: 2) // 'HDVE' #2
        RegisterEventHotKey(
            UInt32(kVK_ANSI_V),
            UInt32(optionKey | shiftKey),
            voiceHotKeyID,
            GetApplicationEventTarget(),
            0,
            &voiceHotKeyRef
        )
        let clearHotKeyID = EventHotKeyID(signature: OSType(0x48445645), id: 3) // 'HDVE' #3
        RegisterEventHotKey(
            UInt32(kVK_ANSI_X),
            UInt32(optionKey | shiftKey),
            clearHotKeyID,
            GetApplicationEventTarget(),
            0,
            &clearHotKeyRef
        )
        let pauseHotKeyID = EventHotKeyID(signature: OSType(0x48445645), id: 4) // 'HDVE' #4
        RegisterEventHotKey(
            UInt32(kVK_ANSI_P),
            UInt32(optionKey | shiftKey),
            pauseHotKeyID,
            GetApplicationEventTarget(),
            0,
            &pauseHotKeyRef
        )
    }

    public func stopWatchdog() {
        if let hk = hotKeyRef {
            UnregisterEventHotKey(hk)
            hotKeyRef = nil
        }
        if let vhk = voiceHotKeyRef {
            UnregisterEventHotKey(vhk)
            voiceHotKeyRef = nil
        }
        if let chk = clearHotKeyRef {
            UnregisterEventHotKey(chk)
            clearHotKeyRef = nil
        }
        if let phk = pauseHotKeyRef {
            UnregisterEventHotKey(phk)
            pauseHotKeyRef = nil
        }
        if let handler = hotKeyHandlerRef {
            RemoveEventHandler(handler)
            hotKeyHandlerRef = nil
        }
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        eventTap = nil
        runLoopSource = nil
    }

    private func handleTapEvent(type: CGEventType, event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return
        }

        // Ignore our own synthetic Helldive events!
        if event.getIntegerValueField(.eventSourceUserData) == Self.helldiveEventMagic {
            return
        }

        if type == .keyDown {
            let keyCode = event.getIntegerValueField(.keyboardEventKeycode)

            // Double-Escape within 650ms -> Emergency Stop
            if keyCode == Int64(kVK_Escape) {
                let now = CFAbsoluteTimeGetCurrent()
                var fireStop = false
                stateLock.lock()
                if now - _lastEscapePressTime <= 0.65 {
                    _abortRequested = true
                    _isAIActing = false
                    _lastEscapePressTime = 0
                    fireStop = true
                } else {
                    _lastEscapePressTime = now
                }
                stateLock.unlock()
                if fireStop {
                    onEmergencyStop?()
                }
                return
            }
            return
        }

        // Check for physical human override:
        // - During active cursor glide/click (_isAIActing): any mouse click, scroll, OR mouse move > 14px yields immediately.
        // - During multi-step thinking (_isCommandSessionActive): any explicit physical mouse click yields immediately
        //   so clicking into another window takes back control instead of Helldive stealing focus back!
        stateLock.lock()
        let acting = _isAIActing
        let sessionActive = _isCommandSessionActive
        var triggeredTakeover = false
        if acting || sessionActive {
            switch type {
            case .leftMouseDown, .rightMouseDown:
                // Never treat clicking Helldive's own annotation X close button as a human takeover abort
                if type == .leftMouseDown && OverlayPanelController.isPointerOverCloseButton {
                    break
                }
                _abortRequested = true
                _isCommandSessionActive = false
                _isAIActing = false
                triggeredTakeover = true
            case .scrollWheel:
                if acting {
                    _abortRequested = true
                    _isCommandSessionActive = false
                    _isAIActing = false
                    triggeredTakeover = true
                }
            case .mouseMoved:
                if acting {
                    if CFAbsoluteTimeGetCurrent() < _suppressWarpUntil {
                        break
                    }
                    let loc = event.location
                    if let prev = _lastPhysicalMousePos {
                        let dist = hypot(loc.x - prev.x, loc.y - prev.y)
                        _accumulatedHumanMove += dist
                        if _accumulatedHumanMove > 14.0 {
                            _abortRequested = true
                            _isCommandSessionActive = false
                            _isAIActing = false
                            triggeredTakeover = true
                        }
                    }
                    _lastPhysicalMousePos = loc
                }
            default:
                break
            }
        }
        stateLock.unlock()

        if triggeredTakeover {
            onHumanTakeover?()
        }
    }

    // MARK: - Cooperative Action Execution

    /// Glide the visual AI cursor to the target, wait briefly for human eyes/override, then perform the OS action.
    @MainActor
    public func execute(
        decision: AgentDecision,
        display: DisplayGeometry,
        axInspector: AccessibilityInspector,
        appRegistry: AppFrecencyRegistry,
        overlay: OverlayPanelController,
        screenWatcher: ScreenWatcher? = nil,
        sourceBundleID: String?,
        dryRun: Bool
    ) async -> String {
        beginActionWindow()
        defer { endActionWindow() }

        // First honor any contextual overlay pruning requested alongside this action!
        if let dismiss = decision.dismissOverlays, !dismiss.isEmpty {
            overlay.dismissAnnotations(tags: dismiss)
        }

        // Pure-vision grounding: resolve exact visual (x, y) / box coordinates directly so broken AX frames never hijack clicks!
        var targetPoint: CGPoint?
        var targetRect: CGRect?

        let anchorModel: (x: Double, y: Double)? = {
            if let mx = decision.x, let my = decision.y, (mx > 0 || my > 0) {
                return (mx, my)
            }
            return nil
        }()
        if let box = decision.box, let r = display.quartzRect(fromModelBox: box, anchor: anchorModel) {
            targetRect = r
        }
        if let am = anchorModel {
            targetPoint = display.quartzPoint(fromModelX: am.x, y: am.y)
        }
        if targetPoint == nil, let r = targetRect {
            targetPoint = CGPoint(x: r.midX, y: r.midY)
        }
        // Fallback to AX element frame ONLY if no visual x/y or box was provided (e.g. Clef fast-click path)
        if targetPoint == nil, let tid = decision.targetId, !tid.isEmpty,
           let frame = axInspector.elementFrame(for: tid), frame.width >= 2, frame.height >= 2 {
            targetRect = frame
            targetPoint = CGPoint(x: frame.midX, y: frame.midY)
        }

        let imgTag = display.imagePixelSize.map { "\(Int($0.width))x\(Int($0.height))" } ?? "norm1000"
        DiagnosticsLog.log("EXEC action=\(decision.action.rawValue) targetId=\(decision.targetId ?? "nil") img=\(imgTag) raw=(\(decision.x ?? -1),\(decision.y ?? -1)) box=\(String(describing: decision.box)) -> quartzPt=\(String(describing: targetPoint)) displayBounds=\(display.quartzBounds)")

        if let rect = targetRect, decision.action != .draw {
            overlay.showHighlight(quartzRect: rect, duration: 3.0)
        }

        let badgePrefix = dryRun ? "DRY-RUN · " : ""

        switch decision.action {
        case .hover, .point:
            guard let pt = targetPoint else { return "No coordinates to point at" }
            let mp = display.modelPoint(fromQuartz: pt)
            overlay.moveCursor(toQuartz: pt, badge: "\(badgePrefix)Pointing")
            return "Pointed to (\(mp.x), \(mp.y)) px"

        case .click, .doubleClick, .rightClick, .middleClick:
            guard let pt = targetPoint else {
                // If the model emitted `click` with `then_keys` but omitted x/y, execute `then_keys` gracefully instead of no-oping!
                if let chain = decision.thenKeys, !chain.isEmpty {
                    await executeKeyChain(chain)
                    return "keys[\(chain.joined(separator: ","))]"
                }
                return "No coordinates to click"
            }
            let mp = display.modelPoint(fromQuartz: pt)
            let modFlags = parseModifiers(decision.modifiers)
            overlay.moveCursor(toQuartz: pt, badge: "\(badgePrefix)\(decision.action.rawValue.replacingOccurrences(of: "_", with: " ").capitalized)")

            // Give the 120 Hz spring ~260ms to glide visibly so the human sees intent and can nudge mouse to cancel!
            try? await Task.sleep(nanoseconds: 260_000_000)
            if isAbortRequested { return "Aborted by human takeover" }

            overlay.triggerClickRipple(atQuartz: pt, isDryRun: dryRun)
            if dryRun {
                return "Dry-run \(decision.action.rawValue) at (\(mp.x), \(mp.y)) px"
            }

            // Always perform a genuine visual mouse click at the exact point where the AI cursor glided
            // (never silently hijacked by broken AXPress handlers on 3D/Chrome/Electron apps!).
            if isAbortRequested { return "Aborted by human takeover" }
            postMouseClick(at: pt, kind: decision.action, modifiers: modFlags)
            if let chain = decision.thenKeys, !chain.isEmpty {
                try? await Task.sleep(nanoseconds: 90_000_000)
                if isAbortRequested { return "Aborted by human takeover" }
                await executeKeyChain(chain)
                return "\(decision.action.rawValue) at (\(mp.x), \(mp.y)) px + keys[\(chain.joined(separator: ","))]"
            }
            return "\(decision.action.rawValue) at (\(mp.x), \(mp.y)) px"

        case .drag:
            guard let startPt = targetPoint,
                  let ex = decision.endX, let ey = decision.endY else {
                return "Missing start/end coordinates for drag"
            }
            let endPt = display.quartzPoint(fromModelX: ex, y: ey)
            let mpStart = display.modelPoint(fromQuartz: startPt)
            let mpEnd = display.modelPoint(fromQuartz: endPt)
            let btn = (decision.button ?? "left").lowercased()
            let modFlags = parseModifiers(decision.modifiers)
            overlay.moveCursor(toQuartz: startPt, badge: "\(badgePrefix)Drag (\(btn))")
            try? await Task.sleep(nanoseconds: 140_000_000)
            if isAbortRequested { return "Aborted by human takeover" }

            overlay.triggerClickRipple(atQuartz: startPt, isDryRun: dryRun)
            overlay.moveCursor(toQuartz: endPt, badge: "\(badgePrefix)Dragging...")

            if dryRun {
                try? await Task.sleep(nanoseconds: 220_000_000)
                return "Dry-run \(btn)-drag (\(mpStart.x),\(mpStart.y)) -> (\(mpEnd.x),\(mpEnd.y)) px"
            }

            let completed = await postSmoothDrag(from: startPt, to: endPt, buttonName: btn, modifiers: modFlags)
            if !completed { return "Aborted by human takeover" }
            overlay.triggerClickRipple(atQuartz: endPt, isDryRun: false)
            return "Dragged \(btn) (\(mpStart.x),\(mpStart.y)) -> (\(mpEnd.x),\(mpEnd.y)) px"

        case .type:
            let text = decision.text ?? ""
            let visualPt = targetPoint ?? CGPoint(x: display.quartzBounds.midX, y: display.quartzBounds.minY + 120)
            overlay.moveCursor(toQuartz: visualPt, badge: "\(badgePrefix)Type: \(text.prefix(20))")
            if let pt = targetPoint {
                try? await Task.sleep(nanoseconds: 220_000_000)
                if isAbortRequested { return "Aborted by human takeover" }
                overlay.triggerClickRipple(atQuartz: pt, isDryRun: dryRun)
                if !dryRun {
                    postMouseClick(at: pt, kind: .click)
                    try? await Task.sleep(nanoseconds: 50_000_000)
                }
            } else {
                try? await Task.sleep(nanoseconds: 140_000_000)
                overlay.triggerClickRipple(atQuartz: visualPt, isDryRun: dryRun)
            }
            if isAbortRequested { return "Aborted by human takeover" }
            if !dryRun, !text.isEmpty {
                let isSecureField = axInspector.isFocusedElementSecureTextField()
                if text.count > 40 && !isSecureField {
                    await pasteUnicodeString(text)
                } else {
                    postUnicodeString(text)
                }
            }
            if let chain = decision.thenKeys, !chain.isEmpty {
                try? await Task.sleep(nanoseconds: 75_000_000)
                if isAbortRequested { return "Aborted by human takeover" }
                if !dryRun {
                    await executeKeyChain(chain)
                }
                return dryRun
                    ? "Dry-run type \"\(text)\" + keys[\(chain.joined(separator: ","))]"
                    : "Typed \"\(text.prefix(32))\" + keys[\(chain.joined(separator: ","))]"
            }
            return dryRun ? "Dry-run type: \"\(text)\"" : "Typed \"\(text.prefix(40))\""

        case .key:
            var chain: [String] = []
            if let list = decision.keys, !list.isEmpty {
                chain.append(contentsOf: list)
            } else if let k = decision.key, !k.isEmpty {
                chain.append(k)
            }
            if let extra = decision.thenKeys, !extra.isEmpty {
                chain.append(contentsOf: extra)
            }
            let badgeKeys = chain.map { Self.prettyKeyLabel($0) }.joined(separator: " → ")
            let visualPt = targetPoint ?? CGPoint(x: display.quartzBounds.midX, y: display.quartzBounds.minY + 110)
            overlay.moveCursor(toQuartz: visualPt, badge: "\(badgePrefix)Keys: \(badgeKeys.prefix(28))")
            try? await Task.sleep(nanoseconds: 160_000_000)
            if isAbortRequested { return "Aborted by human takeover" }
            overlay.triggerClickRipple(atQuartz: visualPt, isDryRun: dryRun)
            if dryRun {
                return "Dry-run keys: [\(chain.joined(separator: " → "))]"
            }
            if !chain.isEmpty {
                let report = await executeKeyChain(chain)
                return report
            }
            return "Keys: []"

        case .scroll:
            let dir = (decision.scrollDirection ?? "").lowercased()
            let scrollPt = targetPoint ?? CGPoint(x: display.quartzBounds.midX, y: display.quartzBounds.midY)
            overlay.moveCursor(toQuartz: scrollPt, badge: "\(badgePrefix)Scrolling")
            try? await Task.sleep(nanoseconds: 100_000_000)
            if isAbortRequested { return "Aborted by human takeover" }

            var dy = Int32(decision.scrollDeltaY ?? 0)
            var dx = Int32(decision.scrollDeltaX ?? 0)
            if dy == 0 && dx == 0 {
                switch dir {
                case "down": dy = -8
                case "up": dy = 8
                case "page_down": dy = -22
                case "page_up": dy = 22
                case "top": dy = 60
                case "bottom": dy = -60
                case "left": dx = 8
                case "right": dx = -8
                default: dy = -8
                }
            }
            if !dryRun {
                postScroll(at: scrollPt, deltaY: dy, deltaX: dx)
            }
            return dryRun ? "Dry-run scroll (\(dir.isEmpty ? "\(dy)" : dir))" : "Scrolled \(dir.isEmpty ? "dy=\(dy)" : dir)"

        case .windowAction:
            let preset = decision.windowPreset ?? decision.text ?? "maximize"
            let app = axInspector.currentTargetApplication()
            let report = WindowController.adjustFrontmostWindow(
                preset: preset,
                targetApp: app,
                display: display,
                customBox: targetRect,
                dryRun: dryRun
            )
            overlay.hideCursor()
            return report

        case .focusApp:
            let name = decision.app ?? decision.text ?? ""
            if dryRun {
                return "Dry-run switch to app: \(name)"
            }
            if let focused = await appRegistry.launchOrActivate(appName: name) {
                if let app = focused.app {
                    axInspector.noteFrontmostApplication(app)
                }
                let focusWin = axInspector.captureSnapshot(display: display, timeBudgetMs: 8.0, maxElements: 1).windowFrame
                let focusPt = focusWin.map { CGPoint(x: $0.midX, y: $0.minY + 90) }
                    ?? CGPoint(x: display.quartzBounds.midX, y: display.quartzBounds.minY + 120)
                overlay.moveCursor(toQuartz: focusPt, badge: "Focused \(focused.name)")
                if let chain = decision.thenKeys, !chain.isEmpty {
                    try? await Task.sleep(nanoseconds: 220_000_000)
                    if isAbortRequested { return "Aborted by human takeover" }
                    await executeKeyChain(chain)
                    return "Switched to \(focused.name) + keys[\(chain.joined(separator: ","))]"
                }
                return "Switched to \(focused.name)"
            }
            if let activated = axInspector.activateApp(named: name) {
                overlay.moveCursor(toQuartz: CGPoint(x: display.quartzBounds.midX, y: display.quartzBounds.minY + 120), badge: "Focused \(activated)")
                return "Switched to \(activated)"
            }
            // Fallback to clicking coordinates if Qwen4 also provided a Dock/window point
            if let pt = targetPoint {
                overlay.moveCursor(toQuartz: pt, badge: "Opening \(name)")
                try? await Task.sleep(nanoseconds: 140_000_000)
                if isAbortRequested { return "Aborted by human takeover" }
                overlay.triggerClickRipple(atQuartz: pt, isDryRun: false)
                postMouseClick(at: pt, kind: .click)
                return "Clicked \(name) at (\(Int(pt.x)), \(Int(pt.y)))"
            }
            return "Could not find app \"\(name)\""

        case .quitApp:
            let requested: [String] = {
                if let list = decision.apps, !list.isEmpty { return list }
                if let single = decision.app?.trimmingCharacters(in: .whitespacesAndNewlines), !single.isEmpty { return [single] }
                if let txt = decision.text?.trimmingCharacters(in: .whitespacesAndNewlines), !txt.isEmpty { return [txt] }
                return []
            }()
            guard !requested.isEmpty else {
                return "No app name specified to quit"
            }
            if dryRun {
                return "Dry-run quit apps: \(requested.joined(separator: ", "))"
            }
            let result = await appRegistry.quitApplications(named: requested)
            let badgeText = result.quit.isEmpty
                ? "Not running: \(requested.joined(separator: ", "))"
                : "Quit \(result.quit.joined(separator: ", "))"
            overlay.moveCursor(
                toQuartz: CGPoint(x: display.quartzBounds.midX, y: display.quartzBounds.minY + 110),
                badge: String(badgeText.prefix(36))
            )
            var parts: [String] = []
            if !result.quit.isEmpty {
                parts.append("Quit \(result.quit.joined(separator: ", "))")
            }
            if !result.notRunning.isEmpty {
                parts.append("not running: \(result.notRunning.joined(separator: ", "))")
            }
            return parts.joined(separator: "; ")

        case .draw:
            let specs = decision.resolvedDrawSpecs()
            let built = buildOverlayDrawings(
                from: specs,
                display: display,
                screenWatcher: screenWatcher,
                sourceBundleID: sourceBundleID
            )
            let replaceExisting = decision.clearExisting ?? false
            if built.isEmpty {
                if replaceExisting {
                    overlay.clearDrawings()
                    return "Cleared drawings (no valid new shapes)"
                }
                return "No valid drawing coordinates provided"
            }
            overlay.addDrawings(built, replaceExisting: replaceExisting)
            let summary = built.map { d in
                let lbl = (d.label?.isEmpty == false) ? " \"\(d.label!.prefix(20))\"" : ""
                return "\(d.kind.rawValue)\(lbl)"
            }.joined(separator: ", ")
            DiagnosticsLog.log("DRAW count=\(built.count) replace=\(replaceExisting) shapes=[\(summary)]")
            return "Drew \(built.count) shape(s): \(summary)"

        case .clearDrawings:
            let tags = decision.dismissOverlays ?? (decision.tag.map { [$0] } ?? ["all"])
            overlay.dismissDrawings(tags: tags, fadeOut: true)
            overlay.hideCursor()
            DiagnosticsLog.log("DRAW_CLEAR tags=\(tags)")
            return "Cleared drawings (\(tags.joined(separator: ", ")))"

        case .dismissOverlays:
            let tags = decision.dismissOverlays ?? ["all"]
            overlay.dismissAnnotations(tags: tags)
            overlay.hideCursor()
            return "Cleared overlays"

        case .annotate:
            let pt = targetPoint ?? CGPoint(x: display.quartzBounds.midX, y: display.quartzBounds.midY)
            overlay.moveCursor(toQuartz: pt, badge: "Note")
            let body = decision.text ?? decision.speak ?? ""
            let dur = OverlayAnnotation.resolvedDuration(for: body, explicitDurationSeconds: decision.durationSeconds)
            let note = OverlayAnnotation(
                tag: "n1",
                anchorQuartzPoint: pt,
                highlightQuartzRect: targetRect,
                title: "Helldive",
                body: body,
                sourceBundleID: sourceBundleID,
                duration: dur
            )
            overlay.setAnnotations([note])
            let mp = display.modelPoint(fromQuartz: pt)
            return "Placed callout at (\(mp.x), \(mp.y)) px"

        case .done:
            overlay.hideCursor()
            return decision.speak?.isEmpty == false ? decision.speak! : "Goal complete"

        case .explain, .wait, .waitForChange, .inspectRegion, .clearRegion, .fullScreen, .writeNotes:
            if let pt = targetPoint {
                overlay.moveCursor(toQuartz: pt, badge: "Inspecting...")
            }
            return decision.speak ?? "Waiting"
        }
    }

    // MARK: - Programmatic Screen Drawing Builder

    @MainActor
    private func buildOverlayDrawings(
        from specs: [DrawShapeSpec],
        display: DisplayGeometry,
        screenWatcher: ScreenWatcher?,
        sourceBundleID: String?
    ) -> [OverlayDrawing] {
        var result: [OverlayDrawing] = []
        let now = CFAbsoluteTimeGetCurrent()

        for (idx, spec) in specs.enumerated() {
            let kind = spec.inferredKind()
            let tag = (spec.tag?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
                ? spec.tag!.trimmingCharacters(in: .whitespacesAndNewlines)
                : "d\(idx + 1)"
            let colorName = spec.color ?? "violet"
            let strokeW = CGFloat(spec.strokeWidth ?? (kind == .path ? 3.0 : 2.6))
            let cornerR = CGFloat(spec.cornerRadius ?? 7.0)
            let filled = spec.filled ?? false
            let dashed = spec.dashed ?? false
            let closed = spec.closed ?? false
            let brackets = spec.brackets ?? false
            let label = spec.label?.trimmingCharacters(in: .whitespacesAndNewlines)
            let duration: TimeInterval? = {
                if let d = spec.durationSeconds {
                    return d > 0 ? d : nil
                }
                return 12.0
            }()
            let targetText = spec.target?.trimmingCharacters(in: .whitespacesAndNewlines)

            switch kind {
            case .circle:
                var center: CGPoint?
                var radiusPt: CGFloat = 0

                if let box = spec.box, let r = display.quartzRect(fromModelBox: box) {
                    center = CGPoint(x: r.midX, y: r.midY)
                    radiusPt = max(r.width, r.height) * 0.54 + 4.0
                } else if let mx = spec.x, let my = spec.y {
                    var c = display.quartzPoint(fromModelX: mx, y: my)
                    var ocrRect: CGRect?
                    if let t = targetText, !t.isEmpty, let hit = screenWatcher?.locateTextTargetInCrop(aroundQuartz: c, target: t) {
                        c = hit.point
                        ocrRect = hit.quartzRect
                    }
                    center = c
                    if let rad = spec.radius, rad > 0 {
                        radiusPt = max(display.quartzRadius(fromModelRadius: rad), 8.0)
                    } else if let or = ocrRect {
                        radiusPt = min(max(max(or.width, or.height) * 0.58 + 8.0, 20.0), 160.0)
                    } else {
                        radiusPt = 34.0
                    }
                }
                guard let c = center else { continue }
                result.append(OverlayDrawing(
                    tag: tag,
                    kind: .circle,
                    centerQuartz: c,
                    radiusX: radiusPt,
                    radiusY: radiusPt,
                    colorName: colorName,
                    strokeWidth: strokeW,
                    cornerRadius: cornerR,
                    filled: filled,
                    dashed: dashed,
                    closed: true,
                    brackets: false,
                    label: label,
                    sourceBundleID: sourceBundleID,
                    createdAt: now,
                    duration: duration
                ))

            case .ellipse:
                var qRect: CGRect?
                var center: CGPoint?
                var rxPt: CGFloat = 0
                var ryPt: CGFloat = 0

                if let box = spec.box, let r = display.quartzRect(fromModelBox: box) {
                    qRect = r
                } else if let mx = spec.x, let my = spec.y {
                    var c = display.quartzPoint(fromModelX: mx, y: my)
                    var ocrRect: CGRect?
                    if let t = targetText, !t.isEmpty, let hit = screenWatcher?.locateTextTargetInCrop(aroundQuartz: c, target: t) {
                        c = hit.point
                        ocrRect = hit.quartzRect
                    }
                    center = c
                    if let rx = spec.rx, let ry = spec.ry, rx > 0, ry > 0 {
                        let sz = display.quartzSize(fromModelWidth: rx, height: ry)
                        rxPt = max(sz.width, 8.0)
                        ryPt = max(sz.height, 8.0)
                    } else if let w = spec.width, let h = spec.height, w > 0, h > 0 {
                        let sz = display.quartzSize(fromModelWidth: w, height: h)
                        rxPt = max(sz.width * 0.5, 8.0)
                        ryPt = max(sz.height * 0.5, 8.0)
                    } else if let or = ocrRect {
                        rxPt = max(or.width * 0.5 + 12.0, 22.0)
                        ryPt = max(or.height * 0.5 + 8.0, 14.0)
                    } else if let rad = spec.radius, rad > 0 {
                        let r = max(display.quartzRadius(fromModelRadius: rad), 8.0)
                        rxPt = r * 1.35
                        ryPt = r * 0.85
                    } else {
                        rxPt = 48.0
                        ryPt = 28.0
                    }
                }
                guard qRect != nil || center != nil else { continue }
                result.append(OverlayDrawing(
                    tag: tag,
                    kind: .ellipse,
                    quartzRect: qRect,
                    centerQuartz: center,
                    radiusX: rxPt,
                    radiusY: ryPt,
                    colorName: colorName,
                    strokeWidth: strokeW,
                    cornerRadius: cornerR,
                    filled: filled,
                    dashed: dashed,
                    closed: true,
                    brackets: false,
                    label: label,
                    sourceBundleID: sourceBundleID,
                    createdAt: now,
                    duration: duration
                ))

            case .rect, .highlight:
                var qRect: CGRect?
                if let box = spec.box, let r = display.quartzRect(fromModelBox: box) {
                    qRect = r
                    if kind == .highlight, let t = targetText, !t.isEmpty,
                       let hit = screenWatcher?.locateTextTargetInCrop(aroundQuartz: CGPoint(x: r.midX, y: r.midY), target: t) {
                        qRect = hit.quartzRect.insetBy(dx: -3.0, dy: -2.0)
                    }
                } else if let mx = spec.x, let my = spec.y, let w = spec.width, let h = spec.height, w > 0, h > 0 {
                    let origin = display.quartzPoint(fromModelX: mx, y: my)
                    let sz = display.quartzSize(fromModelWidth: w, height: h)
                    qRect = CGRect(origin: origin, size: sz)
                } else if let mx = spec.x, let my = spec.y {
                    let c = display.quartzPoint(fromModelX: mx, y: my)
                    if let t = targetText, !t.isEmpty,
                       let hit = screenWatcher?.locateTextTargetInCrop(aroundQuartz: c, target: t) {
                        qRect = hit.quartzRect.insetBy(dx: -5.0, dy: -3.0)
                    } else {
                        let halfW: CGFloat = kind == .highlight ? 72.0 : 54.0
                        let halfH: CGFloat = kind == .highlight ? 14.0 : 26.0
                        qRect = CGRect(x: c.x - halfW, y: c.y - halfH, width: halfW * 2, height: halfH * 2)
                    }
                }
                guard let rect = qRect, rect.width >= 3.0, rect.height >= 3.0 else { continue }
                result.append(OverlayDrawing(
                    tag: tag,
                    kind: kind,
                    quartzRect: rect,
                    colorName: colorName,
                    strokeWidth: strokeW,
                    cornerRadius: cornerR,
                    filled: filled,
                    dashed: dashed,
                    closed: true,
                    brackets: brackets,
                    label: label,
                    sourceBundleID: sourceBundleID,
                    createdAt: now,
                    duration: duration
                ))

            case .arrow, .line:
                var qPts: [CGPoint] = []
                var startPt: CGPoint?
                var endPt: CGPoint?

                if let pts = spec.points, pts.count >= 2 {
                    qPts = display.quartzPoints(fromModelPoints: pts)
                    if kind == .arrow, let t = targetText, !t.isEmpty, let last = qPts.last,
                       let hit = screenWatcher?.locateTextTargetInCrop(aroundQuartz: last, target: t) {
                        qPts[qPts.count - 1] = hit.point
                    }
                } else if let mx = spec.x, let my = spec.y, let ex = spec.endX, let ey = spec.endY {
                    startPt = display.quartzPoint(fromModelX: mx, y: my)
                    var ep = display.quartzPoint(fromModelX: ex, y: ey)
                    if kind == .arrow, let t = targetText, !t.isEmpty,
                       let hit = screenWatcher?.locateTextTargetInCrop(aroundQuartz: ep, target: t) {
                        ep = hit.point
                    }
                    endPt = ep
                } else if kind == .arrow, let mx = spec.x, let my = spec.y {
                    var tip = display.quartzPoint(fromModelX: mx, y: my)
                    if let t = targetText, !t.isEmpty,
                       let hit = screenWatcher?.locateTextTargetInCrop(aroundQuartz: tip, target: t) {
                        tip = hit.point
                    }
                    let b = display.quartzBounds
                    let dx: CGFloat = (tip.x - b.minX > 110) ? -68.0 : 68.0
                    let dy: CGFloat = (tip.y - b.minY > 120) ? -54.0 : 54.0
                    startPt = CGPoint(x: tip.x + dx, y: tip.y + dy)
                    endPt = tip
                }

                guard qPts.count >= 2 || (startPt != nil && endPt != nil) else { continue }
                result.append(OverlayDrawing(
                    tag: tag,
                    kind: kind,
                    startQuartz: startPt,
                    endQuartz: endPt,
                    pointsQuartz: qPts,
                    colorName: colorName,
                    strokeWidth: strokeW,
                    cornerRadius: cornerR,
                    filled: filled,
                    dashed: dashed,
                    closed: false,
                    brackets: false,
                    label: label,
                    sourceBundleID: sourceBundleID,
                    createdAt: now,
                    duration: duration
                ))

            case .path:
                guard let pts = spec.points, pts.count >= 2 else { continue }
                let qPts = display.quartzPoints(fromModelPoints: pts)
                guard qPts.count >= 2 else { continue }
                result.append(OverlayDrawing(
                    tag: tag,
                    kind: .path,
                    pointsQuartz: qPts,
                    colorName: colorName,
                    strokeWidth: strokeW,
                    cornerRadius: cornerR,
                    filled: filled,
                    dashed: dashed,
                    closed: closed,
                    brackets: false,
                    label: label,
                    sourceBundleID: sourceBundleID,
                    createdAt: now,
                    duration: duration
                ))
            }
        }
        return result
    }

    // MARK: - Tagged Synthetic CGEvent Helpers

    private func tag(_ event: CGEvent?) -> CGEvent? {
        event?.setIntegerValueField(.eventSourceUserData, value: Self.helldiveEventMagic)
        return event
    }

    private func parseModifiers(_ mods: [String]?) -> CGEventFlags {
        var flags: CGEventFlags = []
        for m in mods ?? [] {
            switch m.lowercased() {
            case "cmd", "command": flags.insert(.maskCommand)
            case "shift": flags.insert(.maskShift)
            case "opt", "option", "alt": flags.insert(.maskAlternate)
            case "ctrl", "control": flags.insert(.maskControl)
            default: break
            }
        }
        return flags
    }

    private func restoreUserMouseCursor(to origin: CGPoint?) {
        guard let origin, !isAbortRequested else { return }
        usleep(22_000)
        guard !isAbortRequested else { return }
        stateLock.lock()
        _suppressWarpUntil = CFAbsoluteTimeGetCurrent() + 0.09
        _lastPhysicalMousePos = origin
        _accumulatedHumanMove = 0
        stateLock.unlock()
        CGWarpMouseCursorPosition(origin)
    }

    private func postMouseClick(at point: CGPoint, kind: AgentActionKind, modifiers: CGEventFlags = []) {
        guard let src = CGEventSource(stateID: .hidSystemState) else { return }
        let savedUserMouse = CGEvent(source: nil)?.location
        TactileSoundEngine.shared.play(.desktopClick)

        if let move = tag(CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)) {
            move.flags = modifiers
            move.post(tap: .cghidEventTap)
        }
        usleep(12_000)

        let downType: CGEventType
        let upType: CGEventType
        let button: CGMouseButton
        switch kind {
        case .rightClick:
            downType = .rightMouseDown; upType = .rightMouseUp; button = .right
        case .middleClick:
            downType = .otherMouseDown; upType = .otherMouseUp; button = .center
        default:
            downType = .leftMouseDown; upType = .leftMouseUp; button = .left
        }
        let clicks = (kind == .doubleClick) ? 2 : 1

        for clickNum in 1...clicks {
            if let down = tag(CGEvent(mouseEventSource: src, mouseType: downType, mouseCursorPosition: point, mouseButton: button)),
               let up = tag(CGEvent(mouseEventSource: src, mouseType: upType, mouseCursorPosition: point, mouseButton: button)) {
                down.flags = modifiers
                up.flags = modifiers
                down.setIntegerValueField(.mouseEventClickState, value: Int64(clickNum))
                up.setIntegerValueField(.mouseEventClickState, value: Int64(clickNum))
                down.post(tap: .cghidEventTap)
                usleep(18_000)
                up.post(tap: .cghidEventTap)
                if clickNum < clicks {
                    usleep(35_000)
                }
            }
        }
        // Immediately restore the user's real macOS pointer so Helldive doesn't leave it stranded across the screen!
        restoreUserMouseCursor(to: savedUserMouse)
    }

    /// Smooth multi-step mouse drag (supports left, right, and middle mouse + modifiers for 3D apps like Blender!).
    @MainActor
    private func postSmoothDrag(from start: CGPoint, to end: CGPoint, buttonName: String, modifiers: CGEventFlags) async -> Bool {
        guard let src = CGEventSource(stateID: .hidSystemState) else { return false }
        let savedUserMouse = CGEvent(source: nil)?.location

        let downType: CGEventType
        let dragType: CGEventType
        let upType: CGEventType
        let button: CGMouseButton
        switch buttonName {
        case "right":
            downType = .rightMouseDown; dragType = .rightMouseDragged; upType = .rightMouseUp; button = .right
        case "middle", "center":
            downType = .otherMouseDown; dragType = .otherMouseDragged; upType = .otherMouseUp; button = .center
        default:
            downType = .leftMouseDown; dragType = .leftMouseDragged; upType = .leftMouseUp; button = .left
        }

        if let move = tag(CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: start, mouseButton: button)) {
            move.flags = modifiers
            move.post(tap: .cghidEventTap)
        }
        try? await Task.sleep(nanoseconds: 16_000_000)
        if isAbortRequested { return false }

        if let down = tag(CGEvent(mouseEventSource: src, mouseType: downType, mouseCursorPosition: start, mouseButton: button)) {
            down.flags = modifiers
            down.post(tap: .cghidEventTap)
        }

        let steps = 16
        for i in 1...steps {
            if isAbortRequested {
                if let up = tag(CGEvent(mouseEventSource: src, mouseType: upType, mouseCursorPosition: start, mouseButton: button)) {
                    up.post(tap: .cghidEventTap)
                }
                return false
            }
            let t = CGFloat(i) / CGFloat(steps)
            // Ease in-out interpolation so 3D cameras and UI sliders feel smooth & accurate
            let eased = t * t * (3.0 - 2.0 * t)
            let pt = CGPoint(x: start.x + (end.x - start.x) * eased, y: start.y + (end.y - start.y) * eased)
            if let drag = tag(CGEvent(mouseEventSource: src, mouseType: dragType, mouseCursorPosition: pt, mouseButton: button)) {
                drag.flags = modifiers
                drag.post(tap: .cghidEventTap)
            }
            try? await Task.sleep(nanoseconds: 14_000_000)
        }

        if let up = tag(CGEvent(mouseEventSource: src, mouseType: upType, mouseCursorPosition: end, mouseButton: button)) {
            up.flags = modifiers
            up.post(tap: .cghidEventTap)
        }
        restoreUserMouseCursor(to: savedUserMouse)
        return true
    }

    private static func isFrontmostFocusedSecureField() -> Bool {
        guard let front = NSWorkspace.shared.frontmostApplication else { return false }
        let appEl = AXUIElementCreateApplication(front.processIdentifier)
        var focusedRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appEl, kAXFocusedUIElementAttribute as CFString, &focusedRef) == .success,
              let focused = focusedRef,
              CFGetTypeID(focused) == AXUIElementGetTypeID() else {
            return false
        }
        let el = focused as! AXUIElement
        var roleRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(el, kAXRoleAttribute as CFString, &roleRef) == .success,
           let role = roleRef as? String, role == "AXSecureTextField" {
            return true
        }
        var subroleRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(el, kAXSubroleAttribute as CFString, &subroleRef) == .success,
           let subrole = subroleRef as? String, subrole == "AXSecureTextField" {
            return true
        }
        return false
    }

    /// Instant (~120ms) clipboard-paste path for long text (`> 40` chars), preserving and restoring
    /// the user's previous pasteboard items cleanly so typing long prompts/messages takes 0.15s instead of 7+ seconds.
    private func pasteUnicodeString(_ string: String) async {
        let pb = NSPasteboard.general
        var savedItems: [[NSPasteboard.PasteboardType: Data]] = []
        if let items = pb.pasteboardItems {
            for item in items {
                var snapshot: [NSPasteboard.PasteboardType: Data] = [:]
                for t in item.types {
                    if let d = item.data(forType: t) {
                        snapshot[t] = d
                    }
                }
                if !snapshot.isEmpty {
                    savedItems.append(snapshot)
                }
            }
        }

        pb.clearContents()
        pb.setString(string, forType: .string)
        let expectedChangeCount = pb.changeCount

        if let src = CGEventSource(stateID: .privateState),
           let down = tag(CGEvent(keyboardEventSource: src, virtualKey: 9, keyDown: true)), // ANSI 'v'
           let up = tag(CGEvent(keyboardEventSource: src, virtualKey: 9, keyDown: false)) {
            down.flags = .maskCommand
            up.flags = .maskCommand
            down.post(tap: .cghidEventTap)
            usleep(6_000)
            up.post(tap: .cghidEventTap)
        }
        DiagnosticsLog.log("TYPE_FAST_PASTE chars=\(string.count)")

        // Give the target app time to read NSPasteboard before restoring the user's clipboard
        try? await Task.sleep(nanoseconds: 130_000_000)
        if pb.changeCount == expectedChangeCount {
            pb.clearContents()
            if !savedItems.isEmpty {
                let restored: [NSPasteboardItem] = savedItems.map { dict in
                    let item = NSPasteboardItem()
                    for (t, d) in dict {
                        item.setData(d, forType: t)
                    }
                    return item
                }
                pb.writeObjects(restored)
            }
        }
    }

    private func postUnicodeString(_ string: String) {
        // Use `.privateState` so prior synthetic hotkeys (like `cmd+t` / `cmd+l`) NEVER leak Command flags into typing,
        // AND send genuine macOS ANSI virtual keycodes (Chrome's native Omnibox drops `virtualKey: 0` unicode-only events!).
        guard let src = CGEventSource(stateID: .privateState) else { return }
        for ch in string {
            if let (vk, needsShift) = ansiKeyForCharacter(ch) {
                let flags: CGEventFlags = needsShift ? .maskShift : []
                if let down = tag(CGEvent(keyboardEventSource: src, virtualKey: vk, keyDown: true)),
                   let up = tag(CGEvent(keyboardEventSource: src, virtualKey: vk, keyDown: false)) {
                    down.flags = flags
                    up.flags = flags
                    var utf16 = Array(String(ch).utf16)
                    down.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: &utf16)
                    up.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: &utf16)
                    down.post(tap: .cghidEventTap)
                    usleep(3_000)
                    up.post(tap: .cghidEventTap)
                    usleep(4_000)
                }
            } else {
                // Non-ASCII Unicode fallback (emoji, CJK, accented letters)
                for scalar in String(ch).utf16 {
                    var codeUnit = scalar
                    if let down = tag(CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: true)),
                       let up = tag(CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: false)) {
                        down.flags = []
                        up.flags = []
                        down.keyboardSetUnicodeString(stringLength: 1, unicodeString: &codeUnit)
                        up.keyboardSetUnicodeString(stringLength: 1, unicodeString: &codeUnit)
                        down.post(tap: .cghidEventTap)
                        usleep(3_000)
                        up.post(tap: .cghidEventTap)
                        usleep(4_000)
                    }
                }
            }
        }
    }

    private func ansiKeyForCharacter(_ ch: Character) -> (CGKeyCode, Bool)? {
        switch ch {
        case "a": return (CGKeyCode(kVK_ANSI_A), false)
        case "b": return (CGKeyCode(kVK_ANSI_B), false)
        case "c": return (CGKeyCode(kVK_ANSI_C), false)
        case "d": return (CGKeyCode(kVK_ANSI_D), false)
        case "e": return (CGKeyCode(kVK_ANSI_E), false)
        case "f": return (CGKeyCode(kVK_ANSI_F), false)
        case "g": return (CGKeyCode(kVK_ANSI_G), false)
        case "h": return (CGKeyCode(kVK_ANSI_H), false)
        case "i": return (CGKeyCode(kVK_ANSI_I), false)
        case "j": return (CGKeyCode(kVK_ANSI_J), false)
        case "k": return (CGKeyCode(kVK_ANSI_K), false)
        case "l": return (CGKeyCode(kVK_ANSI_L), false)
        case "m": return (CGKeyCode(kVK_ANSI_M), false)
        case "n": return (CGKeyCode(kVK_ANSI_N), false)
        case "o": return (CGKeyCode(kVK_ANSI_O), false)
        case "p": return (CGKeyCode(kVK_ANSI_P), false)
        case "q": return (CGKeyCode(kVK_ANSI_Q), false)
        case "r": return (CGKeyCode(kVK_ANSI_R), false)
        case "s": return (CGKeyCode(kVK_ANSI_S), false)
        case "t": return (CGKeyCode(kVK_ANSI_T), false)
        case "u": return (CGKeyCode(kVK_ANSI_U), false)
        case "v": return (CGKeyCode(kVK_ANSI_V), false)
        case "w": return (CGKeyCode(kVK_ANSI_W), false)
        case "x": return (CGKeyCode(kVK_ANSI_X), false)
        case "y": return (CGKeyCode(kVK_ANSI_Y), false)
        case "z": return (CGKeyCode(kVK_ANSI_Z), false)
        case "A": return (CGKeyCode(kVK_ANSI_A), true)
        case "B": return (CGKeyCode(kVK_ANSI_B), true)
        case "C": return (CGKeyCode(kVK_ANSI_C), true)
        case "D": return (CGKeyCode(kVK_ANSI_D), true)
        case "E": return (CGKeyCode(kVK_ANSI_E), true)
        case "F": return (CGKeyCode(kVK_ANSI_F), true)
        case "G": return (CGKeyCode(kVK_ANSI_G), true)
        case "H": return (CGKeyCode(kVK_ANSI_H), true)
        case "I": return (CGKeyCode(kVK_ANSI_I), true)
        case "J": return (CGKeyCode(kVK_ANSI_J), true)
        case "K": return (CGKeyCode(kVK_ANSI_K), true)
        case "L": return (CGKeyCode(kVK_ANSI_L), true)
        case "M": return (CGKeyCode(kVK_ANSI_M), true)
        case "N": return (CGKeyCode(kVK_ANSI_N), true)
        case "O": return (CGKeyCode(kVK_ANSI_O), true)
        case "P": return (CGKeyCode(kVK_ANSI_P), true)
        case "Q": return (CGKeyCode(kVK_ANSI_Q), true)
        case "R": return (CGKeyCode(kVK_ANSI_R), true)
        case "S": return (CGKeyCode(kVK_ANSI_S), true)
        case "T": return (CGKeyCode(kVK_ANSI_T), true)
        case "U": return (CGKeyCode(kVK_ANSI_U), true)
        case "V": return (CGKeyCode(kVK_ANSI_V), true)
        case "W": return (CGKeyCode(kVK_ANSI_W), true)
        case "X": return (CGKeyCode(kVK_ANSI_X), true)
        case "Y": return (CGKeyCode(kVK_ANSI_Y), true)
        case "Z": return (CGKeyCode(kVK_ANSI_Z), true)
        case "0": return (CGKeyCode(kVK_ANSI_0), false)
        case "1": return (CGKeyCode(kVK_ANSI_1), false)
        case "2": return (CGKeyCode(kVK_ANSI_2), false)
        case "3": return (CGKeyCode(kVK_ANSI_3), false)
        case "4": return (CGKeyCode(kVK_ANSI_4), false)
        case "5": return (CGKeyCode(kVK_ANSI_5), false)
        case "6": return (CGKeyCode(kVK_ANSI_6), false)
        case "7": return (CGKeyCode(kVK_ANSI_7), false)
        case "8": return (CGKeyCode(kVK_ANSI_8), false)
        case "9": return (CGKeyCode(kVK_ANSI_9), false)
        case ")": return (CGKeyCode(kVK_ANSI_0), true)
        case "!": return (CGKeyCode(kVK_ANSI_1), true)
        case "@": return (CGKeyCode(kVK_ANSI_2), true)
        case "#": return (CGKeyCode(kVK_ANSI_3), true)
        case "$": return (CGKeyCode(kVK_ANSI_4), true)
        case "%": return (CGKeyCode(kVK_ANSI_5), true)
        case "^": return (CGKeyCode(kVK_ANSI_6), true)
        case "&": return (CGKeyCode(kVK_ANSI_7), true)
        case "*": return (CGKeyCode(kVK_ANSI_8), true)
        case "(": return (CGKeyCode(kVK_ANSI_9), true)
        case " ": return (CGKeyCode(kVK_Space), false)
        case "-": return (CGKeyCode(kVK_ANSI_Minus), false)
        case "_": return (CGKeyCode(kVK_ANSI_Minus), true)
        case "=": return (CGKeyCode(kVK_ANSI_Equal), false)
        case "+": return (CGKeyCode(kVK_ANSI_Equal), true)
        case "[": return (CGKeyCode(kVK_ANSI_LeftBracket), false)
        case "{": return (CGKeyCode(kVK_ANSI_LeftBracket), true)
        case "]": return (CGKeyCode(kVK_ANSI_RightBracket), false)
        case "}": return (CGKeyCode(kVK_ANSI_RightBracket), true)
        case "\\": return (CGKeyCode(kVK_ANSI_Backslash), false)
        case "|": return (CGKeyCode(kVK_ANSI_Backslash), true)
        case ";": return (CGKeyCode(kVK_ANSI_Semicolon), false)
        case ":": return (CGKeyCode(kVK_ANSI_Semicolon), true)
        case "'": return (CGKeyCode(kVK_ANSI_Quote), false)
        case "\"": return (CGKeyCode(kVK_ANSI_Quote), true)
        case ",": return (CGKeyCode(kVK_ANSI_Comma), false)
        case "<": return (CGKeyCode(kVK_ANSI_Comma), true)
        case ".": return (CGKeyCode(kVK_ANSI_Period), false)
        case ">": return (CGKeyCode(kVK_ANSI_Period), true)
        case "/": return (CGKeyCode(kVK_ANSI_Slash), false)
        case "?": return (CGKeyCode(kVK_ANSI_Slash), true)
        case "`": return (CGKeyCode(kVK_ANSI_Grave), false)
        case "~": return (CGKeyCode(kVK_ANSI_Grave), true)
        case "\n", "\r": return (CGKeyCode(kVK_Return), false)
        case "\t": return (CGKeyCode(kVK_Tab), false)
        default: return nil
        }
    }

    private func postScroll(at point: CGPoint?, deltaY: Int32, deltaX: Int32 = 0) {
        guard let src = CGEventSource(stateID: .hidSystemState) else { return }
        let savedUserMouse = CGEvent(source: nil)?.location
        if let pt = point,
           let move = tag(CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: pt, mouseButton: .left)) {
            move.post(tap: .cghidEventTap)
            usleep(12_000)
        }
        // Send smooth chunked scroll ticks so momentum & web containers respond naturally
        let steps = max(1, min(6, Int(max(abs(deltaY), abs(deltaX)) / 4)))
        let stepY = deltaY / Int32(steps)
        let stepX = deltaX / Int32(steps)
        for _ in 0..<steps {
            if let scroll = tag(CGEvent(scrollWheelEvent2Source: src, units: .line, wheelCount: 2, wheel1: stepY, wheel2: stepX, wheel3: 0)) {
                scroll.post(tap: .cghidEventTap)
                usleep(14_000)
            }
        }
        if point != nil {
            restoreUserMouseCursor(to: savedUserMouse)
        }
    }

    /// Executes a fast sequence of hotkeys/chords and inline text entries (abortable between every step!).
    /// Automatically types unprefixed text strings (e.g. `"Office 53 Calle Palmeras"`, `"00901"`) when they are not
    /// recognized key/hotkey names, and returns an honest report of everything executed (or any unmapped shortcuts).
    @MainActor
    @discardableResult
    private func executeKeyChain(_ steps: [String]) async -> String {
        var executed: [String] = []
        var unmapped: [String] = []
        for (idx, step) in steps.enumerated() {
            if isAbortRequested { break }
            let trimmed = step.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let lower = trimmed.lowercased()
            if lower.hasPrefix("type:") {
                let text = String(trimmed.dropFirst(5))
                if !text.isEmpty {
                    if text.count > 40 && !Self.isFrontmostFocusedSecureField() {
                        await pasteUnicodeString(text)
                    } else {
                        postUnicodeString(text)
                    }
                    executed.append("typed:\"\(text.prefix(24))\"")
                }
            } else if lower.hasPrefix("wait:") {
                let ms = UInt64(Double(trimmed.dropFirst(5)) ?? 150)
                try? await Task.sleep(nanoseconds: min(ms, 2000) * 1_000_000)
                executed.append("wait:\(ms)ms")
            } else if postMediaKeyIfMatched(lower) {
                executed.append(trimmed)
            } else if canResolveKeyChord(trimmed) {
                postKeyChord(trimmed)
                executed.append(trimmed)
            } else if !Self.looksLikeModifierChord(lower) && !Self.looksLikeSpecialKeyIdentifier(lower) {
                // Model passed plain text inside `keys` (e.g. ["Office 53 Calle Palmeras", "tab", "00901"]) — type it faithfully!
                postUnicodeString(trimmed)
                executed.append("typed:\"\(trimmed.prefix(24))\"")
            } else {
                DiagnosticsLog.log("KEY_UNMAPPED chord=\(trimmed)")
                unmapped.append(trimmed)
            }
            if idx + 1 < steps.count {
                let nextTrimmed = steps[idx + 1].trimmingCharacters(in: .whitespacesAndNewlines)
                let nextLower = nextTrimmed.lowercased()
                let nextIsType = nextLower.hasPrefix("type:") || (!canResolveKeyChord(nextTrimmed) && !Self.looksLikeModifierChord(nextLower))
                let pauseNs: UInt64 = {
                    if lower == "cmd+t" || lower == "cmd+n" { return 260_000_000 }
                    if nextIsType { return 140_000_000 }
                    return 85_000_000
                }()
                try? await Task.sleep(nanoseconds: pauseNs)
            }
        }
        var summary = "Keys: [\(executed.joined(separator: " → "))]"
        if !unmapped.isEmpty {
            summary += " (UNMAPPED/SKIPPED: [\(unmapped.joined(separator: ", "))])"
        }
        return summary
    }

    private static func looksLikeModifierChord(_ lower: String) -> Bool {
        let prefixes = ["cmd+", "command+", "ctrl+", "control+", "opt+", "option+", "alt+", "shift+"]
        return prefixes.contains(where: { lower.hasPrefix($0) })
    }

    private static func looksLikeSpecialKeyIdentifier(_ lower: String) -> Bool {
        lower.contains("_") && !lower.contains(" ") && (lower.hasPrefix("audio_") || lower.hasPrefix("media_") || lower.hasPrefix("key_"))
    }

    private func canResolveKeyChord(_ chord: String) -> Bool {
        let parts = chord.lowercased().split(separator: "+").map(String.init)
        guard !parts.isEmpty else { return false }
        let knownMods: Set<String> = ["cmd", "command", "shift", "opt", "option", "alt", "ctrl", "control"]
        for mod in parts.dropLast() {
            if !knownMods.contains(mod) { return false }
        }
        let keyName = parts.last ?? ""
        return virtualKeyCode(for: keyName) != nil
    }

    /// Fires genuine macOS HID media keys (`NX_KEYTYPE_*`) for volume & playback controls.
    private func postMediaKeyIfMatched(_ lower: String) -> Bool {
        let keyType: Int32? = {
            switch lower {
            case "volume_up", "audio_volume_up", "vol_up", "sound_up": return 0      // NX_KEYTYPE_SOUND_UP
            case "volume_down", "audio_volume_down", "vol_down", "sound_down": return 1 // NX_KEYTYPE_SOUND_DOWN
            case "mute", "audio_mute", "volume_mute": return 7                       // NX_KEYTYPE_MUTE
            case "play", "pause", "play_pause", "media_play_pause", "audio_play": return 16 // NX_KEYTYPE_PLAY
            case "next", "next_track", "media_next", "audio_next": return 17         // NX_KEYTYPE_NEXT
            case "previous", "prev", "prev_track", "previous_track", "media_prev": return 18 // NX_KEYTYPE_PREVIOUS
            default: return nil
            }
        }()
        guard let kt = keyType else { return false }
        for isDown in [true, false] {
            let flags = NSEvent.ModifierFlags(rawValue: isDown ? 0xa00 : 0xb00)
            let data1 = Int((Int32(kt) << 16) | (isDown ? 0x0a00 : 0x0b00))
            if let ev = NSEvent.otherEvent(
                with: .systemDefined,
                location: .zero,
                modifierFlags: flags,
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                subtype: 8,
                data1: data1,
                data2: -1
            )?.cgEvent {
                ev.setIntegerValueField(.eventSourceUserData, value: Self.helldiveEventMagic)
                ev.post(tap: .cghidEventTap)
            }
            if isDown { usleep(15_000) }
        }
        return true
    }

    private func postKeyChord(_ chord: String) {
        guard let src = CGEventSource(stateID: .privateState) else { return }
        let parts = chord.lowercased().split(separator: "+").map(String.init)
        var flags: CGEventFlags = []
        var keyName = parts.last ?? ""

        for mod in parts.dropLast() {
            switch mod {
            case "cmd", "command": flags.insert(.maskCommand)
            case "shift": flags.insert(.maskShift)
            case "opt", "option", "alt": flags.insert(.maskAlternate)
            case "ctrl", "control": flags.insert(.maskControl)
            default: break
            }
        }

        if parts.count == 1 {
            keyName = parts[0]
        }

        guard let vk = virtualKeyCode(for: keyName) else {
            DiagnosticsLog.log("KEY_UNMAPPED chord=\(chord) keyName=\(keyName)")
            return
        }
        if let down = tag(CGEvent(keyboardEventSource: src, virtualKey: vk, keyDown: true)),
           let up = tag(CGEvent(keyboardEventSource: src, virtualKey: vk, keyDown: false)) {
            down.flags = flags
            up.flags = flags
            down.post(tap: .cghidEventTap)
            usleep(15_000)
            up.post(tap: .cghidEventTap)
        }
    }

    private static func prettyKeyLabel(_ raw: String) -> String {
        if raw.lowercased().hasPrefix("type:") {
            return "“\(raw.dropFirst(5).prefix(14))”"
        }
        return raw
            .replacingOccurrences(of: "cmd+", with: "⌘", options: .caseInsensitive)
            .replacingOccurrences(of: "command+", with: "⌘", options: .caseInsensitive)
            .replacingOccurrences(of: "shift+", with: "⇧", options: .caseInsensitive)
            .replacingOccurrences(of: "opt+", with: "⌥", options: .caseInsensitive)
            .replacingOccurrences(of: "alt+", with: "⌥", options: .caseInsensitive)
            .replacingOccurrences(of: "ctrl+", with: "⌃", options: .caseInsensitive)
            .replacingOccurrences(of: "grave", with: "`", options: .caseInsensitive)
            .replacingOccurrences(of: "return", with: "↩", options: .caseInsensitive)
            .replacingOccurrences(of: "enter", with: "↩", options: .caseInsensitive)
            .replacingOccurrences(of: "escape", with: "⎋", options: .caseInsensitive)
            .replacingOccurrences(of: "esc", with: "⎋", options: .caseInsensitive)
            .uppercased()
    }

    private func virtualKeyCode(for name: String) -> CGKeyCode? {
        switch name {
        case "return", "enter": return CGKeyCode(kVK_Return)
        case "tab": return CGKeyCode(kVK_Tab)
        case "space": return CGKeyCode(kVK_Space)
        case "escape", "esc": return CGKeyCode(kVK_Escape)
        case "delete", "backspace": return CGKeyCode(kVK_Delete)
        case "forwarddelete": return CGKeyCode(kVK_ForwardDelete)
        case "up": return CGKeyCode(kVK_UpArrow)
        case "down": return CGKeyCode(kVK_DownArrow)
        case "left": return CGKeyCode(kVK_LeftArrow)
        case "right": return CGKeyCode(kVK_RightArrow)
        case "pageup": return CGKeyCode(kVK_PageUp)
        case "pagedown": return CGKeyCode(kVK_PageDown)
        case "home": return CGKeyCode(kVK_Home)
        case "end": return CGKeyCode(kVK_End)
        case "a": return CGKeyCode(kVK_ANSI_A)
        case "b": return CGKeyCode(kVK_ANSI_B)
        case "c": return CGKeyCode(kVK_ANSI_C)
        case "d": return CGKeyCode(kVK_ANSI_D)
        case "e": return CGKeyCode(kVK_ANSI_E)
        case "f": return CGKeyCode(kVK_ANSI_F)
        case "g": return CGKeyCode(kVK_ANSI_G)
        case "h": return CGKeyCode(kVK_ANSI_H)
        case "i": return CGKeyCode(kVK_ANSI_I)
        case "j": return CGKeyCode(kVK_ANSI_J)
        case "k": return CGKeyCode(kVK_ANSI_K)
        case "l": return CGKeyCode(kVK_ANSI_L)
        case "m": return CGKeyCode(kVK_ANSI_M)
        case "n": return CGKeyCode(kVK_ANSI_N)
        case "o": return CGKeyCode(kVK_ANSI_O)
        case "p": return CGKeyCode(kVK_ANSI_P)
        case "q": return CGKeyCode(kVK_ANSI_Q)
        case "r": return CGKeyCode(kVK_ANSI_R)
        case "s": return CGKeyCode(kVK_ANSI_S)
        case "t": return CGKeyCode(kVK_ANSI_T)
        case "u": return CGKeyCode(kVK_ANSI_U)
        case "v": return CGKeyCode(kVK_ANSI_V)
        case "w": return CGKeyCode(kVK_ANSI_W)
        case "x": return CGKeyCode(kVK_ANSI_X)
        case "y": return CGKeyCode(kVK_ANSI_Y)
        case "z": return CGKeyCode(kVK_ANSI_Z)
        case "0": return CGKeyCode(kVK_ANSI_0)
        case "1": return CGKeyCode(kVK_ANSI_1)
        case "2": return CGKeyCode(kVK_ANSI_2)
        case "3": return CGKeyCode(kVK_ANSI_3)
        case "4": return CGKeyCode(kVK_ANSI_4)
        case "5": return CGKeyCode(kVK_ANSI_5)
        case "6": return CGKeyCode(kVK_ANSI_6)
        case "7": return CGKeyCode(kVK_ANSI_7)
        case "8": return CGKeyCode(kVK_ANSI_8)
        case "9": return CGKeyCode(kVK_ANSI_9)
        case "-", "minus": return CGKeyCode(kVK_ANSI_Minus)
        case "=", "equal", "plus": return CGKeyCode(kVK_ANSI_Equal)
        case "[", "leftbracket": return CGKeyCode(kVK_ANSI_LeftBracket)
        case "]", "rightbracket": return CGKeyCode(kVK_ANSI_RightBracket)
        case ".", "period": return CGKeyCode(kVK_ANSI_Period)
        case ",", "comma": return CGKeyCode(kVK_ANSI_Comma)
        case "/", "slash": return CGKeyCode(kVK_ANSI_Slash)
        case ";", "semicolon": return CGKeyCode(kVK_ANSI_Semicolon)
        case "'", "quote": return CGKeyCode(kVK_ANSI_Quote)
        case "\\", "backslash": return CGKeyCode(kVK_ANSI_Backslash)
        case "`", "grave", "backtick", "tilde": return CGKeyCode(kVK_ANSI_Grave)
        case "f1": return CGKeyCode(kVK_F1)
        case "f2": return CGKeyCode(kVK_F2)
        case "f3": return CGKeyCode(kVK_F3)
        case "f4": return CGKeyCode(kVK_F4)
        case "f5": return CGKeyCode(kVK_F5)
        case "f6": return CGKeyCode(kVK_F6)
        case "f7": return CGKeyCode(kVK_F7)
        case "f8": return CGKeyCode(kVK_F8)
        case "f9": return CGKeyCode(kVK_F9)
        case "f10": return CGKeyCode(kVK_F10)
        case "f11": return CGKeyCode(kVK_F11)
        case "f12": return CGKeyCode(kVK_F12)
        case "numpad0", "kp0": return CGKeyCode(kVK_ANSI_Keypad0)
        case "numpad1", "kp1": return CGKeyCode(kVK_ANSI_Keypad1)
        case "numpad2", "kp2": return CGKeyCode(kVK_ANSI_Keypad2)
        case "numpad3", "kp3": return CGKeyCode(kVK_ANSI_Keypad3)
        case "numpad4", "kp4": return CGKeyCode(kVK_ANSI_Keypad4)
        case "numpad5", "kp5": return CGKeyCode(kVK_ANSI_Keypad5)
        case "numpad6", "kp6": return CGKeyCode(kVK_ANSI_Keypad6)
        case "numpad7", "kp7": return CGKeyCode(kVK_ANSI_Keypad7)
        case "numpad8", "kp8": return CGKeyCode(kVK_ANSI_Keypad8)
        case "numpad9", "kp9": return CGKeyCode(kVK_ANSI_Keypad9)
        case "numpad.", "kp.": return CGKeyCode(kVK_ANSI_KeypadDecimal)
        case "numpad+", "kp+": return CGKeyCode(kVK_ANSI_KeypadPlus)
        case "numpad-", "kp-": return CGKeyCode(kVK_ANSI_KeypadMinus)
        case "numpadenter", "kpenter": return CGKeyCode(kVK_ANSI_KeypadEnter)
        default: return nil
        }
    }
}
