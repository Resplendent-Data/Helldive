import Foundation

/// A word tokenized from a live ASR transcript together with its exact source range and normalized form.
/// Preserves contractions as single tokens (`"don't"` -> `"dont"`) for clean barge-in and prefix alignment.
public struct SpokenWord: Sendable, Equatable {
    public let raw: String
    public let normalized: String
    public let range: Range<String.Index>

    public init(raw: String, normalized: String, range: Range<String.Index>) {
        self.raw = raw
        self.normalized = normalized
        self.range = range
    }
}

/// Result of deterministic <1ms zero-silence barge-in detection on live partial speech.
public struct BargeInDetection: Sendable, Equatable {
    /// `true` for hard cancel/abort ("cancel that", "never mind"), `false` for instant pause/stop ("stop, stop, stop", "hold on", "don't click").
    public let abort: Bool
    /// Leading word count in `uncommittedWords` consumed by the stop phrase itself (0 when prohibitive instruction like "don't click send" should remain available if followed by a correction).
    public let consumedWordCount: Int
    /// Whether this was a prohibitive phrase ("don't click...") rather than pure stop filler ("stop, stop").
    public let isProhibitive: Bool
    /// Short human-readable match reason for telemetry and diagnostics.
    public let reason: String
}

/// Real-time streaming speech decision & action segregation router sitting between `VoiceEngine` (Parakeet ANE)
/// and Helldive's main computer-use agent:
/// 1. **Path A (<1ms Deterministic Zero-Silence Barge-In):** Halts Helldive the instant live partials contain
///    imperative stop/cancel commands ("Stop, stop, stop", "Hold on", "Cancel that", "Don't click") WITHOUT waiting
///    for the user to pause speaking, while strictly ignoring normal dictation ("Tell her to stop by tomorrow").
/// 2. **Path B (~450ms Proactive Action Segregator):** Runs a fast non-thinking decision model (`reasoning_effort: "none"`)
///    in single-flight mode on growing live partial transcripts to extract self-contained leading actions
///    (e.g. `"Open Gmail"` from `"Open Gmail and email Kaira..."`) and dispatch them immediately while the user keeps speaking.
/// 3. **Exact Prefix Reconciliation & Deduplication:** Tracks committed tokens across ASR revisions (including
///    split/merged words like `"G mail"` -> `"Gmail"`) so finalizing an utterance dispatches ONLY the uncommitted tail.
@MainActor
public final class SpeechActionRouter {
    // MARK: - Callbacks
    public var isAgentBusyProvider: (() -> Bool)?
    public var onImmediateBargeIn: ((_ abort: Bool, _ reason: String) -> Void)?
    public var onProactiveActionChunk: ((_ chunk: String, _ isContinuation: Bool) -> Void)?
    public var onFinalActionChunk: ((_ chunk: String, _ asrMs: Double, _ isContinuation: Bool, _ isCorrection: Bool) -> Void)?

    // MARK: - Configuration & Networking
    private var brainConfig: BrainBackendConfig
    private let session: URLSession
    private let openCodeVoiceSessionID: String = "speech-\(UUID().uuidString.prefix(12).lowercased())"

    // MARK: - Per-Utterance Streaming State
    private var activeUtteranceID: UInt64 = 0
    private var isUtteranceFinalized: Bool = false
    private var committedTokens: [String] = []
    private var dispatchedChunks: [String] = []
    private var didBargeInStopThisUtterance: Bool = false
    private var bargeInWasProhibitiveOnly: Bool = false
    private var latestPartialText: String = ""
    private var lastEvaluatedTailKey: String = ""
    private var lastEvaluatedWordCount: Int = 0
    private var inFlightGateTask: Task<Void, Never>?
    private var hasPendingReevaluation: Bool = false

    private struct GateResponse: Decodable {
        let ready: Bool
        let chunk: String
        let stop: Bool?
    }

    private static let gateSystemPrompt = """
    You are a real-time voice command segregator sitting in front of a macOS computer-use agent.
    The user is STILL SPEAKING right now. You receive JSON with:
    - "dispatched": leading actions already sent to the agent (may be empty)
    - "live": the remaining words spoken so far (may end mid-sentence)
    - "agent_busy": whether the agent is currently executing an action

    Decide if "live" begins with a COMPLETE, SELF-CONTAINED leading action clause that the agent can safely start executing RIGHT NOW while the user keeps talking.
    Respond with ONLY one JSON object (no markdown): {"ready": bool, "chunk": string, "stop": bool}

    Rules:
    1. "stop": true ONLY when the user is directly commanding the agent to halt/cancel right now (e.g. "stop", "hold on", "wait don't click", "cancel that"). NEVER true for normal dictation mentioning the word "stop" (e.g. "tell her to stop by tomorrow").
    2. "ready": true ONLY when "live" begins with a complete, unambiguous action whose target is already spoken (e.g. "Open Gmail" in "Open Gmail and email", "Go to ClickUp" in "Go to ClickUp and mark the", "Switch to Chrome" in "Switch to Chrome and check", "Scroll down" in "Scroll down and look for").
    3. "chunk": MUST be an EXACT verbatim leading prefix of "live" containing ONLY that complete leading action (drop trailing "and", "then", or unfinished clauses).
    4. "ready": false if "live" is incomplete, mid-object, or specifying message content or a destructive action whose details are still being spoken (e.g. "Open", "Click the", "Email Kaira about", "Type hello", "Delete the").
    """

    public init(brainConfig: BrainBackendConfig = BrainBackendConfig.load()) {
        self.brainConfig = brainConfig
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 3.5
        cfg.timeoutIntervalForResource = 4.5
        self.session = URLSession(configuration: cfg)
    }

