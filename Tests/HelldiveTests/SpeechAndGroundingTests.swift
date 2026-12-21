import AVFoundation
import CoreGraphics
import Foundation
import Testing
@testable import Helldive

@Suite("Vision OCR Target Lock-On")
struct VisionTextLockTests {
    @Test("Matches verbose 'COMPLETE status option' even with 24pt vertical offset")
    func matchesCompleteStatusOption() {
        let roughClick = CGPoint(x: 500, y: 300)
        let candidates = [
            ScreenWatcher.OCRTargetCandidate(text: "IN PROGRESS", quartzRect: CGRect(x: 470, y: 268, width: 90, height: 18)),
            ScreenWatcher.OCRTargetCandidate(text: "COMPLETE", quartzRect: CGRect(x: 470, y: 315, width: 80, height: 18)),
        ]
        let hit = ScreenWatcher.selectBestTextTargetMatch(
            target: "COMPLETE status option",
            quartzCenter: roughClick,
            candidates: candidates
        )
        #expect(hit?.matchedText == "COMPLETE")
    }

    @Test("Strips trailing location clause in 'COMPLETE option in the status dropdown'")
    func stripsPrepositionalLocationClause() {
        let roughClick = CGPoint(x: 500, y: 300)
        let candidates = [
            ScreenWatcher.OCRTargetCandidate(text: "COMPLETE", quartzRect: CGRect(x: 470, y: 314, width: 80, height: 18)),
            ScreenWatcher.OCRTargetCandidate(text: "Status", quartzRect: CGRect(x: 470, y: 270, width: 50, height: 18)),
        ]
        let hit = ScreenWatcher.selectBestTextTargetMatch(
            target: "COMPLETE option in the status dropdown",
            quartzCenter: roughClick,
            candidates: candidates
        )
        #expect(hit?.matchedText == "COMPLETE")
    }

    @Test("Strips trailing location clause in 'invoice INV-101652 link in the task description'")
    func stripsTaskDescriptionSuffix() {
        let roughClick = CGPoint(x: 600, y: 400)
        let candidates = [
            ScreenWatcher.OCRTargetCandidate(text: "invoice INV-101652", quartzRect: CGRect(x: 560, y: 408, width: 130, height: 18)),
            ScreenWatcher.OCRTargetCandidate(text: "Description", quartzRect: CGRect(x: 560, y: 365, width: 80, height: 18)),
        ]
        let hit = ScreenWatcher.selectBestTextTargetMatch(
            target: "invoice INV-101652 link in the task description",
            quartzCenter: roughClick,
            candidates: candidates
        )
        #expect(hit?.matchedText == "invoice INV-101652")
    }

    @Test("Preserves soft context nouns when they are the sole target ('Status dropdown', 'Reply button')")
    func preservesSoleSoftContextTargets() {
        let statusHit = ScreenWatcher.selectBestTextTargetMatch(
            target: "Status dropdown",
            quartzCenter: CGPoint(x: 200, y: 200),
            candidates: [
                ScreenWatcher.OCRTargetCandidate(text: "Status", quartzRect: CGRect(x: 185, y: 196, width: 50, height: 18)),
            ]
        )
        #expect(statusHit?.matchedText == "Status")

        let replyHit = ScreenWatcher.selectBestTextTargetMatch(
            target: "Reply button",
            quartzCenter: CGPoint(x: 200, y: 200),
            candidates: [
                ScreenWatcher.OCRTargetCandidate(text: "Reply", quartzRect: CGRect(x: 185, y: 192, width: 46, height: 18)),
            ]
        )
        #expect(replyHit?.matchedText == "Reply")
    }

    @Test("Rejects upward snap onto external field label above a form input ('Security code CVC field')")
    func rejectsUpwardFormLabelSnap() {
        let insideCVCBox = CGPoint(x: 1263, y: 533)
        let labelAbove = ScreenWatcher.OCRTargetCandidate(
            text: "Security code",
            quartzRect: CGRect(x: 1229, y: 517, width: 80, height: 16) // midY = 525 -> shiftY = -8pt UPWARD
        )
        let hit = ScreenWatcher.selectBestTextTargetMatch(
            target: "Security code CVC field",
            quartzCenter: insideCVCBox,
            candidates: [labelAbove]
        )
        #expect(hit == nil)
    }

    @Test("Allows inside-input placeholder lock ('Search box' -> 'Search messages')")
    func allowsInsideInputPlaceholder() {
        let roughClick = CGPoint(x: 400, y: 120)
        let placeholder = ScreenWatcher.OCRTargetCandidate(
            text: "Search messages",
            quartzRect: CGRect(x: 350, y: 106, width: 110, height: 16) // midY = 114 -> shiftY = -6pt
        )
        let hit = ScreenWatcher.selectBestTextTargetMatch(
            target: "Search box",
            quartzCenter: roughClick,
            candidates: [placeholder]
        )
        #expect(hit?.matchedText == "Search messages")
    }

    @Test("Preserves quoted literal target with 'in' ('Click \"Sign in with Google\"')")
    func preservesQuotedLiteralTarget() {
        let hit = ScreenWatcher.selectBestTextTargetMatch(
            target: "Click \"Sign in with Google\"",
            quartzCenter: CGPoint(x: 500, y: 400),
            candidates: [
                ScreenWatcher.OCRTargetCandidate(text: "Sign in with Google", quartzRect: CGRect(x: 440, y: 392, width: 130, height: 20)),
            ]
        )
        #expect(hit?.matchedText == "Sign in with Google")
    }

    @Test("Locks onto exact same-row toolbar tab up to 145pt horizontally (e.g. 'Memory' +100pt from 'CPU') while rejecting off-row or fuzzy distant matches")
    func locksExactSameRowToolbarTab() {
        let roughClickOnCPU = CGPoint(x: 1754, y: 528)
        let candidates = [
            ScreenWatcher.OCRTargetCandidate(text: "CPU", quartzRect: CGRect(x: 1740, y: 518, width: 32, height: 18)),
            ScreenWatcher.OCRTargetCandidate(text: "Memory", quartzRect: CGRect(x: 1825, y: 514, width: 60, height: 18)), // mid=(1855, 523) -> shift=(+101, -5)
            ScreenWatcher.OCRTargetCandidate(text: "Energy", quartzRect: CGRect(x: 1910, y: 514, width: 56, height: 18)),
        ]
        let hit = ScreenWatcher.selectBestTextTargetMatch(
            target: "Memory",
            quartzCenter: roughClickOnCPU,
            candidates: candidates
        )
        #expect(hit?.matchedText == "Memory")

        // Exact match on a DIFFERENT row (dy = 48pt > 28pt) at +101pt MUST still be rejected
        let offRow = ScreenWatcher.selectBestTextTargetMatch(
            target: "Memory",
            quartzCenter: roughClickOnCPU,
            candidates: [
                ScreenWatcher.OCRTargetCandidate(text: "Memory", quartzRect: CGRect(x: 1825, y: 567, width: 60, height: 18)),
            ]
        )
        #expect(offRow == nil)

        // Fuzzy non-exact text at +110pt MUST still be rejected
        let fuzzyFar = ScreenWatcher.selectBestTextTargetMatch(
            target: "Memory",
            quartzCenter: roughClickOnCPU,
            candidates: [
                ScreenWatcher.OCRTargetCandidate(text: "Memory Pressure", quartzRect: CGRect(x: 1824, y: 518, width: 100, height: 18)),
            ]
        )
        #expect(fuzzyFar == nil)
    }
}

