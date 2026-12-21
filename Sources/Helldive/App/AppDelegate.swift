import AppKit
import Foundation

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private let overlay = OverlayPanelController()
    private let commandBar = CommandBarController()
    private let settingsWindow = SettingsWindowController()
    private let screenWatcher = ScreenWatcher()
    private let axInspector = AccessibilityInspector()
    private let appRegistry = AppFrecencyRegistry()
    private let cursorDriver = CooperativeCursorDriver()
    private let layoutEngine = NonOccludingLayoutEngine()
    private let clefVision = NativeClefVisionEngine()
    private let omlxServer = EmbeddedOMLXServer()
    private let brain = QwenOllamaClient()
    private let harness = AgentHarness()
    private let voiceEngine = VoiceEngine()
    private let speechRouter = SpeechActionRouter()

    private var telemetry = TelemetryState()
    private var activeCommandTask: Task<Void, Never>?
    private var activeCommandGeneration: UInt64 = 0
    private var activeDeepTask: Task<Void, Never>?
    private var activeDeepGeneration: UInt64 = 0
    private var cursorAutoHideTask: Task<Void, Never>?
    private var replyCardAutoDismissTask: Task<Void, Never>?
    private var activeStepUserInterruptHandler: (() -> Void)?
    private var isVoiceModeEnabled: Bool = false
    private var cacheAgeTimer: Timer?
    private var layoutTimer: Timer?
    private var layoutTickCounter: Int = 0
    private var cachedCaretFrame: CGRect?
    private var cachedWindowFrame: CGRect?
    private var voiceModeMenuItem: NSMenuItem?
    private var dryRunMenuItem: NSMenuItem?
    private var hudMenuItem: NSMenuItem?
    private var debugMaskMenuItem: NSMenuItem?
    private var annotationTimerMenuItems: [AnnotationTimerPreset: NSMenuItem] = [:]
    private var soundEffectsMenuItem: NSMenuItem?
    private var brainModeMenuItem: NSMenuItem?
    private var brainConfig: BrainBackendConfig = BrainBackendConfig.load()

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
            await self.applyBrainBackendConfig(self.brainConfig)
        }
    }

    private func applyBrainBackendConfig(_ cfg: BrainBackendConfig) async {
        brainConfig = cfg
        speechRouter.updateBrainConfig(cfg)
        switch cfg.backendKind {
        case .cloud:
            if let urlStr = cfg.baseURL, let url = URL(string: urlStr), let key = cfg.apiKey, let model = cfg.model {
                await omlxServer.stop()
                await brain.configure(
                    baseURL: url,
                    apiKey: key,
                    model: model,
                    backendKind: .cloud,
                    contextWindowTokens: cfg.effectiveContextWindowTokens
                )
                let effortTag = cfg.defaultReasoningEffort ?? "max"
                telemetry.cacheStatus = "CLOUD · \(model) (\(effortTag))"
                telemetry.statusMessage = "Ready (\(model) · \(effortTag)) · ⌥Space type · ⌥⇧V voice"
                brainModeMenuItem?.title = "Brain: Cloud (\(model) · \(effortTag)) - Switch Backend"
                commandBar.setBrainLabel("CLOUD · \(effortTag.uppercased())")
                overlay.updateTelemetry(telemetry)
                return
            }
        case .ollama:
            if let url = URL(string: cfg.effectiveOllamaBaseURLString) {
                let model = cfg.effectiveOllamaModel
                let effortTag = QwenOllamaClient.normalizedOllamaEffortLabel(cfg.effectiveOllamaReasoningEffort, model: model)
                await omlxServer.stop()
                await brain.configure(
                    baseURL: url,
                    apiKey: "ollama",
                    model: model,
                    backendKind: .ollama,
                    contextWindowTokens: cfg.effectiveContextWindowTokens
                )
                let shortModel = model.components(separatedBy: ":").first ?? model
                telemetry.cacheStatus = "OLLAMA · \(model) (\(effortTag))"
                telemetry.statusMessage = "Ready (Ollama \(shortModel) · \(effortTag)) · ⌥Space type · ⌥⇧V voice"
                brainModeMenuItem?.title = "Brain: Local Ollama (\(model) · \(effortTag)) - Switch Backend"
                commandBar.setBrainLabel("OLLAMA · \(effortTag.uppercased())")
                overlay.updateTelemetry(telemetry)
                return
            }
        case .local:
            break
        }

        await brain.configure(
            baseURL: URL(string: "http://127.0.0.1:11436")!,
            apiKey: "helldive-local",
            model: "Inkling-2-Mini-oQ4e-mtp",
            backendKind: .local,
            contextWindowTokens: cfg.effectiveContextWindowTokens
        )
        brainModeMenuItem?.title = "Brain: Local oMLX (Inkling-2-Mini) - Switch Backend"
        commandBar.setBrainLabel("LOCAL · INKLING")
        await omlxServer.startIfNeeded { [weak self] status in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.telemetry.cacheStatus = status
                self.overlay.updateTelemetry(self.telemetry)
            }
        }
        if await omlxServer.isReady() {
            await brain.seedSystemPrefix()
            telemetry.cacheStatus = "oMLX ready"
            telemetry.statusMessage = "Ready (Local Inkling-2-Mini) · ⌥Space type · ⌥⇧V voice"
            overlay.updateTelemetry(telemetry)
        }
    }

    @objc private func toggleBrainBackendMenu() {
        var next = BrainBackendConfig.load()
        let hasCloud = (next.baseURL?.isEmpty == false) && (next.apiKey?.isEmpty == false) && (next.model?.isEmpty == false)
        switch next.backendKind {
        case .cloud:
            next.backend = "ollama"
        case .ollama:
            next.backend = hasCloud ? "cloud" : "local"
        case .local:
            next.backend = hasCloud ? "cloud" : "ollama"
        }
        next.save()
        Task { [weak self] in
            guard let self else { return }
            await self.applyBrainBackendConfig(next)
        }
    }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        overlay.setHUDVisible(true)
        hudMenuItem?.state = .on
        commandBar.show()
        return true
    }

    public func applicationWillTerminate(_ notification: Notification) {
        speechRouter.reset()
        voiceEngine.stop()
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
        item.button?.toolTip = "Helldive - Silent Computer-Use Overlay"

        let menu = NSMenu()
        let cmdItem = NSMenuItem(title: "Open Command Bar (⌥Space)", action: #selector(toggleCommandBar), keyEquivalent: "")
        cmdItem.target = self
        menu.addItem(cmdItem)

        let voiceItem = NSMenuItem(title: "Toggle Voice / Mute Mic (⌥⇧V)", action: #selector(toggleVoiceModeMenu), keyEquivalent: "")
        voiceItem.target = self
        voiceItem.state = .off
        voiceModeMenuItem = voiceItem
        menu.addItem(voiceItem)

        let pauseItem = NSMenuItem(title: "Pause / Resume Actions (⌥⇧P)", action: #selector(togglePauseMenu), keyEquivalent: "")
        pauseItem.target = self
        menu.addItem(pauseItem)

        let resetSessionItem = NSMenuItem(title: "Reset Conversation Context", action: #selector(resetConversationContext), keyEquivalent: "")
        resetSessionItem.target = self
        menu.addItem(resetSessionItem)

        let clearItem = NSMenuItem(title: "Clear Overlays & Drawings (⌥⇧X)", action: #selector(clearOverlays), keyEquivalent: "")
        clearItem.target = self
        menu.addItem(clearItem)

        let timerParent = NSMenuItem(title: "Annotation Timer", action: nil, keyEquivalent: "")
        let timerSubmenu = NSMenu(title: "Annotation Timer")
        let currentPreset = AnnotationTimerPreset.current
        annotationTimerMenuItems.removeAll()
        for preset in AnnotationTimerPreset.allCases {
            let mi = NSMenuItem(title: preset.menuTitle, action: #selector(selectAnnotationTimerPreset(_:)), keyEquivalent: "")
            mi.target = self
            mi.representedObject = preset.rawValue
            mi.state = (preset == currentPreset) ? .on : .off
            timerSubmenu.addItem(mi)
            annotationTimerMenuItems[preset] = mi
        }
        timerParent.submenu = timerSubmenu
        menu.addItem(timerParent)

        let soundItem = NSMenuItem(title: "Tactile Switch Sounds", action: #selector(toggleTactileSoundsMenu), keyEquivalent: "")
        soundItem.target = self
        soundItem.state = TactileSoundEngine.isEnabled ? .on : .off
        soundEffectsMenuItem = soundItem
        menu.addItem(soundItem)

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

        let demoDrawingsItem = NSMenuItem(title: "Drop Sample Screen Drawings", action: #selector(dropSampleDrawings), keyEquivalent: "")
        demoDrawingsItem.target = self
        menu.addItem(demoDrawingsItem)

        let prewarmItem = NSMenuItem(title: "Force Vision Cache Pre-Warm Now", action: #selector(forcePrewarm), keyEquivalent: "")
        prewarmItem.target = self
        menu.addItem(prewarmItem)

        let brainTitle: String = {
            switch brainConfig.backendKind {
            case .cloud:
                return "Brain: Cloud (\(brainConfig.model ?? "cloud")) - Switch Backend"
            case .ollama:
                return "Brain: Local Ollama (\(brainConfig.effectiveOllamaModel)) - Switch Backend"
            case .local:
                return "Brain: Local oMLX (Inkling-2-Mini) - Switch Backend"
            }
        }()
        let brainItem = NSMenuItem(
            title: brainTitle,
            action: #selector(toggleBrainBackendMenu),
            keyEquivalent: ""
        )
        brainItem.target = self
        brainModeMenuItem = brainItem
        menu.addItem(brainItem)

        let settingsItem = NSMenuItem(title: "Settings (API URL & Key)...", action: #selector(openSettingsMenu), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let srPermItem = NSMenuItem(title: "Open Screen Recording Settings...", action: #selector(openScreenRecordingSettings), keyEquivalent: "")
        srPermItem.target = self
        menu.addItem(srPermItem)

        let axPermItem = NSMenuItem(title: "Open Accessibility Settings...", action: #selector(openAccessibilitySettings), keyEquivalent: "")
        axPermItem.target = self
        menu.addItem(axPermItem)

        let micPermItem = NSMenuItem(title: "Open Microphone Settings...", action: #selector(openMicrophoneSettings), keyEquivalent: "")
        micPermItem.target = self
        menu.addItem(micPermItem)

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
        commandBar.onToggleVoiceMode = { [weak self] in
            self?.toggleVoiceMode()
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
        commandBar.onOpenSettings = { [weak self] in
            self?.openSettingsWindow()
        }

        settingsWindow.onSoundEffectsChanged = { [weak self] enabled in
            self?.soundEffectsMenuItem?.state = enabled ? .on : .off
        }

        settingsWindow.onSaveConfig = { [weak self] updated in
            guard let self else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.soundEffectsMenuItem?.state = TactileSoundEngine.isEnabled ? .on : .off
                await self.applyBrainBackendConfig(updated)
                switch updated.backendKind {
                case .cloud:
                    self.telemetry.statusMessage = "Saved API settings · \(updated.model ?? "cloud")"
                case .ollama:
                    self.telemetry.statusMessage = "Saved Local Ollama · \(updated.effectiveOllamaModel)"
                case .local:
                    self.telemetry.statusMessage = "Saved settings · Local oMLX"
                }
                self.overlay.updateTelemetry(self.telemetry)
            }
        }

        cursorDriver.onToggleCommandBar = { [weak self] in
            Task { @MainActor in
                self?.commandBar.toggle()
            }
        }

        cursorDriver.onToggleVoiceMode = { [weak self] in
            Task { @MainActor in
                self?.toggleVoiceMode()
            }
        }

        cursorDriver.onClearOverlays = { [weak self] in
            Task { @MainActor in
                self?.clearOverlays()
            }
        }

        cursorDriver.onTogglePause = { [weak self] in
            Task { @MainActor in
                self?.handleTogglePauseHotkey()
            }
        }

        overlay.onClearAllRequested = { [weak self] in
            self?.clearOverlays()
        }
        overlay.onOpenSettingsRequested = { [weak self] in
            self?.openSettingsWindow()
        }
        overlay.onQuitRequested = { [weak self] in
            self?.quitApp()
        }
        overlay.onToggleCommandBarRequested = { [weak self] in
            self?.commandBar.toggle()
        }
        overlay.onToggleVoiceRequested = { [weak self] in
            self?.toggleVoiceMode()
        }
        overlay.onTogglePauseRequested = { [weak self] in
            self?.handleTogglePauseHotkey()
        }
        overlay.onEmergencyAbortRequested = { [weak self] in
            self?.handleInterrupt(mode: .aborted, message: "Emergency stop (Esc×2)")
        }

        voiceEngine.onStateChanged = { [weak self] state, message in
            guard let self else { return }
            switch state {
            case .off:
                self.isVoiceModeEnabled = false
                self.voiceModeMenuItem?.state = .off
                self.commandBar.setVoiceActive(false)
                self.telemetry.voiceActive = false
                self.telemetry.voiceListening = false
                self.telemetry.voiceTranscript = ""
                if self.telemetry.mode == .idle && !self.telemetry.statusMessage.hasPrefix("Mic muted · finishing") {
                    self.telemetry.statusMessage = "Mic muted · ⌥Space type · ⌥⇧V voice"
                }
            case .loadingModels:
                self.commandBar.setVoiceActive(true)
                self.telemetry.voiceActive = true
                self.telemetry.voiceListening = false
                self.telemetry.statusMessage = message
            case .ready:
                self.isVoiceModeEnabled = true
                self.voiceModeMenuItem?.state = .on
                self.commandBar.setVoiceActive(true)
                self.telemetry.voiceActive = true
                self.telemetry.voiceListening = false
                self.telemetry.voiceTranscript = ""
                if self.telemetry.mode == .idle {
                    self.telemetry.statusMessage = message
                }
            case .listening:
                self.telemetry.voiceActive = true
                self.telemetry.voiceListening = true
            case .transcribing:
                self.telemetry.voiceActive = true
                self.telemetry.voiceListening = true
                if self.telemetry.voiceTranscript.isEmpty {
                    self.telemetry.voiceTranscript = "…"
                }
            case .error:
                self.isVoiceModeEnabled = false
                self.voiceModeMenuItem?.state = .off
                self.commandBar.setVoiceActive(false)
                self.telemetry.voiceActive = false
                self.telemetry.voiceListening = false
                self.telemetry.voiceTranscript = ""
                self.telemetry.mode = .error
                self.telemetry.statusMessage = message
            }
            self.overlay.updateTelemetry(self.telemetry)
        }

        speechRouter.isAgentBusyProvider = { [weak self] in
            guard let self else { return false }
            return self.activeCommandTask != nil || self.activeDeepTask != nil
        }

        speechRouter.onImmediateBargeIn = { [weak self] abort, reason in
            guard let self else { return }
            self.handleVoiceBargeIn(abort: abort, reason: reason)
        }

        speechRouter.onProactiveActionChunk = { [weak self] chunk, isContinuation in
            guard let self else { return }
            self.handleVoiceActionChunk(
                chunk,
                asrMs: 0,
                isProactive: true,
                isSameUtteranceContinuation: isContinuation,
                isCorrection: false
            )
        }

        speechRouter.onFinalActionChunk = { [weak self] chunk, asrMs, isContinuation, isCorrection in
            guard let self else { return }
            self.handleVoiceActionChunk(
                chunk,
                asrMs: asrMs,
                isProactive: false,
                isSameUtteranceContinuation: isContinuation,
                isCorrection: isCorrection
            )
        }

        voiceEngine.onSpeechStarted = { [weak self] utteranceID in
            guard let self else { return }
            self.speechRouter.beginUtterance(id: utteranceID)
            self.telemetry.voiceListening = true
            self.telemetry.voiceTranscript = ""
            self.overlay.updateTelemetry(self.telemetry)
        }

        voiceEngine.onPartialTranscript = { [weak self] utteranceID, partial in
            guard let self else { return }
            self.telemetry.voiceListening = true
            self.telemetry.voiceTranscript = partial
            self.overlay.updateTelemetry(self.telemetry)
            self.speechRouter.handlePartial(utteranceID: utteranceID, transcript: partial)
        }

        voiceEngine.onFinalUtterance = { [weak self] utteranceID, utterance, asrMs in
            guard let self else { return }
            self.telemetry.voiceListening = false
            self.telemetry.voiceTranscript = ""
            self.overlay.updateTelemetry(self.telemetry)
            self.speechRouter.handleFinal(utteranceID: utteranceID, transcript: utterance, asrMs: asrMs)
        }

        voiceEngine.onUtteranceEndedEmpty = { [weak self] utteranceID in
            guard let self else { return }
            self.speechRouter.cancelUtterance(id: utteranceID)
            self.telemetry.voiceListening = false
            self.telemetry.voiceTranscript = ""
            self.overlay.updateTelemetry(self.telemetry)
        }

        cursorDriver.onHumanTakeover = { [weak self] in
            Task { @MainActor in
                self?.handleInterrupt(mode: .humanOverride, message: "Human moved mouse - yielded control")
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

                // Automatically prune stale overlays & drawings anchored to a different app (when not mid-goal)
                if let bid = app.bundleIdentifier, self.telemetry.mode != .multiStep {
                    let pruned = self.overlay.pruneStaleAnnotationsForActiveApp(bundleID: bid)
                    let prunedDrawings = self.overlay.pruneStaleDrawingsForActiveApp(bundleID: bid)
                    if pruned > 0 || prunedDrawings > 0 {
                        DiagnosticsLog.log("Pruned \(pruned) card(s) and \(prunedDrawings) drawing(s) after switching to \(app.localizedName ?? bid)")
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
                self.telemetry.statusMessage = "Screen Recording blocked: remove & re-add Helldive in System Settings, then relaunch"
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
            mouseQuartzPosition: mousePos,
            extraObstacleRects: overlay.activeDrawingBounds(forDisplay: display.displayID)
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

    // MARK: - Silent Continuous Listening & Annotation-Card Replies

    private func toggleVoiceMode() {
        if voiceEngine.isActiveOrStarting || isVoiceModeEnabled {
            TactileSoundEngine.shared.play(.switchToggleOff)
            let wasSpeaking = telemetry.voiceListening
            // Commit-on-mute: flush any speech spoken right before pressing ⌥⇧V while keeping any running task going!
            voiceEngine.stop(flushPendingSpeech: true)
            isVoiceModeEnabled = false
            voiceModeMenuItem?.state = .off
            commandBar.setVoiceActive(false)
            telemetry.voiceActive = false
            telemetry.voiceListening = false
            telemetry.voiceTranscript = ""
            if telemetry.mode == .idle {
                telemetry.statusMessage = wasSpeaking
                    ? "Mic muted · finishing speech…"
                    : "Mic muted · ⌥Space type · ⌥⇧V voice"
            }
            overlay.updateTelemetry(telemetry)
        } else {
            TactileSoundEngine.shared.play(.switchToggleOn)
            isVoiceModeEnabled = true
            voiceModeMenuItem?.state = .on
            commandBar.setVoiceActive(true)
            telemetry.voiceActive = true
            if telemetry.mode == .idle {
                telemetry.statusMessage = "Listening · press ⌥⇧V to mute"
            }
            overlay.updateTelemetry(telemetry)
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.voiceEngine.start()
            }
        }
    }

    private func handleTogglePauseHotkey() {
        if activeCommandTask != nil || activeDeepTask != nil {
            let step = harness.activeSession?.stepCount ?? 0
            DiagnosticsLog.log("PAUSE_HOTKEY action=pause step=\(step)")
            let msg = step > 0
                ? "Paused at step \(step) · ⌥⇧P resume · ⌥Space steer"
                : "Paused (⌥⇧P) · press ⌥⇧P to resume"
            handleInterrupt(mode: .humanOverride, message: msg, preferCustomMessage: true)
            return
        }
        // `pauseActiveSession()` moves the session into `harness.pausedSession` (and clears `activeSession`),
        // so check `pausedSession` (falling back to `recentSession` if HUD is still in `.paused`/`.humanOverride`).
        let resumable = harness.pausedSession
            ?? ((telemetry.mode == .paused || telemetry.mode == .humanOverride) ? harness.recentSession : nil)
        if let paused = resumable {
            TactileSoundEngine.shared.play(.switchToggleOn)
            DiagnosticsLog.log("PAUSE_HOTKEY action=resume step=\(paused.stepCount)")
            handleUserCommand("continue", fromVoice: true)
            return
        }
        if telemetry.mode == .idle {
            TactileSoundEngine.shared.play(.softDismiss)
            telemetry.statusMessage = "Nothing running to pause · ⌥⇧V voice · ⌥Space type"
            overlay.updateTelemetry(telemetry)
        }
    }

    /// Shows a single non-occluding on-screen annotation card (completely silent — zero TTS!).
    /// Automatically dodges text blocks, caret, and mouse cursor via `NonOccludingLayoutEngine`,
    /// and auto-dismisses cleanly after `autoDismissSeconds` so it never clutters the screen.
    private func showReplyCard(
        title: String = "Helldive",
        body: String,
        anchorQuartz: CGPoint? = nil,
        sourceBundleID: String? = nil,
        autoDismissSeconds: Double = 9.0
    ) {
        let cleaned = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }

        let display = screenWatcher.currentDisplayGeometry()
        let anchor: CGPoint = anchorQuartz ?? {
            if let wf = cachedWindowFrame, wf.width > 40, wf.height > 40 {
                return CGPoint(x: wf.midX, y: min(wf.minY + 120, wf.midY))
            }
            return CGPoint(x: display.quartzBounds.midX, y: display.quartzBounds.minY + 140)
        }()

        let resolvedDur: TimeInterval? = {
            if AnnotationTimerPreset.current == .manual {
                return nil
            }
            if autoDismissSeconds > 0, AnnotationTimerPreset.current == .auto {
                return max(autoDismissSeconds, min(28.0, Double(cleaned.count) * 0.045))
            }
            return OverlayAnnotation.resolvedDuration(for: cleaned, explicitDurationSeconds: nil)
        }()

        let existing = overlay.activeAnnotations().filter { $0.tag != "reply" }
        let replyNote = OverlayAnnotation(
            tag: "reply",
            anchorQuartzPoint: anchor,
            highlightQuartzRect: nil,
            title: title,
            body: cleaned,
            sourceBundleID: sourceBundleID,
            duration: resolvedDur
        )
        replyCardAutoDismissTask?.cancel()
        replyCardAutoDismissTask = nil
        overlay.setAnnotations(existing + [replyNote])
        runLayoutSolve(forceRefreshAX: true)
    }

    private func clearReplyCard() {
        replyCardAutoDismissTask?.cancel()
        replyCardAutoDismissTask = nil
        overlay.dismissAnnotations(tags: ["reply"])
    }

    private func syncVoiceAgentBusy() {
        let busy = (activeCommandTask != nil || activeDeepTask != nil)
        voiceEngine.setAgentBusy(busy)
    }

    private func handleVoiceBargeIn(abort: Bool, reason: String) {
        let isBusy = (activeCommandTask != nil || activeDeepTask != nil)
        if abort {
            if isBusy {
                handleInterrupt(mode: .aborted, message: "Cancelled (\(reason))")
            } else {
                harness.clearAllSessions()
                clearReplyCard()
                telemetry.statusMessage = "Context cleared · Listening"
                overlay.updateTelemetry(telemetry)
            }
            return
        }

        if isBusy {
            let statusMsg = telemetry.voiceListening ? "Stopped · listening…" : "Paused"
            handleInterrupt(mode: .humanOverride, message: statusMsg, preferCustomMessage: telemetry.voiceListening)
            if !telemetry.voiceListening {
                showReplyCard(title: "Paused", body: "Paused. Say “continue” or give a new instruction anytime.", autoDismissSeconds: 5.0)
            }
        }
    }

    private func handleVoiceActionChunk(
        _ utterance: String,
        asrMs: Double,
        isProactive: Bool,
        isSameUtteranceContinuation: Bool,
        isCorrection: Bool
    ) {
        let trimmed = utterance.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        DiagnosticsLog.log(String(
            format: "VOICE_DISPATCH proactive=%@ cont=%@ corr=%@ asr=%.0fms running=%@ \"%@\"",
            isProactive ? "true" : "false",
            isSameUtteranceContinuation ? "true" : "false",
            isCorrection ? "true" : "false",
            asrMs,
            activeCommandTask != nil ? "true" : "false",
            trimmed
        ))

        // Ignore pure backchannel murmurs ("Okay", "Cool", "Uh huh") while Helldive is actively executing
        // so they never cancel an in-flight LLM step!
        if activeCommandTask != nil && !isCorrection && SpeechActionRouter.isPureBackchannel(trimmed) {
            DiagnosticsLog.log("VOICE_BACKCHANNEL_IGNORED running=true \"\(trimmed)\"")
            return
        }

        // Live mid-flight steering / proactive chaining while Helldive is actively working:
        // - Only cancel/pivot an in-flight LLM call on explicit corrections ("no", "actually", "don't", "wait", "instead").
        // - Additive voice follow-ups enqueue cleanly onto the active session so the in-flight step finishes without
        //   throwing away work, while passive waits still wake immediately via `session.hasPendingUserMessages`!
        if activeCommandTask != nil, let activeSession = harness.activeSession {
            activeSession.enqueueUserMessage(trimmed)
            let shouldPivotNow = isCorrection
            let eventType = shouldPivotNow ? "voice_steer" : "voice_proactive_queue"
            DiagnosticsLog.log("VOICE_MIDFLIGHT_\(shouldPivotNow ? "PIVOT" : "QUEUE") step=\(activeSession.stepCount) msg=\"\(trimmed)\"")
            RunRecorder.shared.recordEvent(type: eventType, step: activeSession.stepCount, detail: trimmed)
            telemetry.statusMessage = shouldPivotNow
                ? "Adapting: “\(trimmed.prefix(48))”"
                : "Queued next: “\(trimmed.prefix(44))”"
            overlay.updateTelemetry(telemetry)
            if shouldPivotNow {
                activeStepUserInterruptHandler?()
            }
            return
        }

        // Idle or paused: start or resume immediately, preserving recent session context automatically
        handleUserCommand(trimmed, fromVoice: true)
    }

    // MARK: - Unified App-Agnostic Continuous Observe -> Act -> Verify Loop

    private func handleUserCommand(_ command: String, fromVoice: Bool = false) {
        activeCommandGeneration &+= 1
        let myCmdGen = activeCommandGeneration
        activeCommandTask?.cancel()
        activeDeepTask?.cancel()
        activeDeepTask = nil
        cursorAutoHideTask?.cancel()
        clearReplyCard()
        activeStepUserInterruptHandler = nil
        cursorDriver.requestAbort()

        activeCommandTask = Task { @MainActor in
            let cmdStart = CFAbsoluteTimeGetCurrent()
            cursorDriver.clearAbort()
            await brain.beginCommandSession()
            defer {
                if self.activeCommandGeneration == myCmdGen {
                    self.activeStepUserInterruptHandler = nil
                    self.activeCommandTask = nil
                    self.syncVoiceAgentBusy()
                    self.cursorDriver.endCommandSession()
                    Task { await self.brain.endCommandSession() }
                }
            }
            DiagnosticsLog.log("CMD_START source=\(fromVoice ? "voice" : "text") “\(command)”")
            // When launched from the Command Bar, return focus to the previously active target app first.
            // In continuous voice mode, the user's app is already focused — zero focus-switch latency!
            if !fromVoice {
                if let targetApp = axInspector.currentTargetApplication() {
                    targetApp.activate()
                }
                try? await Task.sleep(nanoseconds: 35_000_000)
            }
            cursorDriver.beginCommandSession()

            let defaultEffort: String = {
                switch brainConfig.backendKind {
                case .cloud: return brainConfig.defaultReasoningEffort ?? "max"
                case .ollama: return brainConfig.effectiveOllamaReasoningEffort
                case .local: return brainConfig.localReasoningEffort ?? "minimal"
                }
            }()
            let activeModelName: String = {
                switch brainConfig.backendKind {
                case .cloud: return brainConfig.model ?? "cloud"
                case .ollama: return brainConfig.effectiveOllamaModel
                case .local: return "Inkling-2-Mini-oQ4e-mtp"
                }
            }()
            let activeHostURL: String = {
                switch brainConfig.backendKind {
                case .cloud: return brainConfig.baseURL ?? ""
                case .ollama: return brainConfig.effectiveOllamaBaseURLString
                case .local: return "http://127.0.0.1:11436"
                }
            }()
            let resolution = harness.resolveSession(for: command, defaultReasoningEffort: defaultEffort, preferContinuity: true)
            let session: HarnessSession
            let isResumedSession: Bool
            switch resolution {
            case let .resumed(s, steered):
                session = s
                isResumedSession = true
                telemetry.mode = .multiStep
                telemetry.statusMessage = steered
                    ? "Adapting: “\(command.prefix(44))”…"
                    : "Resuming “\(s.originalGoal.prefix(34))” (step \(s.stepCount + 1))…"
                RunRecorder.shared.recordEvent(type: fromVoice ? "voice_continue" : "text_continue", step: s.stepCount, detail: command)
            case let .fresh(s):
                session = s
                isResumedSession = false
                telemetry.mode = .thinkingFast
                telemetry.statusMessage = "Working on “\(command.prefix(46))”…"
                RunRecorder.shared.startRun(
                    sessionID: s.id.uuidString,
                    goal: command,
                    backend: brainConfig.backendKind.rawValue,
                    model: activeModelName,
                    host: activeHostURL,
                    reasoningEffort: defaultEffort,
                    contextWindowTokens: brainConfig.effectiveContextWindowTokens
                )
            }
            overlay.updateTelemetry(telemetry)
            if let mouseLoc = CGEvent(source: nil)?.location {
                overlay.moveCursor(toQuartz: CGPoint(x: mouseLoc.x + 28, y: mouseLoc.y + 22), badge: isResumedSession ? "Adapting…" : "Working…", instant: true)
            }

            // Pure Context & Execution Loop:
            // Harness ONLY observes, delivers clean multi-turn visual/OS/voice context, settles frames, and executes.
            // The model makes 100% of routing, action, viewport, thinking, and completion decisions!
            @MainActor final class StaleObservationFlag {
                var triggered = false
                var userSpoke = false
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
                let curAX = axInspector.captureSnapshot(display: curDisplay, timeBudgetMs: 3.0, maxElements: 0)
                let curBundleID = curAX.bundleID.isEmpty ? nil : curAX.bundleID
                cachedCaretFrame = curAX.caretFrame
                cachedWindowFrame = curAX.windowFrame
                session.syncActiveApp(curAX.appName)

                // Zero-cost freshness guard: auto-switches display or restarts SCStream if stale after monitor switch/wake
                await screenWatcher.ensureFreshStream(forWindowFrame: curAX.windowFrame)
                if Task.isCancelled || cursorDriver.isAbortRequested { return }

                let stepPrefix = "Step \(step) · "
                telemetry.statusMessage = "\(stepPrefix)Looking at \(curAX.appName)…"
                overlay.updateTelemetry(telemetry)

                let captureFullScreen = session.useFullScreenNextStep
                let captureWindowFrame: CGRect? = captureFullScreen ? nil : curAX.windowFrame
                let captureRegion: CGRect? = captureFullScreen ? nil : session.activeInspectRegionQuartz
                session.useFullScreenNextStep = false

                let captureMaxW: CGFloat? = {
                    switch brainConfig.backendKind {
                    case .cloud: return 1680.0
                    case .ollama: return brainConfig.effectiveOllamaMaxImageWidth
                    case .local: return nil
                    }
                }()
                let captureMaxH: CGFloat? = {
                    switch brainConfig.backendKind {
                    case .cloud: return 1000.0
                    case .ollama: return brainConfig.effectiveOllamaMaxImageHeight
                    case .local: return nil
                    }
                }()
                let captureAlign: CGFloat? = (brainConfig.backendKind == .local) ? nil : 2.0
                guard let curFrame = screenWatcher.captureActiveWindowSnapshot(
                    windowFrame: captureWindowFrame,
                    overrideRegionQuartz: captureRegion,
                    maxWidthOverride: captureMaxW,
                    maxHeightOverride: captureMaxH,
                    patchAlignOverride: captureAlign
                ) else {
                    DiagnosticsLog.log("BLOCKED cmd=\(command) — no screen frame available (Screen Recording permission missing)")
                    telemetry.mode = .error
                    telemetry.statusMessage = "No screen capture! Re-enable Helldive in Screen Recording Settings & relaunch"
                    overlay.updateTelemetry(telemetry)
                    showReplyCard(title: "Screen Recording Needed", body: "Re-enable Helldive in Screen Recording Settings and relaunch.", autoDismissSeconds: 10.0)
                    return
                }

                let curAppProfile = appRegistry.compactPromptSummary()

                // Deep-Agent Context Compaction: keep 100% of frames, tool calls, and verbatim reasoning untouched
                // for maximum KV cache hits, compacting cleanly only when approaching context or HTTP payload limits.
                let retainHistoricalFrames = BrainBackendConfig.shouldRetainHistoricalFrames(
                    backendKind: brainConfig.backendKind,
                    contextWindowTokens: brainConfig.effectiveContextWindowTokens
                )
                let maxThinkingHistoryChars = brainConfig.isCloud ? 0 : 2400
                let compactThreshold = Int(Double(brainConfig.effectiveContextWindowTokens) * 0.85)
                let maxRetainedImageBytes: Int? = retainHistoricalFrames ? 12_000_000 : nil
                if session.needsCompaction(thresholdTokens: compactThreshold, maxRetainedImageBytes: maxRetainedImageBytes) {
                    let keepRecent: Int = {
                        if brainConfig.isCloud || brainConfig.isGeminiModel { return 6 }
                        if brainConfig.isOllama { return 8 }
                        return 6
                    }()
                    let oldTurns = session.oldestTurnsForCompaction(keepRecent: keepRecent)
                    if !oldTurns.isEmpty {
                        telemetry.statusMessage = "\(stepPrefix)Compacting session context…"
                        overlay.updateTelemetry(telemetry)
                        if let summary = await brain.compactHistory(
                            goal: session.effectiveGoal,
                            existingSummary: session.compactedContext,
                            turnsToCompact: oldTurns,
                            workspaceNotes: session.workspaceNotes
                        ) {
                            session.applyCompaction(summary: summary, compactedCount: oldTurns.count)
                        }
                    }
                }

                // Drain any live user voice/text utterances queued for this turn
                let turnUserMessages = session.drainPendingUserMessages()
                let turnUserMessageJoined: String? = turnUserMessages.isEmpty ? nil : turnUserMessages.joined(separator: " | ")

                // Capture <0.3ms baseline RGB signature matching the exact frame we're handing to the VLM
                // so Layer 2 perception hygiene can re-observe if a slow page paints mid-thought.
                let thinkRegion: CGRect? = captureFullScreen ? nil : (session.activeInspectRegionQuartz ?? curAX.windowFrame)
                let thinkBaseSig = screenWatcher.captureRegionLumaSignature(regionQuartz: thinkRegion)
                let thinkBaseIdentity = "\(curAX.appName)|\(curAX.windowTitle)"

                telemetry.mode = .multiStep
                telemetry.statusMessage = turnUserMessages.isEmpty
                    ? "\(stepPrefix)Thinking in \(curAX.appName)…"
                    : "\(stepPrefix)Adapting to “\(turnUserMessages.last!.prefix(38))”…"
                overlay.updateTelemetry(telemetry)
                DiagnosticsLog.log("OBS[\(step)/\(session.stepBudget)] app=\(curAX.appName) win=\"\(curAX.windowTitle.prefix(45))\" zoomed=\(session.activeInspectRegionQuartz != nil) fullScreen=\(captureFullScreen) liveMsgs=\(turnUserMessages.count)")

                let turnCtx = session.buildTurnContext(liveUserMessages: turnUserMessages)

                do {
                    let staleFlag = StaleObservationFlag()
                    let activeOverlaysNow = overlay.activeAnnotations()
                    let activeDrawingsNow = overlay.activeDrawings()
                    let decideTask = Task {
                        try await self.brain.decideNextStep(
                            harnessContext: turnCtx,
                            axSnapshot: curAX,
                            appProfileSummary: curAppProfile,
                            activeOverlays: activeOverlaysNow,
                            activeDrawings: activeDrawingsNow,
                            freshFrame: curFrame,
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

                    // Allow live mid-flight voice utterances to pivot in-flight thinking immediately
                    self.activeStepUserInterruptHandler = {
                        staleFlag.userSpoke = true
                        staleFlag.reason = "live_user_speech"
                        decideTask.cancel()
                    }

                    // Layer 2: Mid-Thinking Stale-Frame Invalidation (0% GPU @ ~6 Hz, pure perception hygiene).
                    // On local Ollama (where cancelling mid-prefill leaves MLX draining the GPU queue for several seconds),
                    // require a larger visual shift (>= 0.14) before aborting prefill while still aborting immediately on app switch!
                    let stalePixelDiffThreshold: Double = (brainConfig.backendKind == .ollama) ? 0.14 : 0.055
                    let staleWatchdog: Task<Void, Never>? = (staleRestartsForCurrentState < 2 && thinkBaseSig != nil)
                        ? Task { @MainActor in
                            while !Task.isCancelled {
                                try? await Task.sleep(nanoseconds: 180_000_000)
                                if Task.isCancelled || self.cursorDriver.isAbortRequested { return }
                                let curSig = self.screenWatcher.captureRegionLumaSignature(regionQuartz: thinkRegion)
                                let diff = ScreenWatcher.lumaSignatureDiff(thinkBaseSig, curSig)
                                let curId = self.axInspector.currentWindowIdentity()
                                let appSwitched = ScreenWatcher.isAppSwitch(from: thinkBaseIdentity, to: curId)
                                if diff >= stalePixelDiffThreshold || appSwitched {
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
                    var stepObsHeader: String
                    var stepArtifact: StepTurnArtifact
                    do {
                        (decision, metrics, usedDisplay, stepThinking, stepRawJSON, stepObsHeader, stepArtifact) = try await withTaskCancellationHandler(
                            operation: { try await decideTask.value },
                            onCancel: {
                                decideTask.cancel()
                                staleWatchdog?.cancel()
                            }
                        )
                        self.activeStepUserInterruptHandler = nil
                        staleWatchdog?.cancel()
                    } catch {
                        self.activeStepUserInterruptHandler = nil
                        staleWatchdog?.cancel()
                        if staleFlag.userSpoke && !Task.isCancelled && !cursorDriver.isAbortRequested {
                            // Preserve any earlier messages from this aborted step right ahead of the new utterance
                            session.prependPendingUserMessages(turnUserMessages)
                            session.stepCount -= 1
                            staleRestartsForCurrentState = 0
                            DiagnosticsLog.log("VOICE_PIVOT_REOBSERVE step=\(step) -> immediately re-observing with new live user speech!")
                            continue
                        }
                        if staleFlag.triggered && !Task.isCancelled && !cursorDriver.isAbortRequested {
                            session.prependPendingUserMessages(turnUserMessages)
                            staleRestartsForCurrentState += 1
                            session.stepCount -= 1
                            DiagnosticsLog.log("STALE_FRAME_ABORT step=\(step) retry=\(staleRestartsForCurrentState)/2 (\(staleFlag.reason)) -> settling & re-observing fresh screen!")
                            RunRecorder.shared.recordEvent(type: "stale_frame_abort", step: step, detail: staleFlag.reason)
                            telemetry.statusMessage = "\(stepPrefix)Screen updated, looking again…"
                            overlay.updateTelemetry(telemetry)
                            let settleRegion = staleFlag.idChanged ? curAX.windowFrame : thinkRegion
                            let settleBaseSig = (settleRegion == thinkRegion) ? thinkBaseSig : nil
                            let settleRes = await screenWatcher.waitForWindowToSettle(
                                regionQuartz: settleRegion,
                                preActionSignature: settleBaseSig,
                                preWindowIdentity: thinkBaseIdentity,
                                currentWindowIdentity: { [axInspector] in axInspector.currentWindowIdentity() },
                                initialWaitMs: 180,
                                maxSettleMs: 1800,
                                quietPeriodMs: 220,
                                shouldCancel: { [cursorDriver, session] in cursorDriver.isAbortRequested || session.hasPendingUserMessages }
                            )
                            DiagnosticsLog.log(String(format: "STALE_FRAME_SETTLED waited=%dms diff=%.3f titleChanged=%@", settleRes.waitedMs, settleRes.diffFromPre, settleRes.titleChanged ? "true" : "false"))
                            continue
                        }
                        throw error
                    }
                    try Task.checkCancellation()

                    if step == 1 { telemetry.lastSys1 = metrics } else { telemetry.lastSys2 = metrics }
                    session.lastPromptTokens = metrics.promptTokens
                    telemetry.cacheStatus = await brain.cacheStatusDescription()

                    // Persist model's own plan, memory, think level, and clear_region flags
                    session.applyAgentStateUpdates(from: decision)
                    if let p = decision.plan, !p.isEmpty {
                        DiagnosticsLog.log("HARNESS_PLAN step=\(step) plan=\"\(p)\"")
                    }
                    if let m = decision.memory, !m.isEmpty {
                        DiagnosticsLog.log("HARNESS_MEM step=\(step) mem=\"\(m)\"")
                    }

                    // Helper to record annotated Flight Recorder frame for this step (0 ms hot-path overhead!)
                    var preLockModelXY: [Double]? = nil
                    var preLockQuartzPt: CGPoint? = nil
                    var visionLockShiftPt: CGPoint? = nil
                    var visionLockDiagNote: String? = nil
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
                            targetQuartzRect: qBox,
                            preLockModelXY: preLockModelXY,
                            preLockQuartzPoint: preLockQuartzPt,
                            visionLockShiftPt: visionLockShiftPt,
                            visionLockNote: visionLockDiagNote
                        )
                    }

                    // 1. Visual explanation handoff (`explain`)
                    if decision.action == .explain {
                        session.appendTurn(
                            stepNumber: step,
                            observationHeader: stepObsHeader,
                            frameBase64: curFrame.jpegBase64,
                            userMessage: turnUserMessageJoined,
                            assistantThinking: stepThinking,
                            assistantJSON: stepRawJSON,
                            resultSummary: "Opened visual explanation overlay.",
                            hadVisualChange: nil,
                            artifact: stepArtifact,
                            retainFrame: retainHistoricalFrames,
                            maxThinkingHistoryChars: maxThinkingHistoryChars
                        )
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
                        let (_, freshVis, _) = await screenWatcher.freshSnapshotAndVisionIfNeeded(includeVisionOCR: true)
                        launchSystem2(
                            prompt: expPrompt,
                            axSnap: richAX,
                            visionAnalysis: freshVis,
                            sourceBundleID: curBundleID,
                            fallbackFrame: curFrame
                        )
                        return
                    }

                    // 2. External scratchpad (`write_notes`) & viewport tools (`full_screen`, `inspect_region`, `clear_region`)
                    if decision.action == .writeNotes {
                        staleRestartsForCurrentState = 0
                        recordVisualStep(decision, nil, nil, nil)
                        let noteText = decision.text ?? decision.memory ?? ""
                        let doAppend = decision.append ?? true
                        session.updateWorkspaceNotes(noteText, append: doAppend)
                        let label = decision.speak ?? "Updated workspace notes"
                        DiagnosticsLog.log("HARNESS_NOTES step=\(step) append=\(doAppend) chars=\(session.workspaceNotes.count)")
                        telemetry.statusMessage = "\(stepPrefix)\(label)"
                        overlay.updateTelemetry(telemetry)
                        session.appendTurn(
                            stepNumber: step,
                            observationHeader: stepObsHeader,
                            frameBase64: curFrame.jpegBase64,
                            userMessage: turnUserMessageJoined,
                            assistantThinking: stepThinking,
                            assistantJSON: stepRawJSON,
                            resultSummary: "Saved notes to persistent workspace scratchpad (\(session.workspaceNotes.count) chars total).",
                            hadVisualChange: nil,
                            artifact: stepArtifact,
                            retainFrame: retainHistoricalFrames,
                            maxThinkingHistoryChars: maxThinkingHistoryChars
                        )
                        continue
                    }

                    if decision.action == .fullScreen {
                        staleRestartsForCurrentState = 0
                        recordVisualStep(decision, nil, nil, nil)
                        session.useFullScreenNextStep = true
                        let label = decision.speak ?? "Capturing full desktop"
                        telemetry.statusMessage = "\(stepPrefix)\(label)"
                        overlay.updateTelemetry(telemetry)
                        session.appendTurn(
                            stepNumber: step,
                            observationHeader: stepObsHeader,
                            frameBase64: curFrame.jpegBase64,
                            userMessage: turnUserMessageJoined,
                            assistantThinking: stepThinking,
                            assistantJSON: stepRawJSON,
                            resultSummary: "Switched next observation to full desktop capture.",
                            hadVisualChange: nil,
                            artifact: stepArtifact,
                            retainFrame: retainHistoricalFrames,
                            maxThinkingHistoryChars: maxThinkingHistoryChars
                        )
                        continue
                    }

                    if decision.action == .inspectRegion || decision.action == .clearRegion {
                        staleRestartsForCurrentState = 0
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
                            session.appendTurn(
                                stepNumber: step,
                                observationHeader: stepObsHeader,
                                frameBase64: curFrame.jpegBase64,
                                userMessage: turnUserMessageJoined,
                                assistantThinking: stepThinking,
                                assistantJSON: stepRawJSON,
                                resultSummary: "Zoom cleared; next frame shows full active window.",
                                hadVisualChange: nil,
                                artifact: stepArtifact,
                                retainFrame: retainHistoricalFrames,
                                maxThinkingHistoryChars: maxThinkingHistoryChars
                            )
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
                            let boxStr = "[\(Int(box[0])), \(Int(box[1])), \(Int(box[2])), \(Int(box[3]))]"
                            session.appendTurn(
                                stepNumber: step,
                                observationHeader: stepObsHeader,
                                frameBase64: curFrame.jpegBase64,
                                userMessage: turnUserMessageJoined,
                                assistantThinking: stepThinking,
                                assistantJSON: stepRawJSON,
                                resultSummary: "Zoomed viewport to box \(boxStr) (sticky=\(sticky)).",
                                hadVisualChange: nil,
                                artifact: stepArtifact,
                                retainFrame: retainHistoricalFrames,
                                maxThinkingHistoryChars: maxThinkingHistoryChars
                            )
                        } else {
                            recordVisualStep(decision, nil, nil, nil)
                            session.clearInspectRegion()
                            session.appendTurn(
                                stepNumber: step,
                                observationHeader: stepObsHeader,
                                frameBase64: curFrame.jpegBase64,
                                userMessage: turnUserMessageJoined,
                                assistantThinking: stepThinking,
                                assistantJSON: stepRawJSON,
                                resultSummary: "Cleared zoom region.",
                                hadVisualChange: nil,
                                artifact: stepArtifact,
                                retainFrame: retainHistoricalFrames,
                                maxThinkingHistoryChars: maxThinkingHistoryChars
                            )
                        }
                        continue
                    }

                    // 3. Passive 0%-GPU wake-up timer (`wait`) & visual change watcher (`wait_for_change`)
                    // Exits instantly if the user speaks mid-wait or triggers abort/takeover!
                    if decision.action == .wait || decision.action == .waitForChange {
                        staleRestartsForCurrentState = 0
                        let finishedWait = await performPassiveWait(
                            decision: decision,
                            step: step,
                            stepPrefix: stepPrefix,
                            session: session,
                            usedDisplay: usedDisplay,
                            curAX: curAX,
                            curFrame: curFrame,
                            curBundleID: curBundleID,
                            thinkRegion: thinkRegion,
                            thinkBaseSig: thinkBaseSig,
                            thinkBaseIdentity: thinkBaseIdentity,
                            stepObsHeader: stepObsHeader,
                            turnUserMessageJoined: turnUserMessageJoined,
                            stepThinking: stepThinking,
                            stepRawJSON: stepRawJSON,
                            stepArtifact: stepArtifact,
                            retainHistoricalFrames: retainHistoricalFrames,
                            maxThinkingHistoryChars: maxThinkingHistoryChars,
                            cmdStart: cmdStart,
                            recordVisualStep: recordVisualStep
                        )
                        if finishedWait || Task.isCancelled || cursorDriver.isAbortRequested { return }
                        continue
                    }

                    // 4. Precision Click Lock-On:
                    // (a) Primary (~10ms ANE, 0% GPU, pure pixels): Vision OCR locates the exact text bounding box of `target`
                    //     inside a 380x240 native crop around the model's rough `(x, y)` (0.0px accuracy, never hallucinates!).
                    // (b) Explicit opt-in (`refine: true` for pure icons without text): falls back to reasoned 440x440 VLM zoom.
                    let targetLabel = decision.target?.trimmingCharacters(in: .whitespacesAndNewlines)
                    let isClickLike = [.click, .doubleClick, .rightClick, .middleClick, .type].contains(decision.action)
                    var foveatedLockNote = ""
                    if isClickLike, session.activeInspectRegionQuartz == nil, let mx = decision.x, let my = decision.y {
                        let roughPt = usedDisplay.quartzPoint(fromModelX: mx, y: my)
                        var lockedPt: CGPoint?

                        if let label = targetLabel, !label.isEmpty,
                           let ocrHit = screenWatcher.locateTextTargetInCrop(aroundQuartz: roughPt, target: label) {
                            let shiftX = ocrHit.point.x - roughPt.x
                            let shiftY = ocrHit.point.y - roughPt.y
                            let pxRefined = usedDisplay.modelPoint(fromQuartz: ocrHit.point)
                            lockedPt = ocrHit.point
                            preLockModelXY = [mx, my]
                            preLockQuartzPt = roughPt
                            visionLockShiftPt = CGPoint(x: shiftX, y: shiftY)
                            visionLockDiagNote = "ocr:\(ocrHit.matchedText.prefix(28))"
                            foveatedLockNote = " [vision-lock \"\(ocrHit.matchedText.prefix(28))\" -> (\(pxRefined.x),\(pxRefined.y))]"
                            DiagnosticsLog.log(String(
                                format: "VISION_TEXT_LOCK %.0fms target=\"%@\" matched=\"%@\" shift=(%+.0f,%+.0f)pt",
                                ocrHit.latencyMs, String(label.prefix(36)), String(ocrHit.matchedText.prefix(36)), shiftX, shiftY
                            ))
                        } else if decision.refine == true {
                            let desc = (targetLabel?.isEmpty == false) ? targetLabel! : (decision.speak?.isEmpty == false ? decision.speak! : command)
                            if let crop = screenWatcher.captureFoveatedCrop(aroundQuartz: roughPt, cropSizePx: 440) {
                                telemetry.statusMessage = "\(stepPrefix)Locking onto “\(desc.prefix(34))”…"
                                overlay.updateTelemetry(telemetry)
                                if let refinedPt = await brain.refinePointInCrop(
                                    targetDescription: desc,
                                    cropBase64: crop.jpegBase64,
                                    cropQuartzBounds: crop.cropQuartzBounds,
                                    cropPixelSize: 440,
                                    roughQuartzPoint: roughPt
                                ) {
                                    let pxRefined = usedDisplay.modelPoint(fromQuartz: refinedPt)
                                    lockedPt = refinedPt
                                    preLockModelXY = [mx, my]
                                    preLockQuartzPt = roughPt
                                    visionLockShiftPt = CGPoint(x: refinedPt.x - roughPt.x, y: refinedPt.y - roughPt.y)
                                    visionLockDiagNote = "foveated:\(desc.prefix(28))"
                                    foveatedLockNote = " [foveated lock -> (\(pxRefined.x),\(pxRefined.y))]"
                                }
                            }
                        }

                        if let finalPt = lockedPt {
                            let pxRefined = usedDisplay.modelPoint(fromQuartz: finalPt)
                            decision = AgentDecision(
                                action: decision.action, done: decision.done, refine: false,
                                target: decision.target,
                                targetId: nil, app: decision.app, apps: decision.apps, button: decision.button,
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

                    // 5. Execute the model's chosen action faithfully (ZERO harness overrides!)
                    telemetry.mode = .acting
                    let actionSummary = decision.speak?.isEmpty == false ? decision.speak! : decision.action.rawValue
                    telemetry.statusMessage = "\(stepPrefix)\(actionSummary)"
                    overlay.updateTelemetry(telemetry)

                    let isDoneFlag = decision.done ?? (decision.action == .point || decision.action == .hover || decision.action == .draw)
                    let isTerminalAction = decision.action == .done || decision.action == .annotate || decision.action == .dismissOverlays || isDoneFlag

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

                    let isAppSwitch = (decision.action == .focusApp || decision.action == .quitApp)
                    let effectRegion: CGRect? = isAppSwitch ? nil : (session.activeInspectRegionQuartz ?? curAX.windowFrame)
                    let localClickRegion: CGRect? = {
                        guard let pt = recPt, [.click, .doubleClick, .rightClick, .middleClick, .type].contains(decision.action) else { return nil }
                        return CGRect(x: pt.x - 95, y: pt.y - 95, width: 190, height: 190)
                    }()
                    let preActionSig = screenWatcher.captureRegionLumaSignature(regionQuartz: effectRegion)
                    let preLocalSig = localClickRegion.flatMap { screenWatcher.captureRegionLumaSignature(regionQuartz: $0, cols: 16, rows: 16) }
                    let preWindowIdentity = "\(curAX.appName)|\(curAX.windowTitle)"
                    let preDesktopWindows = ScreenWatcher.visibleDesktopWindowsSummary(maxWindows: 8)

                    let execReport = await cursorDriver.execute(
                        decision: decision,
                        display: usedDisplay,
                        axInspector: axInspector,
                        appRegistry: appRegistry,
                        overlay: overlay,
                        screenWatcher: screenWatcher,
                        sourceBundleID: curBundleID,
                        dryRun: telemetry.dryRunMode
                    )
                    staleRestartsForCurrentState = 0
                    await brain.recordOutcome(command: session.originalGoal, outcome: "\(actionSummary) in \(curAX.appName)")

                    if clearRegionAfterThisStep {
                        session.clearInspectRegion()
                        clearRegionAfterThisStep = false
                    }

                    if decision.action == .annotate || (decision.action == .draw && overlay.hasAnnotations) {
                        runLayoutSolve(forceRefreshAX: true)
                    }

                    if cursorDriver.isAbortRequested { return }

                    // Strictly respect the model's completion decision (`done: true` or terminal actions),
                    // EXCEPT if the user spoke a brand-new live message while this final step was executing!
                    if isTerminalAction {
                        if session.hasPendingUserMessages {
                            session.appendTurn(
                                stepNumber: step,
                                observationHeader: stepObsHeader,
                                frameBase64: curFrame.jpegBase64,
                                userMessage: turnUserMessageJoined,
                                assistantThinking: stepThinking,
                                assistantJSON: stepRawJSON,
                                resultSummary: "Completed prior step (\(actionSummary)), and user spoke a new message.",
                                hadVisualChange: nil,
                                artifact: stepArtifact,
                                retainFrame: retainHistoricalFrames,
                                maxThinkingHistoryChars: maxThinkingHistoryChars
                            )
                            continue
                        }
                        // Preserve the final turn in session history too so conversational follow-ups know what just completed!
                        session.appendTurn(
                            stepNumber: step,
                            observationHeader: stepObsHeader,
                            frameBase64: curFrame.jpegBase64,
                            userMessage: turnUserMessageJoined,
                            assistantThinking: stepThinking,
                            assistantJSON: stepRawJSON,
                            resultSummary: "Completed (\(execReport)).",
                            hadVisualChange: nil,
                            artifact: stepArtifact,
                            retainFrame: retainHistoricalFrames,
                            maxThinkingHistoryChars: maxThinkingHistoryChars
                        )
                        let elapsed = CFAbsoluteTimeGetCurrent() - cmdStart
                        harness.completeActiveSession()
                        telemetry.mode = .idle
                        telemetry.statusMessage = String(format: "✓ %@ (%.1fs)", actionSummary, elapsed)
                        overlay.updateTelemetry(telemetry)
                        if decision.action != .dismissOverlays && decision.action != .clearDrawings {
                            TactileSoundEngine.shared.play(.jobComplete)
                        }
                        // Silent visual reply via non-occluding annotation card (unless the model already placed an `annotate` card,
                        // dismissed overlays, or the user is actively mid-sentence streaming the next clause!)
                        if !telemetry.voiceListening && decision.action != .annotate && decision.action != .dismissOverlays && decision.action != .clearDrawings,
                           let replyText = (decision.text?.isEmpty == false ? decision.text : decision.speak)?.trimmingCharacters(in: .whitespacesAndNewlines),
                           !replyText.isEmpty {
                            showReplyCard(
                                title: "Helldive",
                                body: replyText,
                                anchorQuartz: recPt,
                                sourceBundleID: curBundleID,
                                autoDismissSeconds: 9.0
                            )
                        }
                        if decision.action == .draw {
                            overlay.hideCursor()
                        } else {
                            scheduleCursorAutoHide()
                        }
                        return
                    }

                    // Overlay-only steps (`draw` / `clear_drawings` with `done: false`) don't alter target app pixels
                    // (Helldive is excluded from capture), so advance immediately without wasting a settle window.
                    if decision.action == .draw || decision.action == .clearDrawings {
                        session.appendTurn(
                            stepNumber: step,
                            observationHeader: stepObsHeader,
                            frameBase64: curFrame.jpegBase64,
                            userMessage: turnUserMessageJoined,
                            assistantThinking: stepThinking,
                            assistantJSON: stepRawJSON,
                            resultSummary: "Executed \(execReport).",
                            hadVisualChange: nil,
                            artifact: stepArtifact,
                            retainFrame: retainHistoricalFrames,
                            maxThinkingHistoryChars: maxThinkingHistoryChars
                        )
                        continue
                    }

                    // Layer 1 — Reactive Visual Settling (pure perception hygiene: wait for real paint/animations to settle;
                    // breaks immediately if the user speaks mid-settle!)
                    let settle = HarnessSession.settleWindowMs(for: decision)
                    let settleRes = await screenWatcher.waitForWindowToSettle(
                        regionQuartz: effectRegion,
                        preActionSignature: preActionSig,
                        localRegionQuartz: localClickRegion,
                        preLocalSignature: preLocalSig,
                        preWindowIdentity: preWindowIdentity,
                        currentWindowIdentity: { [axInspector] in axInspector.currentWindowIdentity() },
                        initialWaitMs: settle.maxMs,
                        maxSettleMs: 2000,
                        quietPeriodMs: 110,
                        shouldCancel: { [cursorDriver, session] in cursorDriver.isAbortRequested || session.hasPendingUserMessages }
                    )
                    if Task.isCancelled || cursorDriver.isAbortRequested { return }

                    let diff = settleRes.diffFromPre
                    let localDiff = settleRes.localDiffFromPre
                    let postDesktopWindows = ScreenWatcher.visibleDesktopWindowsSummary(maxWindows: 8)
                    let bgWindowChanges = ScreenWatcher.detectBackgroundWindowChanges(
                        before: preDesktopWindows,
                        after: postDesktopWindows,
                        activeApp: curAX.appName
                    )
                    if !bgWindowChanges.isEmpty {
                        DiagnosticsLog.log("BG_WINDOW_CHANGED step=\(step) \(bgWindowChanges.joined(separator: "; "))")
                    }
                    let newIdTag = settleRes.titleChanged ? " newWin=\"\(settleRes.newIdentity.prefix(48))\"" : ""
                    RunRecorder.shared.recordEffect(
                        step: step,
                        action: decision.action.rawValue,
                        diff: diff,
                        settleMs: settleRes.waitedMs,
                        titleChanged: settleRes.titleChanged,
                        newIdentity: settleRes.newIdentity
                    )
                    DiagnosticsLog.log(String(format: "ACTION_EFFECT step=%d action=%@ diff=%.4f local=%.4f settle=%dms titleChanged=%@%@", step, decision.action.rawValue, diff, localDiff, settleRes.waitedMs, settleRes.titleChanged ? "true" : "false", newIdTag))

                    // Record objective execution + visual delta into real multi-turn history (with BEFORE frame!)
                    let visualChanged: Bool? = {
                        if decision.action == .focusApp || decision.action == .quitApp || decision.action == .wait { return nil }
                        return diff >= 0.0025 || localDiff >= 0.015 || settleRes.titleChanged
                    }()
                    let resultSummary: String = {
                        if decision.action == .focusApp || decision.action == .quitApp {
                            return "Executed \(execReport) (settled in \(settleRes.waitedMs)ms)."
                        }
                        if decision.action == .wait {
                            return "Waited \(settleRes.waitedMs)ms."
                        }
                        let changeDesc: String
                        if diff < 0.0025 && localDiff < 0.015 && !settleRes.titleChanged {
                            changeDesc = String(format: "no visual change detected (global=%.4f, local=%.4f)", diff, localDiff)
                        } else if localDiff >= 0.015 && diff < 0.006 {
                            changeDesc = String(format: "local visual change near target (local=%.3f, global=%.4f)", localDiff, diff)
                        } else {
                            changeDesc = String(format: "visual change detected (global=%.3f, local=%.3f)", diff, localDiff)
                        }
                        let titleNote = settleRes.titleChanged ? ", window title changed" : ""
                        let bgNote = bgWindowChanges.isEmpty ? "" : "; background window updated: \(bgWindowChanges.joined(separator: "; "))"
                        let detail = (decision.action == .key || decision.action == .type || decision.action == .scroll) ? execReport : actionSummary
                        return "Executed \(decision.action.rawValue) (\(detail))\(foveatedLockNote): \(changeDesc)\(titleNote)\(bgNote), settled in \(settleRes.waitedMs)ms."
                    }()

                    session.appendTurn(
                        stepNumber: step,
                        observationHeader: stepObsHeader,
                        frameBase64: curFrame.jpegBase64,
                        userMessage: turnUserMessageJoined,
                        assistantThinking: stepThinking,
                        assistantJSON: stepRawJSON,
                        resultSummary: resultSummary,
                        hadVisualChange: visualChanged,
                        artifact: stepArtifact,
                        retainFrame: retainHistoricalFrames,
                        maxThinkingHistoryChars: maxThinkingHistoryChars
                    )
                } catch is CancellationError {
                    return
                } catch {
                    DiagnosticsLog.log("STEP[\(step)/\(session.stepBudget)] ERROR: \(error.localizedDescription)")
                    RunRecorder.shared.recordEvent(type: "step_error", step: step, detail: error.localizedDescription)
                    TactileSoundEngine.shared.play(.error)
                    telemetry.mode = .error
                    telemetry.statusMessage = "Error: \(error.localizedDescription)"
                    overlay.updateTelemetry(telemetry)
                    showReplyCard(title: "Helldive Error", body: error.localizedDescription, sourceBundleID: curBundleID, autoDismissSeconds: 9.0)
                    scheduleCursorAutoHide(after: 3.0)
                    return
                }
            }

            // Budget reached: pause cleanly so user can say "continue" with all memory & plan preserved!
            _ = harness.pauseActiveSession()
            let elapsed = CFAbsoluteTimeGetCurrent() - cmdStart
            telemetry.mode = .paused
            telemetry.statusMessage = String(format: "Paused at step %d (%.0fs) · say “continue” or ⌥Space", session.stepCount, elapsed)
            overlay.updateTelemetry(telemetry)
            showReplyCard(title: "Paused", body: "Paused at step \(session.stepCount). Say “continue” or press ⌥Space whenever you're ready.", autoDismissSeconds: 8.0)
            scheduleCursorAutoHide()
        }
        syncVoiceAgentBusy()
    }

    /// Executes a passive 0%-GPU wake-up timer (`wait`) or visual-change wait (`wait_for_change`),
    /// returning `true` if the command session completed (`done == true`).
    private func performPassiveWait(
        decision: AgentDecision,
        step: Int,
        stepPrefix: String,
        session: HarnessSession,
        usedDisplay: DisplayGeometry,
        curAX: AXSnapshot,
        curFrame: ScreenFrameSnapshot,
        curBundleID: String?,
        thinkRegion: CGRect?,
        thinkBaseSig: [UInt8]?,
        thinkBaseIdentity: String,
        stepObsHeader: String,
        turnUserMessageJoined: String?,
        stepThinking: String,
        stepRawJSON: String,
        stepArtifact: StepTurnArtifact,
        retainHistoricalFrames: Bool,
        maxThinkingHistoryChars: Int,
        cmdStart: CFAbsoluteTime,
        recordVisualStep: (AgentDecision, CGPoint?, CGPoint?, CGRect?) -> Void
    ) async -> Bool {
        let requestedSeconds: Double = decision.timeoutSeconds
            ?? decision.durationSeconds
            ?? (decision.action == .waitForChange ? 12.0 : 5.0)
        let clampedSeconds = min(max(requestedSeconds, 0.5), 600.0)
        let wakeOnChange: Bool = {
            if decision.action == .waitForChange { return true }
            if let explicit = decision.wakeOnChange { return explicit }
            // Short waits (<=4s, usually page/UI load pauses) auto-wake the instant pixels or title change!
            // Longer waits (>4s, e.g. terminal builds/apt upgrade) stay pure wake-up timers unless requested.
            return decision.box != nil || clampedSeconds <= 4.0
        }()
        let watchRect: CGRect? = {
            if let box = decision.box, let r = usedDisplay.quartzRect(fromModelBox: box) {
                return r
            }
            return session.activeInspectRegionQuartz ?? curAX.windowFrame
        }()
        recordVisualStep(decision, nil, nil, wakeOnChange ? watchRect : nil)

        let cleanSpeak = decision.speak?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let verb = wakeOnChange ? "Watching" : "Waiting"
        overlay.hideCursor()
        telemetry.mode = .multiStep
        telemetry.statusMessage = cleanSpeak.isEmpty
            ? "\(stepPrefix)\(verb) \(Int(clampedSeconds.rounded()))s…"
            : "\(stepPrefix)\(verb) \(Int(clampedSeconds.rounded()))s · \(cleanSpeak.prefix(46))"
        overlay.updateTelemetry(telemetry)

        if wakeOnChange, decision.box != nil, let r = watchRect {
            overlay.showHighlight(quartzRect: r, duration: 1.2)
        }

        let waitBaseline = (wakeOnChange && watchRect == thinkRegion) ? thinkBaseSig : nil
        let identityProvider: (@Sendable () -> String)?
        if wakeOnChange {
            let axRef = axInspector
            identityProvider = { @Sendable in axRef.currentWindowIdentity() }
        } else {
            identityProvider = nil
        }
        let waitRes = await screenWatcher.waitPassively(
            seconds: clampedSeconds,
            wakeOnChange: wakeOnChange,
            regionQuartz: watchRect,
            baselineSignature: waitBaseline,
            initialWindowIdentity: wakeOnChange ? thinkBaseIdentity : nil,
            currentWindowIdentity: identityProvider,
            settleMs: decision.action == .waitForChange ? 260 : 600,
            onTick: { [weak self] remSec, totalSec in
                Task { @MainActor [weak self] in
                    guard let self, self.telemetry.mode == .multiStep else { return }
                    let status = cleanSpeak.isEmpty
                        ? "\(stepPrefix)\(verb) \(remSec)s / \(totalSec)s…"
                        : "\(stepPrefix)\(verb) \(remSec)s · \(cleanSpeak.prefix(46))"
                    self.telemetry.statusMessage = status
                    self.overlay.updateTelemetry(self.telemetry)
                }
            },
            shouldCancel: { [cursorDriver, session] in cursorDriver.isAbortRequested || session.hasPendingUserMessages }
        )
        if Task.isCancelled || cursorDriver.isAbortRequested { return true }

        let waitedSec = Double(waitRes.waitedMs) / 1000.0
        let effectNote: String
        if session.hasPendingUserMessages {
            effectNote = String(format: "%@ interrupted early after %.1fs because user spoke.", decision.action.rawValue, waitedSec)
        } else {
            switch waitRes.reason {
            case .pixelChange:
                effectNote = String(format: "%@ woke early after %.1fs (screen changed, diff=%.3f); capturing fresh screen.", decision.action.rawValue, waitedSec, waitRes.diff)
            case .titleChanged:
                effectNote = String(format: "%@ woke early after %.1fs (window title changed); capturing fresh screen.", decision.action.rawValue, waitedSec)
            case .timeout:
                effectNote = wakeOnChange
                    ? String(format: "%@ timed out after %.1fs with no visual change; capturing fresh screen.", decision.action.rawValue, waitedSec)
                    : String(format: "Waited %.1fs (wake-up timer expired); capturing fresh screen.", waitedSec)
            case .interrupted:
                effectNote = String(format: "%@ interrupted after %.1fs.", decision.action.rawValue, waitedSec)
            }
        }

        DiagnosticsLog.log("HARNESS_WAIT action=\(decision.action.rawValue) wakeOnChange=\(wakeOnChange) target=\(String(format: "%.1f", clampedSeconds))s reason=\(waitRes.reason.rawValue) waited=\(waitRes.waitedMs)ms")
        RunRecorder.shared.recordEffect(
            step: step,
            action: decision.action.rawValue,
            diff: waitRes.diff,
            settleMs: waitRes.waitedMs,
            titleChanged: waitRes.reason == .titleChanged
        )
        let waitChangedFlag: Bool? = wakeOnChange ? (waitRes.reason == .pixelChange || waitRes.reason == .titleChanged) : nil
        session.appendTurn(
            stepNumber: step,
            observationHeader: stepObsHeader,
            frameBase64: curFrame.jpegBase64,
            userMessage: turnUserMessageJoined,
            assistantThinking: stepThinking,
            assistantJSON: stepRawJSON,
            resultSummary: effectNote,
            hadVisualChange: waitChangedFlag,
            artifact: stepArtifact,
            retainFrame: retainHistoricalFrames,
            maxThinkingHistoryChars: maxThinkingHistoryChars
        )

        if decision.done == true && !session.hasPendingUserMessages {
            let elapsed = CFAbsoluteTimeGetCurrent() - cmdStart
            let finalSummary = cleanSpeak.isEmpty ? String(format: "Waited %.1fs", waitedSec) : cleanSpeak
            harness.completeActiveSession()
            telemetry.mode = .idle
            telemetry.statusMessage = String(format: "✓ %@ (%.1fs)", finalSummary, elapsed)
            overlay.updateTelemetry(telemetry)
            TactileSoundEngine.shared.play(.jobComplete)
            if !cleanSpeak.isEmpty {
                showReplyCard(
                    title: "Helldive",
                    body: cleanSpeak,
                    anchorQuartz: nil,
                    sourceBundleID: curBundleID,
                    autoDismissSeconds: 9.0
                )
            }
            return true
        }
        return false
    }

    private func launchSystem2(
        prompt: String,
        axSnap: AXSnapshot,
        visionAnalysis: VisionAnalysis?,
        sourceBundleID: String?,
        fallbackFrame: ScreenFrameSnapshot?
    ) {
        activeDeepGeneration &+= 1
        let myDeepGen = activeDeepGeneration
        activeDeepTask?.cancel()
        activeDeepTask = Task { @MainActor in
            defer {
                if self.activeDeepGeneration == myDeepGen {
                    self.activeDeepTask = nil
                    self.syncVoiceAgentBusy()
                }
            }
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
                        sourceBundleID: sourceBundleID,
                        duration: OverlayAnnotation.resolvedDuration(for: item.body)
                    )
                }

                overlay.setAnnotations(annotations)
                runLayoutSolve(forceRefreshAX: true)
                overlay.hideCursor()
                telemetry.lastSys2 = metrics
                telemetry.mode = .idle
                telemetry.statusMessage = String(format: "Placed %d note(s) in %.1fs (layout %.1fms)", annotations.count, metrics.totalMs / 1000.0, telemetry.lastLayoutMs)
                overlay.updateTelemetry(telemetry)
                TactileSoundEngine.shared.play(.jobComplete)
            } catch is CancellationError {
                // Aborted cleanly
            } catch {
                TactileSoundEngine.shared.play(.error)
                telemetry.mode = .error
                telemetry.statusMessage = "Explainer failed: \(error.localizedDescription)"
                overlay.updateTelemetry(telemetry)
            }
        }
        syncVoiceAgentBusy()
    }

    private func handleInterrupt(mode: AgentMode, message: String, preferCustomMessage: Bool = false) {
        activeCommandGeneration &+= 1
        activeDeepGeneration &+= 1
        activeCommandTask?.cancel()
        activeCommandTask = nil
        activeDeepTask?.cancel()
        activeDeepTask = nil
        activeStepUserInterruptHandler = nil
        syncVoiceAgentBusy()
        cursorDriver.requestAbort()
        Task { await brain.cancelActiveRequests() }
        overlay.hideCursor()
        if mode == .aborted {
            TactileSoundEngine.shared.play(.softDismiss)
            harness.clearAllSessions()
            overlay.clearAllOverlays()
            telemetry.mode = mode
            telemetry.statusMessage = message
        } else if mode == .humanOverride, let paused = harness.pauseActiveSession() {
            TactileSoundEngine.shared.play(.switchToggleOff)
            telemetry.mode = .paused
            telemetry.statusMessage = preferCustomMessage
                ? message
                : "Paused at step \(paused.stepCount) · ⌥⇧P resume or ⌥Space steer"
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

    @objc private func toggleVoiceModeMenu() {
        toggleVoiceMode()
    }

    @objc private func togglePauseMenu() {
        handleTogglePauseHotkey()
    }

    @objc private func resetConversationContext() {
        harness.clearAllSessions()
        clearReplyCard()
        telemetry.statusMessage = "Conversation context reset · ready for a fresh task"
        overlay.updateTelemetry(telemetry)
    }

    @objc private func clearOverlays() {
        TactileSoundEngine.shared.play(.softDismiss)
        overlay.clearAllOverlays()
        overlay.hideCursor()
        if telemetry.mode == .idle {
            telemetry.statusMessage = "Cleared · ⌥Space to command"
        }
        overlay.updateTelemetry(telemetry)
    }

    @objc private func selectAnnotationTimerPreset(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let preset = AnnotationTimerPreset(rawValue: raw) else {
            return
        }
        AnnotationTimerPreset.current = preset
        for (p, mi) in annotationTimerMenuItems {
            mi.state = (p == preset) ? .on : .off
        }
        telemetry.statusMessage = "Annotation timer: \(preset.menuTitle)"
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
        let bodyA = "Hover over this card to pause the countdown timer, then click X in the top-right to close it (Option-click X or press ⌥⇧X to clear all)."
        let bodyB = "Set the default timer in the HD menu under Annotation Timer (Auto, 8s, 15s, 30s, 60s, or Off). Cards stay put when you hover so you can read and dismiss easily."
        let sample = [
            OverlayAnnotation(
                anchorQuartzPoint: CGPoint(x: b.origin.x + b.width * 0.38, y: b.origin.y + b.height * 0.42),
                highlightQuartzRect: CGRect(x: b.origin.x + b.width * 0.35, y: b.origin.y + b.height * 0.40, width: 180, height: 42),
                title: "Timed Card A",
                body: bodyA,
                duration: OverlayAnnotation.resolvedDuration(for: bodyA)
            ),
            OverlayAnnotation(
                anchorQuartzPoint: CGPoint(x: b.origin.x + b.width * 0.62, y: b.origin.y + b.height * 0.56),
                highlightQuartzRect: CGRect(x: b.origin.x + b.width * 0.59, y: b.origin.y + b.height * 0.54, width: 170, height: 42),
                title: "Timed Card B",
                body: bodyB,
                duration: OverlayAnnotation.resolvedDuration(for: bodyB)
            ),
        ]
        overlay.setAnnotations(sample)
        runLayoutSolve(forceRefreshAX: true)
        telemetry.statusMessage = String(format: "Placed 2 sample cards (layout %.2f ms)", telemetry.lastLayoutMs)
        overlay.updateTelemetry(telemetry)
    }

    @objc private func dropSampleDrawings() {
        let display = screenWatcher.currentDisplayGeometry()
        let b = display.quartzBounds
        let now = CFAbsoluteTimeGetCurrent()
        let cx = b.origin.x + b.width * 0.50
        let cy = b.origin.y + b.height * 0.50

        let circleCenter = CGPoint(x: cx - 190, y: cy - 70)
        let samples: [OverlayDrawing] = [
            // 1. Resplendent Brand Violet circle around a target
            OverlayDrawing(
                tag: "sample_circle",
                kind: .circle,
                centerQuartz: circleCenter,
                radiusX: 48,
                radiusY: 48,
                colorName: "violet",
                strokeWidth: 2.8,
                label: "TARGET 01",
                createdAt: now,
                duration: 14.0
            ),
            // 2. Drafting arrow pointing cleanly at the circle
            OverlayDrawing(
                tag: "sample_arrow",
                kind: .arrow,
                startQuartz: CGPoint(x: circleCenter.x - 140, y: circleCenter.y - 105),
                endQuartz: CGPoint(x: circleCenter.x - 42, y: circleCenter.y - 32),
                colorName: "violet",
                strokeWidth: 2.8,
                label: "START HERE",
                createdAt: now,
                duration: 14.0
            ),
            // 3. Rounded rectangle frame
            OverlayDrawing(
                tag: "sample_rect",
                kind: .rect,
                quartzRect: CGRect(x: cx - 40, y: cy - 115, width: 220, height: 74),
                colorName: "teal",
                strokeWidth: 2.5,
                cornerRadius: 8.0,
                label: "PANEL REGION",
                createdAt: now,
                duration: 14.0
            ),
            // 4. Translucent Brand Gold highlighter band over text/UI line
            OverlayDrawing(
                tag: "sample_highlight",
                kind: .highlight,
                quartzRect: CGRect(x: cx - 40, y: cy - 6, width: 250, height: 26),
                colorName: "gold",
                label: "HIGHLIGHT",
                createdAt: now,
                duration: 14.0
            ),
            // 5. Dashed deep-indigo drafting guide line
            OverlayDrawing(
                tag: "sample_line",
                kind: .line,
                startQuartz: CGPoint(x: cx - 240, y: cy + 68),
                endQuartz: CGPoint(x: cx - 40, y: cy + 68),
                colorName: "ink",
                strokeWidth: 2.2,
                dashed: true,
                label: "ALIGN",
                createdAt: now,
                duration: 14.0
            ),
            // 6. Soft filled Brand Gold ellipse
            OverlayDrawing(
                tag: "sample_ellipse",
                kind: .ellipse,
                centerQuartz: CGPoint(x: cx + 275, y: cy - 68),
                radiusX: 74,
                radiusY: 40,
                colorName: "gold",
                strokeWidth: 2.6,
                filled: true,
                label: "ZONE B",
                createdAt: now,
                duration: 14.0
            ),
            // 7. Smooth freehand pen stroke (Catmull/quadratic smoothed path)
            OverlayDrawing(
                tag: "sample_path",
                kind: .path,
                pointsQuartz: [
                    CGPoint(x: cx + 24, y: cy + 72),
                    CGPoint(x: cx + 76, y: cy + 50),
                    CGPoint(x: cx + 132, y: cy + 92),
                    CGPoint(x: cx + 194, y: cy + 56),
                    CGPoint(x: cx + 252, y: cy + 84),
                    CGPoint(x: cx + 306, y: cy + 62),
                ],
                colorName: "violet",
                strokeWidth: 3.0,
                label: "FREEHAND PEN",
                createdAt: now,
                duration: 14.0
            ),
        ]

        overlay.addDrawings(samples, replaceExisting: true)
        if overlay.hasAnnotations {
            runLayoutSolve(forceRefreshAX: true)
        }
        telemetry.statusMessage = "Dropped 7 sample drawings (auto-fades in 14s · Esc×2 or CLR to clear)"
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

    @objc private func openMicrophoneSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }

    private func openSettingsWindow() {
        let latest = BrainBackendConfig.load()
        brainConfig = latest
        settingsWindow.show(config: latest)
    }

    @objc private func toggleTactileSoundsMenu() {
        let next = !TactileSoundEngine.isEnabled
        if next {
            TactileSoundEngine.isEnabled = true
            TactileSoundEngine.shared.play(.switchToggleOn)
        } else {
            TactileSoundEngine.shared.play(.switchToggleOff, ignoreEnabledFlag: true)
            TactileSoundEngine.isEnabled = false
        }
        soundEffectsMenuItem?.state = next ? .on : .off
        telemetry.statusMessage = next ? "Tactile switch sounds ON" : "Tactile switch sounds OFF"
        overlay.updateTelemetry(telemetry)
    }

    @objc private func openSettingsMenu() {
        openSettingsWindow()
    }

    @objc private func quitApp() {
        if TactileSoundEngine.isEnabled {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.065) {
                NSApp.terminate(nil)
            }
        } else {
            NSApp.terminate(nil)
        }
    }
}
