import CoreGraphics
import Foundation

/// A single completed turn in the agent's real multi-turn conversation history.
/// The harness stores objective observations, the model's exact prior JSON, and the factual execution result.
public struct HarnessTurnRecord: Sendable {
    public let stepNumber: Int
    public let observationHeader: String
    public var frameBase64: String?
    public let assistantJSON: String
    public let resultSummary: String
}

/// Immutable pure-context snapshot handed to the VLM on each turn.
/// Contains ZERO prescriptive instructions — strictly objective state, history, and the model's own plan/memory.
public struct HarnessTurnContext: Sendable {
    public let goal: String
    public let stepNumber: Int
    public let stepBudget: Int
    public let plan: String?
    public let memory: String?
    public let earlierHistory: [String]
    public let recentTurns: [HarnessTurnRecord]
    public let activeViewportNote: String?
    public let factualNote: String?
    public let reasoningEffort: String
}

/// Pure-context session manager for autonomous GUI tasks.
/// Responsibilities:
/// 1. Maintain real multi-turn conversation + before/after visual history.
/// 2. Persist the model's own `plan`, `memory`, `think` preference, and viewport state (`inspect_region` / `full_screen`).
/// 3. Report objective visual/execution observations without overriding or making decisions for the model.
public final class HarnessSession {
    public let id: UUID = UUID()
    public let createdAt: Date = Date()
    public let originalGoal: String
    public var steeringNotes: [String] = []
    public var stepCount: Int = 0
    public var stepBudget: Int = 100

    // Model-maintained cognitive state
    public var plan: String?
    public var memory: String?
    public var lastRequestedThink: String?

    // Real multi-turn history (last `maxRecentTurns` in full; most recent 1 prior turn retains its screenshot for visual diff!)
    public var earlierHistory: [String] = []
    public var turnHistory: [HarnessTurnRecord] = []

    // Model-controlled viewport state
    public var activeInspectRegionQuartz: CGRect?
    public var activeInspectRegionApp: String?
    public var useFullScreenNextStep: Bool = false

    // Objective continuity counters (factual observations only — never override the model's actions)
    public var consecutiveNoChange: Int = 0
    public var isPaused: Bool = false

    private let maxRecentTurns = 4
    private let maxEarlierMilestones = 12

    public init(goal: String) {
        self.originalGoal = goal
    }

    public var effectiveGoal: String {
        if steeringNotes.isEmpty { return originalGoal }
        let tail = steeringNotes.suffix(2).joined(separator: "; ")
        return "\(originalGoal) [User update: \(tail)]"
    }

    /// Persist model-emitted state fields (`plan`, `memory`, `think`, `clear_region`).
    public func applyAgentStateUpdates(from decision: AgentDecision) {
        if let p = decision.plan?.trimmingCharacters(in: .whitespacesAndNewlines), !p.isEmpty {
            self.plan = String(p.prefix(260))
        }
        if let m = decision.memory?.trimmingCharacters(in: .whitespacesAndNewlines), !m.isEmpty {
            self.memory = String(m.prefix(320))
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

    /// Records a completed turn into real multi-turn conversation history.
    /// Keeps the screenshot on the most recent prior turn so the model can visually compare BEFORE vs AFTER,
    /// and compacts turns older than `maxRecentTurns` into brief factual milestones.
    public func appendTurn(
        stepNumber: Int,
        observationHeader: String,
        frameBase64: String?,
        assistantJSON: String,
        resultSummary: String,
        hadVisualChange: Bool?
    ) {
        if let changed = hadVisualChange {
            consecutiveNoChange = changed ? 0 : (consecutiveNoChange + 1)
        } else {
            consecutiveNoChange = 0
        }

        // Strip image payloads from older history turns so at most ONE prior screenshot + ONE live screenshot are sent
        for i in turnHistory.indices {
            turnHistory[i].frameBase64 = nil
        }

        turnHistory.append(HarnessTurnRecord(
            stepNumber: stepNumber,
            observationHeader: observationHeader,
            frameBase64: frameBase64,
            assistantJSON: assistantJSON,
            resultSummary: resultSummary
        ))

        while turnHistory.count > maxRecentTurns {
            let oldest = turnHistory.removeFirst()
            let compact = "Step \(oldest.stepNumber): \(oldest.resultSummary)"
            earlierHistory.append(String(compact.prefix(110)))
            if earlierHistory.count > maxEarlierMilestones {
                earlierHistory.removeFirst(earlierHistory.count - maxEarlierMilestones)
            }
        }
    }

    /// Reasoning effort controlled solely by the model's own `"think"` level (no artificial token truncation).
    public func recommendedReasoningEffort() -> String {
        switch lastRequestedThink {
        case "none", "off", "fast":
            return "none"
        case "low":
            return "low"
        case "medium", "deep":
            return "medium"
        case "high":
            return "high"
        default:
            return "minimal"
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
            earlierHistory: earlierHistory,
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

    public func resolveSession(for command: String) -> SessionResolution {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        let lc = trimmed.lowercased()

        if let paused = pausedSession {
            let pureResumes: Set<String> = [
                "resume", "continue", "keep going", "go on", "carry on", "unpause",
            ]
            if pureResumes.contains(lc) {
                paused.isPaused = false
                if paused.stepCount >= paused.stepBudget - 10 {
                    paused.stepBudget += 60
                }
                paused.consecutiveNoChange = 0
                activeSession = paused
                pausedSession = nil
                DiagnosticsLog.log("HARNESS resumed session id=\(paused.id.uuidString.prefix(6)) goal=\"\(paused.originalGoal)\" step=\(paused.stepCount)/\(paused.stepBudget)")
                return .resumed(paused, steered: false)
            }

            let steerPrefixes = ["steer ", "steer:", "instead ", "actually ", "next ", "now try ", "try "]
            if steerPrefixes.contains(where: { lc.hasPrefix($0) }) {
                paused.isPaused = false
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
        let fresh = HarnessSession(goal: trimmed)
        activeSession = fresh
        DiagnosticsLog.log("HARNESS new session id=\(fresh.id.uuidString.prefix(6)) budget=\(fresh.stepBudget) goal=\"\(trimmed)\"")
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
