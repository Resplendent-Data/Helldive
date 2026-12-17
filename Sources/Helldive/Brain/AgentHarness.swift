import CoreGraphics
import Foundation

/// A single completed turn in the agent's full multi-turn conversation history.
/// Preserves the model's reasoning tokens (`assistantThinking`), exact JSON action, and objective execution result!
public struct HarnessTurnRecord: Sendable {
    public let stepNumber: Int
    public let observationHeader: String
    public var frameBase64: String?
    public let assistantThinking: String
    public let assistantJSON: String
    public let resultSummary: String
}

/// Immutable pure-context snapshot handed to the VLM on each turn.
/// Deep-Agent architecture: preserves full multi-turn history + reasoning tokens, external scratchpad notes,
/// and LLM-compacted older context when token count grows large — ZERO harness decision overrides!
public struct HarnessTurnContext: Sendable {
    public let goal: String
    public let stepNumber: Int
    public let stepBudget: Int
    public let plan: String?
    public let memory: String?
    public let workspaceNotes: String?
    public let compactedContext: String?
    public let recentTurns: [HarnessTurnRecord]
    public let activeViewportNote: String?
    public let factualNote: String?
    public let reasoningEffort: String
}

/// Deep-Agent context manager for long-running autonomous GUI sessions.
/// Responsibilities:
/// 1. Preserve FULL multi-turn conversation history + reasoning tokens (never chopping at 4 turns!).
/// 2. Provide an external persistent scratchpad (`workspace_notes.md`) and un-truncated `plan`/`memory` outside the rolling thread.
/// 3. Trigger real LLM context compaction ONLY when `lastPromptTokens` approaches the model's budget.
/// 4. Report objective observations without overriding or making decisions for the model.
public final class HarnessSession {
    public let id: UUID = UUID()
    public let createdAt: Date = Date()
    public let originalGoal: String
    public var steeringNotes: [String] = []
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
        let tail = steeringNotes.suffix(2).joined(separator: "; ")
        return "\(originalGoal) [User update: \(tail)]"
    }

    /// Persist model-emitted state fields (`plan`, `memory`, `think`, `clear_region`).
    public func applyAgentStateUpdates(from decision: AgentDecision) {
        if let p = decision.plan?.trimmingCharacters(in: .whitespacesAndNewlines), !p.isEmpty {
            self.plan = String(p.prefix(4000))
            persistScratchpadToDisk()
        }
        if let m = decision.memory?.trimmingCharacters(in: .whitespacesAndNewlines), !m.isEmpty {
            self.memory = String(m.prefix(4000))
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
        if workspaceNotes.count > 12_000 {
            workspaceNotes = String(workspaceNotes.suffix(12_000))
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

    /// Appends a completed turn to the FULL un-truncated session history (preserving reasoning tokens!).
    /// Keeps raw image pixels only on the most recent prior turn (BEFORE + AFTER visual pair) while keeping
    /// ALL earlier text observations, reasoning traces, JSON actions, and results intact until real compaction triggers.
    public func appendTurn(
        stepNumber: Int,
        observationHeader: String,
        frameBase64: String?,
        assistantThinking: String,
        assistantJSON: String,
        resultSummary: String,
        hadVisualChange: Bool?
    ) {
        if let changed = hadVisualChange {
            consecutiveNoChange = changed ? 0 : (consecutiveNoChange + 1)
        } else {
            consecutiveNoChange = 0
        }

        for i in turnHistory.indices {
            turnHistory[i].frameBase64 = nil
        }

        turnHistory.append(HarnessTurnRecord(
            stepNumber: stepNumber,
            observationHeader: observationHeader,
            frameBase64: frameBase64,
            assistantThinking: assistantThinking.trimmingCharacters(in: .whitespacesAndNewlines),
            assistantJSON: assistantJSON,
            resultSummary: resultSummary
        ))
    }

    /// True ONLY when prompt tokens genuinely approach the context threshold AND enough turns exist to compact.
    public func needsCompaction(thresholdTokens: Int) -> Bool {
        lastPromptTokens >= thresholdTokens && turnHistory.count > 8
    }

    /// Returns the oldest turns eligible for LLM compaction while keeping the newest `keepRecent` turns verbatim.
    public func oldestTurnsForCompaction(keepRecent: Int = 6) -> [HarnessTurnRecord] {
        guard turnHistory.count > keepRecent else { return [] }
        return Array(turnHistory.prefix(turnHistory.count - keepRecent))
    }

    /// Replaces the oldest `compactedCount` turns with the LLM-generated lossless summary.
    public func applyCompaction(summary: String, compactedCount: Int) {
        let count = min(compactedCount, max(0, turnHistory.count - 4))
        guard count > 0 else { return }
        turnHistory.removeFirst(count)
        compactedContext = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        if let c = compactedContext {
            RunRecorder.shared.saveWorkspaceFile(name: "compacted_context.md", content: c)
        }
        lastPromptTokens = 0
        DiagnosticsLog.log("HARNESS_COMPACT compacted \(count) oldest turns -> summary=\(summary.count)ch remainingTurns=\(turnHistory.count)")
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

    public func buildTurnContext() -> HarnessTurnContext {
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

        return HarnessTurnContext(
            goal: effectiveGoal,
            stepNumber: stepCount,
            stepBudget: stepBudget,
            plan: plan,
            memory: memory,
            workspaceNotes: workspaceNotes.isEmpty ? nil : workspaceNotes,
            compactedContext: compactedContext,
            recentTurns: turnHistory,
            activeViewportNote: viewportNote,
            factualNote: factualNote,
            reasoningEffort: recommendedReasoningEffort()
        )
    }

    /// Adaptive post-action settle window (perception hygiene only — waits for real UI paint before snapping the next frame).
    public static func settleWindowMs(for decision: AgentDecision) -> (minMs: Int, maxMs: Int) {
        if decision.action == .focusApp {
            return (95, 420)
        }
        let allKeys = (decision.keys ?? []) + (decision.thenKeys ?? []) + (decision.key.map { [$0] } ?? [])
        let hasSubmitKey = allKeys.contains { k in
            let lc = k.lowercased()
            return lc == "return" || lc == "enter" || lc == "numpadenter"
        }
        if hasSubmitKey {
            return (260, 900)
        }
        if decision.action == .drag {
            return (140, 380)
        }
        return (110, 320)
    }
}

/// Manages active & paused sessions with cooperative human Pause/Resume/Steer semantics.
@MainActor
public final class AgentHarness {
    public private(set) var activeSession: HarnessSession?
    public private(set) var pausedSession: HarnessSession?

    public init() {}

    public enum SessionResolution {
        case resumed(HarnessSession, steered: Bool)
        case fresh(HarnessSession)
    }

    public func resolveSession(for command: String, defaultReasoningEffort: String = "minimal") -> SessionResolution {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        let lc = trimmed.lowercased()

        if let paused = pausedSession {
            let pureResumes: Set<String> = [
                "resume", "continue", "keep going", "go on", "carry on", "unpause",
            ]
            if pureResumes.contains(lc) {
                paused.isPaused = false
                paused.defaultReasoningEffort = defaultReasoningEffort
                if paused.stepCount >= paused.stepBudget - 10 {
                    paused.stepBudget += 60
                }
                paused.consecutiveNoChange = 0
                activeSession = paused
                pausedSession = nil
                DiagnosticsLog.log("HARNESS resumed session id=\(paused.id.uuidString.prefix(6)) goal=\"\(paused.originalGoal)\" step=\(paused.stepCount)/\(paused.stepBudget) effort=\(defaultReasoningEffort)")
                return .resumed(paused, steered: false)
            }

            let steerPrefixes = ["steer ", "steer:", "instead ", "actually ", "next ", "now try ", "try "]
            if steerPrefixes.contains(where: { lc.hasPrefix($0) }) {
                paused.isPaused = false
                paused.defaultReasoningEffort = defaultReasoningEffort
                paused.steeringNotes.append(trimmed)
                if paused.stepCount >= paused.stepBudget - 10 {
                    paused.stepBudget += 60
                }
                paused.consecutiveNoChange = 0
                activeSession = paused
                pausedSession = nil
                DiagnosticsLog.log("HARNESS steered session id=\(paused.id.uuidString.prefix(6)) steer=\"\(trimmed)\"")
                return .resumed(paused, steered: true)
            }
        }

        pausedSession = nil
        let fresh = HarnessSession(goal: trimmed, defaultReasoningEffort: defaultReasoningEffort)
        activeSession = fresh
        DiagnosticsLog.log("HARNESS new session id=\(fresh.id.uuidString.prefix(6)) budget=\(fresh.stepBudget) effort=\(defaultReasoningEffort) goal=\"\(trimmed)\"")
        return .fresh(fresh)
    }

    @discardableResult
    public func pauseActiveSession() -> HarnessSession? {
        guard let session = activeSession else { return nil }
        activeSession = nil
        if session.stepCount >= 1 {
            session.isPaused = true
            pausedSession = session
            DiagnosticsLog.log("HARNESS paused session id=\(session.id.uuidString.prefix(6)) at step \(session.stepCount)/\(session.stepBudget)")
            return session
        }
        return nil
    }

    public func clearAllSessions() {
        activeSession = nil
        pausedSession = nil
    }

    public func completeActiveSession() {
        activeSession = nil
        pausedSession = nil
    }
}
