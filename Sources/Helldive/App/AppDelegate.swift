import AppKit
import Foundation

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private let overlay = OverlayPanelController()
    private let commandBar = CommandBarController()
    private let screenWatcher = ScreenWatcher()
    private let axInspector = AccessibilityInspector()
    private let appRegistry = AppFrecencyRegistry()
    private let cursorDriver = CooperativeCursorDriver()
    private let layoutEngine = NonOccludingLayoutEngine()
    private let clefVision = NativeClefVisionEngine()
    private let omlxServer = EmbeddedOMLXServer()
    private let brain = QwenOllamaClient()
    private let harness = AgentHarness()

    private var telemetry = TelemetryState()
    private var activeCommandTask: Task<Void, Never>?
    private var activeDeepTask: Task<Void, Never>?
    private var cursorAutoHideTask: Task<Void, Never>?
    private var cacheAgeTimer: Timer?
    private var layoutTimer: Timer?
    private var layoutTickCounter: Int = 0
    private var cachedCaretFrame: CGRect?
    private var cachedWindowFrame: CGRect?
    private var dryRunMenuItem: NSMenuItem?
    private var hudMenuItem: NSMenuItem?
    private var debugMaskMenuItem: NSMenuItem?

    public func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        setupEditMainMenu()
        setupMenuBar()
        wireCallbacks()
        observeFrontmostApp()
        checkPermissionsAndStart()
        startCacheAgeTicker()
        startLayoutTicker()
        Task { [weak self] in
            guard let self else { return }
            await self.omlxServer.startIfNeeded { [weak self] status in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.telemetry.cacheStatus = status
                    self.overlay.updateTelemetry(self.telemetry)
                }
            }
            // Seed oMLX system-prefix boundary immediately so EVERY VLM & text step gets ~100% system KV cache hits!
            if await self.omlxServer.isReady() {
                await self.brain.seedSystemPrefix()
            }
            await self.clefVision.loadAndWarm { [weak self] status in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.telemetry.clefStatus = status
                    self.overlay.updateTelemetry(self.telemetry)
                }
            }
            // Immediately warm Inkling-2-Mini-oQ4e-mtp into unified memory on the current frame so the first command is instant!
            if await self.omlxServer.isReady(), let snap = self.screenWatcher.latestOrFreshSnapshot()?.snapshot {
                await self.brain.prewarmVisionFrame(snap) { [weak self] prewarming, durationMs in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        if !prewarming, let ms = durationMs {
                            self.telemetry.lastPrewarmMs = ms
                        }
                        self.telemetry.cacheStatus = await self.brain.cacheStatusDescription()
                        self.overlay.updateTelemetry(self.telemetry)
                    }
                }
            }
        }
    }

    public func applicationWillTerminate(_ notification: Notification) {
        cursorDriver.stopWatchdog()
        activeCommandTask?.cancel()
        activeDeepTask?.cancel()
        cacheAgeTimer?.invalidate()
        layoutTimer?.invalidate()
        let srv = omlxServer
        Task { await srv.stop() }
    }

    // MARK: - Menu Bar

    /// Installs a hidden Edit menu so ⌘V / ⌘C / ⌘X / ⌘A / ⌘Z always route cleanly in `.accessory` apps.
    private func setupEditMainMenu() {
        let mainMenu = NSMenu()
        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSResponder.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)
        NSApp.mainMenu = mainMenu
    }

    private func setupMenuBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.title = "HD"
        item.button?.toolTip = "Helldive — Local Skydive Experiment 1"

        let menu = NSMenu()
        let cmdItem = NSMenuItem(title: "Open Command Bar (⌥Space)", action: #selector(toggleCommandBar), keyEquivalent: "")
        cmdItem.target = self
        menu.addItem(cmdItem)

        let clearItem = NSMenuItem(title: "Clear Overlays & Cursor", action: #selector(clearOverlays), keyEquivalent: "")
        clearItem.target = self
        menu.addItem(clearItem)

        menu.addItem(.separator())

        let dryItem = NSMenuItem(title: "Dry-Run Mode (Preview Only)", action: #selector(toggleDryRunMenu), keyEquivalent: "")
        dryItem.target = self
        dryItem.state = .off
        dryRunMenuItem = dryItem
        menu.addItem(dryItem)

        let hudItem = NSMenuItem(title: "Show Telemetry HUD", action: #selector(toggleHUDMenu), keyEquivalent: "")
        hudItem.target = self
        hudItem.state = .on
        hudMenuItem = hudItem
        menu.addItem(hudItem)

        let maskItem = NSMenuItem(title: "Show Layout Cost Mask (OCR + Reading Zone)", action: #selector(toggleDebugMaskMenu), keyEquivalent: "")
        maskItem.target = self
        maskItem.state = .off
        debugMaskMenuItem = maskItem
        menu.addItem(maskItem)

        let demoCardsItem = NSMenuItem(title: "Drop Sample Non-Occluding Cards", action: #selector(dropSampleCards), keyEquivalent: "")
        demoCardsItem.target = self
        menu.addItem(demoCardsItem)

        let prewarmItem = NSMenuItem(title: "Force Vision Cache Pre-Warm Now", action: #selector(forcePrewarm), keyEquivalent: "")
        prewarmItem.target = self
        menu.addItem(prewarmItem)

        menu.addItem(.separator())

        let srPermItem = NSMenuItem(title: "Open Screen Recording Settings...", action: #selector(openScreenRecordingSettings), keyEquivalent: "")
        srPermItem.target = self
        menu.addItem(srPermItem)

        let axPermItem = NSMenuItem(title: "Open Accessibility Settings...", action: #selector(openAccessibilitySettings), keyEquivalent: "")
        axPermItem.target = self
        menu.addItem(axPermItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit Helldive", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        item.menu = menu
        statusItem = item
    }

    // MARK: - Wiring

    private func wireCallbacks() {
        commandBar.onSubmitCommand = { [weak self] cmd in
            self?.handleUserCommand(cmd)
        }
        commandBar.onToggleDryRun = { [weak self] enabled in
            self?.setDryRun(enabled)
        }
        commandBar.onToggleMask = { [weak self] enabled in
            self?.setDebugMask(enabled)
        }
        commandBar.onClearOverlays = { [weak self] in
            self?.clearOverlays()
        }

        cursorDriver.onToggleCommandBar = { [weak self] in
            Task { @MainActor in
                self?.commandBar.toggle()
            }
        }

        cursorDriver.onHumanTakeover = { [weak self] in
            Task { @MainActor in
                self?.handleInterrupt(mode: .humanOverride, message: "Human moved mouse — yielded control")
            }
        }

        cursorDriver.onEmergencyStop = { [weak self] in
            Task { @MainActor in
                self?.handleInterrupt(mode: .aborted, message: "Emergency stop (Esc×2)")
            }
        }

        screenWatcher.onSettledFrame = { [weak self] snapshot in
            guard let self else { return }
            Task { [weak self] in
                guard let self else { return }
                // 1. Passive background Clef Vision watchdog: auto-prune obsolete overlays on scroll / tab change!
                await self.runPassiveOverlayWatchdog(snapshot: snapshot)

                // 2. Pre-warm Inkling-2-Mini 1280x720 vision KV prefix in oMLX paged cache (only after both oMLX + Clef are ready!)
                if await self.omlxServer.isReady(), await self.clefVision.isReady() {
                    await self.brain.prewarmVisionFrame(snapshot) { [weak self] prewarming, durationMs in
                        Task { @MainActor [weak self] in
                            guard let self else { return }
                            if prewarming {
                                if self.telemetry.mode == .idle {
                                    self.telemetry.mode = .prewarming
                                }
                                self.telemetry.cacheStatus = "PRE-WARMING..."
                            } else {
                                if self.telemetry.mode == .prewarming {
                                    self.telemetry.mode = .idle
                                }
                                if let ms = durationMs {
                                    self.telemetry.lastPrewarmMs = ms
                                }
                                self.telemetry.cacheStatus = await self.brain.cacheStatusDescription()
                            }
                            self.overlay.updateTelemetry(self.telemetry)
                        }
                    }
                }
            }
        }

        screenWatcher.onVisionAnalysis = { [weak self] analysis in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.telemetry.lastOCRCount = analysis.ocrBoxes.count
                self.runLayoutSolve(forceRefreshAX: true)
                self.overlay.updateTelemetry(self.telemetry)
            }
        }

        screenWatcher.onError = { [weak self] err in
            Task { @MainActor in
                guard let self else { return }
                self.telemetry.mode = .error
                self.telemetry.statusMessage = err
                self.overlay.updateTelemetry(self.telemetry)
            }
        }
    }

    private func observeFrontmostApp() {
        let initialApp = NSWorkspace.shared.frontmostApplication
        axInspector.noteFrontmostApplication(initialApp)
        appRegistry.recordActivation(initialApp)

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            Task { @MainActor [weak self] in
                guard let self, let app else { return }
                guard app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
                self.axInspector.noteFrontmostApplication(app)
                self.appRegistry.recordActivation(app)

                // Automatically prune stale overlays anchored to a different app (when not mid-goal)
                if let bid = app.bundleIdentifier, self.telemetry.mode != .multiStep {
                    let pruned = self.overlay.pruneStaleAnnotationsForActiveApp(bundleID: bid)
                    if pruned > 0 {
                        DiagnosticsLog.log("Pruned \(pruned) stale overlay(s) after switching to \(app.localizedName ?? bid)")
                    }
                }
            }
        }
    }

    private func checkPermissionsAndStart() {
        let hasSR = ScreenWatcher.hasScreenRecordingPermission()
        let hasAX = AccessibilityInspector.isTrusted(prompt: true)
        telemetry.screenRecordingGranted = hasSR
        telemetry.accessibilityGranted = hasAX

        cursorDriver.registerGlobalHotkey()
        let tapOK = cursorDriver.startWatchdog()

        DiagnosticsLog.log("LAUNCH hasSR=\(hasSR) hasAX=\(hasAX) tapOK=\(tapOK) pid=\(ProcessInfo.processInfo.processIdentifier)")

        if !hasSR {
            ScreenWatcher.requestScreenRecordingPermission()
        }

        if !hasSR || !hasAX || !tapOK {
            var missing: [String] = []
            if !hasSR { missing.append("Screen Recording") }
            if !hasAX || !tapOK { missing.append("Accessibility") }
            telemetry.statusMessage = "Grant \(missing.joined(separator: " + ")) in System Settings, then relaunch"
        } else {
            telemetry.statusMessage = "Ready · ⌥Space to command · Esc×2 to stop"
        }
        overlay.updateTelemetry(telemetry)

        // Always attempt ScreenCaptureKit start; SCShareableContent is the authoritative check on macOS
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.screenWatcher.start()
                self.telemetry.screenRecordingGranted = true
                if self.telemetry.accessibilityGranted {
                    self.telemetry.statusMessage = "Watching screen · ⌥Space to command"
                }
                self.overlay.updateTelemetry(self.telemetry)
            } catch {
                DiagnosticsLog.log("ScreenWatcher start failed: \(error.localizedDescription)")
                self.telemetry.screenRecordingGranted = false
                self.telemetry.mode = .error
                self.telemetry.statusMessage = "Screen Recording blocked — remove & re-add Helldive in System Settings, then relaunch"
                self.overlay.updateTelemetry(self.telemetry)
            }
        }
    }

    private func startCacheAgeTicker() {
        cacheAgeTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.telemetry.cacheStatus = await self.brain.cacheStatusDescription()
                self.overlay.updateTelemetry(self.telemetry)
            }
        }
    }

    /// 20 Hz lightweight (<1ms) layout re-solver active ONLY when callout cards or the debug mask are visible.
    private func startLayoutTicker() {
        layoutTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 20.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                guard self.overlay.hasAnnotations || self.overlay.isDebugMaskVisible else { return }
                self.layoutTickCounter &+= 1
                self.runLayoutSolve(forceRefreshAX: self.layoutTickCounter % 5 == 0)
            }
        }
    }

    private func runLayoutSolve(forceRefreshAX: Bool) {
        let display = screenWatcher.currentDisplayGeometry()
        if forceRefreshAX {
            let ax = axInspector.captureSnapshot(display: display, timeBudgetMs: 5.0, maxElements: 1)
            cachedCaretFrame = ax.caretFrame
            cachedWindowFrame = ax.windowFrame
        }
        let mousePos = CGEvent(source: nil)?.location ?? .zero
        let requests = overlay.currentLayoutRequests(forDisplay: display.displayID)
        let vision = screenWatcher.latestVisionAnalysis()

        let output = layoutEngine.solve(
            requests: requests,
            display: display,
            vision: vision,
            caretQuartzFrame: cachedCaretFrame,
            activeWindowQuartzFrame: cachedWindowFrame,
            mouseQuartzPosition: mousePos
        )
        telemetry.lastLayoutMs = output.solveLatencyMs
        overlay.applyLayoutOutput(output)
    }

    private func scheduleCursorAutoHide(after seconds: Double = 2.4) {
        cursorAutoHideTask?.cancel()
        cursorAutoHideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            if self.telemetry.mode == .idle || self.telemetry.mode == .prewarming {
                self.overlay.hideCursor()
            }
        }
    }

    // MARK: - Unified App-Agnostic Continuous Observe -> Act -> Verify Loop

    private func handleUserCommand(_ command: String) {
        activeCommandTask?.cancel()
        activeDeepTask?.cancel()
        cursorAutoHideTask?.cancel()
        cursorDriver.requestAbort()

        activeCommandTask = Task { @MainActor in
            let cmdStart = CFAbsoluteTimeGetCurrent()
            cursorDriver.clearAbort()
            await brain.beginCommandSession()
            defer {
                self.cursorDriver.endCommandSession()
                Task { await self.brain.endCommandSession() }
            }
            DiagnosticsLog.log("CMD_START “\(command)”")
            // Return focus to the previously active target app before observing/acting
            if let targetApp = axInspector.currentTargetApplication() {
                targetApp.activate()
            }
            try? await Task.sleep(nanoseconds: 35_000_000)
            cursorDriver.beginCommandSession()

            let resolution = harness.resolveSession(for: command)
            let session: HarnessSession
            let isResumedSession: Bool
            switch resolution {
            case let .resumed(s, steered):
                session = s
                isResumedSession = true
                telemetry.mode = .multiStep
                telemetry.statusMessage = steered
                    ? "Steering “\(s.originalGoal.prefix(34))”…"
                    : "Resuming “\(s.originalGoal.prefix(34))” (step \(s.stepCount + 1))…"
            case let .fresh(s):
                session = s
                isResumedSession = false
                telemetry.mode = .thinkingFast
                telemetry.statusMessage = "Working on “\(command.prefix(46))”…"
                RunRecorder.shared.startRun(sessionID: s.id.uuidString, goal: command)
            }
            overlay.updateTelemetry(telemetry)
            if let mouseLoc = CGEvent(source: nil)?.location {
                overlay.moveCursor(toQuartz: CGPoint(x: mouseLoc.x + 28, y: mouseLoc.y + 22), badge: isResumedSession ? "Resuming…" : "Working…", instant: true)
            }

            let display = screenWatcher.currentDisplayGeometry()
            let axSnap0 = axInspector.captureSnapshot(display: display)
            telemetry.lastAXMs = axSnap0.captureLatencyMs
            cachedCaretFrame = axSnap0.caretFrame
            cachedWindowFrame = axSnap0.windowFrame

            var didFastSwitch = false

            // 0. Zero-LLM (<1 ms) Explicit App-Switch Fast Path (skipped when resuming an in-progress session)
            if !isResumedSession, let fastSwitch = appRegistry.detectExplicitAppSwitch(command: command, activeAppName: axSnap0.appName) {
                let preFastSig = screenWatcher.captureRegionLumaSignature(regionQuartz: nil)
                let preFastIdentity = "\(axSnap0.appName)|\(axSnap0.windowTitle)"
                telemetry.statusMessage = "Opening \(fastSwitch.appName)…"
                overlay.updateTelemetry(telemetry)

                let switchDecision = AgentDecision(
                    action: .focusApp, done: fastSwitch.isPureSwitch, refine: false,
                    app: fastSwitch.appName, speak: "Opening \(fastSwitch.appName)"
                )
                let report = await cursorDriver.execute(
                    decision: switchDecision,
                    display: display,
                    axInspector: axInspector,
                    appRegistry: appRegistry,
                    overlay: overlay,
                    sourceBundleID: axSnap0.bundleID.isEmpty ? nil : axSnap0.bundleID,
                    dryRun: telemetry.dryRunMode
                )
                DiagnosticsLog.log("FAST_SWITCH app=\(fastSwitch.appName) pure=\(fastSwitch.isPureSwitch) report=\(report)")

                if fastSwitch.isPureSwitch {
                    let elapsed = CFAbsoluteTimeGetCurrent() - cmdStart
                    harness.completeActiveSession()
                    telemetry.mode = .idle
                    telemetry.statusMessage = String(format: "✓ Opened %@ (%.1fs)", fastSwitch.appName, elapsed)
                    overlay.updateTelemetry(telemetry)
                    await brain.recordOutcome(command: command, outcome: report)
                    scheduleCursorAutoHide()
                    return
                }

                session.recordStep("Opening \(fastSwitch.appName) [focus_app]")
                session.recordActionEffect(action: .focusApp, pixelDiff: nil, note: "switched_to:\(fastSwitch.appName)")
                didFastSwitch = true
                // Wait reactively for the newly focused/launched app window to actually appear & paint!
                _ = await screenWatcher.waitForWindowToSettle(
                    regionQuartz: nil,
                    preActionSignature: preFastSig,
                    preWindowIdentity: preFastIdentity,
                    currentWindowIdentity: { [axInspector] in axInspector.currentWindowIdentity() },
                    initialWaitMs: 450,
                    maxSettleMs: 1800,
                    quietPeriodMs: 180,
                    shouldCancel: { [cursorDriver] in cursorDriver.isAbortRequested }
                )
            }

            let freshFrame0: ScreenFrameSnapshot?
            let cachedFrame0: ScreenFrameSnapshot?
            let vision0: VisionAnalysis?
            let wasFresh0: Bool
            let clefDecision: ClefRoutingDecision?
            let activeOverlays0 = overlay.activeAnnotations()
            let sourceBundle0 = axSnap0.bundleID.isEmpty ? nil : axSnap0.bundleID

            if didFastSwitch || isResumedSession {
                freshFrame0 = nil
                cachedFrame0 = nil
                vision0 = nil
                wasFresh0 = true
                clefDecision = nil
            } else {
                let (ff, fv, wf) = await screenWatcher.freshSnapshotAndVisionIfNeeded()
                freshFrame0 = ff
                cachedFrame0 = await brain.cachedSnapshot()
                vision0 = fv ?? screenWatcher.latestVisionAnalysis()
                wasFresh0 = wf

                if cachedFrame0 == nil && freshFrame0 == nil {
                    DiagnosticsLog.log("BLOCKED cmd=\(command) — no screen frame available (Screen Recording permission missing)")
                    telemetry.mode = .error
                    telemetry.statusMessage = "No screen capture! Re-enable Helldive in Screen Recording Settings & relaunch"
                    overlay.updateTelemetry(telemetry)
                    return
                }

                // 1. Native in-process Clef Vision 0.8B (~300 ms): 100% App-Agnostic router & overlay pruner
                let appProfile0 = appRegistry.compactPromptSummary()
                let activeOverlaysSummary = activeOverlays0.isEmpty
                    ? "none"
                    : activeOverlays0.map { "\($0.tag):\($0.title)" }.joined(separator: ", ")
                clefDecision = await clefVision.evaluateRoute(
                    command: command,
                    activeApp: axSnap0.appName,
                    appRolesSummary: appProfile0,
                    activeOverlaysSummary: activeOverlaysSummary,
                    image: (freshFrame0 ?? cachedFrame0)?.cgImage
                )
            }

            if let cd = clefDecision {
                telemetry.clefStatus = String(format: "%@ %.0fms", cd.route, cd.latencyMs)

                if !activeOverlays0.isEmpty && cd.overlaysRelevantProb < 0.30 {
                    overlay.clearAnnotations()
                    DiagnosticsLog.log("Clef0.8B auto-pruned stale overlays (prob=\(Int(cd.overlaysRelevantProb * 100))%)")
                }

                // Zero-Qwen4 Fast Path A: Dismiss Overlays
                if cd.route == "dismiss_overlays" && cd.routeConfidence >= 0.68 {
                    overlay.clearAnnotations()
                    overlay.hideCursor()
                    harness.completeActiveSession()
                    telemetry.mode = .idle
                    telemetry.statusMessage = "✓ Cleared overlays"
                    overlay.updateTelemetry(telemetry)
                    await brain.recordOutcome(command: command, outcome: "Cleared overlays")
                    return
                }

                // Zero-Qwen4 Fast Path B: Direct visible click/point on clear OCR/AX match
                let lowerCmd = command.lowercased()
                let wantsSimpleClickOrPoint = (lowerCmd.hasPrefix("click ") || lowerCmd.hasPrefix("point ") || lowerCmd.hasPrefix("show me ") || lowerCmd.hasPrefix("press "))
                    && !lowerCmd.contains(" and ") && !lowerCmd.contains(" then ")
                if cd.route == "in_current_window" && cd.routeConfidence >= 0.62 && cd.targetVisibleProb >= 0.60 && wantsSimpleClickOrPoint {
                    let uiCandidates = Self.buildUICandidates(command: command, axSnap: axSnap0, vision: vision0)
                    if !uiCandidates.isEmpty,
                       let pick = await clefVision.selectCandidate(
                           command: command,
                           activeApp: axSnap0.appName,
                           candidates: uiCandidates,
                           image: (freshFrame0 ?? cachedFrame0)?.cgImage
                       ), let matched = pick.matchedCandidate, pick.probability >= 0.76,
                       case let .uiElement(label, axID, quartzFrame) = matched.payload {
                        let isPointOnly = lowerCmd.hasPrefix("point ") || lowerCmd.hasPrefix("show me ")
                        let normCenter = display.normalizedPoint(fromQuartz: CGPoint(x: quartzFrame.midX, y: quartzFrame.midY))
                        let normBox = display.normalizedBox(fromQuartz: quartzFrame).map(Double.init)
                        let fastDecision = AgentDecision(
                            action: isPointOnly ? .point : .click,
                            done: true, refine: false, targetId: axID,
                            x: Double(normCenter.x), y: Double(normCenter.y),
                            box: normBox, speak: label
                        )
                        let report = await cursorDriver.execute(
                            decision: fastDecision,
                            display: display,
                            axInspector: axInspector,
                            appRegistry: appRegistry,
                            overlay: overlay,
                            sourceBundleID: sourceBundle0,
                            dryRun: telemetry.dryRunMode
                        )
                        let elapsed = CFAbsoluteTimeGetCurrent() - cmdStart
                        harness.completeActiveSession()
                        telemetry.clefStatus = "ui \(Int(cd.latencyMs + pick.totalMs))ms"
                        telemetry.mode = .idle
                        telemetry.statusMessage = String(format: "✓ %@ (%.1fs)", label, elapsed)
                        overlay.updateTelemetry(telemetry)
                        await brain.recordOutcome(command: command, outcome: report)
                        scheduleCursorAutoHide()
                        return
                    }
                }

                // Direct Tier 2 visual explainer
                if cd.route == "explain_overlay" && cd.routeConfidence >= 0.72 {
                    harness.completeActiveSession()
                    telemetry.mode = .thinkingDeep
                    telemetry.statusMessage = "Analyzing screen to explain…"
                    overlay.updateTelemetry(telemetry)
                    launchSystem2(
                        prompt: command,
                        axSnap: axSnap0,
                        visionAnalysis: vision0,
                        sourceBundleID: sourceBundle0,
                        fallbackFrame: freshFrame0 ?? cachedFrame0
                    )
                    return
                }
            }

            // 2. Agent Harness v1 Continuous Loop (supports 1-step clicks AND 150-step games/3D workflows with memory,
            //    40px-aligned pure-vision captures, 1:1 inspect_region zoom, two-layer human settling, and stale-frame invalidation!)
            @MainActor final class StaleObservationFlag {
                var triggered = false
                var idChanged = false
                var reason = ""
            }
            var clearRegionAfterThisStep = false
            var staleRestartsForCurrentState = 0

            while session.stepCount < session.stepBudget {
                if Task.isCancelled || cursorDriver.isAbortRequested { return }
                session.stepCount += 1
                let step = session.stepCount

                let curDisplay = screenWatcher.currentDisplayGeometry()
                let isFirstStep = (step == 1 && !didFastSwitch && !isResumedSession)
                let wantsPureSwitchStep1: Bool = {
                    guard isFirstStep, let cd = clefDecision else { return false }
                    return cd.route == "switch_app" && cd.routeConfidence >= 0.65
                }()
                // Pure-Vision Active-Window Capture: always screenshot the active app window directly (~15ms, ZERO AX crawl, ZERO OCR wait!)
                // unless Step 1 is a high-confidence off-screen app switch!
                let useActiveCrop = (!wantsPureSwitchStep1)
                let curAX = isFirstStep
                    ? axSnap0
                    : axInspector.captureSnapshot(display: curDisplay, timeBudgetMs: 3.0, maxElements: 0)
                let curBundleID = curAX.bundleID.isEmpty ? nil : curAX.bundleID
                session.syncActiveApp(curAX.appName)

                let curFrame: ScreenFrameSnapshot?
                let curVision: VisionAnalysis? = nil
                let curWasFresh: Bool
                if !useActiveCrop {
                    curFrame = freshFrame0 ?? cachedFrame0
                    curWasFresh = wasFresh0
                } else {
                    let stepPrefix = session.isLongRunning ? "Step \(step) · " : ""
                    telemetry.statusMessage = "\(stepPrefix)Looking at \(curAX.appName)…"
                    overlay.updateTelemetry(telemetry)
                    // If the last action pressed a global launcher hotkey (e.g. cmd+space Spotlight), capture FULL SCREEN so overlays aren't cropped!
                    let captureWindowFrame: CGRect? = session.forceFullScreenNextStep ? nil : curAX.windowFrame
                    let captureRegion: CGRect? = session.forceFullScreenNextStep ? nil : session.activeInspectRegionQuartz
                    session.forceFullScreenNextStep = false
                    // Fast ~15ms Pure-Vision screenshot of the exact active app window (ZERO bleed, 40px-aligned <=1280px!)
                    curFrame = screenWatcher.captureActiveWindowSnapshot(
                        windowFrame: captureWindowFrame,
                        overrideRegionQuartz: captureRegion
                    )
                    curWasFresh = true
                }

                let curAppProfile = appRegistry.compactPromptSummary()
                let stepThink: String = useActiveCrop ? "low" : "off"
                let includeImage: Bool = !wantsPureSwitchStep1

                // Capture <0.3ms baseline signature matching the exact frame we're handing to Inkling
                // so our Layer 2 Human Eye Watchdog can abort & re-observe if a slow page paints mid-thought!
                let thinkRegion = session.activeInspectRegionQuartz ?? curAX.windowFrame
                let thinkBaseSig = includeImage ? screenWatcher.captureRegionLumaSignature(regionQuartz: thinkRegion) : nil
                let thinkBaseIdentity = "\(curAX.appName)|\(curAX.windowTitle)"

                let stepPrefix = session.isLongRunning ? "Step \(step) · " : ""
                telemetry.mode = useActiveCrop ? .multiStep : .thinkingFast
                telemetry.statusMessage = useActiveCrop
                    ? "\(stepPrefix)Thinking in \(curAX.appName)…"
                    : "Working on “\(command.prefix(44))”…"
                overlay.updateTelemetry(telemetry)
                DiagnosticsLog.log("OBS[\(step)/\(session.stepBudget)] app=\(curAX.appName) win=\"\(curAX.windowTitle.prefix(45))\" zoomed=\(session.activeInspectRegionQuartz != nil) pureVision=true")

                let turnCtx = session.buildTurnContext(
                    useActiveCrop: useActiveCrop,
                    clefDeepProb: clefDecision?.needsDeepThinkingProb ?? 0.0
                )

                do {
                    let staleFlag = StaleObservationFlag()
                    let activeOverlaysNow = overlay.activeAnnotations()
                    let decideTask = Task {
                        try await self.brain.decideNextStep(
                            harnessContext: turnCtx,
                            thinkLevel: stepThink,
                            axSnapshot: curAX,
                            visionAnalysis: curVision,
                            appProfileSummary: curAppProfile,
                            activeOverlays: activeOverlaysNow,
                            clefHint: (!useActiveCrop) ? clefDecision : nil,
                            freshFrame: curFrame,
                            frameWasFreshlyCaptured: curWasFresh,
                            includeImage: includeImage,
                            onThinkingUpdate: { snippet in
                                Task { @MainActor in
                                    if self.telemetry.mode == .multiStep || self.telemetry.mode == .thinkingFast {
                                        self.telemetry.statusMessage = "\(stepPrefix)\(curAX.appName): \(snippet)"
                                        self.overlay.updateTelemetry(self.telemetry)
                                    }
                                }
                            }
                        )
                    }

                    // Layer 2 — Human Eye Watchdog (Mid-Thinking Stale-Frame Invalidation, 0% GPU @ ~6 Hz):
                    // If a slow web page or modal finishes painting (diff >= 0.055) OR the frontmost app switches
                    // while Inkling is mid-thought, cancel the stale inference and re-observe fresh pixels!
                    // (Never abort on diff=0.000 tab-title flickers like Chrome's " - Audio playing" sound badge!)
                    let staleWatchdog: Task<Void, Never>? = (includeImage && staleRestartsForCurrentState < 2 && thinkBaseSig != nil)
                        ? Task { @MainActor in
                            while !Task.isCancelled {
                                try? await Task.sleep(nanoseconds: 180_000_000)
                                if Task.isCancelled || self.cursorDriver.isAbortRequested { return }
                                let curSig = self.screenWatcher.captureRegionLumaSignature(regionQuartz: thinkRegion)
                                let diff = ScreenWatcher.lumaSignatureDiff(thinkBaseSig, curSig)
                                let curId = self.axInspector.currentWindowIdentity()
                                let appSwitched = ScreenWatcher.isAppSwitch(from: thinkBaseIdentity, to: curId)
                                if diff >= 0.055 || appSwitched {
                                    staleFlag.triggered = true
                                    staleFlag.idChanged = appSwitched
                                    staleFlag.reason = appSwitched
                                        ? "appSwitched=\"\(curId.prefix(48))\" diff=\(String(format: "%.3f", diff))"
                                        : "pixelsChanged diff=\(String(format: "%.3f", diff))"
                                    decideTask.cancel()
                                    return
                                }
                            }
                        }
                        : nil

                    var decision: AgentDecision
                    var metrics: LatencyMetrics
                    var usedDisplay: DisplayGeometry
                    var stepThinking: String
                    var stepRawJSON: String
                    do {
                        (decision, metrics, usedDisplay, stepThinking, stepRawJSON) = try await withTaskCancellationHandler(
                            operation: { try await decideTask.value },
                            onCancel: {
                                decideTask.cancel()
                                staleWatchdog?.cancel()
                            }
                        )
                        staleWatchdog?.cancel()
                    } catch {
                        staleWatchdog?.cancel()
                        if staleFlag.triggered && !Task.isCancelled && !cursorDriver.isAbortRequested {
                            staleRestartsForCurrentState += 1
                            session.stepCount -= 1
                            DiagnosticsLog.log("STALE_FRAME_ABORT step=\(step) retry=\(staleRestartsForCurrentState)/2 (\(staleFlag.reason)) -> settling & re-observing fresh screen!")
                            RunRecorder.shared.recordEvent(type: "stale_frame_abort", step: step, detail: staleFlag.reason)
                            telemetry.statusMessage = "\(stepPrefix)Page updated — looking again…"
                            overlay.updateTelemetry(telemetry)
                            let settleRegion = staleFlag.idChanged ? curAX.windowFrame : thinkRegion
                            let settleBaseSig = (settleRegion == thinkRegion) ? thinkBaseSig : nil
                            if staleFlag.idChanged, let z = session.activeInspectRegionQuartz, (z.width < 550 || z.height < 280) {
                                session.clearInspectRegion()
                            }
                            let settleRes = await screenWatcher.waitForWindowToSettle(
                                regionQuartz: settleRegion,
                                preActionSignature: settleBaseSig,
                                preWindowIdentity: thinkBaseIdentity,
                                currentWindowIdentity: { [axInspector] in axInspector.currentWindowIdentity() },
                                initialWaitMs: 180,
                                maxSettleMs: 1800,
                                quietPeriodMs: 220,
                                shouldCancel: { [cursorDriver] in cursorDriver.isAbortRequested }
                            )
                            DiagnosticsLog.log(String(format: "STALE_FRAME_SETTLED waited=%dms diff=%.3f titleChanged=%@", settleRes.waitedMs, settleRes.diffFromPre, settleRes.titleChanged ? "true" : "false"))
                            continue
                        }
                        throw error
                    }
                    try Task.checkCancellation()

                    if step == 1 { telemetry.lastSys1 = metrics } else { telemetry.lastSys2 = metrics }
                    telemetry.cacheStatus = await brain.cacheStatusDescription()

                    // Persist agent-updated plan, working memory, think mode, and clear_region flags
                    session.applyAgentStateUpdates(from: decision)
                    if let p = decision.plan, !p.isEmpty {
                        DiagnosticsLog.log("HARNESS_PLAN step=\(step) plan=\"\(p)\"")
                    }
                    if let m = decision.memory, !m.isEmpty {
                        DiagnosticsLog.log("HARNESS_MEM step=\(step) mem=\"\(m)\"")
                    }

                    // Helper to record annotated Flight Recorder frame for this step (0 ms hot-path overhead!)
                    let recordVisualStep: (AgentDecision, CGPoint?, CGPoint?, CGRect?) -> Void = { dec, qPt, qEnd, qBox in
                        RunRecorder.shared.recordStep(
                            step: step,
                            appName: curAX.appName,
                            windowTitle: curAX.windowTitle,
                            zoomed: session.activeInspectRegionQuartz != nil,
                            frame: curFrame,
                            display: usedDisplay,
                            decision: dec,
                            thinking: stepThinking,
                            rawJSON: stepRawJSON,
                            metrics: metrics,
                            targetQuartzPoint: qPt,
                            endQuartzPoint: qEnd,
                            targetQuartzRect: qBox
                        )
                    }

                    // Handle multi-card visual explanation handoff
                    if decision.action == .explain {
                        harness.completeActiveSession()
                        let expPrompt = decision.explainPrompt?.isEmpty == false ? decision.explainPrompt! : command
                        let anchorPt: CGPoint = {
                            if let mx = decision.x, let my = decision.y, (mx > 0 || my > 0) {
                                return usedDisplay.quartzPoint(fromModelX: mx, y: my)
                            }
                            return CGPoint(x: usedDisplay.quartzBounds.midX, y: usedDisplay.quartzBounds.midY)
                        }()
                        recordVisualStep(decision, anchorPt, nil, nil)
                        overlay.setAnnotations([
                            OverlayAnnotation(
                                tag: "thinking",
                                anchorQuartzPoint: anchorPt,
                                title: "Helldive Thinking...",
                                body: decision.speak ?? "Analyzing screen...",
                                sourceBundleID: curBundleID,
                                isThinkingPlaceholder: true
                            )
                        ])
                        runLayoutSolve(forceRefreshAX: true)
                        telemetry.mode = .thinkingDeep
                        telemetry.statusMessage = "Planning visual overlay..."
                        overlay.updateTelemetry(telemetry)
                        let richAX = axInspector.captureSnapshot(display: curDisplay, timeBudgetMs: 25.0, maxElements: 40)
                        launchSystem2(
                            prompt: expPrompt,
                            axSnap: richAX,
                            visionAnalysis: curVision,
                            sourceBundleID: curBundleID,
                            fallbackFrame: curFrame
                        )
                        return
                    }

                    // Harness Action A: 1:1 Native Sub-Region Zoom (`inspect_region` / `clear_region`)
                    if decision.action == .inspectRegion || decision.action == .clearRegion {
                        staleRestartsForCurrentState = 0
                        session.recordExecutedActionSignature(for: decision)
                        let isFullFrameBox: Bool = {
                            guard let box = decision.box, box.count == 4 else { return true }
                            let maxW = Double(usedDisplay.imagePixelSize?.width ?? 1000.0)
                            let maxH = Double(usedDisplay.imagePixelSize?.height ?? 1000.0)
                            return box[0] <= maxW * 0.03 && box[1] <= maxH * 0.03 && box[2] >= maxW * 0.97 && box[3] >= maxH * 0.97
                        }()
                        let isZoomOutRequest = (decision.action == .clearRegion) || (decision.clearRegion == true) || isFullFrameBox
                        if isZoomOutRequest {
                            recordVisualStep(decision, nil, nil, nil)
                            session.clearInspectRegion()
                            let label = decision.speak ?? "Viewing full active window"
                            DiagnosticsLog.log("HARNESS_ZOOM cleared (viewing active window)")
                            telemetry.statusMessage = "\(stepPrefix)\(label)"
                            overlay.updateTelemetry(telemetry)
                            session.recordStep("\(label) [view_window]")
                            session.recordActionEffect(action: .inspectRegion, pixelDiff: nil, note: "viewing_active_window")
                        } else if let box = decision.box, let rect = usedDisplay.quartzRect(fromModelBox: box) {
                            recordVisualStep(decision, nil, nil, rect)
                            let sticky = decision.stickyRegion ?? true
                            session.setInspectRegion(rect, appName: curAX.appName)
                            clearRegionAfterThisStep = !sticky
                            let label = decision.speak ?? "Zooming in on region"
                            DiagnosticsLog.log("HARNESS_ZOOM rect=(\(Int(rect.minX)),\(Int(rect.minY)) \(Int(rect.width))x\(Int(rect.height))) sticky=\(sticky)")
                            overlay.showHighlight(quartzRect: rect, duration: 1.6)
                            telemetry.statusMessage = "\(stepPrefix)\(label)"
                            overlay.updateTelemetry(telemetry)
                            session.recordStep("\(label) [inspect_region in \(curAX.appName)]")
                            session.recordActionEffect(action: .inspectRegion, pixelDiff: nil, note: "zoomed_in_1to1")
                        } else {
                            recordVisualStep(decision, nil, nil, nil)
                            session.clearInspectRegion()
                            session.recordActionEffect(action: .inspectRegion, pixelDiff: nil, note: "cleared_region")
                        }
                        continue
                    }

                    // Harness Action B: Zero-GPU Pixel-Change Watcher (`wait_for_change` — e.g. opponent's chess move!)
                    if decision.action == .waitForChange {
                        staleRestartsForCurrentState = 0
                        let watchRect: CGRect? = {
                            if let box = decision.box, let r = usedDisplay.quartzRect(fromModelBox: box) {
                                return r
                            }
                            return session.activeInspectRegionQuartz ?? curAX.windowFrame
                        }()
                        recordVisualStep(decision, nil, nil, watchRect)
                        let timeout = decision.timeoutSeconds ?? 12.0
                        let label = decision.speak ?? "Waiting for change…"
                        telemetry.mode = .multiStep
                        telemetry.statusMessage = "\(stepPrefix)\(label)"
                        overlay.updateTelemetry(telemetry)
                        if let r = watchRect {
                            overlay.showHighlight(quartzRect: r, duration: 1.2)
                        }
                        let waitRes = await screenWatcher.waitForPixelChange(
                            regionQuartz: watchRect,
                            timeoutSeconds: timeout,
                            shouldCancel: { [cursorDriver] in cursorDriver.isAbortRequested }
                        )
                        if Task.isCancelled || cursorDriver.isAbortRequested { return }
                        session.recentClicksByApp[curAX.appName] = []
                        let effectNote = waitRes.changed
                            ? String(format: "waited_for_change: CHANGED (diff=%.3f) after %dms", waitRes.diff, waitRes.waitedMs)
                            : String(format: "waited_for_change: TIMEOUT after %dms (no pixel change)", waitRes.waitedMs)
                        DiagnosticsLog.log("HARNESS_WAIT_CHANGE \(effectNote)")
                        RunRecorder.shared.recordEffect(step: step, action: "wait_for_change", diff: waitRes.diff, settleMs: waitRes.waitedMs, titleChanged: false)
                        session.recordStep("\(label) [wait_for_change \(waitRes.waitedMs)ms]")
                        session.recordActionEffect(action: .waitForChange, pixelDiff: waitRes.diff, note: effectNote)
                        continue
                    }

                    // Optional 1:1 Foveated Zoom Refinement before clicking tiny targets (e.g. tab close X or Blender icon)!
                    if decision.refine == true,
                       [.click, .doubleClick, .rightClick, .middleClick].contains(decision.action),
                       let mx = decision.x, let my = decision.y {
                        let roughPt = usedDisplay.quartzPoint(fromModelX: mx, y: my)
                        if let crop = screenWatcher.captureFoveatedCrop(aroundQuartz: roughPt, cropSizePx: 480) {
                            telemetry.statusMessage = "\(stepPrefix)Zooming 1:1 on target..."
                            overlay.updateTelemetry(telemetry)
                            let desc = decision.speak?.isEmpty == false ? decision.speak! : command
                            if let refinedPt = await brain.refinePointInCrop(
                                targetDescription: desc,
                                cropBase64: crop.jpegBase64,
                                cropQuartzBounds: crop.cropQuartzBounds,
                                cropPixelSize: 480
                            ) {
                                let pxRefined = usedDisplay.modelPoint(fromQuartz: refinedPt)
                                decision = AgentDecision(
                                    action: decision.action, done: decision.done, refine: false,
                                    targetId: nil, app: decision.app, button: decision.button,
                                    modifiers: decision.modifiers,
                                    x: Double(pxRefined.x), y: Double(pxRefined.y),
                                    endX: decision.endX, endY: decision.endY,
                                    box: decision.box, text: decision.text, key: decision.key,
                                    keys: decision.keys, thenKeys: decision.thenKeys,
                                    scrollDirection: decision.scrollDirection,
                                    scrollDeltaY: decision.scrollDeltaY, scrollDeltaX: decision.scrollDeltaX,
                                    windowPreset: decision.windowPreset,
                                    dismissOverlays: decision.dismissOverlays,
                                    speak: decision.speak, explainPrompt: decision.explainPrompt,
                                    timeoutSeconds: decision.timeoutSeconds,
                                    stickyRegion: decision.stickyRegion, clearRegion: decision.clearRegion,
                                    plan: decision.plan, memory: decision.memory, think: decision.think
                                )
                            }
                        }
                    }

                    // Skip redundant focus_app ONLY if the resolved target app is literally the already-active app!
                    if decision.action == .focusApp,
                       let rawTarget = decision.app?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !rawTarget.isEmpty,
                       (decision.thenKeys?.isEmpty ?? true) {
                        let resolved = appRegistry.resolveApp(matching: rawTarget)
                        let isAlreadyActive: Bool = {
                            if let resolved {
                                if !curAX.bundleID.isEmpty && resolved.bundleID == curAX.bundleID {
                                    return true
                                }
                                return resolved.name.lowercased() == curAX.appName.lowercased()
                            }
                            return rawTarget.lowercased() == curAX.appName.lowercased()
                        }()
                        if isAlreadyActive {
                            DiagnosticsLog.log("SKIP_REDUNDANT_FOCUS already in \(curAX.appName) (requested=\"\(rawTarget)\")")
                            session.recordStep("already_in:\(curAX.appName)")
                            continue
                        }
                    }

                    // Anti-double-toggle guard for short commands (prevents Play -> Pause undo bugs while allowing multi-move games!)
                    let lowerGoal = command.lowercased()
                    let allowsRepeatClick = session.isLongRunning || lowerGoal.contains("twice") || lowerGoal.contains("again")
                        || lowerGoal.contains("times") || lowerGoal.contains("next")
                        || lowerGoal.contains("previous") || lowerGoal.contains("more")
                        || lowerGoal.contains("back")
                    if !allowsRepeatClick, decision.action == .click, (decision.thenKeys?.isEmpty ?? true),
                       let nx = decision.x, let ny = decision.y,
                       let prevClicks = session.recentClicksByApp[curAX.appName],
                       prevClicks.contains(where: { hypot($0.x - nx, $0.y - ny) < 22.0 }) {
                        DiagnosticsLog.log("SKIP_DUPLICATE_CLICK already clicked near (\(Int(nx)),\(Int(ny))) in \(curAX.appName)")
                        let elapsed = CFAbsoluteTimeGetCurrent() - cmdStart
                        harness.completeActiveSession()
                        telemetry.mode = .idle
                        telemetry.statusMessage = String(format: "✓ Done (%.1fs)", elapsed)
                        overlay.updateTelemetry(telemetry)
                        scheduleCursorAutoHide()
                        return
                    }

                    telemetry.mode = .acting
                    let actionSummary = decision.speak?.isEmpty == false ? decision.speak! : decision.action.rawValue
                    telemetry.statusMessage = "\(stepPrefix)\(actionSummary)"
                    overlay.updateTelemetry(telemetry)

                    // Record visual Flight Recorder frame with exact crosshair / drag arrow / box overlay!
                    let recPt: CGPoint? = {
                        if let mx = decision.x, let my = decision.y, (mx > 0 || my > 0) {
                            return usedDisplay.quartzPoint(fromModelX: mx, y: my)
                        }
                        return nil
                    }()
                    let recEndPt: CGPoint? = {
                        if decision.action == .drag, let ex = decision.endX, let ey = decision.endY {
                            return usedDisplay.quartzPoint(fromModelX: ex, y: ey)
                        }
                        return nil
                    }()
                    let recBox: CGRect? = decision.box.flatMap { usedDisplay.quartzRect(fromModelBox: $0) }
                    recordVisualStep(decision, recPt, recEndPt, recBox)

                    // Capture fast (<0.5 ms) pre-action RGB signatures (active window + 190x190pt patch right around click!)
                    // so Layer 1 settling detects BOTH full-page paints AND single-square chess highlights!
                    let isAppSwitch = (decision.action == .focusApp)
                    let effectRegion: CGRect? = isAppSwitch ? nil : (session.activeInspectRegionQuartz ?? curAX.windowFrame)
                    let localClickRegion: CGRect? = {
                        guard let pt = recPt, [.click, .doubleClick, .rightClick, .middleClick].contains(decision.action) else { return nil }
                        return CGRect(x: pt.x - 95, y: pt.y - 95, width: 190, height: 190)
                    }()
                    let preActionSig = screenWatcher.captureRegionLumaSignature(regionQuartz: effectRegion)
                    let preLocalSig = localClickRegion.flatMap { screenWatcher.captureRegionLumaSignature(regionQuartz: $0, cols: 16, rows: 16) }
                    let preWindowIdentity = "\(curAX.appName)|\(curAX.windowTitle)"

                    let _ = await cursorDriver.execute(
                        decision: decision,
                        display: usedDisplay,
                        axInspector: axInspector,
                        appRegistry: appRegistry,
                        overlay: overlay,
                        sourceBundleID: curBundleID,
                        dryRun: telemetry.dryRunMode
                    )
                    staleRestartsForCurrentState = 0
                    if [.type, .key, .scroll, .drag].contains(decision.action) {
                        session.recentClicksByApp[curAX.appName] = []
                    }

                    let normTag: String = {
                        if let nx = decision.x, let ny = decision.y {
                            if let ex = decision.endX, let ey = decision.endY, decision.action == .drag {
                                return " (\(Int(nx)),\(Int(ny)))->(\(Int(ex)),\(Int(ey)))"
                            }
                            return " (\(Int(nx)),\(Int(ny)))"
                        }
                        return ""
                    }()
                    session.recordExecutedActionSignature(for: decision)
                    session.recordStep("\(actionSummary) [\(decision.action.rawValue)\(normTag) in \(curAX.appName)]")
                    // Record clean human summary ONLY (never raw 6K Quartz pixels, which previously leaked 1642,332 into 0..1000 coords!)
                    await brain.recordOutcome(command: session.originalGoal, outcome: "\(actionSummary) in \(curAX.appName)")

                    if clearRegionAfterThisStep {
                        session.clearInspectRegion()
                        clearRegionAfterThisStep = false
                    }

                    if decision.action == .annotate {
                        runLayoutSolve(forceRefreshAX: true)
                    }

                    if cursorDriver.isAbortRequested { return }

                    // Stop loop ONLY when the model explicitly sets done=true (or emits a terminal action).
                    let isDoneFlag = decision.done ?? (decision.action == .point || decision.action == .hover)
                    let likelyNeedsFollowup: Bool = {
                        guard decision.action == .focusApp && (decision.thenKeys?.isEmpty ?? true) else { return false }
                        let lc = command.lowercased()
                        let pureSwitch = (lc.hasPrefix("open ") || lc.hasPrefix("focus ") || lc.hasPrefix("switch to "))
                            && lc.split(separator: " ").count <= 3
                        return !pureSwitch
                    }()

                    if decision.action == .done || decision.action == .annotate || decision.action == .dismissOverlays || (isDoneFlag && !likelyNeedsFollowup) {
                        let elapsed = CFAbsoluteTimeGetCurrent() - cmdStart
                        harness.completeActiveSession()
                        telemetry.mode = .idle
                        telemetry.statusMessage = String(format: "✓ %@ (%.1fs)", actionSummary, elapsed)
                        overlay.updateTelemetry(telemetry)
                        scheduleCursorAutoHide()
                        return
                    }

                    // Layer 1 — Human-Style Reactive Visual Settling (NO dumb fixed sleeps!):
                    // - Fast local UI clicks settle & return in ~220-260ms.
                    // - Web navigations (title changed OR pixels actively painting) wait until the new page renders & stops moving!
                    // - Static / missed clicks exit fast at `initialWaitMs` without stalling!
                    let settle = HarnessSession.settleWindowMs(for: decision)
                    let settleRes = await screenWatcher.waitForWindowToSettle(
                        regionQuartz: effectRegion,
                        preActionSignature: preActionSig,
                        localRegionQuartz: localClickRegion,
                        preLocalSignature: preLocalSig,
                        preWindowIdentity: preWindowIdentity,
                        currentWindowIdentity: { [axInspector] in axInspector.currentWindowIdentity() },
                        initialWaitMs: settle.maxMs,
                        maxSettleMs: 2600,
                        quietPeriodMs: 190,
                        shouldCancel: { [cursorDriver] in cursorDriver.isAbortRequested }
                    )
                    if Task.isCancelled || cursorDriver.isAbortRequested { return }

                    // Feed free post-action visual diff into Harness for next turn!
                    let newIdTag = settleRes.titleChanged ? " newWin=\"\(settleRes.newIdentity.prefix(48))\"" : ""
                    RunRecorder.shared.recordEffect(
                        step: step,
                        action: decision.action.rawValue,
                        diff: settleRes.diffFromPre,
                        settleMs: settleRes.waitedMs,
                        titleChanged: settleRes.titleChanged,
                        newIdentity: settleRes.newIdentity
                    )
                    if decision.action == .focusApp {
                        DiagnosticsLog.log(String(format: "ACTION_EFFECT step=%d action=focus_app diff=%.4f settle=%dms titleChanged=%@%@", step, settleRes.diffFromPre, settleRes.waitedMs, settleRes.titleChanged ? "true" : "false", newIdTag))
                        session.recordActionEffect(action: .focusApp, pixelDiff: nil, note: "focused:\(decision.app ?? curAX.appName)")
                    } else if decision.action == .wait {
                        session.recordActionEffect(action: .wait, pixelDiff: nil, note: "waited")
                    } else {
                        let diff = settleRes.diffFromPre
                        let localDiff = settleRes.localDiffFromPre
                        DiagnosticsLog.log(String(format: "ACTION_EFFECT step=%d action=%@ diff=%.4f local=%.4f settle=%dms titleChanged=%@%@", step, decision.action.rawValue, diff, localDiff, settleRes.waitedMs, settleRes.titleChanged ? "true" : "false", newIdTag))
                        if settleRes.titleChanged && diff < 0.0025 && localDiff < 0.015 {
                            session.recordActionEffect(action: decision.action, pixelDiff: nil, note: "page_navigated")
                        } else {
                            session.recordActionEffect(action: decision.action, pixelDiff: diff, localDiff: localDiff)
                        }
                        // Only record into anti-double-toggle guard if the click ACTUALLY changed pixels (never block retrying a missed NO_CHANGE click!)
                        if decision.action == .click, (diff >= 0.0025 || localDiff >= 0.015 || settleRes.titleChanged), let nx = decision.x, let ny = decision.y {
                            session.recentClicksByApp[curAX.appName, default: []].append((nx, ny))
                        }
                        // If we were zoomed into a tiny UI button crop (e.g. Start button) and clicking it caused
                        // a major page transition (diff >= 0.22 or window title changed), auto-zoom back out so the agent sees the new screen/board immediately!
                        if let z = session.activeInspectRegionQuartz, (z.width < 550 || z.height < 280), (diff >= 0.22 || settleRes.titleChanged) {
                            session.clearInspectRegion()
                            DiagnosticsLog.log(String(format: "HARNESS_ZOOM auto-cleared tiny crop after major screen change (diff=%.3f titleChanged=%@)", diff, settleRes.titleChanged ? "true" : "false"))
                        }
                    }
                } catch is CancellationError {
                    return
                } catch {
                    DiagnosticsLog.log("STEP[\(step)/\(session.stepBudget)] ERROR: \(error.localizedDescription)")
                    telemetry.mode = .error
                    telemetry.statusMessage = "Error: \(error.localizedDescription)"
                    overlay.updateTelemetry(telemetry)
                    scheduleCursorAutoHide(after: 3.0)
                    return
                }
            }

            // Budget reached: pause cleanly so user can say "continue" with all memory & plan preserved!
            _ = harness.pauseActiveSession()
            let elapsed = CFAbsoluteTimeGetCurrent() - cmdStart
            telemetry.mode = .paused
            telemetry.statusMessage = String(format: "Paused at step %d (%.0fs) · ⌥Space “continue”", session.stepCount, elapsed)
            overlay.updateTelemetry(telemetry)
            scheduleCursorAutoHide()
        }
    }

    private func launchSystem2(
        prompt: String,
        axSnap: AXSnapshot,
        visionAnalysis: VisionAnalysis?,
        sourceBundleID: String?,
        fallbackFrame: ScreenFrameSnapshot?
    ) {
        activeDeepTask?.cancel()
        activeDeepTask = Task { @MainActor in
            do {
                let (items, metrics, usedDisplay) = try await brain.planOverlayDeep(
                    prompt: prompt,
                    axSnapshot: axSnap,
                    visionAnalysis: visionAnalysis,
                    fallbackFrame: fallbackFrame
                )
                try Task.checkCancellation()

                let annotations: [OverlayAnnotation] = items.enumerated().map { idx, item in
                    var rect: CGRect?
                    var pt: CGPoint?
                    if let tid = item.targetId, !tid.isEmpty, let f = axInspector.elementFrame(for: tid),
                       f.width >= 2, f.height >= 2 {
                        rect = f
                        pt = CGPoint(x: f.midX, y: f.midY)
                    }
                    let anchorNorm: (x: Double, y: Double)? = {
                        if let nx = item.x, let ny = item.y, (nx > 0 || ny > 0) {
                            return (nx, ny)
                        }
                        return nil
                    }()
                    if rect == nil, let b = item.box {
                        rect = usedDisplay.quartzRect(fromNormalizedBox: b, anchorNorm: anchorNorm)
                    }
                    if pt == nil, let an = anchorNorm {
                        pt = usedDisplay.quartzPoint(fromNormalizedX: an.x, y: an.y)
                    }
                    if pt == nil, let r = rect {
                        pt = CGPoint(x: r.midX, y: r.midY)
                    }
                    return OverlayAnnotation(
                        tag: "n\(idx + 1)",
                        anchorQuartzPoint: pt ?? CGPoint(x: usedDisplay.quartzBounds.midX, y: usedDisplay.quartzBounds.midY),
                        highlightQuartzRect: rect,
                        title: item.title,
                        body: item.body,
                        sourceBundleID: sourceBundleID
                    )
                }

                overlay.setAnnotations(annotations)
                runLayoutSolve(forceRefreshAX: true)
                overlay.hideCursor()
                telemetry.lastSys2 = metrics
                telemetry.mode = .idle
                telemetry.statusMessage = String(format: "Placed %d note(s) in %.1fs (layout %.1fms)", annotations.count, metrics.totalMs / 1000.0, telemetry.lastLayoutMs)
                overlay.updateTelemetry(telemetry)
            } catch is CancellationError {
                // Aborted cleanly
            } catch {
                telemetry.mode = .error
                telemetry.statusMessage = "Explainer failed: \(error.localizedDescription)"
                overlay.updateTelemetry(telemetry)
            }
        }
    }

    private func handleInterrupt(mode: AgentMode, message: String) {
        activeCommandTask?.cancel()
        activeDeepTask?.cancel()
        cursorDriver.requestAbort()
        Task { await brain.cancelActiveRequests() }
        overlay.hideCursor()
        if mode == .aborted {
            harness.clearAllSessions()
            overlay.clearAnnotations()
            telemetry.mode = mode
            telemetry.statusMessage = message
        } else if mode == .humanOverride, let paused = harness.pauseActiveSession() {
            telemetry.mode = .paused
            telemetry.statusMessage = "Paused at step \(paused.stepCount) · ⌥Space “resume” or “steer …”"
        } else {
            telemetry.mode = mode
            telemetry.statusMessage = message
        }
        overlay.updateTelemetry(telemetry)
    }

    // MARK: - Passive Clef Watchdog & Candidate Builders

    private func runPassiveOverlayWatchdog(snapshot: ScreenFrameSnapshot) async {
        guard let cgImg = snapshot.cgImage else { return }
        let activeCards = overlay.activeAnnotations().filter { !$0.isThinkingPlaceholder }
        guard !activeCards.isEmpty else { return }
        guard telemetry.mode == .idle || telemetry.mode == .prewarming else { return }

        // Only evaluate cards that have been on screen at least 3 seconds so freshly placed notes aren't pruned prematurely
        let oldestAge = activeCards.map { Date().timeIntervalSince($0.createdAt) }.min() ?? 0
        guard oldestAge >= 3.0 else { return }

        let activeApp = axInspector.currentTargetApplication()?.localizedName ?? "Desktop"
        let titles = activeCards.map(\.title)
        if let keepProb = await clefVision.checkOverlaysStillRelevant(overlayTitles: titles, activeApp: activeApp, image: cgImg),
           keepProb < 0.28 {
            overlay.clearAnnotations()
            telemetry.statusMessage = "Auto-cleared stale overlays (screen changed)"
            overlay.updateTelemetry(telemetry)
        }
    }

    private static func buildUICandidates(
        command: String,
        axSnap: AXSnapshot,
        vision: VisionAnalysis?
    ) -> [ClefCandidate] {
        let stopWords: Set<String> = ["click", "point", "show", "press", "the", "on", "at", "to", "me", "my", "this", "that", "button", "tab", "link", "text"]
        let tokens = command
            .lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 2 && !stopWords.contains($0) }

        var scored: [(score: Int, candidate: ClefCandidate)] = []

        for el in axSnap.elements {
            let lower = el.title.lowercased()
            var s = 0
            for tok in tokens where lower.contains(tok) { s += (lower == tok ? 25 : 12) }
            guard s > 0 else { continue }
            scored.append((s, ClefCandidate(
                id: "ax_\(el.id)",
                description: "\(el.role.replacingOccurrences(of: "AX", with: "")): \(el.title.prefix(40))",
                payload: .uiElement(label: el.title, axID: el.id, quartzFrame: el.quartzFrame)
            )))
        }

        if let boxes = vision?.ocrBoxes {
            for (i, box) in boxes.enumerated() {
                let lower = box.text.lowercased()
                var s = 0
                for tok in tokens where lower.contains(tok) { s += (lower == tok ? 22 : 10) }
                guard s > 0 else { continue }
                scored.append((s, ClefCandidate(
                    id: "ocr_\(i)",
                    description: "Text: \"\(box.text.prefix(40))\"",
                    payload: .uiElement(label: box.text, axID: nil, quartzFrame: box.quartzFrame)
                )))
            }
        }

        return scored
            .sorted { $0.score > $1.score }
            .prefix(10)
            .map(\.candidate)
    }

    // MARK: - Menu Actions

    private func setDryRun(_ enabled: Bool) {
        telemetry.dryRunMode = enabled
        dryRunMenuItem?.state = enabled ? .on : .off
        commandBar.setDryRun(enabled)
        overlay.updateTelemetry(telemetry)
    }

    @objc private func toggleCommandBar() {
        commandBar.toggle()
    }

    @objc private func clearOverlays() {
        overlay.clearAnnotations()
        overlay.hideCursor()
        telemetry.mode = .idle
        telemetry.statusMessage = "Cleared · ⌥Space to command"
        overlay.updateTelemetry(telemetry)
    }

    @objc private func toggleDryRunMenu() {
        setDryRun(!telemetry.dryRunMode)
    }

    @objc private func toggleHUDMenu() {
        let next = (hudMenuItem?.state != .on)
        hudMenuItem?.state = next ? .on : .off
        overlay.setHUDVisible(next)
    }

    private func setDebugMask(_ enabled: Bool) {
        debugMaskMenuItem?.state = enabled ? .on : .off
        commandBar.setShowMask(enabled)
        overlay.setDebugMaskVisible(enabled)
        if enabled {
            runLayoutSolve(forceRefreshAX: true)
        }
    }

    @objc private func toggleDebugMaskMenu() {
        setDebugMask(!overlay.isDebugMaskVisible)
    }

    @objc private func dropSampleCards() {
        let display = screenWatcher.currentDisplayGeometry()
        let b = display.quartzBounds
        let sample = [
            OverlayAnnotation(
                anchorQuartzPoint: CGPoint(x: b.origin.x + b.width * 0.38, y: b.origin.y + b.height * 0.42),
                highlightQuartzRect: CGRect(x: b.origin.x + b.width * 0.35, y: b.origin.y + b.height * 0.40, width: 180, height: 42),
                title: "Non-Occluding Card A",
                body: "Move your mouse near me or type in an editor — I dodge OCR text blocks, your caret, and your cursor automatically."
            ),
            OverlayAnnotation(
                anchorQuartzPoint: CGPoint(x: b.origin.x + b.width * 0.62, y: b.origin.y + b.height * 0.56),
                highlightQuartzRect: CGRect(x: b.origin.x + b.width * 0.59, y: b.origin.y + b.height * 0.54, width: 170, height: 42),
                title: "Non-Occluding Card B",
                body: "Toggle “Mask” in the Command Bar or HD menu to see the live ANE OCR boxes, saliency heat, and mouse exclusion zone."
            ),
        ]
        overlay.setAnnotations(sample)
        runLayoutSolve(forceRefreshAX: true)
        telemetry.statusMessage = String(format: "Placed 2 sample cards (layout %.2f ms)", telemetry.lastLayoutMs)
        overlay.updateTelemetry(telemetry)
    }

    @objc private func forcePrewarm() {
        guard let res = screenWatcher.latestOrFreshSnapshot(forceReencode: true) else {
            telemetry.statusMessage = "No screen frame yet (check Screen Recording permission)"
            overlay.updateTelemetry(telemetry)
            return
        }
        let snap = res.snapshot
        Task { [weak self] in
            guard let self else { return }
            await self.brain.prewarmVisionFrame(snap) { [weak self] prewarming, ms in
                Task { @MainActor in
                    guard let self else { return }
                    self.telemetry.mode = prewarming ? .prewarming : .idle
                    if let ms { self.telemetry.lastPrewarmMs = ms }
                    self.telemetry.cacheStatus = await self.brain.cacheStatusDescription()
                    self.telemetry.statusMessage = prewarming ? "Pre-warming 1280×720 vision KV..." : String(format: "Warmed in %.0f ms", ms ?? 0)
                    self.overlay.updateTelemetry(self.telemetry)
                }
            }
        }
    }

    @objc private func openScreenRecordingSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}
