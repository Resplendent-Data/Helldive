import CoreGraphics
import Foundation

/// Exact verbatim tool call emitted by the VLM (`id`, `name`, exact `arguments` JSON string).
/// Replayed unmodified in subsequent requests so server-side KV caches stay token-for-token hot.
public struct RecordedToolCall: Sendable, Equatable {
    public let id: String
    public let name: String
    public let arguments: String

    public init(id: String, name: String, arguments: String) {
        self.id = id
        self.name = name
        self.arguments = arguments
    }
}

/// Immutable exact payload of what was sent to and received from the VLM on a single step,
/// allowing 100% byte-identical prefix replay across turns so KV caches stay maximally hot
/// and DeepSeek's native interleaved-thinking `tool_calls` + `reasoning_content` chain stays intact.
public struct StepTurnArtifact: Sendable {
    public let sentObservationText: String
    public let sentToolResultText: String?
    public let assistantContent: String
    public let assistantThinking: String
    public let toolCallID: String?
    public let toolCallName: String?
    public let toolCallArguments: String?
    public let toolCalls: [RecordedToolCall]
    public let reportedAppProfile: String?
    public let reportedVisibleWindows: String?

    public init(
        sentObservationText: String,
        sentToolResultText: String? = nil,
        assistantContent: String,
        assistantThinking: String,
        toolCallID: String? = nil,
        toolCallName: String? = nil,
        toolCallArguments: String? = nil,
        toolCalls: [RecordedToolCall] = [],
        reportedAppProfile: String? = nil,
        reportedVisibleWindows: String? = nil
    ) {
        self.sentObservationText = sentObservationText
        self.sentToolResultText = sentToolResultText
        self.assistantContent = assistantContent
        self.assistantThinking = assistantThinking
        if !toolCalls.isEmpty {
            self.toolCalls = toolCalls
            self.toolCallID = toolCalls[0].id
            self.toolCallName = toolCalls[0].name
            self.toolCallArguments = toolCalls[0].arguments
        } else if let id = toolCallID, let name = toolCallName, let args = toolCallArguments {
            self.toolCalls = [RecordedToolCall(id: id, name: name, arguments: args)]
            self.toolCallID = id
            self.toolCallName = name
            self.toolCallArguments = args
        } else {
            self.toolCalls = []
            self.toolCallID = toolCallID
            self.toolCallName = toolCallName
            self.toolCallArguments = toolCallArguments
        }
        self.reportedAppProfile = reportedAppProfile
        self.reportedVisibleWindows = reportedVisibleWindows
    }
}

/// A single completed turn in the agent's full multi-turn conversation history.
/// Preserves the exact immutable observation (and screenshot on high-context cloud backends),
/// untruncated reasoning tokens (`assistantThinking`), native `tool_calls` envelope
/// (`toolCalls`, `toolCallID`, `toolCallName`, raw `toolCallArguments`), live user interjections,
/// exact JSON action, and objective execution result up until compaction.
public struct HarnessTurnRecord: Sendable {
    public let stepNumber: Int
    public let observationHeader: String
    public let sentObservationText: String?
    public let sentToolResultText: String?
    public var frameBase64: String?
    public let userMessage: String?
    public let assistantContent: String
    public let assistantThinking: String
    public let assistantJSON: String
    public let toolCallID: String?
    public let toolCallName: String?
    public let toolCallArguments: String?
    public let toolCalls: [RecordedToolCall]
    public let resultSummary: String

    /// All verbatim tool calls emitted on this turn (ordered as emitted by the model).
    public var resolvedToolCalls: [RecordedToolCall] {
        if !toolCalls.isEmpty { return toolCalls }
        if let id = toolCallID, let name = toolCallName, let args = toolCallArguments {
            return [RecordedToolCall(id: id, name: name, arguments: args)]
        }
        return []
    }

