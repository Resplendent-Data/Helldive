import CoreGraphics
import Foundation

/// Immutable snapshot of persistent harness state injected into each VLM turn.
public struct HarnessTurnContext: Sendable {
    public let goal: String
    public let stepNumber: Int
    public let stepBudget: Int
    public let isLongRunning: Bool
    public let plan: String?
    public let memory: String?
    public let compactedMilestones: [String]
    public let recentSteps: [String]
    public let lastActionEffect: String?
    public let activeRegionNote: String?
    public let stuckRecoveryHint: String?
    public let thinkingBudgetOverride: Int?
}

/// Persistent session state for short reflexes AND 100+ turn autonomous GUI tasks
/// (e.g., playing a full game of chess, building a 3D model in Blender, multi-page workflows).
public final class HarnessSession {
    public let id: UUID = UUID()
    public let createdAt: Date = Date()
    public let originalGoal: String
    public var steeringNotes: [String] = []
    public var isLongRunning: Bool
    public var stepCount: Int = 0
    public var stepBudget: Int

    // Agent-maintained cognitive scaffolding
    public var plan: String?
    public var memory: String?
    public var compactedMilestones: [String] = []
    public var recentSteps: [String] = []

    // Spatial focus & action verification state
    public var activeInspectRegionQuartz: CGRect?
    public var activeInspectRegionApp: String?
    public var forceFullScreenNextStep: Bool = false
    public var lastActionEffect: String?
    public var lastRequestedThink: String?
    public var lastActionSignature: String?
    public var recentActionSignatures: [String] = []
    public var consecutiveSameAction: Int = 0
    public var consecutiveInspectRegions: Int = 0
    public var detectedCycleLoop: Bool = false
    public var consecutiveNoChange: Int = 0
    public var consecutiveWaits: Int = 0
    public var recentClicksByApp: [String: [(x: Double, y: Double)]] = [:]
    public var isPaused: Bool = false

    private let maxRecentSteps = 6
    private let maxMilestones = 10

    public init(goal: String) {
        self.originalGoal = goal
        let long = Self.detectLongRunningGoal(goal)
        self.isLongRunning = long
        self.stepBudget = long ? 150 : 25
    }

    public var effectiveGoal: String {
        if steeringNotes.isEmpty { return originalGoal }
        let tail = steeringNotes.suffix(2).joined(separator: "; ")
        return "\(originalGoal) [USER STEERING: \(tail)]"
    }

    public static func detectLongRunningGoal(_ command: String) -> Bool {
        let lc = command.lowercased()
        let signals = [
            "chess", "game of", "play a game", "play against", "match",
            "complete the", "all the way", "finish the", "until ", "solve ",
            "build a ", "model a ", "create a 3d", "tutorial", "every ",
            "fill out", "checkmate", "checkers", "sudoku", "wordle", "2048",
        ]
        return signals.contains(where: { lc.contains($0) })
    }