@Suite("Real-Time Speech Barge-In & Action Segregator")
@MainActor
struct SpeechActionRouterTests {
    @Test("Deterministic <1ms barge-in catches emergency halts and ignores dictation")
    func deterministicBargeInPrecision() {
        // Emergency repeated halts
        let stop3 = SpeechActionRouter.detectImmediateBargeIn(in: SpeechActionRouter.tokenize("Stop, stop, stop"))
        #expect(stop3 != nil)
        #expect(stop3?.abort == false)
        #expect(stop3?.consumedWordCount == 3)

        let stopThenSteer = SpeechActionRouter.detectImmediateBargeIn(
            in: SpeechActionRouter.tokenize("Stop, stop, don't click send, change the greeting to hi Dan")
        )
        #expect(stopThenSteer != nil)
        #expect(stopThenSteer?.abort == false)
        #expect(stopThenSteer?.consumedWordCount == 2)

        let midSentenceStop = SpeechActionRouter.detectImmediateBargeIn(
            in: SpeechActionRouter.tokenize("Oh wait no stop stop stop open Slack instead")
        )
        #expect(midSentenceStop != nil)
        #expect(midSentenceStop?.abort == false)
        #expect(midSentenceStop?.consumedWordCount == 6)

        // Hard aborts
        let cancel = SpeechActionRouter.detectImmediateBargeIn(in: SpeechActionRouter.tokenize("Cancel that"))
        #expect(cancel?.abort == true)
        #expect(cancel?.consumedWordCount == 2)

        let neverMind = SpeechActionRouter.detectImmediateBargeIn(in: SpeechActionRouter.tokenize("Never mind"))
        #expect(neverMind?.abort == true)

        // Prohibitive interrupt
        let dontClick = SpeechActionRouter.detectImmediateBargeIn(in: SpeechActionRouter.tokenize("Don't click send"))
        #expect(dontClick != nil)
        #expect(dontClick?.abort == false)
        #expect(dontClick?.isProhibitive == true)
        #expect(dontClick?.consumedWordCount == 0)

        // Dictation & wait-tool false positive guards (MUST NOT trigger barge-in)
        #expect(SpeechActionRouter.detectImmediateBargeIn(in: SpeechActionRouter.tokenize("Tell her to stop by tomorrow")) == nil)
        #expect(SpeechActionRouter.detectImmediateBargeIn(in: SpeechActionRouter.tokenize("Type stop into the search box")) == nil)
        #expect(SpeechActionRouter.detectImmediateBargeIn(in: SpeechActionRouter.tokenize("Click the stop button")) == nil)
        #expect(SpeechActionRouter.detectImmediateBargeIn(in: SpeechActionRouter.tokenize("Look for the bus stop")) == nil)
        #expect(SpeechActionRouter.detectImmediateBargeIn(in: SpeechActionRouter.tokenize("Wait 15 seconds for the build to finish")) == nil)
        #expect(SpeechActionRouter.detectImmediateBargeIn(in: SpeechActionRouter.tokenize("Wait for the page to load")) == nil)
    }

    @Test("Prefix alignment handles ASR split/merged compound words ('G mail' -> 'Gmail')")
    func prefixAlignmentHandlesASRRevisions() {
        let finalWords = SpeechActionRouter.tokenize("Open Gmail and email Kaira about the dropdown")
        let alignedExact = SpeechActionRouter.alignCommittedPrefix(committed: ["open", "gmail"], against: finalWords)
        #expect(alignedExact == 2)

        let alignedSplit = SpeechActionRouter.alignCommittedPrefix(committed: ["open", "g", "mail"], against: finalWords)
        #expect(alignedSplit == 2)

        let alignedTypo = SpeechActionRouter.alignCommittedPrefix(committed: ["open", "gmal"], against: finalWords)
        #expect(alignedTypo == 2)
    }

    @Test("Verbatim verification allows leading spoken fillers and rejects hallucinations")
    func verbatimAndSafetyGuardrails() {
        let liveWords = SpeechActionRouter.tokenize("Open Gmail and email Kaira")
        let exact = SpeechActionRouter.verifyVerbatimLeadingPrefix(chunk: "Open Gmail", against: liveWords)
        #expect(exact?.skipCount == 0 && exact?.matchedCount == 2)
        #expect(SpeechActionRouter.verifyVerbatimLeadingPrefix(chunk: "Launch Mail", against: liveWords) == nil)

        // Real-world spoken fillers ("uh", "Yeah and I'll") that previously rejected 11/13 proactive commands
        let uhOpen = SpeechActionRouter.tokenize("uh open Chrome and then hit sign with Google")
        let m1 = SpeechActionRouter.verifyVerbatimLeadingPrefix(chunk: "open Chrome", against: uhOpen)
        #expect(m1?.skipCount == 1 && m1?.matchedCount == 2)

        let yeahInbox = SpeechActionRouter.tokenize("Yeah and I'll go to inbox and then look at Deborah")
        let m2 = SpeechActionRouter.verifyVerbatimLeadingPrefix(chunk: "go to inbox", against: yeahInbox)
        #expect(m2?.skipCount == 3 && m2?.matchedCount == 3)

        // Still rejects hallucinated action even after fillers
        #expect(SpeechActionRouter.verifyVerbatimLeadingPrefix(chunk: "delete inbox", against: yeahInbox) == nil)

        // Pure backchannel filter
        #expect(SpeechActionRouter.isPureBackchannel("Okay") == true)
        #expect(SpeechActionRouter.isPureBackchannel("Uh huh") == true)
        #expect(SpeechActionRouter.isPureBackchannel("All right") == true)
        #expect(SpeechActionRouter.isPureBackchannel("Send the CSV") == false)
        #expect(SpeechActionRouter.isPureBackchannel("The one uh yeah") == false)

        #expect(SpeechActionRouter.isSafeProactiveChunk(SpeechActionRouter.tokenize("Open Gmail")) == true)
        #expect(SpeechActionRouter.isSafeProactiveChunk(SpeechActionRouter.tokenize("Go to ClickUp")) == true)
        #expect(SpeechActionRouter.isSafeProactiveChunk(SpeechActionRouter.tokenize("Scroll down")) == true)

        // Dangling / incomplete / destructive chunks MUST be held
        #expect(SpeechActionRouter.isSafeProactiveChunk(SpeechActionRouter.tokenize("Open the")) == false)
        #expect(SpeechActionRouter.isSafeProactiveChunk(SpeechActionRouter.tokenize("Click")) == false)
        #expect(SpeechActionRouter.isSafeProactiveChunk(SpeechActionRouter.tokenize("Send the email")) == false)
        #expect(SpeechActionRouter.isSafeProactiveChunk(SpeechActionRouter.tokenize("Pay the invoice")) == false)
        #expect(SpeechActionRouter.isSafeProactiveChunk(SpeechActionRouter.tokenize("Delete the draft")) == false)
    }