    public init(
        stepNumber: Int,
        observationHeader: String,
        sentObservationText: String? = nil,
        sentToolResultText: String? = nil,
        frameBase64: String? = nil,
        userMessage: String? = nil,
        assistantContent: String? = nil,
        assistantThinking: String,
        assistantJSON: String,
        toolCallID: String? = nil,
        toolCallName: String? = nil,
        toolCallArguments: String? = nil,
        toolCalls: [RecordedToolCall] = [],
        resultSummary: String
    ) {
        self.stepNumber = stepNumber
        self.observationHeader = observationHeader
        self.sentObservationText = sentObservationText
        self.sentToolResultText = sentToolResultText
        self.frameBase64 = frameBase64
        self.userMessage = userMessage
        self.assistantContent = assistantContent ?? assistantJSON
        self.assistantThinking = assistantThinking
        self.assistantJSON = assistantJSON
        if !toolCalls.isEmpty {
            self.toolCalls = toolCalls
            self.toolCallID = toolCalls[0].id
            self.toolCallName = toolCalls[0].name
            self.toolCallArguments = toolCalls[0].arguments
        } else if let id = toolCallID, let name = toolCallName, let args = toolCallArguments {
            self.toolCalls = [RecordedToolCall(id: id, name: name, arguments: args)]
            self.toolCallID = id
            self.toolCallName = name
            self.toolCallArguments = args
        } else {
            self.toolCalls = []
            self.toolCallID = toolCallID
            self.toolCallName = toolCallName
            self.toolCallArguments = toolCallArguments
        }
        self.resultSummary = resultSummary
    }
}

/// Immutable pure-context snapshot handed to the VLM on each turn.
/// Deep-Agent architecture: preserves full multi-turn history + reasoning tokens + tool choices,
/// live user voice/text messages, external scratchpad notes, and LLM-compacted older context
/// when token count grows large (zero harness decision overrides).
public struct HarnessTurnContext: Sendable {
    public let sessionID: String
    public let goal: String
    public let stepNumber: Int
    public let stepBudget: Int
    public let plan: String?
    public let memory: String?
    public let workspaceNotes: String?
    public let compactedContext: String?
    public let recentTurns: [HarnessTurnRecord]
    public let liveUserMessages: [String]
    public let activeViewportNote: String?
    public let factualNote: String?
    public let reasoningEffort: String
    public let lastReportedAppProfile: String?
    public let lastReportedVisibleWindows: String?
}

/// Deep-Agent context manager for long-running autonomous GUI sessions.
/// Responsibilities:
/// 1. Preserve FULL multi-turn conversation history + reasoning tokens (never chopping at 4 turns!).
/// 2. Provide an external persistent scratchpad (`workspace_notes.md`) and un-truncated `plan`/`memory` outside the rolling thread.
/// 3. Trigger real LLM context compaction ONLY when `lastPromptTokens` approaches the model's budget.
/// 4. Report objective observations without overriding or making decisions for the model.
public final class HarnessSession: @unchecked Sendable {
    public let id: UUID = UUID()
    public let createdAt: Date = Date()
    public var lastActivityAt: Date = Date()
    public let originalGoal: String
    public var steeringNotes: [String] = []
    private let pendingLock = NSLock()
    private var _pendingUserMessages: [String] = []
    public var stepCount: Int = 0
    public var stepBudget: Int = 120
    public var defaultReasoningEffort: String

    // External persistent scratchpad & model-maintained cognitive state (survives compaction 100% lossless!)
    public var plan: String?
    public var memory: String?
    public var workspaceNotes: String = ""
    public var lastRequestedThink: String?

    // Full multi-turn conversation history + LLM-compacted summary of older compacted turns
    public var compactedContext: String?
    public var turnHistory: [HarnessTurnRecord] = []
    public var lastPromptTokens: Int = 0
    public var lastReportedAppProfile: String?
    public var lastReportedVisibleWindows: String?

    /// Total base64 bytes of screenshots currently pinned in `turnHistory`.
    public var retainedFrameBase64Bytes: Int {
        turnHistory.reduce(0) { $0 + ($1.frameBase64?.utf8.count ?? 0) }
    }

    // Model-controlled viewport state
    public var activeInspectRegionQuartz: CGRect?
    public var activeInspectRegionApp: String?
    public var useFullScreenNextStep: Bool = false

    // Objective continuity counters (factual observations only)
    public var consecutiveNoChange: Int = 0
    public var isPaused: Bool = false

    public init(goal: String, defaultReasoningEffort: String = "minimal") {
        self.originalGoal = goal
        self.defaultReasoningEffort = defaultReasoningEffort
    }