    /// Incorporate agent-emitted plan / scratchpad / think updates and expand budget if multi-phase work emerges.
    public func applyAgentStateUpdates(from decision: AgentDecision) {
        if let p = decision.plan?.trimmingCharacters(in: .whitespacesAndNewlines), !p.isEmpty {
            self.plan = String(p.prefix(240))
            // If agent established a multi-phase plan on a non-long-running goal, give it room to finish!
            if !isLongRunning && stepBudget < 60 && (p.contains("|") || p.contains("->") || p.contains("[ ]")) {
                stepBudget = 60
            }
        }
        if let m = decision.memory?.trimmingCharacters(in: .whitespacesAndNewlines), !m.isEmpty {
            self.memory = String(m.prefix(280))
        }
        if let t = decision.think?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !t.isEmpty {
            self.lastRequestedThink = t
        } else {
            self.lastRequestedThink = nil
        }
        if decision.clearRegion == true {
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

    /// Automatically drop a sticky sub-region zoom if the active application changed.
    public func syncActiveApp(_ appName: String) {
        if let regionApp = activeInspectRegionApp,
           !regionApp.isEmpty,
           regionApp.lowercased() != appName.lowercased() {
            clearInspectRegion()
        }
    }

    /// Records a completed step and automatically compacts older steps into rolling milestones once recent > 6.
    public func recordStep(_ summary: String) {
        recentSteps.append(summary)
        while recentSteps.count > maxRecentSteps {
            let oldest = recentSteps.removeFirst()
            // Skip pure no-op wait lines when rolling into long-term milestones
            if oldest.lowercased().hasPrefix("wait") || oldest.contains("[wait ") {
                continue
            }
            compactedMilestones.append(String(oldest.prefix(90)))
            if compactedMilestones.count > maxMilestones {
                compactedMilestones.removeFirst(compactedMilestones.count - maxMilestones)
            }
        }
    }

    public func recordActionEffect(action: AgentActionKind, pixelDiff: Double?, localDiff: Double? = nil, note: String? = nil) {
        switch action {
        case .focusApp:
            consecutiveNoChange = 0
            consecutiveWaits = 0
            lastActionEffect = note ?? "switched_app"
        case .inspectRegion, .clearRegion:
            consecutiveNoChange = 0
            consecutiveWaits = 0
            consecutiveInspectRegions += 1
            lastActionEffect = note ?? "zoomed_region"
        case .waitForChange:
            consecutiveNoChange = 0
            consecutiveInspectRegions = 0
            if let note, note.contains("TIMEOUT") {
                consecutiveWaits += 1
            } else {
                consecutiveWaits = 0
            }
            lastActionEffect = note
        case .wait:
            consecutiveWaits += 1
            consecutiveInspectRegions = 0
            lastActionEffect = note ?? "waited"
        default:
            consecutiveWaits = 0
            consecutiveInspectRegions = 0
            if let diff = pixelDiff {
                let loc = localDiff ?? 0.0
                if diff < 0.0025 && loc < 0.015 {
                    consecutiveNoChange += 1
                    lastActionEffect = String(format: "NO_CHANGE (diff=%.4f, local=%.4f) — screen pixels did not change after last %@", diff, loc, action.rawValue)
                } else if loc >= 0.015 && diff < 0.006 {
                    consecutiveNoChange = 0
                    lastActionEffect = String(format: "changed locally at click target (local_diff=%.3f) — check the live screenshot (e.g. piece selected / button toggled)", loc)
                } else {
                    consecutiveNoChange = 0
                    lastActionEffect = String(format: "changed (diff=%.3f)", diff)
                }
            } else {
                consecutiveNoChange = 0
                lastActionEffect = note
            }
        }
    }

    /// Tracks repeated identical actions (catches toggle loops like pressing `cmd+space` repeatedly even when pixels change!).
    public func recordExecutedActionSignature(for decision: AgentDecision) {
        let sig: String = {
            switch decision.action {
            case .key:
                let ks = (decision.keys ?? (decision.key.map { [$0] } ?? [])).joined(separator: ",")
                return "key:\(ks.lowercased())"
            case .click, .doubleClick, .rightClick, .middleClick:
                let nx = Int((decision.x ?? -1) / 15.0)
                let ny = Int((decision.y ?? -1) / 15.0)
                return "\(decision.action.rawValue):\(nx),\(ny)"
            case .focusApp:
                return "focus_app:\((decision.app ?? "").lowercased())"
            case .inspectRegion:
                if let b = decision.box, b.count == 4 {
                    return "inspect:\(Int(b[0])),\(Int(b[1])),\(Int(b[2])),\(Int(b[3]))"
                }
                return "inspect:clear"
            case .clearRegion:
                return "inspect:clear"
            default:
                return decision.action.rawValue
            }
        }()
        if sig == lastActionSignature {
            consecutiveSameAction += 1
        } else {
            lastActionSignature = sig
            consecutiveSameAction = 1
        }
        recentActionSignatures.append(sig)
        if recentActionSignatures.count > 8 {
            recentActionSignatures.removeFirst(recentActionSignatures.count - 8)
        }
        // Detect 2-step oscillation loops (A -> B -> A -> B), e.g. zoom-in / zoom-out ping-pong!
        let n = recentActionSignatures.count
        if n >= 4,
           recentActionSignatures[n - 1] == recentActionSignatures[n - 3],
           recentActionSignatures[n - 2] == recentActionSignatures[n - 4] {
            detectedCycleLoop = true
        } else {
            detectedCycleLoop = false
        }

        // If a global system overlay hotkey (Spotlight / Launcher / App Switcher) was pressed,
        // capture full screen on the next step so we never crop out the floating launcher overlay!
        let allKeys = ((decision.keys ?? []) + (decision.thenKeys ?? []) + (decision.key.map { [$0] } ?? []))
            .map { $0.lowercased() }
        if allKeys.contains(where: { $0 == "cmd+space" || $0 == "command+space" || $0 == "cmd+tab" || $0 == "opt+space" }) {
            forceFullScreenNextStep = true
        }
    }

    /// Computes dynamic `thinking_budget` (gives enough reasoning room for modal scans & chess tactics without slowing reflexes!).
    public func recommendedThinkingBudget(useActiveCrop: Bool, clefDeepProb: Double) -> Int {
        // Automatic stuck-recovery escalation!
        if consecutiveNoChange >= 2 || consecutiveWaits >= 2 || consecutiveSameAction >= 2 || detectedCycleLoop || consecutiveInspectRegions >= 2 {
            return 240
        }
        if let req = lastRequestedThink {
            switch req {
            case "deep", "high": return 240
            case "fast", "low": return 65
            default: break
            }
        }
        // Long-running visual tasks/games (chess, 3D builds) benefit from clean visual + tactical scanning (~1.8s at 85 tok/s)
        if isLongRunning && useActiveCrop {
            return 165
        }
        if !useActiveCrop {
            return clefDeepProb >= 0.78 ? 110 : 45
        }
        return 140
    }

    public func buildTurnContext(useActiveCrop: Bool, clefDeepProb: Double) -> HarnessTurnContext {
        let regionNote: String? = {
            guard activeInspectRegionQuartz != nil else { return nil }
            return "ZOOMED 1:1 REGION ACTIVE: coords map in IMAGE PIXELS (0..IMG_W, 0..IMG_H) directly inside THIS cropped view! Emit \"clear_region\":true to zoom back out."
        }()

        let stuckHint: String? = {
            if consecutiveInspectRegions >= 2 || detectedCycleLoop {
                return "LOOP DETECTED: Stop calling `inspect_region` repeatedly! You ALREADY have a crisp high-res screenshot. Take a REAL physical action right now (`click`, `drag`, `type`, `key`, `focus_app`, or `done`)!"
            }
            if consecutiveSameAction >= 2, let sig = lastActionSignature {
                return "LOOP DETECTED: You repeated `\(sig)` \(consecutiveSameAction) times in a row! Stop repeating it — look carefully at the screenshot and choose a DIFFERENT action (e.g. keyboard shortcut like `cmd+t`/`cmd+l`, `focus_app`, or different visual coordinates)."
            }
            if consecutiveNoChange >= 2 {
                return "Last \(consecutiveNoChange) actions caused NO visual change! Look carefully at the screenshot, adjust coordinates, try `drag` vs `click`, or use a keyboard shortcut."
            }
            if consecutiveWaits >= 2 {
                return "You waited \(consecutiveWaits) times with little progress. Take a concrete action, use wait_for_change (with timeout_s) instead of wait, or check if the goal is already complete."
            }
            return nil
        }()

        return HarnessTurnContext(
            goal: effectiveGoal,
            stepNumber: stepCount,
            stepBudget: stepBudget,
            isLongRunning: isLongRunning,
            plan: plan,
            memory: memory,
            compactedMilestones: compactedMilestones,
            recentSteps: recentSteps,
            lastActionEffect: lastActionEffect,
            activeRegionNote: regionNote,
            stuckRecoveryHint: stuckHint,
            thinkingBudgetOverride: recommendedThinkingBudget(useActiveCrop: useActiveCrop, clefDeepProb: clefDeepProb)
        )
    }

    /// Determines adaptive post-action settle window (eliminates wasted `wait` steps after search submissions!).
    public static func settleWindowMs(for decision: AgentDecision) -> (minMs: Int, maxMs: Int) {
        if decision.action == .focusApp {
            return (95, 380)
        }
        let allKeys = (decision.keys ?? []) + (decision.thenKeys ?? []) + (decision.key.map { [$0] } ?? [])
        let hasSubmitKey = allKeys.contains { k in
            let lc = k.lowercased()
            return lc == "return" || lc == "enter" || lc == "numpadenter"
        }
        if hasSubmitKey {
            // Give web searches / URL navigations time to load results before snapping the next screenshot!
            return (260, 850)
        }
        if decision.action == .drag {
            return (140, 380)
        }
        return (110, 300)
    }
}

/// Manages active & paused long-running `HarnessSession`s with cooperative Pause/Resume/Steer semantics.
@MainActor
public final class AgentHarness {
    public private(set) var activeSession: HarnessSession?
    public private(set) var pausedSession: HarnessSession?

    public init() {}

    public enum SessionResolution {
        case resumed(HarnessSession, steered: Bool)
        case fresh(HarnessSession)
    }

    /// Resolves whether a user command should resume/steer a paused long-running session or start a new session.
    public func resolveSession(for command: String) -> SessionResolution {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        let lc = trimmed.lowercased()

        if let paused = pausedSession {
            let pureResumes: Set<String> = [
                "resume", "continue", "keep going", "go on", "keep playing", "carry on", "unpause",
            ]
            if pureResumes.contains(lc) {
                paused.isPaused = false
                if paused.stepCount >= paused.stepBudget - 10 {
                    paused.stepBudget += paused.isLongRunning ? 80 : 20
                }
                paused.consecutiveNoChange = 0
                paused.consecutiveWaits = 0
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
                    paused.stepBudget += paused.isLongRunning ? 80 : 20
                }
                paused.consecutiveNoChange = 0
                paused.consecutiveWaits = 0
                activeSession = paused
                pausedSession = nil
                DiagnosticsLog.log("HARNESS steered session id=\(paused.id.uuidString.prefix(6)) steer=\"\(trimmed)\"")
                return .resumed(paused, steered: true)
            }
        }

        // Fresh session
        pausedSession = nil
        let fresh = HarnessSession(goal: trimmed)
        activeSession = fresh
        DiagnosticsLog.log("HARNESS new session id=\(fresh.id.uuidString.prefix(6)) longRunning=\(fresh.isLongRunning) budget=\(fresh.stepBudget) goal=\"\(trimmed)\"")
        return .fresh(fresh)
    }

    /// Called on cooperative human mouse takeover: preserves multi-step/long-running sessions so the user can steer or resume!
    @discardableResult
    public func pauseActiveSession() -> HarnessSession? {
        guard let session = activeSession else { return nil }
        activeSession = nil
        if session.isLongRunning || session.stepCount >= 2 {
            session.isPaused = true
            pausedSession = session
            DiagnosticsLog.log("HARNESS paused session id=\(session.id.uuidString.prefix(6)) at step \(session.stepCount)/\(session.stepBudget)")
            return session
        }
        return nil
    }

    /// Called on hard Esc×2 stop or clean completion.
    public func clearAllSessions() {
        activeSession = nil
        pausedSession = nil
    }

    public func completeActiveSession() {
        activeSession = nil
        pausedSession = nil
    }
}