    public func updateBrainConfig(_ config: BrainBackendConfig) {
        self.brainConfig = config
    }

    public func reset() {
        inFlightGateTask?.cancel()
        inFlightGateTask = nil
        activeUtteranceID = 0
        isUtteranceFinalized = false
        committedTokens.removeAll(keepingCapacity: true)
        dispatchedChunks.removeAll(keepingCapacity: true)
        didBargeInStopThisUtterance = false
        bargeInWasProhibitiveOnly = false
        latestPartialText = ""
        lastEvaluatedTailKey = ""
        lastEvaluatedWordCount = 0
        hasPendingReevaluation = false
    }

    // MARK: - Live Utterance Lifecycle

    public func beginUtterance(id: UInt64) {
        inFlightGateTask?.cancel()
        inFlightGateTask = nil
        activeUtteranceID = id
        isUtteranceFinalized = false
        committedTokens.removeAll(keepingCapacity: true)
        dispatchedChunks.removeAll(keepingCapacity: true)
        didBargeInStopThisUtterance = false
        bargeInWasProhibitiveOnly = false
        latestPartialText = ""
        lastEvaluatedTailKey = ""
        lastEvaluatedWordCount = 0
        hasPendingReevaluation = false
    }

    public func cancelUtterance(id: UInt64) {
        guard id == activeUtteranceID else { return }
        inFlightGateTask?.cancel()
        inFlightGateTask = nil
        isUtteranceFinalized = true
        hasPendingReevaluation = false
    }

    /// Processes a live partial transcript while the user is STILL speaking.
    public func handlePartial(utteranceID: UInt64, transcript: String) {
        if utteranceID != activeUtteranceID {
            beginUtterance(id: utteranceID)
        }
        guard !isUtteranceFinalized else { return }
        let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        latestPartialText = trimmed

        let allWords = Self.tokenize(trimmed)
        guard !allWords.isEmpty else { return }

        let committedCount = Self.alignCommittedPrefix(committed: committedTokens, against: allWords)
        let uncommittedWords = Array(allWords.dropFirst(committedCount))
        guard !uncommittedWords.isEmpty else { return }

        let agentBusy = isAgentBusyProvider?() ?? false

        // PATH A: Deterministic <1ms zero-silence barge-in while Helldive is actively working
        if agentBusy && !didBargeInStopThisUtterance,
           let bargeIn = Self.detectImmediateBargeIn(in: uncommittedWords) {
            didBargeInStopThisUtterance = true
            bargeInWasProhibitiveOnly = bargeIn.isProhibitive
            inFlightGateTask?.cancel()
            inFlightGateTask = nil
            hasPendingReevaluation = false

            if bargeIn.consumedWordCount > 0 {
                let consumed = uncommittedWords.prefix(bargeIn.consumedWordCount).map(\.normalized)
                committedTokens.append(contentsOf: consumed)
                lastEvaluatedTailKey = ""
                lastEvaluatedWordCount = 0
            }

            DiagnosticsLog.log("VOICE_BARGE_IN id=\(utteranceID) abort=\(bargeIn.abort) consumed=\(bargeIn.consumedWordCount) reason=\"\(bargeIn.reason)\" partial=\"\(trimmed.prefix(72))\"")
            onImmediateBargeIn?(bargeIn.abort, bargeIn.reason)
            return
        }

        // If we already barged in during this utterance, swallow extra immediate stop repetitions (e.g. 3rd "stop")
        if didBargeInStopThisUtterance && !bargeInWasProhibitiveOnly {
            let extraStopCount = Self.countLeadingStopRepetitions(in: uncommittedWords)
            if extraStopCount > 0 {
                committedTokens.append(contentsOf: uncommittedWords.prefix(extraStopCount).map(\.normalized))
                lastEvaluatedTailKey = ""
                lastEvaluatedWordCount = 0
            }
        }

        // Recompute uncommitted slice after any stop-filler consumption
        let updatedCommittedCount = Self.alignCommittedPrefix(committed: committedTokens, against: allWords)
        let freshUncommitted = Array(allWords.dropFirst(updatedCommittedCount))
        let glueSkip = Self.leadingGlueWordCount(
            in: freshUncommitted,
            afterPriorDispatch: !dispatchedChunks.isEmpty || didBargeInStopThisUtterance
        )
        let clauseWords = Array(freshUncommitted.dropFirst(glueSkip))
        guard clauseWords.count >= 2 else { return }

        let tailText = Self.substring(of: trimmed, for: clauseWords)
        let tailKey = clauseWords.map(\.normalized).joined(separator: " ")
        guard tailKey != lastEvaluatedTailKey else { return }

        // Gate pacing: trigger on first >=2 words, every >=2 new words, or immediately upon crossing a clause boundary
        let wordDelta = clauseWords.count - lastEvaluatedWordCount
        let crossedBoundary = Self.hasClauseBoundaryCue(in: clauseWords, rawTail: tailText)
        guard lastEvaluatedWordCount == 0 || wordDelta >= 2 || (wordDelta >= 1 && crossedBoundary) else {
            return
        }

        // Single-flight coalescing: never pile up concurrent HTTP calls
        if inFlightGateTask != nil {
            hasPendingReevaluation = true
            return
        }

        // Local-only mode: never compete with local GPU VLM; use fast deterministic clause-boundary segregator instead
        guard brainConfig.isCloud,
              let urlStr = brainConfig.baseURL,
              let baseURL = URL(string: urlStr),
              let apiKey = brainConfig.apiKey, !apiKey.isEmpty,
              let model = brainConfig.model, !model.isEmpty else {
            lastEvaluatedTailKey = tailKey
            lastEvaluatedWordCount = clauseWords.count
            if let detChunk = Self.fallbackDeterministicClauseSplit(uncommittedWords: clauseWords) {
                commitAndDispatchProactiveChunk(
                    utteranceID: utteranceID,
                    proposedChunk: detChunk,
                    latencyMs: 0.0,
                    source: "local-boundary"
                )
            }
            return
        }

        lastEvaluatedTailKey = tailKey
        lastEvaluatedWordCount = clauseWords.count
        hasPendingReevaluation = false

        let dispatchedSummary = dispatchedChunks.joined(separator: "; ")
        let evalAgentBusy = isAgentBusyProvider?() ?? false
        let evalURL = baseURL
        let evalKey = apiKey
        let evalModel = model

        inFlightGateTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let t0 = CFAbsoluteTimeGetCurrent()
            let gateResult = await self.queryCloudDecisionGate(
                baseURL: evalURL,
                apiKey: evalKey,
                model: evalModel,
                dispatched: dispatchedSummary,
                liveTail: tailText,
                agentBusy: evalAgentBusy
            )
            let latencyMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0

            // Always clear in-flight slot for this task
            guard self.activeUtteranceID == utteranceID, !self.isUtteranceFinalized, !Task.isCancelled else {
                self.inFlightGateTask = nil
                return
            }
            self.inFlightGateTask = nil

            if let decision = gateResult {
                // Backup LLM stop catch (for subtle phrasings the deterministic matcher skipped)
                if decision.stop == true,
                   (self.isAgentBusyProvider?() ?? false),
                   !self.didBargeInStopThisUtterance,
                   !Self.looksLikeDictationMentioningStop(tailText) {
                    self.didBargeInStopThisUtterance = true
                    self.bargeInWasProhibitiveOnly = false
                    DiagnosticsLog.log(String(format: "VOICE_BARGE_IN_LLM id=%llu (%.0fms) tail=\"%@\"", utteranceID, latencyMs, String(tailText.prefix(64))))
                    self.onImmediateBargeIn?(false, "Voice stop")
                    return
                }

                if decision.ready, !decision.chunk.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    self.commitAndDispatchProactiveChunk(
                        utteranceID: utteranceID,
                        proposedChunk: decision.chunk,
                        latencyMs: latencyMs,
                        source: "cloud-gate"
                    )
                }
            }