    public var effectiveGoal: String {
        if steeringNotes.isEmpty { return originalGoal }
        let tail = steeringNotes.suffix(3).joined(separator: "; ")
        return "\(originalGoal) [User updates: \(tail)]"
    }

    /// Enqueue a live user utterance/message to be delivered to the model immediately on the next observation turn.
    public func enqueueUserMessage(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        pendingLock.lock()
        _pendingUserMessages.append(trimmed)
        pendingLock.unlock()
        steeringNotes.append(trimmed)
        if steeringNotes.count > 12 {
            steeringNotes.removeFirst(steeringNotes.count - 12)
        }
        lastActivityAt = Date()
        persistScratchpadToDisk()
    }

    /// Re-prepend undelivered messages ahead of any newly arrived utterances (e.g., when a mid-flight pivot aborts a step).
    public func prependPendingUserMessages(_ messages: [String]) {
        guard !messages.isEmpty else { return }
        pendingLock.lock()
        _pendingUserMessages = messages + _pendingUserMessages
        pendingLock.unlock()
    }

    /// Atomically drains queued user messages for the upcoming VLM turn.
    public func drainPendingUserMessages() -> [String] {
        pendingLock.lock()
        defer { pendingLock.unlock() }
        guard !_pendingUserMessages.isEmpty else { return [] }
        let msgs = _pendingUserMessages
        _pendingUserMessages.removeAll()
        return msgs
    }

    public var hasPendingUserMessages: Bool {
        pendingLock.lock()
        defer { pendingLock.unlock() }
        return !_pendingUserMessages.isEmpty
    }

    /// Persist model-emitted state fields (`plan`, `memory`, `think`, `clear_region`).
    public func applyAgentStateUpdates(from decision: AgentDecision) {
        if let p = decision.plan?.trimmingCharacters(in: .whitespacesAndNewlines), !p.isEmpty {
            self.plan = String(p.prefix(8000))
            persistScratchpadToDisk()
        }
        if let m = decision.memory?.trimmingCharacters(in: .whitespacesAndNewlines), !m.isEmpty {
            self.memory = String(m.prefix(8000))
            persistScratchpadToDisk()
        }
        if let t = decision.think?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !t.isEmpty {
            self.lastRequestedThink = t
        } else {
            self.lastRequestedThink = nil
        }
        if decision.clearRegion == true || decision.action == .clearRegion {
            clearInspectRegion()
        }
    }

