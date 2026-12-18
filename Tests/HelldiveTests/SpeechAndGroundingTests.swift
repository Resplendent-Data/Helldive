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

    @Test("Verbatim verification and high-risk action guardrails")
    func verbatimAndSafetyGuardrails() {
        let liveWords = SpeechActionRouter.tokenize("Open Gmail and email Kaira")
        #expect(SpeechActionRouter.verifyVerbatimLeadingPrefix(chunk: "Open Gmail", against: liveWords) == 2)
        #expect(SpeechActionRouter.verifyVerbatimLeadingPrefix(chunk: "Launch Mail", against: liveWords) == nil)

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
    }
}