    @Test("Zero-silence barge-in followed seamlessly by live correction with zero duplicates")
    @MainActor
    func streamingBargeInThenCorrection() {
        let localCfg = BrainBackendConfig(backend: "local", baseURL: nil, apiKey: nil, model: nil, defaultReasoningEffort: nil, localReasoningEffort: nil, contextWindowTokens: nil)
        let router = SpeechActionRouter(brainConfig: localCfg)
        var isBusy = true
        var bargeIns: [(abort: Bool, reason: String)] = []
        var finals: [(chunk: String, cont: Bool, corr: Bool)] = []

        router.isAgentBusyProvider = { isBusy }
        router.onImmediateBargeIn = { abort, reason in
            bargeIns.append((abort, reason))
            isBusy = false
        }
        router.onFinalActionChunk = { chunk, _, cont, corr in
            finals.append((chunk, cont, corr))
        }

        router.beginUtterance(id: 1)
        // Partial 1 while user keeps talking (no silence!)
        router.handlePartial(utteranceID: 1, transcript: "Stop, stop")
        #expect(bargeIns.count == 1)
        #expect(bargeIns[0].abort == false)

        // Partial 2: user keeps talking ("stop, open Slack")
        router.handlePartial(utteranceID: 1, transcript: "Stop, stop, stop, open Slack")
        #expect(bargeIns.count == 1) // no duplicate barge-in

        // Final utterance arrives after user stops speaking
        router.handleFinal(utteranceID: 1, transcript: "Stop, stop, stop, open Slack", asrMs: 55)
        #expect(finals.count == 1)
        #expect(finals[0].chunk == "open Slack")
        #expect(finals[0].corr == true)
    }

    @Test("Standalone 'Stop, stop, stop' or 'Don't click that' stays paused on finalization")
    @MainActor
    func standaloneStopStaysPaused() {
        let localCfg = BrainBackendConfig(backend: "local", baseURL: nil, apiKey: nil, model: nil, defaultReasoningEffort: nil, localReasoningEffort: nil, contextWindowTokens: nil)
        let router = SpeechActionRouter(brainConfig: localCfg)
        var isBusy = true
        var bargeIns = 0
        var dispatched: [String] = []

        router.isAgentBusyProvider = { isBusy }
        router.onImmediateBargeIn = { _, _ in
            bargeIns += 1
            isBusy = false
        }
        router.onProactiveActionChunk = { c, _ in dispatched.append(c) }
        router.onFinalActionChunk = { c, _, _, _ in dispatched.append(c) }

        router.beginUtterance(id: 10)
        router.handlePartial(utteranceID: 10, transcript: "Stop, stop")
        router.handleFinal(utteranceID: 10, transcript: "Stop, stop, stop", asrMs: 40)
        #expect(bargeIns == 1)
        #expect(dispatched.isEmpty)

        // Standalone prohibitive halt ("Don't click that")
        isBusy = true
        router.beginUtterance(id: 11)
        router.handlePartial(utteranceID: 11, transcript: "Don't click")
        router.handleFinal(utteranceID: 11, transcript: "Don't click that", asrMs: 42)
        #expect(bargeIns == 2)
        #expect(dispatched.isEmpty)

        // Prohibitive halt WITH real follow-up correction ("Don't click send, attach the PDF first")
        isBusy = true
        router.beginUtterance(id: 12)
        router.handlePartial(utteranceID: 12, transcript: "Don't click")
        router.handleFinal(utteranceID: 12, transcript: "Don't click send, attach the PDF first", asrMs: 60)
        #expect(bargeIns == 3)
        #expect(dispatched == ["Don't click send, attach the PDF first"])
    }

    @Test("Proactive leading chunk dispatches mid-speech and deduplicates cleanly on finalization")
    @MainActor
    func proactiveDispatchAndDeduplication() {
        let localCfg = BrainBackendConfig(backend: "local", baseURL: nil, apiKey: nil, model: nil, defaultReasoningEffort: nil, localReasoningEffort: nil, contextWindowTokens: nil)
        let router = SpeechActionRouter(brainConfig: localCfg)
        var proactive: [(String, Bool)] = []
        var finals: [(String, Bool, Bool)] = []

        router.isAgentBusyProvider = { false }
        router.onProactiveActionChunk = { chunk, cont in proactive.append((chunk, cont)) }
        router.onFinalActionChunk = { chunk, _, cont, corr in finals.append((chunk, cont, corr)) }

        router.beginUtterance(id: 20)
        router.handlePartial(utteranceID: 20, transcript: "Open Gmail and email")
        #expect(proactive.count == 1)
        #expect(proactive[0].0 == "Open Gmail")
        #expect(proactive[0].1 == false)

        router.handleFinal(utteranceID: 20, transcript: "Open Gmail and email Kaira about the dropdown fix", asrMs: 58)
        #expect(finals.count == 1)
        #expect(finals[0].0 == "email Kaira about the dropdown fix")
        #expect(finals[0].1 == true)
        #expect(finals[0].2 == false)
    }

    @Test("Live Cloud Decision Gate smoke test (opt-in via HELLDIVE_LIVE_GATE_TEST=1)")
    @MainActor
    func liveCloudGateEndToEnd() async throws {
        guard ProcessInfo.processInfo.environment["HELLDIVE_LIVE_GATE_TEST"] == "1" else { return }
        let cfg = BrainBackendConfig.load()
        guard cfg.isCloud else { return }

        let router = SpeechActionRouter(brainConfig: cfg)
        var proactive: [(String, Bool)] = []
        var finals: [(String, Bool, Bool)] = []

        router.isAgentBusyProvider = { false }
        router.onProactiveActionChunk = { chunk, cont in proactive.append((chunk, cont)) }
        router.onFinalActionChunk = { chunk, _, cont, corr in finals.append((chunk, cont, corr)) }

        router.beginUtterance(id: 99)
        router.handlePartial(utteranceID: 99, transcript: "Open Gmail and email")

        // Wait up to 3.0s for the ~450ms cloud decision gate to respond
        let deadline = CFAbsoluteTimeGetCurrent() + 3.0
        while proactive.isEmpty && CFAbsoluteTimeGetCurrent() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }

        #expect(proactive.count == 1)
        #expect(proactive[0].0 == "Open Gmail")
        #expect(proactive[0].1 == false)

        // Now finalize the full sentence and verify ONLY the remaining delta dispatches
        router.handleFinal(utteranceID: 99, transcript: "Open Gmail and email Kaira about the dropdown fix", asrMs: 62)
        #expect(finals.count == 1)
        #expect(finals[0].0 == "email Kaira about the dropdown fix")
        #expect(finals[0].1 == true)
        #expect(finals[0].2 == false)
    }
}