    public func updateWorkspaceNotes(_ text: String, append: Bool) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if append && !workspaceNotes.isEmpty {
            workspaceNotes += "\n\n" + trimmed
        } else {
            workspaceNotes = trimmed
        }
        if workspaceNotes.count > 24_000 {
            workspaceNotes = String(workspaceNotes.suffix(24_000))
        }
        persistScratchpadToDisk()
    }

    private func persistScratchpadToDisk() {
        var sections: [String] = ["# Helldive Session Scratchpad", "Goal: \(effectiveGoal)"]
        if let p = plan, !p.isEmpty { sections.append("## Plan\n\(p)") }
        if let m = memory, !m.isEmpty { sections.append("## Memory\n\(m)") }
        if !workspaceNotes.isEmpty { sections.append("## Notes\n\(workspaceNotes)") }
        RunRecorder.shared.saveWorkspaceFile(name: "workspace_notes.md", content: sections.joined(separator: "\n\n"))
    }

    public func setInspectRegion(_ quartzRect: CGRect, appName: String) {
        activeInspectRegionQuartz = quartzRect
        activeInspectRegionApp = appName
    }

    public func clearInspectRegion() {
        activeInspectRegionQuartz = nil
        activeInspectRegionApp = nil
    }

    /// Drop an app-specific sub-region zoom only if the active application itself changed.
    public func syncActiveApp(_ appName: String) {
        if let regionApp = activeInspectRegionApp,
           !regionApp.isEmpty,
           regionApp.lowercased() != appName.lowercased() {
            clearInspectRegion()
        }
    }

    /// Appends a completed turn to the append-only session history.
    /// Historical turns are strictly immutable once appended so KV prefix caches stay maximally hot
    /// across voice updates, app switches, zooms, and multi-step tool loops.
    /// - When `retainFrame` is true (high-context Cloud backends up until compaction), the exact JPEG
    ///   sent on this turn is retained verbatim so even prior screenshots stay KV-cached.
    /// - When `maxThinkingHistoryChars == 0` (Cloud), `assistantThinking` is preserved 100% verbatim
    ///   (zero trimming or truncation) so DeepSeek interleaved-thinking token IDs match the KV cache.
    public func appendTurn(
        stepNumber: Int,
        observationHeader: String,
        frameBase64: String?,
        userMessage: String? = nil,
        assistantThinking: String,
        assistantJSON: String,
        resultSummary: String,
        hadVisualChange: Bool?,
        artifact: StepTurnArtifact? = nil,
        retainFrame: Bool = false,
        maxThinkingHistoryChars: Int = 2400
    ) {
        lastActivityAt = Date()
        if let changed = hadVisualChange {
            consecutiveNoChange = changed ? 0 : (consecutiveNoChange + 1)
        } else {
            consecutiveNoChange = 0
        }

        let rawThinking = artifact?.assistantThinking ?? assistantThinking
        let storedThinking: String
        if maxThinkingHistoryChars > 0 {
            let trimmedThinking = rawThinking.trimmingCharacters(in: .whitespacesAndNewlines)
            storedThinking = trimmedThinking.count > maxThinkingHistoryChars
                ? String(trimmedThinking.prefix(maxThinkingHistoryChars)) + "…"
                : trimmedThinking
        } else {
            // Exact unmodified raw thinking string so server KV cache matches assistant output tokens verbatim
            storedThinking = rawThinking
        }

        if let apps = artifact?.reportedAppProfile, !apps.isEmpty {
            lastReportedAppProfile = apps
        }
        if let wins = artifact?.reportedVisibleWindows, !wins.isEmpty {
            lastReportedVisibleWindows = wins
        }

        turnHistory.append(HarnessTurnRecord(
            stepNumber: stepNumber,
            observationHeader: observationHeader,
            sentObservationText: artifact?.sentObservationText,
            sentToolResultText: artifact?.sentToolResultText,
            frameBase64: retainFrame ? frameBase64 : nil,
            userMessage: userMessage,
            assistantContent: artifact?.assistantContent ?? assistantJSON,
            assistantThinking: storedThinking,
            assistantJSON: assistantJSON,
            toolCallID: artifact?.toolCallID,
            toolCallName: artifact?.toolCallName,
            toolCallArguments: artifact?.toolCallArguments,
            toolCalls: artifact?.toolCalls ?? [],
            resultSummary: resultSummary
        ))
    }

    /// True when prompt tokens genuinely approach the context threshold OR retained inline screenshots
    /// reach a safe HTTP payload cap, AND enough turns exist to compact cleanly without per-turn prefix mutation.
    public func needsCompaction(thresholdTokens: Int, maxRetainedImageBytes: Int? = nil) -> Bool {
        guard turnHistory.count > 8 else { return false }
        if lastPromptTokens >= thresholdTokens { return true }
        if let maxBytes = maxRetainedImageBytes, maxBytes > 0, retainedFrameBase64Bytes >= maxBytes {
            return true
        }
        return false
    }

    /// Returns the oldest turns eligible for LLM compaction while keeping the newest `keepRecent` turns verbatim.
    public func oldestTurnsForCompaction(keepRecent: Int = 6) -> [HarnessTurnRecord] {
        guard turnHistory.count > keepRecent else { return [] }
        return Array(turnHistory.prefix(turnHistory.count - keepRecent))
    }

    /// Replaces the oldest `compactedCount` turns with the LLM-generated lossless summary.
    /// Freezes any current plan/memory/workspace notes into `compactedContext` at compaction time so the
    /// post-compaction anchor message stays 100% immutable (preserving KV cache) until the next compaction.
    public func applyCompaction(summary: String, compactedCount: Int) {
        let count = min(compactedCount, max(0, turnHistory.count - 4))
        guard count > 0 else { return }
        turnHistory.removeFirst(count)
        var sections: [String] = [summary.trimmingCharacters(in: .whitespacesAndNewlines)]
        if let p = plan?.trimmingCharacters(in: .whitespacesAndNewlines), !p.isEmpty {
            sections.append("Plan at compaction:\n\(p)")
        }
        if let m = memory?.trimmingCharacters(in: .whitespacesAndNewlines), !m.isEmpty {
            sections.append("Memory at compaction:\n\(m)")
        }
        let notesTrimmed = workspaceNotes.trimmingCharacters(in: .whitespacesAndNewlines)
        if !notesTrimmed.isEmpty {
            sections.append("Workspace notes at compaction:\n\(notesTrimmed)")
        }
        compactedContext = sections.joined(separator: "\n\n")
        if let c = compactedContext {
            RunRecorder.shared.saveWorkspaceFile(name: "compacted_context.md", content: c)
        }
        lastPromptTokens = 0
        lastReportedAppProfile = nil
        lastReportedVisibleWindows = nil
        DiagnosticsLog.log("HARNESS_COMPACT compacted \(count) oldest turns -> summary=\(summary.count)ch remainingTurns=\(turnHistory.count) retainedImgKB=\(retainedFrameBase64Bytes / 1024)")
    }

    /// Reasoning effort controlled solely by the configured default think level (e.g. `"max"` for cloud)
    /// or the model's own explicit `"think"` override — ZERO artificial token truncation!
    public func recommendedReasoningEffort() -> String {
        switch lastRequestedThink {
        case "none", "off", "fast":
            return "none"
        case "minimal":
            return "minimal"
        case "low":
            return "low"
        case "medium":
            return "medium"
        case "high":
            return "high"
        case "max", "deep":
            return "max"
        default:
            return defaultReasoningEffort
        }
    }

    public func buildTurnContext(liveUserMessages: [String] = []) -> HarnessTurnContext {
        let viewportNote: String? = {
            if useFullScreenNextStep {
                return "Viewport: full desktop screenshot."
            }
            if activeInspectRegionQuartz != nil {
                return "Viewport: zoomed sub-region active (image pixel coordinates map inside this cropped view; call clear_region to return to full window)."
            }
            return nil
        }()

        let factualNote: String? = {
            if consecutiveNoChange >= 2 {
                return "Observation: the last \(consecutiveNoChange) actions resulted in no detected visual change."
            }
            return nil
        }()

        // Keep `goal` strictly immutable (`originalGoal`) so Turn 0 never mutates when voice updates arrive
        // (live user updates are recorded chronologically in each turn's `userMessage` / `liveUserMessages`),
        // preserving 90%+ KV prefix cache hits across the entire session!
        return HarnessTurnContext(
            sessionID: id.uuidString,
            goal: originalGoal,
            stepNumber: stepCount,
            stepBudget: stepBudget,
            plan: plan,
            memory: memory,
            workspaceNotes: workspaceNotes.isEmpty ? nil : workspaceNotes,
            compactedContext: compactedContext,
            recentTurns: turnHistory,
            liveUserMessages: liveUserMessages,
            activeViewportNote: viewportNote,
            factualNote: factualNote,
            reasoningEffort: recommendedReasoningEffort(),
            lastReportedAppProfile: lastReportedAppProfile,
            lastReportedVisibleWindows: lastReportedVisibleWindows
        )
    }

    /// Adaptive post-action settle window (perception hygiene only: fast exit on local UI, reactive settle on slow paints).
    public static func settleWindowMs(for decision: AgentDecision) -> (minMs: Int, maxMs: Int) {
        if decision.action == .focusApp || decision.action == .quitApp {
            return (70, 240)
        }
        let allKeys = (decision.keys ?? []) + (decision.thenKeys ?? []) + (decision.key.map { [$0] } ?? [])
        let hasSubmitKey = allKeys.contains { k in
            let lc = k.lowercased()
            return lc == "return" || lc == "enter" || lc == "numpadenter"
        }
        if hasSubmitKey {
            return (180, 680)
        }
        if decision.action == .type || decision.action == .key || decision.action == .scroll {
            return (65, 165)
        }
        if decision.action == .drag {
            return (100, 240)
        }
        return (80, 240)
    }
}