            // If new speech arrived while this gate call was in flight, immediately evaluate the freshest tail
            if self.hasPendingReevaluation && !self.isUtteranceFinalized && self.activeUtteranceID == utteranceID {
                self.hasPendingReevaluation = false
                let freshest = self.latestPartialText
                if !freshest.isEmpty {
                    self.handlePartial(utteranceID: utteranceID, transcript: freshest)
                }
            }
        }
    }

    /// Reconciles the finalized utterance after silence endpointing, stripping any already-dispatched leading chunks
    /// or consumed barge-in stop words so Helldive receives ONLY the remaining uncommitted delta (zero duplicates!).
    public func handleFinal(utteranceID: UInt64, transcript: String, asrMs: Double) {
        if utteranceID != activeUtteranceID {
            beginUtterance(id: utteranceID)
        }
        inFlightGateTask?.cancel()
        inFlightGateTask = nil
        isUtteranceFinalized = true
        hasPendingReevaluation = false

        let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let finalWords = Self.tokenize(trimmed)
        guard !finalWords.isEmpty else { return }

        let alignedCommitted = Self.alignCommittedPrefix(committed: committedTokens, against: finalWords)
        var remainingWords = Array(finalWords.dropFirst(alignedCommitted))

        // If we barged in earlier during this utterance, strip any leftover leading stop filler words
        if didBargeInStopThisUtterance {
            if !bargeInWasProhibitiveOnly {
                let extraStops = Self.countLeadingStopRepetitions(in: remainingWords)
                if extraStops > 0 {
                    remainingWords.removeFirst(extraStops)
                }
            } else if remainingWords.count <= 4 {
                // Pure standalone prohibitive halt ("Don't click that", "Don't send it"): stay paused!
                DiagnosticsLog.log("VOICE_FINAL_STAY_PAUSED id=\(utteranceID) prohibitive=\"\(trimmed)\"")
                return
            }
        } else {
            // Check if the entire utterance was a short stop/cancel command that finalized before a partial ran
            if let wholeBarge = Self.detectImmediateBargeIn(in: remainingWords) {
                let agentBusy = isAgentBusyProvider?() ?? false
                if wholeBarge.consumedWordCount >= remainingWords.count {
                    // Pure stop/cancel utterance (e.g. "Stop, stop, stop" or "Cancel that")
                    DiagnosticsLog.log("VOICE_FINAL_HALT id=\(utteranceID) abort=\(wholeBarge.abort) busy=\(agentBusy) reason=\"\(wholeBarge.reason)\"")
                    if agentBusy || wholeBarge.abort {
                        onImmediateBargeIn?(wholeBarge.abort, wholeBarge.reason)
                    }
                    return
                }
                if wholeBarge.isProhibitive && remainingWords.count <= 4 {
                    if agentBusy {
                        onImmediateBargeIn?(false, wholeBarge.reason)
                    }
                    return
                }
                // User spoke stop + immediate correction in a single fast breath (e.g. "Stop, open Slack")
                if agentBusy {
                    onImmediateBargeIn?(wholeBarge.abort, wholeBarge.reason)
                }
                if wholeBarge.consumedWordCount > 0 {
                    remainingWords.removeFirst(wholeBarge.consumedWordCount)
                }
            }
        }

        let hadPriorProactive = !dispatchedChunks.isEmpty
        let glueSkip = Self.leadingGlueWordCount(
            in: remainingWords,
            afterPriorDispatch: hadPriorProactive || didBargeInStopThisUtterance
        )
        if glueSkip > 0 && remainingWords.count - glueSkip >= 1 {
            remainingWords.removeFirst(glueSkip)
        }

        guard !remainingWords.isEmpty else {
            DiagnosticsLog.log("VOICE_FINAL_DEDUPED id=\(utteranceID) committed=\(dispatchedChunks.count) bargedIn=\(didBargeInStopThisUtterance)")
            return
        }

        let remainingText = Self.substring(of: trimmed, for: remainingWords)
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",.;:-")))
        guard remainingText.unicodeScalars.filter({ CharacterSet.alphanumerics.contains($0) }).count >= 2 else {
            DiagnosticsLog.log("VOICE_FINAL_DEDUPED id=\(utteranceID) trivialTail=\"\(remainingText)\"")
            return
        }

        // Drop tiny politeness/filler tails left over after proactive dispatch (e.g. "please", "thanks")
        if hadPriorProactive && remainingWords.count == 1 && Self.trailingPoliteFillers.contains(remainingWords[0].normalized) {
            DiagnosticsLog.log("VOICE_FINAL_DEDUPED id=\(utteranceID) politeTail=\"\(remainingText)\"")
            return
        }

        let isCorrection = didBargeInStopThisUtterance || Self.isCorrectionLeadIn(remainingWords)
        DiagnosticsLog.log("VOICE_FINAL_DELTA id=\(utteranceID) continuation=\(hadPriorProactive) correction=\(isCorrection) delta=\"\(remainingText)\"")
        onFinalActionChunk?(remainingText, asrMs, hadPriorProactive, isCorrection)
    }

    // MARK: - Proactive Verification & Dispatch

    private func commitAndDispatchProactiveChunk(
        utteranceID: UInt64,
        proposedChunk: String,
        latencyMs: Double,
        source: String
    ) {
        guard utteranceID == activeUtteranceID, !isUtteranceFinalized else { return }
        let liveText = latestPartialText
        let allWords = Self.tokenize(liveText)
        let committedCount = Self.alignCommittedPrefix(committed: committedTokens, against: allWords)
        let uncommittedWords = Array(allWords.dropFirst(committedCount))
        let hadPriorDispatch = !dispatchedChunks.isEmpty
        let glueSkip = Self.leadingGlueWordCount(
            in: uncommittedWords,
            afterPriorDispatch: hadPriorDispatch || didBargeInStopThisUtterance
        )
        let clauseWords = Array(uncommittedWords.dropFirst(glueSkip))

        guard let match = Self.verifyVerbatimLeadingPrefix(chunk: proposedChunk, against: clauseWords) else {
            DiagnosticsLog.log("VOICE_PROACTIVE_REJECTED id=\(utteranceID) source=\(source) chunk=\"\(proposedChunk)\" reason=prefix_mismatch")
            return
        }

        let matchedWords = Array(clauseWords[match.skipCount..<(match.skipCount + match.matchedCount)])
        guard Self.isSafeProactiveChunk(matchedWords) else {
            DiagnosticsLog.log("VOICE_PROACTIVE_HELD id=\(utteranceID) source=\(source) chunk=\"\(proposedChunk)\" reason=incomplete_or_high_risk")
            return
        }

        let verbatimChunk = Self.substring(of: liveText, for: matchedWords)
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",.;:-")))
        guard !verbatimChunk.isEmpty else { return }

        // Commit glue + skipped spoken fillers ("uh", "yeah and I'll") + matched clause words contiguously
        let totalConsumed = glueSkip + match.skipCount + match.matchedCount
        committedTokens.append(contentsOf: uncommittedWords.prefix(totalConsumed).map(\.normalized))
        dispatchedChunks.append(verbatimChunk)
        lastEvaluatedTailKey = ""
        lastEvaluatedWordCount = 0

        let remainingCount = max(0, uncommittedWords.count - totalConsumed)
        DiagnosticsLog.log(String(
            format: "VOICE_PROACTIVE_CHUNK id=%llu source=%@ latency=%.0fms continuation=%@ chunk=\"%@\" remainingWords=%d",
            utteranceID, source, latencyMs, hadPriorDispatch ? "true" : "false", verbatimChunk, remainingCount
        ))
        onProactiveActionChunk?(verbatimChunk, hadPriorDispatch)
    }

    // MARK: - Fast Cloud Decision Gate (Non-Thinking, ~450ms, 0% Mac GPU)

    private func queryCloudDecisionGate(
        baseURL: URL,
        apiKey: String,
        model: String,
        dispatched: String,
        liveTail: String,
        agentBusy: Bool
    ) async -> GateResponse? {
        let url = BrainBackendConfig.chatCompletionsURL(from: baseURL)
        let isOpenCode = BrainBackendConfig.isOpenCodeHost(url)
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("Helldive/1.0", forHTTPHeaderField: "User-Agent")
        if isOpenCode {
            req.setValue(
                BrainBackendConfig.openCodeSessionHeaderValue(sessionID: openCodeVoiceSessionID),
                forHTTPHeaderField: "x-opencode-session"
            )
        }

        let inputObj: [String: Any] = [
            "dispatched": dispatched,
            "live": liveTail,
            "agent_busy": agentBusy,
        ]
        guard let inputData = try? JSONSerialization.data(withJSONObject: inputObj),
              let inputStr = String(data: inputData, encoding: .utf8) else {
            return nil
        }

        let gateEffort = QwenOllamaClient.sanitizedOpenAIReasoningEffort("none", model: model, isOpenCode: isOpenCode)
        let gateMaxTokens = (gateEffort == nil || gateEffort == "none") ? 96 : 360
        var payload: [String: Any] = [
            "model": model,
            "messages": [
                ["role": "system", "content": Self.gateSystemPrompt],
                ["role": "user", "content": inputStr],
            ],
            "stream": false,
            "temperature": 0.0,
            "max_tokens": gateMaxTokens,
            "response_format": ["type": "json_object"],
        ]
        if let gateEffort {
            payload["reasoning_effort"] = gateEffort
        }

        do {
            req.httpBody = try JSONSerialization.data(withJSONObject: payload)
            let (data, response) = try await session.data(for: req)
            guard !Task.isCancelled else { return nil }
            guard let http = response as? HTTPURLResponse else { return nil }
            guard http.statusCode == 200 else {
                let preview = String(data: data.prefix(200), encoding: .utf8)?.replacingOccurrences(of: "\n", with: " ") ?? ""
                DiagnosticsLog.log("SPEECH_GATE_HTTP_ERROR status=\(http.statusCode) model=\(model) body=\(preview)")
                return nil
            }
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let choices = json["choices"] as? [[String: Any]],
                  let first = choices.first,
                  let msg = first["message"] as? [String: Any],
                  let rawContent = msg["content"] as? String else {
                return nil
            }
            return Self.decodeGateResponse(from: rawContent)
        } catch {
            return nil
        }
    }

    private static func decodeGateResponse(from raw: String) -> GateResponse? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let data = trimmed.data(using: .utf8),
           let decoded = try? JSONDecoder().decode(GateResponse.self, from: data) {
            return decoded
        }
        // Fallback: extract first balanced {...} JSON object
        if let start = trimmed.firstIndex(of: "{"),
           let end = trimmed.lastIndex(of: "}"),
           start <= end {
            let slice = String(trimmed[start...end])
            if let data = slice.data(using: .utf8),
               let decoded = try? JSONDecoder().decode(GateResponse.self, from: data) {
                return decoded
            }
        }
        return nil
    }

    // MARK: - Pure Static Helpers (Unit-Testable)

    private static let exclamatoryLeadIns: Set<String> = [
        "no", "hey", "oh", "whoa", "woah", "uh", "um", "actually", "ok", "okay", "please",
    ]
    private static let singleHaltRepeats: Set<String> = [
        "stop", "wait", "pause", "freeze", "cancel", "abort", "hold",
    ]
    private static let stopNonImperativeFollowers: Set<String> = [
        "by", "sign", "light", "watch", "motion", "loss", "gap", "word", "button", "at", "in", "for",
    ]
    private static let waitImperativeFollowers: Set<String> = [
        "wait", "stop", "hold", "hang", "pause", "freeze", "dont", "no", "actually",
        "a", "up", "sec", "second", "minute", "moment", "please", "cancel",
    ]
    private static let prohibitiveVerbs: Set<String> = [
        "click", "send", "press", "submit", "delete", "remove", "close", "buy",
        "pay", "confirm", "do", "touch", "hit", "type", "move", "open", "run",
        "merge", "publish", "deploy", "post",
    ]
    private static let trailingPoliteFillers: Set<String> = [
        "please", "thanks", "thank", "ok", "okay", "um", "uh", "hmm", "yeah", "now",
    ]
    private static let danglingEndWords: Set<String> = [
        "and", "or", "but", "so", "to", "the", "a", "an", "in", "on", "at", "for",
        "of", "with", "from", "into", "about", "that", "this", "these", "those",
        "my", "your", "our", "his", "her", "their", "then", "also", "if", "when",
        "while", "because", "as", "by", "is", "are", "was", "were", "be", "can",
        "could", "would", "should", "will", "just", "very", "really", "um", "uh",
    ]
    private static let safeSingleWordCommands: Set<String> = [
        "scroll", "undo", "redo", "escape", "refresh", "reload", "back", "forward", "maximize", "minimize",
    ]
    private static let highRiskIrreversibleWords: Set<String> = [
        "send", "submit", "pay", "purchase", "buy", "delete", "remove", "erase",
        "merge", "publish", "deploy", "confirm", "checkout", "wire", "transfer",
        "drop", "destroy", "terminate", "uninstall", "format", "wipe",
    ]
    private static let correctionLeadWords: Set<String> = [
        "actually", "instead", "no", "nope", "wrong", "wait", "stop", "dont", "never", "nevermind", "cancel", "change", "scratch",
    ]
    private static let leadingSpokenFillers: Set<String> = [
        "uh", "um", "er", "ah", "hmm", "mm", "mhm",
        "yeah", "yep", "yes", "okay", "ok", "alright", "right",
        "so", "well", "like", "hey", "now", "and", "then", "also",
        "ill", "lets", "we", "i", "just", "please", "can", "could", "would", "you",
    ]
    private static let pureBackchannelPhrases: Set<String> = [
        "okay", "ok", "uh", "um", "hmm", "mm", "mhm", "uh huh", "cool", "nice",
        "alright", "all right", "got it", "thanks", "thank you", "oh", "ah",
    ]
    private static let clauseBoundaryWords: Set<String> = [
        "and", "then", "so", "also", "after", "but", "now", "next",
    ]

    /// Tokenizes a transcript into `SpokenWord` items keeping contractions (`"don't"` -> `"dont"`) as single words
    /// and preserving exact `Range<String.Index>` back into the original string.
    public static func tokenize(_ text: String) -> [SpokenWord] {
        var result: [SpokenWord] = []
        var idx = text.startIndex
        let end = text.endIndex

        while idx < end {
            // Skip whitespace
            while idx < end && text[idx].isWhitespace {
                idx = text.index(after: idx)
            }
            guard idx < end else { break }
            let tokenStart = idx
            while idx < end && !text[idx].isWhitespace {
                idx = text.index(after: idx)
            }
            let tokenEnd = idx

            // Trim outer punctuation while preserving inner apostrophes/hyphens
            var trimStart = tokenStart
            var trimEnd = tokenEnd
            while trimStart < trimEnd && !isWordCoreChar(text[trimStart]) {
                trimStart = text.index(after: trimStart)
            }
            while trimEnd > trimStart {
                let prev = text.index(before: trimEnd)
                if isWordCoreChar(text[prev]) { break }
                trimEnd = prev
            }
            guard trimStart < trimEnd else { continue }

            let raw = String(text[trimStart..<trimEnd])
            let normScalars = raw.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
            let normalized = String(String.UnicodeScalarView(normScalars))
            guard !normalized.isEmpty else { continue }
            result.append(SpokenWord(raw: raw, normalized: normalized, range: trimStart..<trimEnd))
        }
        return result
    }

    private static func isWordCoreChar(_ ch: Character) -> Bool {
        ch.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) }
    }

    public static func substring(of text: String, for words: [SpokenWord]) -> String {
        guard let first = words.first, let last = words.last else { return "" }
        return String(text[first.range.lowerBound..<last.range.upperBound])
    }

    /// Deterministic <1ms zero-silence barge-in detector on uncommitted words.
    /// Catches repeated emergency halts anywhere ("stop stop stop"), leading pause/cancel commands, and leading
    /// prohibitive instructions ("don't click...") while rejecting prose/dictation ("tell her to stop by tomorrow").
    public static func detectImmediateBargeIn(in words: [SpokenWord]) -> BargeInDetection? {
        guard !words.isEmpty else { return nil }
        let norms = words.map(\.normalized)

        // 1. Repeated halt words anywhere in the tail ("stop stop", "wait wait", "cancel cancel", "hold on hold on")
        //    Strong emergency signal even mid-sentence; consumes everything through the halt burst so only
        //    instructions spoken AFTER the halt become the new command!
        for i in 0..<(norms.count - 1) {
            if singleHaltRepeats.contains(norms[i]) && norms[i] == norms[i + 1] {
                var endIdx = i + 2
                while endIdx < norms.count && isHaltSpanToken(norms, at: endIdx) {
                    endIdx += 1
                }
                let isAbort = norms[i] == "cancel" || norms[i] == "abort"
                return BargeInDetection(
                    abort: isAbort,
                    consumedWordCount: endIdx,
                    isProhibitive: false,
                    reason: "\(norms[i]) \(norms[i + 1])"
                )
            }
            // "hold on hold on"
            if i + 3 < norms.count,
               norms[i] == "hold", norms[i + 1] == "on",
               norms[i + 2] == "hold", norms[i + 3] == "on" {
                return BargeInDetection(
                    abort: false,
                    consumedWordCount: i + 4,
                    isProhibitive: false,
                    reason: "hold on hold on"
                )
            }
        }

        // Skip up to 2 leading exclamatory words ("no", "hey", "oh", "whoa", "actually")
        var idx = 0
        while idx < min(2, norms.count) && exclamatoryLeadIns.contains(norms[idx]) {
            idx += 1
        }
        guard idx < norms.count else { return nil }

        let w0 = norms[idx]
        let w1 = (idx + 1 < norms.count) ? norms[idx + 1] : nil
        let w2 = (idx + 2 < norms.count) ? norms[idx + 2] : nil

        // 2. Leading hard abort ("cancel", "cancel that", "abort", "never mind", "nevermind", "forget it")
        if w0 == "cancel" || w0 == "abort" || w0 == "nevermind" {
            var endIdx = idx + 1
            if w0 == "cancel", let next = w1, (next == "that" || next == "it") { endIdx += 1 }
            while endIdx < norms.count && isHaltSpanToken(norms, at: endIdx) { endIdx += 1 }
            return BargeInDetection(abort: true, consumedWordCount: endIdx, isProhibitive: false, reason: w0)
        }
        if (w0 == "never" && w1 == "mind") || (w0 == "forget" && (w1 == "it" || w1 == "that")) {
            return BargeInDetection(abort: true, consumedWordCount: idx + 2, isProhibitive: false, reason: "\(w0) \(w1 ?? "")")
        }

        // 3. Leading instant pause ("stop", "stop it", "stop that", "hold on", "hang on", "pause", "freeze", "wait...")
        if w0 == "stop" {
            if let next = w1, stopNonImperativeFollowers.contains(next) {
                return nil
            }
            var endIdx = idx + 1
            if let next = w1, (next == "it" || next == "that" || next == "everything" || next == "now") {
                endIdx += 1
            } else if w1 == "right" && w2 == "there" {
                endIdx += 2
            }
            while endIdx < norms.count && isHaltSpanToken(norms, at: endIdx) { endIdx += 1 }
            return BargeInDetection(abort: false, consumedWordCount: endIdx, isProhibitive: false, reason: "stop")
        }

        if (w0 == "hold" || w0 == "hang"), (w1 == "on" || w1 == "up") {
            var endIdx = idx + 2
            while endIdx < norms.count && isHaltSpanToken(norms, at: endIdx) { endIdx += 1 }
            return BargeInDetection(abort: false, consumedWordCount: endIdx, isProhibitive: false, reason: "\(w0) \(w1 ?? "")")
        }

        if w0 == "pause" || w0 == "freeze" {
            var endIdx = idx + 1
            if let next = w1, (next == "it" || next == "that") { endIdx += 1 }
            while endIdx < norms.count && isHaltSpanToken(norms, at: endIdx) { endIdx += 1 }
            return BargeInDetection(abort: false, consumedWordCount: endIdx, isProhibitive: false, reason: w0)
        }

        if w0 == "wait" {
            // Do NOT hijack `"wait for the build..."` or `"wait 15 seconds..."` (those are wait-tool instructions!)
            if let next = w1 {
                guard waitImperativeFollowers.contains(next) else { return nil }
                var endIdx = idx + 1
                if next == "a", let third = w2, ["sec", "second", "minute", "moment"].contains(third) {
                    endIdx += 2
                } else if ["up", "sec", "second", "minute", "moment"].contains(next) {
                    endIdx += 1
                }
                while endIdx < norms.count && isHaltSpanToken(norms, at: endIdx) { endIdx += 1 }
                return BargeInDetection(abort: false, consumedWordCount: endIdx, isProhibitive: false, reason: "wait")
            } else {
                return BargeInDetection(abort: false, consumedWordCount: idx + 1, isProhibitive: false, reason: "wait")
            }
        }

        // 4. Leading prohibitive interrupt ("don't click...", "do not send...", "don't do that")
        if w0 == "dont", let verb = w1, prohibitiveVerbs.contains(verb) {
            return BargeInDetection(abort: false, consumedWordCount: 0, isProhibitive: true, reason: "don't \(verb)")
        }
        if w0 == "do", w1 == "not", let verb = w2, prohibitiveVerbs.contains(verb) {
            return BargeInDetection(abort: false, consumedWordCount: 0, isProhibitive: true, reason: "do not \(verb)")
        }

        return nil
    }

    private static func isHaltSpanToken(_ norms: [String], at index: Int) -> Bool {
        let w = norms[index]
        if w == "stop" || w == "pause" || w == "freeze" || w == "cancel" || w == "abort" {
            return true
        }
        if w == "wait" {
            let next = (index + 1 < norms.count) ? norms[index + 1] : nil
            return next == nil || waitImperativeFollowers.contains(next!)
        }
        if (w == "hold" || w == "hang"), index + 1 < norms.count, (norms[index + 1] == "on" || norms[index + 1] == "up") {
            return true
        }
        if (w == "on" || w == "up"), index > 0, (norms[index - 1] == "hold" || norms[index - 1] == "hang") {
            return true
        }
        if w == "no" && index + 1 < norms.count && singleHaltRepeats.contains(norms[index + 1]) {
            return true
        }
        return false
    }

    public static func countLeadingStopRepetitions(in words: [SpokenWord]) -> Int {
        let norms = words.map(\.normalized)
        var i = 0
        while i < norms.count {
            let w = norms[i]
            if w == "stop" || w == "pause" || w == "freeze" {
                i += 1
            } else if (w == "hold" || w == "hang"), i + 1 < norms.count, (norms[i + 1] == "on" || norms[i + 1] == "up") {
                i += 2
            } else if w == "wait", (i + 1 == norms.count || waitImperativeFollowers.contains(norms[i + 1])) {
                i += 1
            } else if (w == "it" || w == "that" || w == "now"), i > 0 {
                i += 1
            } else {
                break
            }
        }
        return i
    }

    private static func looksLikeDictationMentioningStop(_ text: String) -> Bool {
        let lower = text.lowercased()
        let dictationCues = ["to stop", "won't stop", "wont stop", "bus stop", "the stop", "a stop", "full stop", "non stop", "nonstop", "stop by", "stop sign", "stop light"]
        return dictationCues.contains(where: { lower.contains($0) })
    }

    public static func isPureBackchannel(_ text: String) -> Bool {
        let norms = tokenize(text).map(\.normalized)
        guard !norms.isEmpty, norms.count <= 3 else { return false }
        let phrase = norms.joined(separator: " ")
        return pureBackchannelPhrases.contains(phrase)
    }

    public static func isCorrectionLeadIn(_ words: [SpokenWord]) -> Bool {
        guard let first = words.first?.normalized else { return false }
        if correctionLeadWords.contains(first) { return true }
        if words.count >= 2 && first == "do" && words[1].normalized == "not" { return true }
        // Catch filler + correction (e.g. "uh no ...", "oh wait ...", "yeah don't ...")
        if words.count >= 2 && leadingSpokenFillers.contains(first) && correctionLeadWords.contains(words[1].normalized) {
            return true
        }
        return false
    }

    public static func leadingGlueWordCount(in words: [SpokenWord], afterPriorDispatch: Bool) -> Int {
        guard afterPriorDispatch, words.count >= 2 else { return 0 }
        let glue: Set<String> = ["and", "then", "so", "also"]
        var count = 0
        while count < min(2, words.count - 1) && glue.contains(words[count].normalized) {
            count += 1
        }
        return count
    }

    /// Aligns `committed` normalized tokens against the beginning of `words`, tolerating minor streaming ASR
    /// revisions such as split/merged compound words (`["open", "g", "mail"]` <-> `["open", "gmail"]`).
    public static func alignCommittedPrefix(committed: [String], against words: [SpokenWord]) -> Int {
        guard !committed.isEmpty, !words.isEmpty else { return 0 }
        let norms = words.map(\.normalized)

        // 1. Exact token-by-token prefix match
        if norms.count >= committed.count && Array(norms.prefix(committed.count)) == committed {
            return committed.count
        }

        // 2. Exact compact concatenation match (handles "g mail" <-> "gmail", "click up" <-> "clickup")
        let targetCompact = committed.joined()
        var runningCompact = ""
        for k in 0..<min(norms.count, committed.count + 3) {
            runningCompact += norms[k]
            if runningCompact == targetCompact {
                return k + 1
            }
        }

        // 3. Fuzzy compact prefix match near `committed.count` (handles minor 1-2 char ASR revision in early words)
        let minK = max(1, committed.count - 2)
        let maxK = min(norms.count, committed.count + 2)
        var bestK = 0
        var bestRatio = 0.0
        if minK <= maxK {
            for k in minK...maxK {
                let candidateCompact = norms.prefix(k).joined()
                let maxLen = max(candidateCompact.count, targetCompact.count)
                guard maxLen > 0 else { continue }
                let dist = levenshtein(candidateCompact, targetCompact)
                let sim = 1.0 - (Double(dist) / Double(maxLen))
                if sim > bestRatio {
                    bestRatio = sim
                    bestK = k
                }
            }
        }
        if bestRatio >= 0.78 {
            return bestK
        }

        // 4. Token prefix overlap fallback
        var matched = 0
        let limit = min(committed.count, norms.count)
        while matched < limit && (committed[matched] == norms[matched] || levenshtein(committed[matched], norms[matched]) <= 1) {
            matched += 1
        }
        return matched
    }

    /// Verifies that a model-proposed `chunk` matches a verbatim leading prefix of `clauseWords`,
    /// allowing leading spoken fillers (`"uh"`, `"um"`, `"yeah and I'll"`, `"can you"`) right before the action
    /// while still strictly rejecting any paraphrasing or hallucination!
    public static func verifyVerbatimLeadingPrefix(
        chunk: String,
        against clauseWords: [SpokenWord]
    ) -> (skipCount: Int, matchedCount: Int)? {
        let chunkWords = tokenize(chunk)
        guard !chunkWords.isEmpty, !clauseWords.isEmpty else { return nil }
        let chunkNorms = chunkWords.map(\.normalized)
        let clauseNorms = clauseWords.map(\.normalized)
        let chunkCompact = chunkNorms.joined()

        // Allow skipping up to 5 contiguous leading spoken fillers ("uh", "yeah and I'll", "okay can you")
        let maxSkip = min(5, clauseNorms.count - 1)
        var startIdx = 0
        while startIdx <= maxSkip {
            let tail = Array(clauseNorms.dropFirst(startIdx))

            // 1. Exact token-by-token prefix at `startIdx`
            if tail.count >= chunkNorms.count && Array(tail.prefix(chunkNorms.count)) == chunkNorms {
                return (startIdx, chunkNorms.count)
            }

            // 2. Compact concatenation prefix (e.g. model normalized "G mail" -> "Gmail")
            var running = ""
            for k in 0..<min(tail.count, chunkNorms.count + 2) {
                running += tail[k]
                if running == chunkCompact {
                    return (startIdx, k + 1)
                }
            }

            // Only advance past `startIdx` if `clauseNorms[startIdx]` is genuinely a spoken filler word!
            guard leadingSpokenFillers.contains(clauseNorms[startIdx]) else { break }
            startIdx += 1
        }
        return nil
    }

    /// Safety guardrail for proactively dispatching a chunk while the user is STILL speaking:
    /// - Rejects single words unless safe navigation/utility verbs.
    /// - Rejects dangling prepositions/conjunctions/articles at the end.
    /// - Holds irreversible/destructive actions (send, pay, delete, merge, submit) until the user finishes speaking.
    public static func isSafeProactiveChunk(_ words: [SpokenWord]) -> Bool {
        guard let last = words.last else { return false }
        if words.count == 1 {
            return safeSingleWordCommands.contains(last.normalized)
        }
        if danglingEndWords.contains(last.normalized) {
            return false
        }
        // Never proactively execute irreversible actions before silence confirms the user isn't mid-correction
        let normSet = Set(words.map(\.normalized))
        if !normSet.isDisjoint(with: highRiskIrreversibleWords) {
            return false
        }
        return true
    }

    private static func hasClauseBoundaryCue(in words: [SpokenWord], rawTail: String) -> Bool {
        if rawTail.contains(",") || rawTail.contains(".") || rawTail.contains(";") {
            return true
        }
        return words.dropFirst().contains(where: { clauseBoundaryWords.contains($0.normalized) })
    }

    /// Lightweight local-only deterministic clause splitter used only when running on local oMLX without cloud access.
    /// Fires when a clear leading navigation/open clause crosses an explicit `"and"` / `"then"` boundary.
    public static func fallbackDeterministicClauseSplit(uncommittedWords: [SpokenWord]) -> String? {
        guard uncommittedWords.count >= 4 else { return nil }
        let safeLeadVerbs: Set<String> = ["open", "go", "switch", "focus", "launch", "scroll", "close"]
        guard safeLeadVerbs.contains(uncommittedWords[0].normalized) else { return nil }
        for i in 2..<(uncommittedWords.count - 1) {
            let w = uncommittedWords[i].normalized
            if w == "and" || w == "then" {
                let prefix = Array(uncommittedWords.prefix(i))
                guard isSafeProactiveChunk(prefix) else { return nil }
                return prefix.map(\.raw).joined(separator: " ")
            }
        }
        return nil
    }

    private static func levenshtein(_ a: String, _ b: String) -> Int {
        if a == b { return 0 }
        let aChars = Array(a)
        let bChars = Array(b)
        if aChars.isEmpty { return bChars.count }
        if bChars.isEmpty { return aChars.count }
        var prev = Array(0...bChars.count)
        var curr = [Int](repeating: 0, count: bChars.count + 1)
        for i in 1...aChars.count {
            curr[0] = i
            for j in 1...bChars.count {
                let cost = (aChars[i - 1] == bChars[j - 1]) ? 0 : 1
                curr[j] = min(prev[j] + 1, min(curr[j - 1] + 1, prev[j - 1] + cost))
            }
            swap(&prev, &curr)
        }
        return prev[bChars.count]
    }
}