@Suite("API URL Normalization")
struct BrainBackendURLTests {
    @Test("Normalizes root, /v1, /api/v1, and full /chat/completions API URLs cleanly")
    func normalizesChatCompletionsURLs() {
        let root = BrainBackendConfig.chatCompletionsURL(from: URL(string: "https://ollama.com")!)
        #expect(root.absoluteString == "https://ollama.com/v1/chat/completions")

        let withV1 = BrainBackendConfig.chatCompletionsURL(from: URL(string: "https://api.openai.com/v1")!)
        #expect(withV1.absoluteString == "https://api.openai.com/v1/chat/completions")

        let openRouter = BrainBackendConfig.chatCompletionsURL(from: URL(string: "https://openrouter.ai/api/v1/")!)
        #expect(openRouter.absoluteString == "https://openrouter.ai/api/v1/chat/completions")

        let alreadyFull = BrainBackendConfig.chatCompletionsURL(from: URL(string: "https://custom.host/v1/chat/completions")!)
        #expect(alreadyFull.absoluteString == "https://custom.host/v1/chat/completions")

        #expect(BrainBackendConfig.normalizedBaseURLString("  https://api.openai.com/v1/chat/completions/ ") == "https://api.openai.com/v1")
        #expect(BrainBackendConfig.normalizedBaseURLString("https://ollama.com///") == "https://ollama.com")
        #expect(BrainBackendConfig.normalizedBaseURLString("http://127.0.0.1:11434/api/chat/") == "http://127.0.0.1:11434")

        #expect(BrainBackendConfig.ollamaChatURL(from: URL(string: "http://127.0.0.1:11434")!).absoluteString == "http://127.0.0.1:11434/api/chat")
        #expect(BrainBackendConfig.ollamaChatURL(from: URL(string: "http://127.0.0.1:11434/v1")!).absoluteString == "http://127.0.0.1:11434/api/chat")
        #expect(BrainBackendConfig.ollamaChatURL(from: URL(string: "http://127.0.0.1:11434/api/chat")!).absoluteString == "http://127.0.0.1:11434/api/chat")
        #expect(BrainBackendConfig.ollamaTagsURL(from: URL(string: "http://127.0.0.1:11434")!).absoluteString == "http://127.0.0.1:11434/api/tags")

        // OpenCode Go endpoints & session header detection
        let ocZenGo = BrainBackendConfig.chatCompletionsURL(from: URL(string: "https://opencode.ai/zen/go/v1")!)
        #expect(ocZenGo.absoluteString == "https://opencode.ai/zen/go/v1/chat/completions")
        let ocInfGo = BrainBackendConfig.chatCompletionsURL(from: URL(string: "https://opencode.ai/inference/go/v1")!)
        #expect(ocInfGo.absoluteString == "https://opencode.ai/inference/go/v1/chat/completions")
        #expect(BrainBackendConfig.isOpenCodeHost(ocZenGo) == true)
        #expect(BrainBackendConfig.isOpenCodeHost(URL(string: "https://ollama.com/v1/chat/completions")!) == false)
        #expect(BrainBackendConfig.openCodeSessionHeaderValue(sessionID: "ABC-123") == "helldive-ABC-123")
        #expect(BrainBackendConfig.openCodeSessionHeaderValue(sessionID: "helldive-xyz") == "helldive-xyz")
        #expect(BrainBackendConfig.openCodeSessionHeaderValue(sessionID: nil) == "helldive-default")
    }

    @Test("Sanitizes reasoning_effort cleanly for OpenCode Go vision models while leaving non-OpenCode hosts untouched")
    func sanitizesOpenCodeGoReasoningEfforts() {
        // Non-OpenCode hosts pass through unchanged
        #expect(QwenOllamaClient.sanitizedOpenAIReasoningEffort("none", model: "deepseek-v4.1-flash:1214", isOpenCode: false) == "none")

        // DeepSeek V4.1 Flash on OpenCode Go accepts ["low", "high", "max"]
        #expect(QwenOllamaClient.sanitizedOpenAIReasoningEffort("none", model: "deepseek-v4.1-flash", isOpenCode: true) == "low")
        #expect(QwenOllamaClient.sanitizedOpenAIReasoningEffort("medium", model: "deepseek-v4.1-flash-fast", isOpenCode: true) == "high")
        #expect(QwenOllamaClient.sanitizedOpenAIReasoningEffort("max", model: "deepseek-v4.1-flash", isOpenCode: true) == "max")

        // Grok / Qwen4 map max -> xhigh; Gemini 4 maps max -> high; GPT-6 Luna keeps none/max
        #expect(QwenOllamaClient.sanitizedOpenAIReasoningEffort("max", model: "grok-4.7", isOpenCode: true) == "xhigh")
        #expect(QwenOllamaClient.sanitizedOpenAIReasoningEffort("max", model: "qwen4-max", isOpenCode: true) == "xhigh")
        #expect(QwenOllamaClient.sanitizedOpenAIReasoningEffort("max", model: "gemini-4-argon", isOpenCode: true) == "high")
        #expect(QwenOllamaClient.sanitizedOpenAIReasoningEffort("none", model: "gpt-6-luna", isOpenCode: true) == "none")
        #expect(QwenOllamaClient.sanitizedOpenAIReasoningEffort("none", model: "claude-haiku-5-5", isOpenCode: true) == "low")

        // Non-reasoning / toggle-only models omit reasoning_effort
        #expect(QwenOllamaClient.sanitizedOpenAIReasoningEffort("high", model: "jev-1.16", isOpenCode: true) == nil)
        #expect(QwenOllamaClient.sanitizedOpenAIReasoningEffort("high", model: "mimo-v2.6-flash", isOpenCode: true) == nil)
    }

    @Test("Local Ollama backend preserves cloud credentials, maps Muse Glimmer think levels, and converts messages")
    func localOllamaBackendConfigAndConversion() throws {
        // Backward-compatible decode of old config without ollama* fields
        let legacyJSON = #"{"backend":"cloud","baseURL":"https://ollama.com","apiKey":"test-key","model":"deepseek-v4.1-flash:1214"}"#
        let legacy = try JSONDecoder().decode(BrainBackendConfig.self, from: Data(legacyJSON.utf8))
        #expect(legacy.backendKind == .cloud)
        #expect(legacy.isCloud == true)
        #expect(legacy.isOllama == false)
        #expect(legacy.effectiveContextWindowTokens == 400_000)

        var switched = legacy
        switched.backend = "ollama"
        switched.ollamaBaseURL = "http://127.0.0.1:11434"
        switched.ollamaModel = "muse-glimmer-1.5:30b-nvfp4"
        switched.ollamaReasoningEffort = "low"
        #expect(switched.backendKind == .ollama)
        #expect(switched.isOllama == true)
        #expect(switched.isCloud == false)
        #expect(switched.apiKey == "test-key") // Cloud API key preserved!
        #expect(switched.effectiveContextWindowTokens == 20_480)
        #expect(switched.effectiveOllamaMaxImageWidth == 1024)
        #expect(switched.effectiveOllamaMaxImageHeight == 640)

        // Muse Glimmer thinking level mapping
        #expect(QwenOllamaClient.normalizedOllamaEffortLabel("max", model: "muse-glimmer-1.5:30b-nvfp4") == "xhigh")
        #expect(QwenOllamaClient.normalizedOllamaEffortLabel("max", model: "qwen3-vl:8b") == "high")
        #expect(QwenOllamaClient.normalizedOllamaEffortLabel("minimal", model: "muse-glimmer-1.5:30b-nvfp4") == "low")
        #expect((QwenOllamaClient.ollamaThinkParameter(for: "none", model: "muse-glimmer-1.5:30b-nvfp4") as? Bool) == false)
        #expect((QwenOllamaClient.ollamaThinkParameter(for: "low", model: "muse-glimmer-1.5:30b-nvfp4") as? String) == "low")

        // Multimodal OpenAI -> native Ollama /api/chat message conversion
        let openAIMsgs: [[String: Any]] = [
            ["role": "system", "content": "sys"],
            ["role": "assistant", "content": "{\"action\":\"wait\"}", "reasoning_content": "thinking trace"],
            [
                "role": "user",
                "content": [
                    ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,AAAA1234"]],
                    ["type": "text", "text": "Click OK"],
                ],
            ],
        ]
        let ollamaMsgs = QwenOllamaClient.convertMessagesForOllama(openAIMsgs)
        #expect(ollamaMsgs.count == 3)
        #expect((ollamaMsgs[1]["thinking"] as? String) == "thinking trace")
        #expect((ollamaMsgs[2]["content"] as? String) == "Click OK")
        #expect((ollamaMsgs[2]["images"] as? [String]) == ["AAAA1234"])
    }