/// Manages continuous conversational sessions with mid-flight steering & seamless Pause/Resume.
@MainActor
public final class AgentHarness {
    public private(set) var activeSession: HarnessSession?
    public private(set) var pausedSession: HarnessSession?
    /// Keeps the most recent completed or paused session warm for 10 minutes so continuous voice/text follow-ups
    /// retain full multi-turn reasoning & workspace notes unless the user explicitly resets.
    public private(set) var recentSession: HarnessSession?

    private static let sessionContinuityWindowSeconds: TimeInterval = 600

    public init() {}

    public enum SessionResolution {
        case resumed(HarnessSession, steered: Bool)
        case fresh(HarnessSession)
    }

    public func resolveSession(
        for command: String,
        defaultReasoningEffort: String = "minimal",
        preferContinuity: Bool = true
    ) -> SessionResolution {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        let lc = trimmed.lowercased()

        // Explicit clean-slate reset phrases
        let resetPrefixes = ["new task", "start over", "fresh session", "reset session", "new session", "forget everything"]
        let forceFresh = resetPrefixes.contains(where: { lc == $0 || lc.hasPrefix($0 + " ") || lc.hasPrefix($0 + ":") || lc.hasPrefix($0 + ",") })

        if !forceFresh, let candidate = pausedSession ?? recentSession {
            let age = Date().timeIntervalSince(candidate.lastActivityAt)
            if age <= Self.sessionContinuityWindowSeconds {
                let pureResumes: Set<String> = [
                    "resume", "continue", "keep going", "go on", "carry on", "unpause", "keep playing",
                ]
                candidate.isPaused = false
                candidate.defaultReasoningEffort = defaultReasoningEffort
                candidate.lastActivityAt = Date()
                if candidate.stepCount >= candidate.stepBudget - 15 {
                    candidate.stepBudget += 60
                }
                candidate.consecutiveNoChange = 0

                if pureResumes.contains(lc) {
                    activeSession = candidate
                    pausedSession = nil
                    recentSession = candidate
                    DiagnosticsLog.log("HARNESS resumed session id=\(candidate.id.uuidString.prefix(6)) goal=\"\(candidate.originalGoal)\" step=\(candidate.stepCount)/\(candidate.stepBudget) effort=\(defaultReasoningEffort)")
                    return .resumed(candidate, steered: false)
                }

                if preferContinuity || pausedSession != nil {
                    candidate.enqueueUserMessage(trimmed)
                    activeSession = candidate
                    pausedSession = nil
                    recentSession = candidate
                    DiagnosticsLog.log("HARNESS continued session id=\(candidate.id.uuidString.prefix(6)) step=\(candidate.stepCount) msg=\"\(trimmed)\"")
                    return .resumed(candidate, steered: true)
                }
            }
        }

        pausedSession = nil
        let cleanGoal: String = {
            if forceFresh {
                for p in resetPrefixes where lc.hasPrefix(p) {
                    let rest = trimmed.dropFirst(p.count).trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ":,.-")))
                    if !rest.isEmpty { return rest }
                }
            }
            return trimmed
        }()

        let fresh = HarnessSession(goal: cleanGoal, defaultReasoningEffort: defaultReasoningEffort)
        activeSession = fresh
        recentSession = fresh
        DiagnosticsLog.log("HARNESS new session id=\(fresh.id.uuidString.prefix(6)) budget=\(fresh.stepBudget) effort=\(defaultReasoningEffort) goal=\"\(cleanGoal)\"")
        return .fresh(fresh)
    }

    @discardableResult
    public func pauseActiveSession() -> HarnessSession? {
        guard let session = activeSession else { return nil }
        activeSession = nil
        session.lastActivityAt = Date()
        if session.stepCount >= 1 {
            session.isPaused = true
            pausedSession = session
            recentSession = session
            DiagnosticsLog.log("HARNESS paused session id=\(session.id.uuidString.prefix(6)) at step \(session.stepCount)/\(session.stepBudget)")
            return session
        }
        return nil
    }

    public func clearAllSessions() {
        activeSession = nil
        pausedSession = nil
        recentSession = nil
        DiagnosticsLog.log("HARNESS cleared all sessions")
    }

    public func completeActiveSession() {
        if let s = activeSession {
            s.lastActivityAt = Date()
            recentSession = s
        }
        activeSession = nil
        pausedSession = nil
    }
}
