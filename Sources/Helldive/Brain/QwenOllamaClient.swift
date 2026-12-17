import CoreGraphics
import Foundation

/// Local Apple Silicon VLM Brain client talking directly to Helldive's embedded zero-Ollama `oMLX` sidecar
/// (`mlx-community/Inkling-2-Mini-oQ4e-mtp` — Apache 2.0, Lightning MTP 80-99 tok/s, tiered vision KV prefix cache!).
/// Keeps the `QwenOllamaClient` type name for drop-in compatibility across Helldive.
public actor QwenOllamaClient {
    public let baseURL: URL
    public let apiKey: String
    public let model: String
    public let numCtx: Int

    private let session: URLSession
    private var cachedFrame: ScreenFrameSnapshot?
    private var lastPrewarmDurationMs: Double = 0
    private var lastPrewarmFinishedAt: Date = .distantPast
    private var isPrewarming: Bool = false
    private var isBusyWithCommand: Bool = false
    private var isCommandSessionActive: Bool = false
    private var hasSeededSystemPrefix: Bool = false
    private var recentTurns: [(command: String, outcome: String)] = []

    private let minPrewarmCooldownSeconds: TimeInterval = 6.0
    private var activePrewarmTask: Task<Void, Never>?

    /// Lean, pure-vision Agent Harness v1 system prompt (100% cached via `seedSystemPrefix()`).
    /// Zero AX/OCR text dumps — Inkling looks directly at the crisp 40px-aligned screenshot of the active app window
    /// and outputs coordinates in its native image-pixel space (`x: 0..IMG_W, y: 0..IMG_H`, ~1.5px mean error!).
    private static let systemPrompt = """
    You are Helldive, a pure-vision macOS computer-use agent. Look directly at the fresh live screenshot of the active app window.
    Coords: exact IMAGE PIXEL integers (x in 0..IMG_W, y in 0..IMG_H) matching the IMAGE_SIZE given on each turn, where (0,0) is TOP-LEFT. Boxes: [x1,y1,x2,y2] in image pixels.
    Output ONE valid JSON object ONLY (no markdown fences). Omit null fields. ALWAYS include "action", "done" (bool), and "speak" (3-6 words).
    Actions: click|double_click|right_click|middle_click|drag|hover|point|type|key|scroll|window_action|focus_app|wait_for_change|inspect_region|clear_region|dismiss_overlays|annotate|explain|wait|done
    Fields: action, done, speak, app, x, y, end_x, end_y, button (left|right|middle), modifiers (["shift","cmd","opt","ctrl"]), refine (true for tiny icons), keys (["cmd+t","type:url","return"]), then_keys (hotkeys right after click/type/focus_app), text, scroll_dir (down|up|left|right|page_down|page_up|top|bottom), window_preset (maximize|left_half|right_half|top_half|bottom_half|center|wider|narrower|taller|shorter|custom), box ([x1,y1,x2,y2]), timeout_s (for wait_for_change), sticky (bool for inspect_region), clear_region (true to zoom out), plan (short checklist), memory (persistent notes), think ("fast"|"normal"|"deep"), dismiss_overlays, explain_prompt.
    Rules:
    - The screenshot is ALWAYS a brand-new live capture taken AFTER your previous action. First scan the ENTIRE screen (including the center!) for any blocking modal, popup, tutorial, or cookie dialog ("Got it!", "I Agree", "Continue", "Close", "X") — ALWAYS click to dismiss/confirm it BEFORE clicking dimmed elements behind it!
    - Trust what the live screenshot shows right now: if a button you tried to click (like "Play") is still visible on screen, click it directly instead of calling `wait` or `wait_for_change`.
    - `focus_app` LAUNCHES or focuses ANY installed macOS app by name (e.g. "Activity Monitor", "Google Chrome", "YouTube", "YouTube Music", "Blender", "Terminal") even if NOT in `RUNNING:[...]`. NEVER use `cmd+space` / Spotlight to open apps, and NEVER call `focus_app` on `ACTIVE_APP`.
    - Prefer fast native hotkeys over hunting tiny chrome icons: e.g. `{"action":"key","keys":["cmd+t","type:chess.com","return"],"done":false}` to open a new browser tab & navigate in ONE step, `["cmd+w"]` to close the current tab, `["cmd+l","type:url","return"]` for address bar.
    - Never `hover` before clicking. To search/replace text in a visible field in ONE step: `click` on the field + `"then_keys":["cmd+a","backspace","type:<query>","return"]`.
    - Set `"done":true` ON the action that completes the ENTIRE goal — NEVER emit `wait` just to re-check a click! Set `"done":false` whenever more actions remain.
    - Your screenshot is already full-resolution — do NOT call `inspect_region` when buttons or chess pieces are already clearly visible. Use `clear_region` to zoom back out if zoomed.
    - For long-running tasks & board games (chess, 3D builds):
      1) Keep `plan` and `memory` updated (e.g. your color, moves played like `1. e4 e5`, next tactical move).
      2) Prefer ONE smooth `drag` from piece center `(x,y)` to destination square center `(end_x,end_y)` to move a piece in a single step! If a piece is already highlighted yellow with legal-move dots, click the destination square directly.
      3) Use `wait_for_change` (`timeout_s:10`) ONLY after your move has visibly landed on the board and it is the opponent's turn to reply (or a render/download is in progress).
      4) Check `LAST_EFFECT`: if `NO_CHANGE`, adjust coordinates or switch between `drag` and `click`. Set `"think":"deep"` before complex tactical moves.
    - Think step-by-step concisely: (1) check for blocking popups/modals, (2) verify current state on the live screenshot, (3) choose exact action & pixel coordinates.
    """

    private static let deepOverlayPrompt = """
    You are Helldive's visual explainer. Using the screenshot, OCR items, and AX tree, create 1 to 3 concise, non-overlapping on-screen callout cards anchored directly to UI elements.
    CRITICAL: `box` MUST be tight corner format `[x1, y1, x2, y2]` in 0..1000 (x2 > x1, y2 > y1).
    Respond with ONLY a valid JSON object (no markdown):
    {"cards":[{"target_id":null,"x":500,"y":300,"box":[480,290,520,310],"title":"Short Title","body":"1-2 crisp sentences."}]}
    """

    public init(
        baseURL: URL = URL(string: "http://127.0.0.1:11436")!,
        apiKey: String = "helldive-local",
        model: String = "Inkling-2-Mini-oQ4e-mtp",
        numCtx: Int = 8192
    ) {
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.model = model
        self.numCtx = numCtx
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 120
        cfg.timeoutIntervalForResource = 180
        self.session = URLSession(configuration: cfg)
    }

    public func cachedSnapshot() -> ScreenFrameSnapshot? {
        cachedFrame
    }

    public func cacheStatusDescription() -> String {
        if isPrewarming { return "PRE-WARMING..." }
        guard let f = cachedFrame else { return "COLD" }
        let age = Date().timeIntervalSince(f.timestamp)
        return String(format: "WARM %dx%d · %.1fs ago", f.width, f.height, age)
    }

    public func beginCommandSession() {
        isCommandSessionActive = true
        cancelActiveRequests()
    }

    public func endCommandSession() {
        isCommandSessionActive = false
    }

    public func cancelActiveRequests() {
        activePrewarmTask?.cancel()
        activePrewarmTask = nil
        isPrewarming = false
    }

    public func recordOutcome(command: String, outcome: String) {
        if let last = recentTurns.last, last.command == command {
            recentTurns[recentTurns.count - 1] = (command: command, outcome: outcome)
        } else {
            recentTurns.append((command: command, outcome: outcome))
            if recentTurns.count > 4 {
                recentTurns.removeFirst(recentTurns.count - 4)
            }
        }
    }

    /// Seeds oMLX's paged KV cache with a terminal boundary snapshot right at the end of `systemPrompt`
    /// (`[{"role":"system","content":systemPrompt}]` with no user turn). Because `Inkling-2-Mini` is a hybrid/looped
    /// model, this single 500ms call unlocks ~100% system-prefix cache hits on EVERY fresh VLM screenshot & text step!
    public func seedSystemPrefix() async {
        if hasSeededSystemPrefix || isCommandSessionActive || isBusyWithCommand { return }
        do {
            let result = try await streamChat(
                messages: [["role": "system", "content": Self.systemPrompt]],
                reasoningEffort: "minimal",
                thinkingBudget: 1,
                maxTokens: 2,
                formatJSON: false
            )
            hasSeededSystemPrefix = true
            DiagnosticsLog.log(String(
                format: "oMLX system-prefix seeded prompt=%d cached=%d total=%.0fms",
                result.metrics.promptTokens, result.cachedTokens, result.metrics.totalMs
            ))
        } catch {
            DiagnosticsLog.log("oMLX system-prefix seed failed: \(error.localizedDescription)")
        }
    }

    public func prewarmVisionFrame(
        _ snapshot: ScreenFrameSnapshot,
        onStateChange: (@Sendable (Bool, Double?) -> Void)? = nil
    ) {
        // Never cancel an in-flight prewarm for another background prewarm, and enforce cooldown during video playback
        if isCommandSessionActive || isBusyWithCommand || isPrewarming { return }
        if Date().timeIntervalSince(lastPrewarmFinishedAt) < minPrewarmCooldownSeconds { return }

        isPrewarming = true
        onStateChange?(true, nil)

        let messages = buildCachedPrefixMessages(for: snapshot)
        let prewarmMessages = Array(messages.prefix(2))

        activePrewarmTask = Task {
            do {
                if !self.hasSeededSystemPrefix {
                    await self.seedSystemPrefix()
                }
                let result = try await self.streamChat(
                    messages: prewarmMessages,
                    reasoningEffort: "minimal",
                    thinkingBudget: 1,
                    maxTokens: 2,
                    formatJSON: true
                )
                if !Task.isCancelled {
                    self.finishPrewarm(snapshot: snapshot, durationMs: result.metrics.totalMs)
                    DiagnosticsLog.log(String(format: "oMLX prewarm frame=#%llu total=%.0fms prompt=%d cached=%d", snapshot.id, result.metrics.totalMs, result.metrics.promptTokens, result.cachedTokens))
                    onStateChange?(false, result.metrics.totalMs)
                }
            } catch {
                self.finishPrewarm(snapshot: nil, durationMs: nil)
                onStateChange?(false, nil)
            }
        }
    }

    private func finishPrewarm(snapshot: ScreenFrameSnapshot?, durationMs: Double?) {
        if let snapshot { cachedFrame = snapshot }
        if let durationMs { lastPrewarmDurationMs = durationMs }
        lastPrewarmFinishedAt = Date()
        isPrewarming = false
    }

    /// Unified Agent Harness v1 step decision on oMLX `Inkling-2-Mini-oQ4e-mtp`!
    public func decideNextStep(
        harnessContext: HarnessTurnContext,
        thinkLevel: String,
        axSnapshot: AXSnapshot,
        visionAnalysis: VisionAnalysis?,
        appProfileSummary: String,
        activeOverlays: [OverlayAnnotation],
        clefHint: ClefRoutingDecision?,
        freshFrame: ScreenFrameSnapshot?,
        frameWasFreshlyCaptured: Bool,
        includeImage: Bool,
        onThinkingUpdate: (@Sendable (String) -> Void)? = nil
    ) async throws -> (decision: AgentDecision, metrics: LatencyMetrics, usedDisplay: DisplayGeometry, thinking: String, rawJSON: String) {
        cancelActiveRequests()
        isBusyWithCommand = true
        defer { isBusyWithCommand = false }

        if !hasSeededSystemPrefix {
            // Seed exact system-prefix boundary once so every step hits oMLX's paged KV cache!
            do {
                let seed = try await streamChat(
                    messages: [["role": "system", "content": Self.systemPrompt]],
                    reasoningEffort: "minimal",
                    thinkingBudget: 1,
                    maxTokens: 2,
                    formatJSON: false
                )
                hasSeededSystemPrefix = true
                DiagnosticsLog.log(String(format: "oMLX lazy system-prefix seed prompt=%d cached=%d total=%.0fms", seed.metrics.promptTokens, seed.cachedTokens, seed.metrics.totalMs))
            } catch {}
        }

        let effort = Self.mapReasoningEffort(thinkLevel)
        let frame = frameWasFreshlyCaptured ? (freshFrame ?? cachedFrame) : (cachedFrame ?? freshFrame)
        let usedCache = (includeImage && !frameWasFreshlyCaptured && cachedFrame != nil && frame?.id == cachedFrame?.id)
        let display = frame?.display ?? DisplayGeometry(
            displayID: CGMainDisplayID(),
            quartzBounds: CGDisplayBounds(CGMainDisplayID()),
            scaleFactor: 2.0
        )

        let goal = harnessContext.goal
        let modeTag = harnessContext.isLongRunning ? " | MODE: LONG_RUNNING" : ""
        let winTag = axSnapshot.windowTitle.isEmpty ? "" : " | WIN: \"\(axSnapshot.windowTitle.prefix(52))\""
        let imgTag: String = {
            guard includeImage, let f = frame, f.width > 0, f.height > 0 else { return "" }
            return " | IMAGE_SIZE: \(f.width)x\(f.height) px (x:0..\(f.width), y:0..\(f.height))"
        }()
        var lines: [String] = [
            "GOAL: \(goal)",
            "STEP: \(harnessContext.stepNumber)/\(harnessContext.stepBudget) | ACTIVE_APP: \(axSnapshot.appName)\(winTag)\(imgTag)\(modeTag)",
            "APPS: \(appProfileSummary)",
        ]
        if let plan = harnessContext.plan, !plan.isEmpty {
            lines.append("PLAN: \(plan)")
        }
        if let memory = harnessContext.memory, !memory.isEmpty {
            lines.append("MEMORY: \(memory)")
        }
        if !harnessContext.compactedMilestones.isEmpty {
            lines.append("EARLIER_MILESTONES: " + harnessContext.compactedMilestones.joined(separator: " -> "))
        }
        if !recentTurns.isEmpty && harnessContext.recentSteps.isEmpty {
            lines.append("RECENT_CMDS: " + recentTurns.suffix(2).map { "\"\($0.command)\"->\($0.outcome)" }.joined(separator: " | "))
        } else if !recentTurns.isEmpty && goal.lowercased().count <= 24 {
            lines.append("RECENT_CMDS: " + recentTurns.suffix(2).map { "\"\($0.command)\"->\($0.outcome)" }.joined(separator: " | "))
        }
        if !harnessContext.recentSteps.isEmpty {
            lines.append("DONE_SO_FAR: " + harnessContext.recentSteps.enumerated().map { "[\($0.offset + 1)] \($0.element)" }.joined(separator: " | "))
        }
        if let effect = harnessContext.lastActionEffect, !effect.isEmpty {
            lines.append("LAST_EFFECT: \(effect)")
        }
        if let regionNote = harnessContext.activeRegionNote {
            lines.append("REGION: \(regionNote)")
        }
        if let stuck = harnessContext.stuckRecoveryHint {
            lines.append("STUCK_RECOVERY: \(stuck)")
        }
        if !activeOverlays.isEmpty {
            let ov = activeOverlays.map { "\($0.tag):\"\($0.title.replacingOccurrences(of: "\"", with: "'"))\"" }.joined(separator: ", ")
            lines.append("OVERLAYS: [\(ov)]")
        }
        if let cd = clefHint, cd.route == "switch_app" {
            lines.append(String(format: "HINT: Target likely in a different app than %@ (%.0f%%); use focus_app.", axSnapshot.appName, cd.routeConfidence * 100))
        }
        lines.append("Output ONLY one valid JSON object (include action, done, speak; omit null fields).")
        let userTurn = lines.joined(separator: "\n")

        // Clean 2-message format: 100% KV-cached system prompt + ONE fresh live screenshot turn
        // (NEVER inject a fake "Live screen frame cached." + assistant "wait" turn, which misled Inkling into thinking screenshots were stale!)
        var messages: [[String: Any]] = [
            ["role": "system", "content": Self.systemPrompt],
        ]
        if includeImage, let frame {
            if harnessContext.stepNumber == 1 {
                cachedFrame = frame
            }
            messages.append([
                "role": "user",
                "content": [
                    ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,\(frame.jpegBase64)"]],
                    ["type": "text", "text": "FRESH LIVE SCREENSHOT (captured NOW after all steps in DONE_SO_FAR):\n\(userTurn)"],
                ],
            ])
        } else {
            messages.append(["role": "user", "content": userTurn])
        }

        // Keep reasoning_effort="minimal" unified across all calls so 100% of `systemPrompt` hits oMLX's paged KV cache!
        // Dynamically scale `thinking_budget` via AgentHarness (40 fast / 95 normal / 165-220 deep tactical or recovery).
        let isFastStep = (effort == "none")
        let budget = harnessContext.thinkingBudgetOverride ?? (isFastStep ? 40 : 95)
        let maxTokens = budget + 240
        var result: StreamResult
        do {
            result = try await streamChat(
                messages: messages,
                reasoningEffort: "minimal",
                thinkingBudget: budget,
                maxTokens: maxTokens,
                formatJSON: true,
                maxThinkingChars: 0,
                onThinkingUpdate: onThinkingUpdate
            )
            if result.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw ThinkingSpiralError.emptyContent
            }
        } catch is ThinkingSpiralError {
            DiagnosticsLog.log("STEP[\(harnessContext.stepNumber)/\(harnessContext.stepBudget)] empty content -> instant budget=16 recovery!")
            onThinkingUpdate?("Finalizing decision…")
            result = try await streamChat(
                messages: messages,
                reasoningEffort: "minimal",
                thinkingBudget: 16,
                maxTokens: 280,
                formatJSON: true,
                maxThinkingChars: 0,
                onThinkingUpdate: nil
            )
        }
        result.metrics.usedVisionCache = usedCache || result.cachedTokens > 400

        // If oMLX's LRU cache evicted our system-prefix seed during a long session, mark it for automatic re-seed on next turn!
        if hasSeededSystemPrefix && result.cachedTokens == 0 && result.metrics.promptTokens > 900 {
            hasSeededSystemPrefix = false
            DiagnosticsLog.log("oMLX prefix cache evicted (cached=0) -> will auto-reseed system prefix on next turn")
        }

        let cleanThink = result.thinking
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "  ", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanRaw = result.content.replacingOccurrences(of: "\n", with: " ")
        DiagnosticsLog.log(String(
            format: "STEP[%d/%d] budget=%d img=%@ frame=#%llu (%dx%d) prompt=%d cached=%d ttft=%.0fms total=%.0fms tok/s=%.1f rc=%d raw=%@",
            harnessContext.stepNumber, harnessContext.stepBudget, budget, includeImage ? "true" : "false", frame?.id ?? 0,
            frame?.width ?? 0, frame?.height ?? 0,
            result.metrics.promptTokens, result.cachedTokens, result.metrics.ttftMs, result.metrics.totalMs,
            result.metrics.decodeTokPerSec, result.metrics.thinkingChars, cleanRaw
        ))
        if !cleanThink.isEmpty {
            DiagnosticsLog.log("THINK[\(harnessContext.stepNumber)/\(harnessContext.stepBudget)] \(cleanThink.prefix(320))")
        }

        do {
            let decision = try parseJSON(AgentDecision.self, from: result.content)
            return (decision, result.metrics, display, result.thinking, cleanRaw)
        } catch {
            DiagnosticsLog.log("STEP[\(harnessContext.stepNumber)/\(harnessContext.stepBudget)] JSON parse fallback -> retrying once with budget=12")
            var retry = try await streamChat(
                messages: messages,
                reasoningEffort: "minimal",
                thinkingBudget: 12,
                maxTokens: 260,
                formatJSON: true,
                maxThinkingChars: 0,
                onThinkingUpdate: nil
            )
            retry.metrics.usedVisionCache = usedCache || retry.cachedTokens > 400
            let retryRaw = retry.content.replacingOccurrences(of: "\n", with: " ")
            DiagnosticsLog.log("STEP[\(harnessContext.stepNumber)/\(harnessContext.stepBudget)] RETRY raw=\(retryRaw)")
            let decision = try parseJSON(AgentDecision.self, from: retry.content)
            return (decision, retry.metrics, display, retry.thinking, retryRaw)
        }
    }

    /// 1:1 Foveated Zoom Refinement: locates pinpoint coordinates inside a magnified 480x480 native pixel crop!
    public func refinePointInCrop(
        targetDescription: String,
        cropBase64: String,
        cropQuartzBounds: CGRect,
        cropPixelSize: Int = 480
    ) async -> CGPoint? {
        isBusyWithCommand = true
        defer { isBusyWithCommand = false }

        let sz = Double(cropPixelSize)
        let messages: [[String: Any]] = [
            ["role": "system", "content": "Output ONLY valid JSON: {\"x\":240,\"y\":240} (exact pixel integer coords x in 0..\(cropPixelSize), y in 0..\(cropPixelSize) inside this \(cropPixelSize)x\(cropPixelSize) zoomed crop)."],
            [
                "role": "user",
                "content": [
                    ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,\(cropBase64)"]],
                    ["type": "text", "text": "IMAGE_SIZE: \(cropPixelSize)x\(cropPixelSize) px. Return exact pixel center x,y of: \(targetDescription)"],
                ],
            ],
        ]

        struct PointJSON: Decodable { let x: Double; let y: Double }
        do {
            let result = try await streamChat(messages: messages, reasoningEffort: "minimal", thinkingBudget: 12, maxTokens: 120, formatJSON: true)
            let pt = try parseJSON(PointJSON.self, from: result.content)
            var px = pt.x, py = pt.y
            if px <= 1.0 && py <= 1.0 && (px > 0 || py > 0) { px *= sz; py *= sz }
            let qx = cropQuartzBounds.origin.x + CGFloat(min(max(px / sz, 0), 1.0)) * cropQuartzBounds.width
            let qy = cropQuartzBounds.origin.y + CGFloat(min(max(py / sz, 0), 1.0)) * cropQuartzBounds.height
            DiagnosticsLog.log(String(format: "FOVEATED_REFINE %.0fms cropPx=(%.0f,%.0f)/%d -> quartz=(%.0f,%.0f)", result.metrics.totalMs, px, py, cropPixelSize, qx, qy))
            return CGPoint(x: qx, y: qy)
        } catch {
            return nil
        }
    }

    /// Tier 2 visual explainer (`reasoning_effort="minimal"`) creating 1-3 non-occluding tethered callout cards.
    public func planOverlayDeep(
        prompt: String,
        axSnapshot: AXSnapshot,
        visionAnalysis: VisionAnalysis?,
        fallbackFrame: ScreenFrameSnapshot?
    ) async throws -> (items: [OverlayPlanItem], metrics: LatencyMetrics, usedDisplay: DisplayGeometry) {
        isBusyWithCommand = true
        defer { isBusyWithCommand = false }
        let frame = cachedFrame ?? fallbackFrame
        let display = frame?.display ?? DisplayGeometry(
            displayID: CGMainDisplayID(),
            quartzBounds: CGDisplayBounds(CGMainDisplayID()),
            scaleFactor: 2.0
        )

        var messages: [[String: Any]]
        if let frame {
            messages = buildCachedPrefixMessages(for: frame)
        } else {
            messages = [["role": "system", "content": Self.systemPrompt]]
        }

        let axText = axSnapshot.compactPromptJSON(display: display, command: prompt, maxElements: 20)
        let ocrText = VisionAnalyzer.compactOCRPromptJSON(analysis: visionAnalysis, command: prompt, maxItems: 22)
        messages.append([
            "role": "user",
            "content": "\(Self.deepOverlayPrompt)\nOCR: \(ocrText)\nAX: \(axText)\nTASK: \(prompt)",
        ])

        let result = try await streamChat(messages: messages, reasoningEffort: "minimal", thinkingBudget: 180, maxTokens: 900, formatJSON: true)
        DiagnosticsLog.log("EXPLAIN prompt=\(prompt) total=\(Int(result.metrics.totalMs))ms raw=\(result.content.replacingOccurrences(of: "\n", with: " "))")
        struct CardsWrapper: Decodable { let cards: [OverlayPlanItem] }
        let items: [OverlayPlanItem]
        if let wrapped = try? parseJSON(CardsWrapper.self, from: result.content) {
            items = wrapped.cards
        } else {
            items = try parseJSON([OverlayPlanItem].self, from: result.content)
        }
        return (items, result.metrics, display)
    }

    // MARK: - OpenAI-Compatible oMLX Prefix & SSE Streaming

    private static func mapReasoningEffort(_ level: String) -> String {
        switch level.lowercased() {
        case "off", "none", "false": return "none"
        case "minimal", "low": return "minimal"
        case "medium": return "low"
        case "high": return "medium"
        default: return "minimal"
        }
    }

    private func buildCachedPrefixMessages(for snapshot: ScreenFrameSnapshot) -> [[String: Any]] {
        [
            ["role": "system", "content": Self.systemPrompt],
            [
                "role": "user",
                "content": [
                    ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,\(snapshot.jpegBase64)"]],
                    ["type": "text", "text": "Live screen frame cached."],
                ],
            ],
            ["role": "assistant", "content": "{\"action\":\"wait\",\"done\":true}"],
        ]
    }

    private enum ThinkingSpiralError: Error {
        case exceededThinkingBudget
        case emptyContent
    }

    private struct StreamResult {
        var content: String
        var thinking: String
        var cachedTokens: Int
        var metrics: LatencyMetrics
    }

    private func streamChat(
        messages: [[String: Any]],
        reasoningEffort: String,
        thinkingBudget: Int? = nil,
        maxTokens: Int,
        formatJSON: Bool = true,
        maxThinkingChars: Int = 0,
        onThinkingUpdate: (@Sendable (String) -> Void)? = nil
    ) async throws -> StreamResult {
        let url = baseURL.appendingPathComponent("v1/chat/completions")
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")

        var payload: [String: Any] = [
            "model": model,
            "messages": messages,
            "stream": true,
            "stream_options": ["include_usage": true],
            "temperature": 0.05,
            "max_tokens": maxTokens,
            "reasoning_effort": reasoningEffort,
        ]
        if let budget = thinkingBudget {
            payload["thinking_budget"] = budget
        }
        // Note: Omit `response_format` because oMLX's VLM lane has no grammar compiler and falls back to
        // injecting extra prompt tokens + logging warnings on every request; our system prompt already enforces JSON.
        _ = formatJSON
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let t0 = CFAbsoluteTimeGetCurrent()
        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await session.bytes(for: req)
        } catch let err as URLError where err.code == .cancelled {
            throw CancellationError()
        }

        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw NSError(
                domain: "Helldive.oMLX",
                code: http.statusCode,
                userInfo: [NSLocalizedDescriptionKey: "oMLX returned HTTP \(http.statusCode)"]
            )
        }

        var ttftMs: Double?
        var content = ""
        var thinking = ""
        var lastSnippetEmit = 0.0
        var promptTokens = 0
        var cachedTokens = 0
        var completionTokens = 0

        do {
            for try await rawLine in bytes.lines {
                try Task.checkCancellation()
                let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                guard trimmed.hasPrefix("data:") else { continue }
                let jsonStr = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                if jsonStr == "[DONE]" { break }
                guard let data = jsonStr.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    continue
                }

                if let usage = obj["usage"] as? [String: Any] {
                    promptTokens = (usage["prompt_tokens"] as? Int) ?? promptTokens
                    completionTokens = (usage["completion_tokens"] as? Int) ?? completionTokens
                    if let details = usage["prompt_tokens_details"] as? [String: Any],
                       let cached = details["cached_tokens"] as? Int {
                        cachedTokens = cached
                    }
                }

                if let choices = obj["choices"] as? [[String: Any]],
                   let first = choices.first,
                   let delta = first["delta"] as? [String: Any] {
                    let th = (delta["reasoning_content"] as? String)
                        ?? (delta["reasoning"] as? String)
                        ?? ""
                    let ct = (delta["content"] as? String) ?? ""
                    if ttftMs == nil, (!th.isEmpty || !ct.isEmpty) {
                        ttftMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
                    }
                    if !th.isEmpty {
                        thinking.append(th)
                        if maxThinkingChars > 0 && content.isEmpty && thinking.count > maxThinkingChars {
                            throw ThinkingSpiralError.exceededThinkingBudget
                        }
                        let now = CFAbsoluteTimeGetCurrent()
                        if let cb = onThinkingUpdate, now - lastSnippetEmit >= 0.45 {
                            lastSnippetEmit = now
                            let snippet = Self.extractLiveThinkingSnippet(from: thinking)
                            if !snippet.isEmpty {
                                cb(snippet)
                            }
                        }
                    }
                    if !ct.isEmpty {
                        content.append(ct)
                    }
                }
            }
        } catch let err as URLError where err.code == .cancelled {
            throw CancellationError()
        }
        try Task.checkCancellation()

        let totalMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
        let firstMs = ttftMs ?? totalMs
        let genSec = max((totalMs - firstMs) / 1000.0, 0.001)
        let metrics = LatencyMetrics(
            ttftMs: firstMs,
            totalMs: totalMs,
            promptEvalMs: firstMs,
            promptTokens: promptTokens,
            decodeTokens: completionTokens,
            decodeTokPerSec: completionTokens > 0 ? Double(completionTokens) / genSec : 0,
            thinkingChars: thinking.count,
            usedVisionCache: cachedTokens > 400
        )
        return StreamResult(content: content, thinking: thinking, cachedTokens: cachedTokens, metrics: metrics)
    }

    /// Extracts a clean, human-readable 1-line phrase from streaming `reasoning_content` for the live top pill.
    private static func extractLiveThinkingSnippet(from thinking: String) -> String {
        let trimmed = thinking.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let parts = trimmed.components(separatedBy: CharacterSet(charactersIn: "\n.!?"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 6 }
        guard var latest = parts.last else { return "" }
        latest = latest.replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "`", with: "")
            .replacingOccurrences(of: "  ", with: " ")
        if latest.count > 68 {
            latest = String(latest.prefix(67)) + "…"
        }
        return latest
    }

    private func parseJSON<T: Decodable>(_ type: T.Type, from raw: String) throws -> T {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("```") {
            let lines = cleaned.components(separatedBy: .newlines)
            cleaned = lines.dropFirst().dropLast(lines.last?.hasPrefix("```") == true ? 1 : 0).joined(separator: "\n")
        }

        if let startObj = cleaned.firstIndex(of: "{"), let endObj = cleaned.lastIndex(of: "}"), T.self != [OverlayPlanItem].self {
            cleaned = String(cleaned[startObj...endObj])
        } else if let startArr = cleaned.firstIndex(of: "["), let endArr = cleaned.lastIndex(of: "]") {
            cleaned = String(cleaned[startArr...endArr])
        }

        guard let data = cleaned.data(using: .utf8) else {
            throw NSError(domain: "Helldive.Parse", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid UTF-8 JSON"])
        }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw NSError(
                domain: "Helldive.Parse",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "JSON parse failed: \(error.localizedDescription) | raw: \(cleaned.prefix(160))"]
            )
        }
    }
}