    @Test("SpeechActionRouter uses local boundary mode (zero GPU contention) when backend is ollama")
    @MainActor
    func speechRouterAvoidsOllamaGPUContention() {
        let ollamaCfg = BrainBackendConfig(
            backend: "ollama",
            baseURL: "https://ollama.com",
            apiKey: "unused-cloud-key",
            model: "deepseek-v4.1-flash:1214",
            ollamaBaseURL: "http://127.0.0.1:11434",
            ollamaModel: "muse-glimmer-1.5:30b-nvfp4",
            ollamaReasoningEffort: "low"
        )
        #expect(ollamaCfg.isOllama == true)
        #expect(ollamaCfg.isCloud == false)

        let router = SpeechActionRouter(brainConfig: ollamaCfg)
        var proactive: [String] = []
        router.isAgentBusyProvider = { false }
        router.onProactiveActionChunk = { chunk, _ in proactive.append(chunk) }

        router.beginUtterance(id: 99)
        router.handlePartial(utteranceID: 99, transcript: "Open Chrome and check my calendar")
        #expect(proactive == ["Open Chrome"])
    }
}

@Suite("Harness Speed, Decoding & Resume Reliability")
struct HarnessSpeedAndReliabilityTests {
    @Test("Decodes stringified coordinates in AgentDecision (e.g. x:\"250\")")
    func decodesStringifiedCoordinates() throws {
        let raw = #"{"x":"250","action":"drag","end_x":"23","end_y":139,"y":"78"}"#
        let dec = try JSONDecoder().decode(AgentDecision.self, from: Data(raw.utf8))
        #expect(dec.action == .drag)
        #expect(dec.x == 250.0)
        #expect(dec.y == 78.0)
        #expect(dec.endX == 23.0)
        #expect(dec.endY == 139.0)
    }

    @Test("Synthesizes 0-retry JSON from XML-tagged actions (<action>click</action> <x>960</x> <y>500</y>)")
    func synthesizesXMLTaggedActions() throws {
        let xmlClick = "<action>click</action> <x>960</x> <y>500</y> <target>Compose</target>"
        let jsonStr = QwenOllamaClient.synthesizeJSONFromXMLTags(from: xmlClick)
        #expect(jsonStr != nil)
        let dec = try JSONDecoder().decode(AgentDecision.self, from: Data(jsonStr!.utf8))
        #expect(dec.action == .click)
        #expect(dec.x == 960.0)
        #expect(dec.y == 500.0)
        #expect(dec.target == "Compose")

        let xmlType = "<action>type</action> <text>in:sent to:greg</text>"
        let typeStr = QwenOllamaClient.synthesizeJSONFromXMLTags(from: xmlType)
        #expect(typeStr != nil)
        let typeDec = try JSONDecoder().decode(AgentDecision.self, from: Data(typeStr!.utf8))
        #expect(typeDec.action == .type)
        #expect(typeDec.text == "in:sent to:greg")
    }

    @Test("Decodes quit_app batch and atomic click+type actions cleanly")
    func decodesQuitAppAndAtomicType() throws {
        let batchQuit = #"{"action":"quit_app","apps":["Zed","Firefox","YouTube"],"done":false,"speak":"Quitting Zed, Firefox, and YouTube."}"#
        let q1 = try JSONDecoder().decode(AgentDecision.self, from: Data(batchQuit.utf8))
        #expect(q1.action == .quitApp)
        #expect(q1.apps == ["Zed", "Firefox", "YouTube"])

        let aliasQuit = #"{"action":"close_app","app":"Firefox"}"#
        let q2 = try JSONDecoder().decode(AgentDecision.self, from: Data(aliasQuit.utf8))
        #expect(q2.action == .quitApp)
        #expect(q2.app == "Firefox")

        let atomicType = #"{"action":"type","x":700,"y":730,"target":"Ask anything","text":"Hello world","then_keys":["return"]}"#
        let t1 = try JSONDecoder().decode(AgentDecision.self, from: Data(atomicType.utf8))
        #expect(t1.action == .type)
        #expect(t1.x == 700)
        #expect(t1.y == 730)
        #expect(t1.target == "Ask anything")
        #expect(t1.text == "Hello world")
        #expect(t1.thenKeys == ["return"])
    }

    @Test("Unwraps stringified JSON arrays in keys (Step 4 regression) and distinguishes type vs annotate with x,y (Step 8 regression)")
    func fixesStringifiedKeysAndTypeVsAnnotate() throws {
        // Exact Step 4 regression payload from DeepSeek tool_call
        let badKeysJSON = """
        {"action":"key","keys":"[\\"cmd+a\\", \\"type:We need really satisfying physical switch sounds.\\"],\\n\\"speak\\": \\"Replacing text.\\"\\n"}
        """
        let keyDec = try JSONDecoder().decode(AgentDecision.self, from: Data(badKeysJSON.utf8))
        #expect(keyDec.action == .key)
        #expect(keyDec.keys == ["cmd+a", "type:We need really satisfying physical switch sounds."])

        // Exact Step 8 regression payload: generic tool_call(name="action", {x, y, text}) without duration_s -> type
        let typeTool = QwenOllamaClient.synthesizeJSONFromToolCall(
            name: "action",
            arguments: #"{"x":800,"y":870,"text":"We need physical switch sounds."}"#
        )
        #expect(typeTool != nil)
        let typeDec = try JSONDecoder().decode(AgentDecision.self, from: Data(typeTool!.utf8))
        #expect(typeDec.action == .type)
        #expect(typeDec.x == 800)
        #expect(typeDec.y == 870)

        // Generic tool_call(name="action", {x, y, text, speak}) without done:true/duration_s -> still type!
        let typeWithSpeak = QwenOllamaClient.synthesizeJSONFromToolCall(
            name: "action",
            arguments: #"{"x":800,"y":870,"text":"We need physical switch sounds.","speak":"Typing message."}"#
        )
        #expect(typeWithSpeak != nil)
        let typeSpeakDec = try JSONDecoder().decode(AgentDecision.self, from: Data(typeWithSpeak!.utf8))
        #expect(typeSpeakDec.action == .type)

        // Explicit annotate fields (duration_s or terminal done:true without then_keys/target) still infer annotate
        let annTool = QwenOllamaClient.synthesizeJSONFromToolCall(
            name: "action",
            arguments: #"{"x":600,"y":750,"text":"48 GB RAM used","duration_s":12}"#
        )
        #expect(annTool != nil)
        let annDec = try JSONDecoder().decode(AgentDecision.self, from: Data(annTool!.utf8))
        #expect(annDec.action == .annotate)

        let annDoneTool = QwenOllamaClient.synthesizeJSONFromToolCall(
            name: "action",
            arguments: #"{"x":520,"y":120,"text":"Antigravity is open.","done":true}"#
        )
        #expect(annDoneTool != nil)
        let annDoneDec = try JSONDecoder().decode(AgentDecision.self, from: Data(annDoneTool!.utf8))
        #expect(annDoneDec.action == .annotate)
    }

    @Test("TactileSoundEngine synthesizes valid, audible, non-clipping 48kHz stereo PCM WAVs playable by AVAudioPlayer")
    func synthesizesValidTactileSwitchWAVs() throws {
        for effect in TactileSoundEngine.SoundEffect.allCases {
            let wav = TactileSoundEngine.synthesizeWAVData(for: effect, variant: 0)
            #expect(wav.count > 1000)
            #expect(String(data: wav.prefix(4), encoding: .ascii) == "RIFF")
            #expect(String(data: wav.subdata(in: 8..<12), encoding: .ascii) == "WAVE")
            // Verify non-silent, non-clipping audio payload
            let pcm = wav.dropFirst(44)
            var peak: Int32 = 0
            pcm.withUnsafeBytes { raw in
                let samples = raw.bindMemory(to: Int16.self)
                for s in samples {
                    peak = max(peak, abs(Int32(s)))
                }
            }
            #expect(peak >= 2500)
            #expect(peak <= 32767)
            // Verify AVFoundation decodes the exact in-memory WAV cleanly
            let player = try AVAudioPlayer(data: wav)
            #expect(player.duration > 0.02)
            #expect(player.numberOfChannels == 2)
        }
        // Verify switchClick variants differ subtly so repeated clicks feel organic
        let v0 = TactileSoundEngine.synthesizeWAVData(for: .switchClick, variant: 0)
        let v1 = TactileSoundEngine.synthesizeWAVData(for: .switchClick, variant: 1)
        #expect(v0 != v1)
    }

    @Test("Turn 0 goal stays immutable across live voice updates and pause/resume finds pausedSession")
    @MainActor
    func immutableTurn0GoalAndPauseResume() {
        let harness = AgentHarness()
        let res = harness.resolveSession(for: "Open Chrome and check Wave", defaultReasoningEffort: "medium")
        guard case let .fresh(session) = res else {
            Issue.record("Expected fresh session")
            return
        }
        session.stepCount = 3
        session.enqueueUserMessage("Export November as CSV")

        // Turn 0 goal MUST stay immutable (`originalGoal`) to preserve KV prefix cache hits!
        let ctx = session.buildTurnContext(liveUserMessages: session.drainPendingUserMessages())
        #expect(ctx.goal == "Open Chrome and check Wave")
        #expect(ctx.liveUserMessages == ["Export November as CSV"])

        // Pausing moves session to `pausedSession`, and resuming finds it cleanly!
        let paused = harness.pauseActiveSession()
        #expect(paused != nil)
        #expect(harness.activeSession == nil)
        #expect(harness.pausedSession?.id == session.id)

        let resumed = harness.resolveSession(for: "continue", defaultReasoningEffort: "medium")
        guard case let .resumed(resumedSession, steered) = resumed else {
            Issue.record("Expected resumed session")
            return
        }
        #expect(resumedSession.id == session.id)
        #expect(steered == false)
        #expect(harness.activeSession?.id == session.id)
        #expect(harness.pausedSession == nil)
    }

    @Test("Cloud native tool-calling preserves verbatim untruncated reasoning, tool_calls, screenshots, and 100% byte-identical KV prefix across turns")
    func cloudToolModePreservesReasoningAndKVCachePrefix() throws {
        // Host capability detection
        #expect(BrainBackendConfig.supportsMultimodalToolMessages(baseURL: URL(string: "https://ollama.com")!, backendKind: .cloud) == true)
        #expect(BrainBackendConfig.supportsMultimodalToolMessages(baseURL: URL(string: "https://opencode.ai/zen/go/v1")!, backendKind: .cloud) == false)
        #expect(BrainBackendConfig.shouldRetainHistoricalFrames(backendKind: .cloud, contextWindowTokens: 400_000) == true)
        #expect(BrainBackendConfig.shouldRetainHistoricalFrames(backendKind: .ollama, contextWindowTokens: 20_480) == false)
        #expect(BrainBackendConfig.shouldRetainHistoricalFrames(backendKind: .local, contextWindowTokens: 8_192) == false)

        // Empty `{}` tool call arguments must return nil (prevents 17-step json_retry regressions!)
        #expect(QwenOllamaClient.synthesizeJSONFromToolCall(name: "action", arguments: "{}") == nil)
        #expect(QwenOllamaClient.synthesizeJSONFromToolCall(name: "helldive_action", arguments: "{}") == nil)
        let validTool = QwenOllamaClient.synthesizeJSONFromToolCall(
            name: "helldive_action",
            arguments: #"{"action":"scroll","done":false,"scroll_dir":"down","speak":"Scrolling down.","x":250,"y":280}"#
        )
        #expect(validTool != nil)

        let session = HarnessSession(goal: "Check Bambu Studio plates", defaultReasoningEffort: "high")
        let longReasoning1 = "OBSERVED_PLATE_1_01_DRIVE_STL " + String(repeating: "detailed analysis ", count: 220) // > 4000 chars (must NOT truncate!)
        let longReasoning2 = "OBSERVED_PLATE_2_02_FORK_AND_PLATE_3 " + String(repeating: "more analysis ", count: 220)
        let rawArgs1 = #"{"x":250,"y":280,"action":"scroll","scroll_dir":"down","done":false,"speak":"Scrolling."}"#
        let rawArgs2 = #"{"x":18,"y":292,"action":"click","done":false,"speak":"Expanding Plate 3."}"#

        // Turn 1
        session.stepCount = 1
        let ctx1 = session.buildTurnContext()
        let b1 = QwenOllamaClient.buildCloudToolMessages(
            harnessContext: ctx1,
            observationHeader: "Step 1/120 | Active app: Bambu Studio | Image: 660x386 px",
            desktopWinLine: "Visible windows: Bambu Studio (\"* Untitled\")",
            appProfileSummary: "Bambu Studio, Google Chrome",
            activeOverlays: [],
            activeDrawings: [],
            recentCompletedCommands: [],
            liveFrameBase64: "FRAME_BASE64_STEP_1",
            multimodalToolMessages: true
        )
        #expect(b1.messages.count == 2) // [system, user]
        #expect(b1.reportedAppProfile == "Bambu Studio, Google Chrome")
        #expect(b1.reportedVisibleWindows == "Visible windows: Bambu Studio (\"* Untitled\")")
        let bytes1 = try JSONSerialization.data(withJSONObject: b1.messages, options: [.sortedKeys])

        let art1 = StepTurnArtifact(
            sentObservationText: b1.sentObservationText,
            sentToolResultText: b1.sentToolResultText,
            assistantContent: "",
            assistantThinking: longReasoning1,
            toolCalls: [RecordedToolCall(id: "call_t1", name: "helldive_action", arguments: rawArgs1)],
            reportedAppProfile: b1.reportedAppProfile,
            reportedVisibleWindows: b1.reportedVisibleWindows
        )
        session.appendTurn(
            stepNumber: 1,
            observationHeader: "Step 1/120 | Active app: Bambu Studio | Image: 660x386 px",
            frameBase64: "FRAME_BASE64_STEP_1",
            assistantThinking: longReasoning1,
            assistantJSON: rawArgs1,
            resultSummary: "Executed scroll (Scrolled down): visual change detected (global=0.042).",
            hadVisualChange: true,
            artifact: art1,
            retainFrame: true,
            maxThinkingHistoryChars: 0
        )
        #expect(session.turnHistory[0].assistantThinking == longReasoning1) // 100% untruncated!
        #expect(session.turnHistory[0].frameBase64 == "FRAME_BASE64_STEP_1")

        // Turn 2 (with live user speech delivered inside role:"tool" to keep interleaved thinking intact!)
        session.stepCount = 2
        session.enqueueUserMessage("Also check Plate 3")
        let ctx2 = session.buildTurnContext(liveUserMessages: session.drainPendingUserMessages())
        let b2 = QwenOllamaClient.buildCloudToolMessages(
            harnessContext: ctx2,
            observationHeader: "Step 2/120 | Active app: Bambu Studio | Image: 660x386 px",
            desktopWinLine: "Visible windows: Bambu Studio (\"* Untitled\")", // unchanged -> deduplicated!
            appProfileSummary: "Bambu Studio, Google Chrome",               // unchanged -> deduplicated!
            activeOverlays: [],
            activeDrawings: [],
            recentCompletedCommands: [],
            liveFrameBase64: "FRAME_BASE64_STEP_2",
            multimodalToolMessages: true
        )
        #expect(b2.messages.count == 4) // [system, user1, assistant1, tool1]
        #expect(b2.reportedAppProfile == nil)
        #expect(b2.reportedVisibleWindows == nil)
        #expect((b2.messages[3]["role"] as? String) == "tool")
        #expect((b2.messages[3]["tool_call_id"] as? String) == "call_t1")
        // Verify messages[0..<2] are 100% BYTE-FOR-BYTE IDENTICAL to Turn 1!
        let prefix2Bytes = try JSONSerialization.data(withJSONObject: Array(b2.messages.prefix(2)), options: [.sortedKeys])
        #expect(prefix2Bytes == bytes1)
        // Verify assistant1 preserves FULL verbatim reasoning_content + verbatim raw arguments
        #expect((b2.messages[2]["reasoning_content"] as? String) == longReasoning1)
        let tcArr = b2.messages[2]["tool_calls"] as? [[String: Any]]
        #expect((tcArr?.first?["id"] as? String) == "call_t1")
        #expect(((tcArr?.first?["function"] as? [String: Any])?["arguments"] as? String) == rawArgs1)

        let bytes2 = try JSONSerialization.data(withJSONObject: b2.messages, options: [.sortedKeys])
        let art2 = StepTurnArtifact(
            sentObservationText: b2.sentObservationText,
            sentToolResultText: b2.sentToolResultText,
            assistantContent: "",
            assistantThinking: longReasoning2,
            toolCalls: [
                RecordedToolCall(id: "call_t2_a", name: "helldive_action", arguments: rawArgs2),
                RecordedToolCall(id: "call_t2_b", name: "helldive_action", arguments: rawArgs2), // extra parallel tool call safety check
            ],
            reportedAppProfile: b2.reportedAppProfile,
            reportedVisibleWindows: b2.reportedVisibleWindows
        )
        session.appendTurn(
            stepNumber: 2,
            observationHeader: "Step 2/120 | Active app: Bambu Studio | Image: 660x386 px",
            frameBase64: "FRAME_BASE64_STEP_2",
            assistantThinking: longReasoning2,
            assistantJSON: rawArgs2,
            resultSummary: "Executed click (Expanding Plate 3).",
            hadVisualChange: true,
            artifact: art2,
            retainFrame: true,
            maxThinkingHistoryChars: 0
        )

        // Turn 3
        session.stepCount = 3
        let ctx3 = session.buildTurnContext()
        let b3 = QwenOllamaClient.buildCloudToolMessages(
            harnessContext: ctx3,
            observationHeader: "Step 3/120 | Active app: Bambu Studio | Image: 660x386 px",
            desktopWinLine: "Visible windows: Bambu Studio (\"* Untitled\")",
            appProfileSummary: "Bambu Studio, Google Chrome",
            activeOverlays: [],
            activeDrawings: [],
            recentCompletedCommands: [],
            liveFrameBase64: "FRAME_BASE64_STEP_3",
            multimodalToolMessages: true
        )
        // [system, user1, asst1, tool1, asst2, tool2_primary, tool2_extra_skipped]
        #expect(b3.messages.count == 7)
        let prefix3Bytes = try JSONSerialization.data(withJSONObject: Array(b3.messages.prefix(4)), options: [.sortedKeys])
        #expect(prefix3Bytes == bytes2) // 100% byte-identical prefix across Turn 2 -> Turn 3!
        #expect((b3.messages[5]["tool_call_id"] as? String) == "call_t2_a")
        #expect((b3.messages[6]["tool_call_id"] as? String) == "call_t2_b")
    }

    @Test("Compaction triggers on retained image byte budget and re-anchors post-compaction history cleanly with role:user")
    func compactionReAnchorsToolChainWithoutOrphanedToolMessage() {
        let session = HarnessSession(goal: "Inspect all lower leg plates", defaultReasoningEffort: "high")
        session.updateWorkspaceNotes("01-drive, 02-fork confirmed", append: false)
        let dummyFrame = String(repeating: "A", count: 2000)

        for i in 1...10 {
            session.stepCount = i
            let art = StepTurnArtifact(
                sentObservationText: "Result of Step \(i - 1): ok\nStep \(i)/120 | Active app: Bambu Studio",
                assistantContent: "",
                assistantThinking: "Thinking step \(i)",
                toolCalls: [RecordedToolCall(id: "call_\(i)", name: "helldive_action", arguments: #"{"action":"scroll","done":false,"speak":"s"}"#)]
            )
            session.appendTurn(
                stepNumber: i,
                observationHeader: "Step \(i)/120 | Active app: Bambu Studio",
                frameBase64: dummyFrame,
                assistantThinking: "Thinking step \(i)",
                assistantJSON: #"{"action":"scroll","done":false,"speak":"s"}"#,
                resultSummary: "Scrolled down.",
                hadVisualChange: true,
                artifact: art,
                retainFrame: true,
                maxThinkingHistoryChars: 0
            )
        }

        // Retained bytes = 10 * 2000 = 20_000 -> triggers compaction when cap is 15_000 even if promptTokens == 0!
        #expect(session.retainedFrameBase64Bytes == 20_000)
        #expect(session.needsCompaction(thresholdTokens: 400_000, maxRetainedImageBytes: 15_000) == true)

        let oldTurns = session.oldestTurnsForCompaction(keepRecent: 4)
        #expect(oldTurns.count == 6)
        session.applyCompaction(summary: "Steps 1-6: confirmed Plate 1 and Plate 2.", compactedCount: oldTurns.count)
        #expect(session.turnHistory.count == 4)
        #expect(session.retainedFrameBase64Bytes == 8_000)
        #expect(session.compactedContext?.contains("01-drive, 02-fork confirmed") == true)

        // Post-compaction messages MUST start with [system, user (NOT orphaned role:tool!), assistant, tool, ...]
        session.stepCount = 11
        let ctx = session.buildTurnContext()
        let built = QwenOllamaClient.buildCloudToolMessages(
            harnessContext: ctx,
            observationHeader: "Step 11/120 | Active app: Bambu Studio",
            desktopWinLine: "Visible windows: Bambu Studio",
            appProfileSummary: "Bambu Studio",
            activeOverlays: [],
            activeDrawings: [],
            recentCompletedCommands: [],
            liveFrameBase64: "FRAME_11",
            multimodalToolMessages: true
        )
        #expect((built.messages[0]["role"] as? String) == "system")
        #expect((built.messages[1]["role"] as? String) == "user")
        #expect((built.messages[2]["role"] as? String) == "assistant")
        #expect((built.messages[3]["role"] as? String) == "tool")
        #expect((built.messages[3]["tool_call_id"] as? String) == "call_7")
    }

    @Test("Live Cloud DeepSeek native tool-calling preserves reasoning & hits KV cache end-to-end (opt-in via HELLDIVE_LIVE_CLOUD_CACHE_TEST=1)")
    func liveCloudDeepSeekReasoningAndKVCache() async throws {
        guard ProcessInfo.processInfo.environment["HELLDIVE_LIVE_CLOUD_CACHE_TEST"] == "1" else { return }
        let cfg = BrainBackendConfig.load()
        guard cfg.isCloud,
              let urlStr = cfg.baseURL, let baseURL = URL(string: urlStr),
              let apiKey = cfg.apiKey, let model = cfg.model else { return }

        let client = QwenOllamaClient(
            baseURL: baseURL,
            apiKey: apiKey,
            model: model,
            backendKind: .cloud,
            numCtx: cfg.effectiveContextWindowTokens
        )
        let session = HarnessSession(
            goal: "Remember codeword SOLARIS_902 in your thinking, scroll down once, then report both the codeword and what you saw.",
            defaultReasoningEffort: "low"
        )
        let disp = DisplayGeometry(displayID: CGMainDisplayID(), quartzBounds: CGRect(x: 0, y: 0, width: 660, height: 386), scaleFactor: 2.0, imagePixelSize: CGSize(width: 660, height: 386))
        let ax = AXSnapshot(timestamp: Date(), appName: "Bambu Studio", pid: 1, bundleID: "com.bambulab.bambu-studio", windowTitle: "* Untitled", windowFrame: disp.quartzBounds, caretFrame: nil, mousePosition: CGPoint(x: 100, y: 100), elements: [], captureLatencyMs: 1.0)

        let img1Path = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Helldive-runs/20261221-072832-F36D37/step-102-scroll.jpg")
        let img2Path = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Helldive-runs/20261221-072832-F36D37/step-103-scroll.jpg")
        let b64_1 = (try? Data(contentsOf: img1Path).base64EncodedString()) ?? ""
        let b64_2 = (try? Data(contentsOf: img2Path).base64EncodedString()) ?? ""
        let frame1 = b64_1.isEmpty ? nil : ScreenFrameSnapshot(id: 1, timestamp: Date(), display: disp, jpegBase64: b64_1, cgImage: nil, width: 660, height: 386, byteCount: b64_1.count, encodeLatencyMs: 1, changedFraction: 1)
        let frame2 = b64_2.isEmpty ? nil : ScreenFrameSnapshot(id: 2, timestamp: Date(), display: disp, jpegBase64: b64_2, cgImage: nil, width: 660, height: 386, byteCount: b64_2.count, encodeLatencyMs: 1, changedFraction: 1)

        // Step 1
        session.stepCount = 1
        let out1 = try await client.decideNextStep(
            harnessContext: session.buildTurnContext(),
            axSnapshot: ax,
            appProfileSummary: "Bambu Studio",
            activeOverlays: [],
            freshFrame: frame1
        )
        #expect(!out1.artifact.toolCalls.isEmpty)
        #expect(out1.metrics.recoveryNote == nil)
        session.appendTurn(
            stepNumber: 1,
            observationHeader: out1.observationHeader,
            frameBase64: frame1?.jpegBase64,
            assistantThinking: out1.thinking,
            assistantJSON: out1.rawJSON,
            resultSummary: "Executed scroll (Scrolled down): visual change detected (global=0.042).",
            hadVisualChange: true,
            artifact: out1.artifact,
            retainFrame: true,
            maxThinkingHistoryChars: 0
        )

        // Step 2
        session.stepCount = 2
        session.enqueueUserMessage("Now call done and state your Step 1 codeword plus the filenames visible across both screenshots.")
        let out2 = try await client.decideNextStep(
            harnessContext: session.buildTurnContext(liveUserMessages: session.drainPendingUserMessages()),
            axSnapshot: ax,
            appProfileSummary: "Bambu Studio",
            activeOverlays: [],
            freshFrame: frame2
        )
        #expect(!out2.artifact.toolCalls.isEmpty)
        #expect(out2.metrics.recoveryNote == nil)
        #expect(out2.metrics.cachedTokens >= 512)
        let speak2 = out2.decision.speak ?? out2.rawJSON
        #expect(speak2.contains("SOLARIS_902"))
        print("LIVE_SWIFT_VERIFY T1: p=\(out1.metrics.promptTokens) c=\(out1.metrics.cachedTokens) rc=\(out1.thinking.count) tc=\(out1.artifact.toolCalls.first?.name ?? "nil") | T2: p=\(out2.metrics.promptTokens) c=\(out2.metrics.cachedTokens) (\(String(format: "%.1f", Double(out2.metrics.cachedTokens) * 100.0 / Double(max(out2.metrics.promptTokens, 1))))%) speak=\(speak2)")
    }
}
