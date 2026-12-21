import CoreGraphics
import Foundation

/// Local-only JSON config loaded from `~/Library/Application Support/Helldive/brain-config.json` (never committed to Git).
/// Supports seamless switching between:
/// - `"cloud"`: Frontier cloud OpenAI-compatible VLM (e.g. Ollama Cloud `deepseek-v4.1-flash:1214`)
/// - `"ollama"`: Local Ollama daemon (`http://127.0.0.1:11434`) via native `/api/chat` (e.g. `muse-glimmer-1.5:30b-nvfp4`)
/// - `"local"`: Embedded zero-Ollama `oMLX` (`Inkling-2-Mini-oQ4e-mtp`)
public struct BrainBackendConfig: Codable, Sendable {
    public enum BackendKind: String, Sendable, Equatable {
        case cloud
        case ollama
        case local
    }

    public static let defaultOllamaBaseURL = "http://127.0.0.1:11434"
    public static let defaultOllamaModel = "muse-glimmer-1.5:30b-nvfp4"
    public static let defaultOllamaContextWindowTokens = 20_480
    public static let defaultOllamaMaxImageWidth = 1024

    public var backend: String // "cloud" | "ollama" | "local"
    public var baseURL: String?
    public var apiKey: String?
    public var model: String?
    public var defaultReasoningEffort: String?
    public var localReasoningEffort: String?
    public var contextWindowTokens: Int?
    public var ollamaBaseURL: String?
    public var ollamaModel: String?
    public var ollamaReasoningEffort: String?
    public var ollamaContextWindowTokens: Int?
    public var ollamaMaxImageWidth: Int?

    public init(
        backend: String = "local",
        baseURL: String? = nil,
        apiKey: String? = nil,
        model: String? = nil,
        defaultReasoningEffort: String? = nil,
        localReasoningEffort: String? = nil,
        contextWindowTokens: Int? = nil,
        ollamaBaseURL: String? = nil,
        ollamaModel: String? = nil,
        ollamaReasoningEffort: String? = nil,
        ollamaContextWindowTokens: Int? = nil,
        ollamaMaxImageWidth: Int? = nil
    ) {
        self.backend = backend
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.model = model
        self.defaultReasoningEffort = defaultReasoningEffort
        self.localReasoningEffort = localReasoningEffort
        self.contextWindowTokens = contextWindowTokens
        self.ollamaBaseURL = ollamaBaseURL
        self.ollamaModel = ollamaModel
        self.ollamaReasoningEffort = ollamaReasoningEffort
        self.ollamaContextWindowTokens = ollamaContextWindowTokens
        self.ollamaMaxImageWidth = ollamaMaxImageWidth
    }

    public var isCloud: Bool {
        backend.lowercased() == "cloud"
            && (baseURL?.isEmpty == false)
            && (apiKey?.isEmpty == false)
            && (model?.isEmpty == false)
    }

    public var isOllama: Bool {
        backend.lowercased() == "ollama"
            && !effectiveOllamaModel.isEmpty
            && URL(string: effectiveOllamaBaseURLString) != nil
    }

    public var backendKind: BackendKind {
        if isCloud { return .cloud }
        if isOllama { return .ollama }
        return .local
    }

    public var effectiveOllamaBaseURLString: String {
        let raw = ollamaBaseURL?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !raw.isEmpty else { return Self.defaultOllamaBaseURL }
        return Self.normalizedBaseURLString(raw)
    }

    public var effectiveOllamaModel: String {
        let raw = ollamaModel?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return raw.isEmpty ? Self.defaultOllamaModel : raw
    }

    public var effectiveOllamaReasoningEffort: String {
        let raw = ollamaReasoningEffort?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        return raw.isEmpty ? "low" : raw
    }

    public var effectiveOllamaMaxImageWidth: CGFloat {
        let raw = ollamaMaxImageWidth ?? Self.defaultOllamaMaxImageWidth
        return CGFloat(min(max(raw, 640), 1920))
    }

    public var effectiveOllamaMaxImageHeight: CGFloat {
        let scaled = (effectiveOllamaMaxImageWidth * 0.625).rounded()
        return min(max(scaled, 512), 1000)
    }

    public var isGeminiModel: Bool {
        let activeModel = isOllama ? effectiveOllamaModel : (model ?? "")
        return activeModel.lowercased().contains("gemini")
    }

    /// Normalizes a user-supplied API base URL (trims whitespace, trailing slashes,
    /// and any accidental trailing `/chat/completions`, `/api/chat`, or `/api/tags` suffix)
    /// while preserving versioned paths like `/api/v1`.
    public static func normalizedBaseURLString(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") {
            s.removeLast()
        }
        let suffixes = ["/chat/completions", "/api/chat", "/api/tags"]
        let lower = s.lowercased()
        for suffix in suffixes {
            if lower.hasSuffix(suffix) {
                s = String(s.dropLast(suffix.count))
                while s.hasSuffix("/") { s.removeLast() }
                break
            }
        }
        return s
    }

    /// Builds the exact OpenAI-compatible `/chat/completions` endpoint from any base URL format:
    /// - `https://ollama.com` -> `https://ollama.com/v1/chat/completions`
    /// - `https://api.openai.com/v1` -> `https://api.openai.com/v1/chat/completions`
    /// - `https://openrouter.ai/api/v1` -> `https://openrouter.ai/api/v1/chat/completions`
    /// - `https://example.com/v1/chat/completions` -> `https://example.com/v1/chat/completions`
    public static func chatCompletionsURL(from baseURL: URL) -> URL {
        var path = baseURL.path
        while path.hasSuffix("/") { path.removeLast() }
        let lower = path.lowercased()
        if lower.hasSuffix("/chat/completions") {
            return baseURL
        }
        if lower.hasSuffix("/v1") || lower.hasSuffix("/v1beta/openai") {
            return baseURL.appendingPathComponent("chat/completions")
        }
        return baseURL.appendingPathComponent("v1/chat/completions")
    }

    /// Builds Ollama's native `/api/chat` endpoint from any host/base URL format:
    /// - `http://127.0.0.1:11434` -> `http://127.0.0.1:11434/api/chat`
    /// - `http://127.0.0.1:11434/v1` -> `http://127.0.0.1:11434/api/chat`
    /// - `http://127.0.0.1:11434/api/chat` -> `http://127.0.0.1:11434/api/chat`
    public static func ollamaChatURL(from baseURL: URL) -> URL {
        var s = baseURL.absoluteString
        while s.hasSuffix("/") { s.removeLast() }
        let lower = s.lowercased()
        if lower.hasSuffix("/api/chat") {
            return URL(string: s) ?? baseURL
        }
        if lower.hasSuffix("/v1/chat/completions") {
            s = String(s.dropLast("/v1/chat/completions".count))
        } else if lower.hasSuffix("/v1") {
            s = String(s.dropLast("/v1".count))
        } else if lower.hasSuffix("/api") {
            s = String(s.dropLast("/api".count))
        }
        while s.hasSuffix("/") { s.removeLast() }
        return URL(string: s + "/api/chat") ?? baseURL.appendingPathComponent("api/chat")
    }

    /// Builds Ollama's native `/api/tags` endpoint to list locally pulled models.
    public static func ollamaTagsURL(from baseURL: URL) -> URL {
        let chatURL = ollamaChatURL(from: baseURL)
        return chatURL.deletingLastPathComponent().appendingPathComponent("tags")
    }

    /// Returns `true` when `url` targets OpenCode (`opencode.ai` or a subdomain),
    /// which requires a stable per-conversation `x-opencode-session` header for OpenCode Go routing & prompt caching.
    public static func isOpenCodeHost(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return host == "opencode.ai" || host.hasSuffix(".opencode.ai")
    }

    /// Returns `true` when `url` targets Ollama Cloud (`ollama.com`) or a local Ollama host.
    public static func isOllamaHost(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return host == "ollama.com" || host.hasSuffix(".ollama.com")
            || host == "127.0.0.1" || host == "localhost" || host == "::1"
    }

    /// Returns `true` when the backend/host accepts multimodal images inside `role: "tool"` responses,
    /// enabling a pure single-turn DeepSeek interleaved-thinking tool loop with zero intermediate `role: "user"` resets.
    public static func supportsMultimodalToolMessages(baseURL: URL, backendKind: BackendKind) -> Bool {
        switch backendKind {
        case .ollama:
            return true
        case .cloud:
            return isOllamaHost(baseURL)
        case .local:
            return false
        }
    }

    /// High-context Cloud backends (`>= 100k` tokens) retain historical screenshots verbatim in the immutable
    /// prefix cache up until compaction, maximizing KV cache hit rates and visual continuity.
    public static func shouldRetainHistoricalFrames(backendKind: BackendKind, contextWindowTokens: Int) -> Bool {
        backendKind == .cloud && contextWindowTokens >= 100_000
    }

    /// Formats a stable, clean `x-opencode-session` header identifier for OpenCode Go requests.
    public static func openCodeSessionHeaderValue(sessionID: String?) -> String {
        let cleaned = (sessionID ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "-")
        if cleaned.isEmpty {
            return "helldive-default"
        }
        return cleaned.hasPrefix("helldive-") ? cleaned : "helldive-\(cleaned)"
    }

    /// Effective context window / compaction threshold in tokens.
    /// Defaults to at least 400,000 tokens for Cloud and Gemini models, 65,536 for Local Ollama, and 8,000 for local oMLX.
    public var effectiveContextWindowTokens: Int {
        switch backendKind {
        case .cloud:
            if let explicit = contextWindowTokens, explicit > 0 {
                return max(explicit, 400_000)
            }
            return 400_000
        case .ollama:
            if let explicit = ollamaContextWindowTokens, explicit > 0 {
                return explicit
            }
            return Self.defaultOllamaContextWindowTokens
        case .local:
            if let explicit = contextWindowTokens, explicit > 0 {
                return isGeminiModel ? max(explicit, 400_000) : explicit
            }
            return isGeminiModel ? 400_000 : 8_000
        }
    }

    public static var configURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Helldive/brain-config.json")
    }

    public static func load() -> BrainBackendConfig {
        guard let data = try? Data(contentsOf: configURL),
              let cfg = try? JSONDecoder().decode(BrainBackendConfig.self, from: data) else {
            return BrainBackendConfig(backend: "local")
        }
        return cfg
    }

    public func save() {
        let dir = Self.configURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(self) {
            try? data.write(to: Self.configURL, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: Self.configURL.path)
        }
    }
}

/// Unified VLM Brain client supporting:
/// - Cloud OpenAI-compatible APIs (e.g. Ollama Cloud `deepseek-v4.1-flash:1214`)
/// - Local Ollama daemon (`http://127.0.0.1:11434`) via native `/api/chat` (e.g. `muse-glimmer-1.5:30b-nvfp4`)
/// - Embedded local `oMLX` (`mlx-community/Inkling-2-Mini-oQ4e-mtp`)
public actor QwenOllamaClient {
    public private(set) var baseURL: URL
    public private(set) var apiKey: String
    public private(set) var model: String
    public private(set) var backendKind: BrainBackendConfig.BackendKind
    public var isCloudBackend: Bool { backendKind == .cloud }
    public var isOllamaBackend: Bool { backendKind == .ollama }
    public private(set) var numCtx: Int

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
    private var activeSessionID: String = UUID().uuidString
    /// Automatically degrades from multimodal `role: "tool"` to split `role: "tool"` + `role: "user"`
    /// if a custom OpenAI-compatible proxy rejects image parts inside tool responses with HTTP 400.
    private var multimodalToolImageFallback: Bool = false

    public static let helldiveActionToolName = "helldive_action"

    /// Static, deterministic OpenAI/DeepSeek function-calling schema for Cloud interleaved-thinking mode.
    /// Keeping this definition 100% static (and serialized with `.sortedKeys`) ensures the entire
    /// system + tools prefix hits KV cache from token 0 on every turn while enabling DeepSeek's official
    /// `reasoning_content` + `tool_calls` -> `role: "tool"` reasoning preservation across turns.
    public static var helldiveActionTools: [[String: Any]] {
        [[
            "type": "function",
            "function": [
                "name": helldiveActionToolName,
                "description": "Execute one macOS GUI, viewport, annotation, drawing, wait, notes, or completion action.",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "action": [
                            "type": "string",
                            "enum": [
                                "click", "double_click", "right_click", "middle_click", "drag", "hover", "point",
                                "type", "key", "scroll", "window_action", "focus_app", "quit_app",
                                "inspect_region", "clear_region", "full_screen", "write_notes",
                                "wait", "wait_for_change", "draw", "clear_drawings",
                                "explain", "annotate", "dismiss_overlays", "done",
                            ],
                        ],
                        "done": ["type": "boolean", "description": "True when the user's current request is finished."],
                        "speak": ["type": "string", "description": "Short visual status or reply (no em dashes)."],
                        "x": ["type": "number", "description": "Exact image pixel X in 0..W."],
                        "y": ["type": "number", "description": "Exact image pixel Y in 0..H."],
                        "end_x": ["type": "number"],
                        "end_y": ["type": "number"],
                        "box": ["type": "array", "items": ["type": "number"], "description": "Tight [x1,y1,x2,y2] in image pixels."],
                        "target": ["type": "string", "description": "Concise visible text label for fast 10ms OCR lock-on."],
                        "refine": ["type": "boolean", "description": "Set true for icon-only crop zoom lock-on."],
                        "button": ["type": "string", "enum": ["left", "right", "middle"]],
                        "modifiers": ["type": "array", "items": ["type": "string"]],
                        "text": ["type": "string"],
                        "key": ["type": "string"],
                        "keys": ["type": "array", "items": ["type": "string"]],
                        "then_keys": ["type": "array", "items": ["type": "string"]],
                        "scroll_dir": ["type": "string", "enum": ["down", "up", "left", "right", "page_down", "page_up", "top", "bottom"]],
                        "scroll_dy": ["type": "number"],
                        "scroll_dx": ["type": "number"],
                        "window_preset": ["type": "string", "enum": ["maximize", "left_half", "right_half", "top_half", "bottom_half", "center", "wider", "narrower", "taller", "shorter"]],
                        "app": ["type": "string"],
                        "apps": ["type": "array", "items": ["type": "string"]],
                        "sticky": ["type": "boolean"],
                        "clear_region": ["type": "boolean"],
                        "append": ["type": "boolean"],
                        "seconds": ["type": "number"],
                        "timeout_s": ["type": "number"],
                        "wake_on_change": ["type": "boolean"],
                        "duration_s": ["type": "number"],
                        "shape": ["type": "string", "enum": ["circle", "ellipse", "rect", "highlight", "arrow", "line", "path"]],
                        "shapes": ["type": "array", "items": ["type": "object"]],
                        "radius": ["type": "number"],
                        "rx": ["type": "number"],
                        "ry": ["type": "number"],
                        "width": ["type": "number"],
                        "height": ["type": "number"],
                        "points": ["type": "array", "items": ["type": "array", "items": ["type": "number"]]],
                        "color": ["type": "string"],
                        "stroke_width": ["type": "number"],
                        "corner_radius": ["type": "number"],
                        "filled": ["type": "boolean"],
                        "dashed": ["type": "boolean"],
                        "closed": ["type": "boolean"],
                        "brackets": ["type": "boolean"],
                        "label": ["type": "string"],
                        "tag": ["type": "string"],
                        "clear_existing": ["type": "boolean"],
                        "dismiss_overlays": ["type": "array", "items": ["type": "string"]],
                        "explain_prompt": ["type": "string"],
                        "plan": ["type": "string"],
                        "memory": ["type": "string"],
                        "think": ["type": "string", "enum": ["none", "minimal", "low", "medium", "high", "max"]],
                    ],
                    "required": ["action", "done", "speak"],
                ],
            ],
        ]]
    }

    /// Minimal, general-purpose Cloud tool-calling system prompt (100% static & KV-cached at token 0).
    /// Uses native `helldive_action` tool calls so DeepSeek preserves full `reasoning_content` across turns.
    private static let cloudToolSystemPrompt = """
    You are Helldive, a silent macOS computer-use agent. You have no voice output; communicate with the user visually via on-screen annotation cards (`annotate` / `explain`), screen drawings (`draw`), or your brief `speak` status text.
    Style rule: You are strictly forbidden from using em dashes (U+2014) anywhere in any text you write, type, or display (including `text`, `speak`, `label`, and annotation cards). Use commas, periods, colons, or regular hyphens instead.
    Each turn provides live visual screenshots and objective system context.
    Coordinates are exact image pixel integers (x in 0..W, y in 0..H) with (0,0) at top-left. Boxes are [x1,y1,x2,y2].
    Always invoke the `helldive_action` tool with ONE action per turn (including `done` when finished). Always include `action`, `done`, and `speak`.

    Key action notes:
    - click | double_click | right_click | middle_click: set concise `target` (e.g. "Confirm squash and merge") for fast 10ms visual text lock-on, or `refine: true` for icon-only crop zoom.
    - type: if x,y provided, clicks to focus before typing; optional `then_keys`.
    - key: single `key` or chained `keys` like ["cmd+t","type:example.com","return"].
    - focus_app / quit_app: launch, focus, or gracefully quit macOS apps by name.
    - inspect_region / clear_region / full_screen: zoom into a sub-region box, zoom back out to the active window, or capture the full desktop.
    - write_notes: persist structured notes to the external session scratchpad.
    - wait / wait_for_change: passive wake-up timer up to 600s (`wake_on_change: true` wakes early on screen/box pixel change).
    - draw / clear_drawings / annotate / explain / dismiss_overlays: visual callouts and drawings on screen.
    """

    /// Minimal, general-purpose system prompt (~330 tokens, 100% KV-cached via `seedSystemPrefix()`).
    /// Defines ONLY the coordinate space and available actions (zero scenario-specific prescriptions).
    private static let systemPrompt = """
    You are Helldive, a silent macOS computer-use agent. You have no voice output; communicate with the user visually via on-screen annotation cards (`annotate` / `explain`), screen drawings (`draw`), or your brief `speak` status text.
    Style rule: You are strictly forbidden from using em dashes (U+2014) anywhere in any text you write, type, or display (including `text`, `speak`, `label`, and annotation cards). Use commas, periods, colons, or regular hyphens instead.
    Each turn provides live visual screenshots and objective system context.
    Coordinates are exact image pixel integers (x in 0..W, y in 0..H) with (0,0) at top-left. Boxes are [x1,y1,x2,y2].
    Respond with ONE valid JSON object ONLY (no markdown fences). Omit unused fields. Always include "action", "done" (bool), and "speak" (short visual status/reply).

    Actions:
    - click | double_click | right_click | middle_click: {x, y, target?, refine?, modifiers?, then_keys?} (set concise "target" e.g. "Confirm squash and merge" for fast 10ms visual text lock-on; set refine:true for icon-only crop zoom)
    - drag: {x, y, end_x, end_y, button?, modifiers?}
    - hover | point: {x, y}
    - type: {text, x?, y?, target?, then_keys?} (if x,y provided, clicks to focus before typing)
    - key: {key? | keys: ["cmd+t","type:example.com","return"]}
    - scroll: {scroll_dir: "down|up|left|right|page_down|page_up|top|bottom", x?, y?}
    - window_action: {window_preset: "maximize|left_half|right_half|top_half|bottom_half|center|wider|narrower|taller|shorter"}
    - focus_app: {app, then_keys?} (launches or focuses any macOS app by name)
    - quit_app: {app? | apps?: ["App1","App2"]} (gracefully quits one or more running macOS apps)
    - inspect_region: {box: [x1,y1,x2,y2], sticky?} (zoom into a sub-region)
    - clear_region (no extra fields; zoom back out to active window)
    - full_screen (no extra fields; capture the full desktop on the next turn)
    - write_notes: {text, append?} (persist structured notes to external session scratchpad)
    - wait: {seconds (or timeout_s), wake_on_change?, box?} (passive wake-up timer up to 600s; sleep until the timer expires and then get a fresh screen observation; ideal for long-running commands like apt update/upgrade, builds, downloads, or installs; set wake_on_change:true to wake sooner if screen/box pixels change)
    - wait_for_change: {timeout_s?, box?} (wait passively up to 600s and wake early as soon as visual pixels change and settle)
    - draw: {shape?: "circle|ellipse|rect|highlight|arrow|line|path", x?, y?, radius?, rx?, ry?, box?, end_x?, end_y?, points?: [[x,y],...], color?: "violet|gold|orange|teal|red|green|ink|white|#RRGGBB", stroke_width?, filled?, dashed?, closed?, brackets?, label?, target?, duration_s?, tag?, clear_existing?, shapes?: [{...}]} (draw visual callouts on screen; duration_s defaults to 12s with fade-out, 0 keeps until cleared)
    - clear_drawings: {dismiss_overlays?: ["all" | tag]} (clear drawn shapes)
    - explain: {explain_prompt?} | annotate: {x, y, text, duration_s?} | dismiss_overlays: {dismiss_overlays?}
    - done (no extra fields)

    Optional persistent state fields: plan (string), memory (string), think ("none"|"minimal"|"low"|"medium"|"high"|"max").
    """

    private static let deepOverlayPrompt = """
    You are Helldive's visual explainer. Using the screenshot, OCR items, and AX tree, create 1 to 3 concise, non-overlapping on-screen callout cards anchored directly to UI elements.
    Style rule: Never use em dashes (U+2014) anywhere in card titles or bodies.
    CRITICAL: `box` MUST be tight corner format `[x1, y1, x2, y2]` in 0..1000 (x2 > x1, y2 > y1).
    Respond with ONLY a valid JSON object (no markdown):
    {"cards":[{"target_id":null,"x":500,"y":300,"box":[480,290,520,310],"title":"Short Title","body":"1-2 crisp sentences."}]}
    """

    public init(
        baseURL: URL = URL(string: "http://127.0.0.1:11436")!,
        apiKey: String = "helldive-local",
        model: String = "Inkling-2-Mini-oQ4e-mtp",
        backendKind: BrainBackendConfig.BackendKind = .local,
        numCtx: Int = 8192
    ) {
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.model = model
        self.backendKind = backendKind
        self.numCtx = numCtx
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 180
        cfg.timeoutIntervalForResource = 300
        self.session = URLSession(configuration: cfg)
    }

    public func configure(
        baseURL: URL,
        apiKey: String,
        model: String,
        backendKind: BrainBackendConfig.BackendKind,
        contextWindowTokens: Int? = nil
    ) {
        cancelActiveRequests()
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.model = model
        self.backendKind = backendKind
        let isGemini = model.lowercased().contains("gemini")
        switch backendKind {
        case .cloud:
            if let ctx = contextWindowTokens, ctx > 0 {
                self.numCtx = max(ctx, 400_000)
            } else {
                self.numCtx = 400_000
            }
        case .ollama:
            if let ctx = contextWindowTokens, ctx > 0 {
                self.numCtx = ctx
            } else {
                self.numCtx = BrainBackendConfig.defaultOllamaContextWindowTokens
            }
        case .local:
            if let ctx = contextWindowTokens, ctx > 0 {
                self.numCtx = isGemini ? max(ctx, 400_000) : ctx
            } else {
                self.numCtx = isGemini ? 400_000 : 8_192
            }
        }
        self.hasSeededSystemPrefix = false
        self.multimodalToolImageFallback = false
        DiagnosticsLog.log("BRAIN_CONFIG backend=\(backendKind.rawValue) model=\(model) ctx=\(self.numCtx) url=\(baseURL.absoluteString)")
    }

    /// Queries a local Ollama server's `/api/tags` endpoint to list installed models for Settings & diagnostics.
    public static func fetchLocalOllamaModels(baseURL: URL) async -> [String] {
        let tagsURL = BrainBackendConfig.ollamaTagsURL(from: baseURL)
        var req = URLRequest(url: tagsURL)
        req.timeoutInterval = 2.5
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse,
              http.statusCode == 200,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let models = obj["models"] as? [[String: Any]] else {
            return []
        }
        return models.compactMap { $0["name"] as? String }.filter { !$0.isEmpty }
    }

    public func backendDisplayLabel() -> String {
        switch backendKind {
        case .cloud: return "Cloud · \(model)"
        case .ollama: return "Ollama · \(model)"
        case .local: return "Local · \(model)"
        }
    }

    public func cachedSnapshot() -> ScreenFrameSnapshot? {
        cachedFrame
    }

    public func cacheStatusDescription() -> String {
        switch backendKind {
        case .cloud: return "CLOUD · \(model)"
        case .ollama: return "OLLAMA · \(model)"
        case .local:
            if isPrewarming { return "PRE-WARMING..." }
            guard let f = cachedFrame else { return "READY · \(model)" }
            let age = Date().timeIntervalSince(f.timestamp)
            return String(format: "WARM %dx%d · %.1fs ago", f.width, f.height, age)
        }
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
        if backendKind != .local || hasSeededSystemPrefix || isCommandSessionActive || isBusyWithCommand { return }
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
        if backendKind == .cloud || isCommandSessionActive || isBusyWithCommand || isPrewarming { return }
        if Date().timeIntervalSince(lastPrewarmFinishedAt) < minPrewarmCooldownSeconds { return }

        isPrewarming = true
        onStateChange?(true, nil)

        let messages = buildCachedPrefixMessages(for: snapshot)
        let prewarmMessages = Array(messages.prefix(2))

        activePrewarmTask = Task {
            do {
                if self.backendKind == .local && !self.hasSeededSystemPrefix {
                    await self.seedSystemPrefix()
                }
                let result = try await self.streamChat(
                    messages: prewarmMessages,
                    reasoningEffort: self.backendKind == .ollama ? "none" : "minimal",
                    thinkingBudget: self.backendKind == .local ? 1 : nil,
                    maxTokens: 2,
                    formatJSON: true
                )
                if !Task.isCancelled {
                    self.finishPrewarm(snapshot: snapshot, durationMs: result.metrics.totalMs)
                    DiagnosticsLog.log(String(format: "%@ prewarm frame=#%llu total=%.0fms load=%.0fms prompt=%d cached=%d", self.backendKind.rawValue, snapshot.id, result.metrics.totalMs, result.metrics.loadMs, result.metrics.promptTokens, result.cachedTokens))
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

    /// Builds the exact immutable append-only OpenAI/DeepSeek message array for Cloud native tool-calling mode.
    /// Guarantees:
    /// 1. Static `system` prompt at index 0 (100% KV-cached).
    /// 2. Every historical turn replays its exact `sentObservationText` + retained `frameBase64` +
    ///    untruncated `reasoning_content` + verbatim `tool_calls` without mutating any earlier byte.
    /// 3. On multimodal-tool hosts (Ollama Cloud), step results + screenshots + live user voice updates
    ///    are delivered inside `role: "tool"` so DeepSeek's interleaved-thinking loop never resets.
    /// 4. Post-compaction `idx == 0` always re-anchors cleanly as `role: "user"` (never an orphaned `role: "tool"`).
    public static func buildCloudToolMessages(
        harnessContext: HarnessTurnContext,
        observationHeader: String,
        desktopWinLine: String?,
        appProfileSummary: String,
        activeOverlays: [OverlayAnnotation],
        activeDrawings: [OverlayDrawing],
        recentCompletedCommands: [(command: String, outcome: String)],
        liveFrameBase64: String?,
        multimodalToolMessages: Bool
    ) -> (
        messages: [[String: Any]],
        sentObservationText: String,
        sentToolResultText: String?,
        reportedAppProfile: String?,
        reportedVisibleWindows: String?
    ) {
        func imageOrTextContent(text: String, frameBase64: String?) -> Any {
            if let b64 = frameBase64, !b64.isEmpty {
                return [
                    ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,\(b64)"]],
                    ["type": "text", "text": text],
                ] as [[String: Any]]
            }
            return text
        }

        func appendAssistantMessage(for turn: HarnessTurnRecord, to messages: inout [[String: Any]]) {
            var asstMsg: [String: Any] = ["role": "assistant", "content": turn.assistantContent]
            if !turn.assistantThinking.isEmpty {
                asstMsg["reasoning_content"] = turn.assistantThinking
            }
            let tcs = turn.resolvedToolCalls
            if !tcs.isEmpty {
                asstMsg["tool_calls"] = tcs.map { tc -> [String: Any] in
                    [
                        "id": tc.id,
                        "type": "function",
                        "function": [
                            "name": tc.name,
                            "arguments": tc.arguments,
                        ],
                    ]
                }
            }
            messages.append(asstMsg)
        }

        var messages: [[String: Any]] = [
            ["role": "system", "content": Self.cloudToolSystemPrompt],
        ]

        // 1. Replay immutable historical turns 0..<N byte-for-byte
        for (idx, turn) in harnessContext.recentTurns.enumerated() {
            let prevTurn: HarnessTurnRecord? = (idx > 0) ? harnessContext.recentTurns[idx - 1] : nil
            let prevToolCalls: [RecordedToolCall] = prevTurn?.resolvedToolCalls ?? []

            let histText: String = {
                if let saved = turn.sentObservationText, !saved.isEmpty {
                    if idx == 0,
                       let compacted = harnessContext.compactedContext, !compacted.isEmpty,
                       !saved.contains("Compacted earlier session history:") {
                        return "Goal: \(harnessContext.goal)\nCompacted earlier session history:\n\(compacted)\n\(saved)"
                    }
                    return saved
                }
                var lines: [String] = []
                if idx == 0 {
                    lines.append("Goal: \(harnessContext.goal)")
                    if let compacted = harnessContext.compactedContext, !compacted.isEmpty {
                        lines.append("Compacted earlier session history:\n\(compacted)")
                    }
                } else if let prev = prevTurn {
                    lines.append("Result of Step \(prev.stepNumber): \(prev.resultSummary)")
                }
                if let um = turn.userMessage, !um.isEmpty {
                    lines.append("User said: \"\(um)\"")
                }
                lines.append(turn.observationHeader)
                return lines.joined(separator: "\n")
            }()

            if !prevToolCalls.isEmpty {
                let primaryID = prevToolCalls[0].id
                if multimodalToolMessages {
                    messages.append([
                        "role": "tool",
                        "tool_call_id": primaryID,
                        "content": imageOrTextContent(text: histText, frameBase64: turn.frameBase64),
                    ])
                    for extra in prevToolCalls.dropFirst() {
                        messages.append([
                            "role": "tool",
                            "tool_call_id": extra.id,
                            "content": "Skipped: only one GUI action executes per turn.",
                        ])
                    }
                } else {
                    let toolText = turn.sentToolResultText
                        ?? "Result of Step \(prevTurn!.stepNumber): \(prevTurn!.resultSummary)"
                    messages.append([
                        "role": "tool",
                        "tool_call_id": primaryID,
                        "content": toolText,
                    ])
                    for extra in prevToolCalls.dropFirst() {
                        messages.append([
                            "role": "tool",
                            "tool_call_id": extra.id,
                            "content": "Skipped: only one GUI action executes per turn.",
                        ])
                    }
                    messages.append([
                        "role": "user",
                        "content": imageOrTextContent(text: histText, frameBase64: turn.frameBase64),
                    ])
                }
            } else {
                messages.append([
                    "role": "user",
                    "content": imageOrTextContent(text: histText, frameBase64: turn.frameBase64),
                ])
            }

            appendAssistantMessage(for: turn, to: &messages)
        }

        // 2. Build the live current observation turn (deduplicating unchanging static context blocks)
        let lastTurn = harnessContext.recentTurns.last
        let lastToolCalls = lastTurn?.resolvedToolCalls ?? []
        let isAnchorTurn = harnessContext.recentTurns.isEmpty

        var curLines: [String] = []
        var sentToolResultText: String? = nil

        if isAnchorTurn {
            curLines.append("Goal: \(harnessContext.goal)")
            if let compacted = harnessContext.compactedContext, !compacted.isEmpty {
                curLines.append("Compacted earlier session history:\n\(compacted)")
            }
            if !recentCompletedCommands.isEmpty {
                curLines.append("Recent commands: " + recentCompletedCommands.suffix(2).map { "\"\($0.command)\" -> \($0.outcome)" }.joined(separator: " | "))
            }
            if let plan = harnessContext.plan, !plan.isEmpty {
                curLines.append("Plan: \(plan)")
            }
            if let memory = harnessContext.memory, !memory.isEmpty {
                curLines.append("Memory: \(memory)")
            }
            if let notes = harnessContext.workspaceNotes, !notes.isEmpty {
                curLines.append("Persistent workspace notes:\n\(notes)")
            }
        } else if let prev = lastTurn {
            let resultLine = "Result of Step \(prev.stepNumber): \(prev.resultSummary)"
            if multimodalToolMessages || lastToolCalls.isEmpty {
                curLines.append(resultLine)
            } else {
                sentToolResultText = resultLine
            }
        }

        if !harnessContext.liveUserMessages.isEmpty {
            let joined = harnessContext.liveUserMessages.joined(separator: " | ")
            curLines.append("User just said: \"\(joined)\"")
        }

        curLines.append(observationHeader)

        var reportedVisibleWindows: String? = nil
        if let dw = desktopWinLine, !dw.isEmpty, (isAnchorTurn || dw != harnessContext.lastReportedVisibleWindows) {
            curLines.append(dw)
            reportedVisibleWindows = dw
        }

        var reportedAppProfile: String? = nil
        if !appProfileSummary.isEmpty, (isAnchorTurn || appProfileSummary != harnessContext.lastReportedAppProfile) {
            curLines.append("Apps: \(appProfileSummary)")
            reportedAppProfile = appProfileSummary
        }

        if let vp = harnessContext.activeViewportNote {
            curLines.append(vp)
        }
        if let note = harnessContext.factualNote {
            curLines.append(note)
        }
        if !activeOverlays.isEmpty {
            let ov = activeOverlays.map { "\($0.tag):\"\($0.title.replacingOccurrences(of: "\"", with: "'"))\"" }.joined(separator: ", ")
            curLines.append("Active overlays: [\(ov)]")
        }
        if !activeDrawings.isEmpty {
            let dr = activeDrawings.map { d -> String in
                let lbl = (d.label?.isEmpty == false) ? ":\"\(d.label!.replacingOccurrences(of: "\"", with: "'"))\"" : ""
                return "\(d.tag)(\(d.kind.rawValue)\(lbl))"
            }.joined(separator: ", ")
            curLines.append("Active drawings: [\(dr)]")
        }

        let currentTurnText = curLines.joined(separator: "\n")

        if !lastToolCalls.isEmpty {
            let primaryID = lastToolCalls[0].id
            if multimodalToolMessages {
                messages.append([
                    "role": "tool",
                    "tool_call_id": primaryID,
                    "content": imageOrTextContent(text: currentTurnText, frameBase64: liveFrameBase64),
                ])
                for extra in lastToolCalls.dropFirst() {
                    messages.append([
                        "role": "tool",
                        "tool_call_id": extra.id,
                        "content": "Skipped: only one GUI action executes per turn.",
                    ])
                }
            } else {
                let toolText = sentToolResultText ?? "Result of Step \(lastTurn!.stepNumber): \(lastTurn!.resultSummary)"
                sentToolResultText = toolText
                messages.append([
                    "role": "tool",
                    "tool_call_id": primaryID,
                    "content": toolText,
                ])
                for extra in lastToolCalls.dropFirst() {
                    messages.append([
                        "role": "tool",
                        "tool_call_id": extra.id,
                        "content": "Skipped: only one GUI action executes per turn.",
                    ])
                }
                messages.append([
                    "role": "user",
                    "content": imageOrTextContent(text: currentTurnText, frameBase64: liveFrameBase64),
                ])
            }
        } else {
            messages.append([
                "role": "user",
                "content": imageOrTextContent(text: currentTurnText, frameBase64: liveFrameBase64),
            ])
        }

        return (messages, currentTurnText, sentToolResultText, reportedAppProfile, reportedVisibleWindows)
    }

    /// Unified pure-context multi-turn step decision across Cloud (DeepSeek native tool calling + preserved
    /// interleaved thinking + immutable KV-cached prefix), Local Ollama, and Local oMLX.
    /// Lets the model make 100% of decisions without harness overrides.
    public func decideNextStep(
        harnessContext: HarnessTurnContext,
        axSnapshot: AXSnapshot,
        appProfileSummary: String,
        activeOverlays: [OverlayAnnotation],
        activeDrawings: [OverlayDrawing] = [],
        freshFrame: ScreenFrameSnapshot?,
        onThinkingUpdate: (@Sendable (String) -> Void)? = nil
    ) async throws -> (decision: AgentDecision, metrics: LatencyMetrics, usedDisplay: DisplayGeometry, thinking: String, rawJSON: String, observationHeader: String, artifact: StepTurnArtifact) {
        cancelActiveRequests()
        isBusyWithCommand = true
        defer { isBusyWithCommand = false }
        if !harnessContext.sessionID.isEmpty {
            activeSessionID = harnessContext.sessionID
        }

        if backendKind == .local && !hasSeededSystemPrefix {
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

        let frame = freshFrame ?? cachedFrame
        let display = frame?.display ?? DisplayGeometry(
            displayID: CGMainDisplayID(),
            quartzBounds: CGDisplayBounds(CGMainDisplayID()),
            scaleFactor: 2.0
        )

        // Build objective observation header for the current turn (used in live prompt AND saved into multi-turn history)
        let winTag = axSnapshot.windowTitle.isEmpty ? "" : " | Window: \"\(axSnapshot.windowTitle.prefix(128))\""
        let imgTag: String = {
            guard let f = frame, f.width > 0, f.height > 0 else { return "" }
            return " | Image: \(f.width)x\(f.height) px (exact pixel coords x:0..\(f.width), y:0..\(f.height))"
        }()
        let cursorTag: String = {
            guard display.quartzBounds.contains(axSnapshot.mousePosition) else { return "" }
            let mp = display.modelPoint(fromQuartz: axSnapshot.mousePosition)
            return " | User mouse: (\(mp.x), \(mp.y)) px"
        }()
        let observationHeader = "Step \(harnessContext.stepNumber)/\(harnessContext.stepBudget) | Active app: \(axSnapshot.appName)\(winTag)\(imgTag)\(cursorTag)"

        let desktopWindows = ScreenWatcher.visibleDesktopWindowsSummary(maxWindows: 5)
        let desktopWinLine: String? = {
            guard !desktopWindows.isEmpty else { return nil }
            let summary = desktopWindows.map { w in
                w.title.isEmpty ? w.app : "\(w.app) (\"\(w.title.prefix(52))\")"
            }.joined(separator: " | ")
            return "Visible windows: \(summary)"
        }()

        let useCloudNativeTools = (backendKind == .cloud)
        var useMultimodalTools = useCloudNativeTools
            && !multimodalToolImageFallback
            && BrainBackendConfig.supportsMultimodalToolMessages(baseURL: baseURL, backendKind: backendKind)

        if let frame, harnessContext.stepNumber == 1 {
            cachedFrame = frame
        }

        var messages: [[String: Any]]
        var sentObservationText: String
        var sentToolResultText: String? = nil
        var reportedAppProfile: String? = nil
        var reportedVisibleWindows: String? = nil

        if useCloudNativeTools {
            let built = Self.buildCloudToolMessages(
                harnessContext: harnessContext,
                observationHeader: observationHeader,
                desktopWinLine: desktopWinLine,
                appProfileSummary: appProfileSummary,
                activeOverlays: activeOverlays,
                activeDrawings: activeDrawings,
                recentCompletedCommands: recentTurns,
                liveFrameBase64: frame?.jpegBase64,
                multimodalToolMessages: useMultimodalTools
            )
            messages = built.messages
            sentObservationText = built.sentObservationText
            sentToolResultText = built.sentToolResultText
            reportedAppProfile = built.reportedAppProfile
            reportedVisibleWindows = built.reportedVisibleWindows
        } else {
            // Local Ollama & Local oMLX path (compact text-only history for 8k-20k context windows)
            messages = [["role": "system", "content": Self.systemPrompt]]
            let totalPriorTurns = harnessContext.recentTurns.count
            if totalPriorTurns > 0 {
                for (idx, turn) in harnessContext.recentTurns.enumerated() {
                    var userLines: [String] = []
                    if idx == 0 {
                        userLines.append("Goal: \(harnessContext.goal)")
                        if let compacted = harnessContext.compactedContext, !compacted.isEmpty {
                            userLines.append("Compacted earlier session history:\n\(compacted)")
                        }
                    } else {
                        let prev = harnessContext.recentTurns[idx - 1]
                        userLines.append("Result of Step \(prev.stepNumber): \(prev.resultSummary)")
                    }
                    if let um = turn.userMessage, !um.isEmpty {
                        userLines.append("User said: \"\(um)\"")
                    }
                    userLines.append(turn.observationHeader)
                    let turnText = userLines.joined(separator: "\n")

                    messages.append(["role": "user", "content": turnText])
                    var asstMsg: [String: Any] = ["role": "assistant", "content": turn.assistantJSON]
                    if !turn.assistantThinking.isEmpty {
                        asstMsg["reasoning_content"] = turn.assistantThinking
                    }
                    messages.append(asstMsg)
                }
            }

            var curLines: [String] = []
            if !harnessContext.liveUserMessages.isEmpty {
                let joined = harnessContext.liveUserMessages.joined(separator: " | ")
                curLines.append("User just said: \"\(joined)\"")
            }
            if harnessContext.recentTurns.isEmpty {
                curLines.append("Goal: \(harnessContext.goal)")
                if let compacted = harnessContext.compactedContext, !compacted.isEmpty {
                    curLines.append("Compacted earlier session history:\n\(compacted)")
                }
                if !recentTurns.isEmpty {
                    curLines.append("Recent commands: " + recentTurns.suffix(2).map { "\"\($0.command)\" -> \($0.outcome)" }.joined(separator: " | "))
                }
            } else if let lastTurn = harnessContext.recentTurns.last {
                curLines.append("Result of Step \(lastTurn.stepNumber): \(lastTurn.resultSummary)")
            }
            curLines.append(observationHeader)
            if let dw = desktopWinLine {
                curLines.append(dw)
            }
            curLines.append("Apps: \(appProfileSummary)")
            if let plan = harnessContext.plan, !plan.isEmpty {
                curLines.append("Plan: \(plan)")
            }
            if let memory = harnessContext.memory, !memory.isEmpty {
                curLines.append("Memory: \(memory)")
            }
            if let notes = harnessContext.workspaceNotes, !notes.isEmpty {
                curLines.append("Persistent workspace notes:\n\(notes)")
            }
            if let vp = harnessContext.activeViewportNote {
                curLines.append(vp)
            }
            if let note = harnessContext.factualNote {
                curLines.append(note)
            }
            if !activeOverlays.isEmpty {
                let ov = activeOverlays.map { "\($0.tag):\"\($0.title.replacingOccurrences(of: "\"", with: "'"))\"" }.joined(separator: ", ")
                curLines.append("Active overlays: [\(ov)]")
            }
            if !activeDrawings.isEmpty {
                let dr = activeDrawings.map { d -> String in
                    let lbl = (d.label?.isEmpty == false) ? ":\"\(d.label!.replacingOccurrences(of: "\"", with: "'"))\"" : ""
                    return "\(d.tag)(\(d.kind.rawValue)\(lbl))"
                }.joined(separator: ", ")
                curLines.append("Active drawings: [\(dr)]")
            }
            sentObservationText = curLines.joined(separator: "\n")

            if let frame {
                messages.append([
                    "role": "user",
                    "content": [
                        ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,\(frame.jpegBase64)"]],
                        ["type": "text", "text": sentObservationText],
                    ],
                ])
            } else {
                messages.append(["role": "user", "content": sentObservationText])
            }
        }

        // Let the model think freely: the SOLE controller on reasoning depth is `reasoning_effort` / Ollama `think`!
        let effort: String = {
            switch backendKind {
            case .cloud:
                return harnessContext.reasoningEffort
            case .ollama:
                return Self.normalizedOllamaEffortLabel(harnessContext.reasoningEffort, model: model)
            case .local:
                return (harnessContext.reasoningEffort == "max") ? "high" : harnessContext.reasoningEffort
            }
        }()
        let maxTokens: Int = {
            switch backendKind {
            case .cloud: return 8192
            case .ollama: return 4096
            case .local: return 2048
            }
        }()
        let activeTools: [[String: Any]]? = useCloudNativeTools ? Self.helldiveActionTools : nil
        let parallelToolCallsFlag: Bool? = useCloudNativeTools ? false : nil

        var result: StreamResult
        var preservedThinking = ""
        do {
            do {
                result = try await streamChat(
                    messages: messages,
                    reasoningEffort: effort,
                    thinkingBudget: nil,
                    maxTokens: maxTokens,
                    formatJSON: !useCloudNativeTools,
                    maxThinkingChars: 0,
                    tools: activeTools,
                    parallelToolCalls: parallelToolCallsFlag,
                    onThinkingUpdate: onThinkingUpdate
                )
            } catch let nsErr as NSError where useCloudNativeTools && useMultimodalTools && nsErr.code == 400 {
                // Automatic safety net if an OpenAI-compatible host rejects image parts inside `role: "tool"`
                DiagnosticsLog.log("CLOUD_TOOL_IMAGE_FALLBACK step=\(harnessContext.stepNumber) HTTP 400 -> retrying with split tool+user image messages")
                multimodalToolImageFallback = true
                useMultimodalTools = false
                let rebuilt = Self.buildCloudToolMessages(
                    harnessContext: harnessContext,
                    observationHeader: observationHeader,
                    desktopWinLine: desktopWinLine,
                    appProfileSummary: appProfileSummary,
                    activeOverlays: activeOverlays,
                    activeDrawings: activeDrawings,
                    recentCompletedCommands: recentTurns,
                    liveFrameBase64: frame?.jpegBase64,
                    multimodalToolMessages: false
                )
                messages = rebuilt.messages
                sentObservationText = rebuilt.sentObservationText
                sentToolResultText = rebuilt.sentToolResultText
                reportedAppProfile = rebuilt.reportedAppProfile
                reportedVisibleWindows = rebuilt.reportedVisibleWindows
                result = try await streamChat(
                    messages: messages,
                    reasoningEffort: effort,
                    thinkingBudget: nil,
                    maxTokens: maxTokens,
                    formatJSON: false,
                    maxThinkingChars: 0,
                    tools: activeTools,
                    parallelToolCalls: parallelToolCallsFlag,
                    onThinkingUpdate: onThinkingUpdate
                )
            }
            if result.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                preservedThinking = result.thinking.trimmingCharacters(in: .whitespacesAndNewlines)
                DiagnosticsLog.log("STEP[\(harnessContext.stepNumber)/\(harnessContext.stepBudget)] empty content (backend=\(backendKind.rawValue) finish=\(result.finishReason) rc=\(preservedThinking.count)) -> finalizing action WITH preserved reasoning!")
                throw ThinkingSpiralError.emptyContent
            }
        } catch is ThinkingSpiralError {
            onThinkingUpdate?("Finalizing decision…")
            var recoveryMessages = messages
            let recoveryInstruction = useCloudNativeTools
                ? "Now invoke the `\(Self.helldiveActionToolName)` tool with ONE action based on your reasoning above."
                : "Now output ONLY the single valid JSON action object based on your reasoning above."
            if !preservedThinking.isEmpty {
                let snippet = preservedThinking.count > 3000
                    ? "…" + String(preservedThinking.suffix(3000))
                    : preservedThinking
                recoveryMessages.append([
                    "role": "user",
                    "content": "Your reasoning for this turn:\n\(snippet)\n\n\(recoveryInstruction)",
                ])
            } else {
                recoveryMessages.append([
                    "role": "user",
                    "content": recoveryInstruction,
                ])
            }
            let isOpenCode = BrainBackendConfig.isOpenCodeHost(baseURL)
            var rec = try await streamChat(
                messages: recoveryMessages,
                reasoningEffort: "none",
                thinkingBudget: nil,
                maxTokens: isOpenCode ? 900 : 420,
                formatJSON: !useCloudNativeTools,
                maxThinkingChars: 0,
                tools: activeTools,
                parallelToolCalls: parallelToolCallsFlag,
                onThinkingUpdate: nil
            )
            if rec.thinking.isEmpty && !preservedThinking.isEmpty {
                rec.thinking = preservedThinking
                rec.metrics.thinkingChars = preservedThinking.count
            }
            rec.metrics.recoveryNote = "empty_content_recovered"
            result = rec
        }
        result.metrics.usedVisionCache = result.cachedTokens > 250
        result.metrics.backend = backendKind.rawValue
        result.metrics.model = model
        result.metrics.reasoningEffort = effort

        if backendKind == .local && hasSeededSystemPrefix && result.cachedTokens == 0 && result.metrics.promptTokens > 300 {
            hasSeededSystemPrefix = false
            DiagnosticsLog.log("oMLX prefix cache evicted (cached=0) -> will auto-reseed system prefix on next turn")
        }

        let cleanThink = result.thinking
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "  ", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanRaw = result.content.replacingOccurrences(of: "\n", with: " ")
        DiagnosticsLog.log(String(
            format: "STEP[%d/%d] backend=%@ model=%@ effort=%@ turns=%d frame=#%llu (%dx%d) prompt=%d cached=%d load=%.0fms pe=%.0fms ttft=%.0fms total=%.0fms ev=%d tok/s=%.1f finish=%@ tc=%d rc=%d raw=%@",
            harnessContext.stepNumber, harnessContext.stepBudget, backendKind.rawValue, model, effort, harnessContext.recentTurns.count, frame?.id ?? 0,
            frame?.width ?? 0, frame?.height ?? 0,
            result.metrics.promptTokens, result.cachedTokens, result.metrics.loadMs, result.metrics.promptEvalMs,
            result.metrics.ttftMs, result.metrics.totalMs, result.metrics.decodeTokens,
            result.metrics.decodeTokPerSec, result.finishReason, result.toolCalls.count, result.metrics.thinkingChars, cleanRaw
        ))
        if !cleanThink.isEmpty {
            DiagnosticsLog.log("THINK[\(harnessContext.stepNumber)/\(harnessContext.stepBudget)] \(cleanThink.prefix(360))")
        }

        func makeArtifact(from streamRes: StreamResult, finalThinking: String) -> StepTurnArtifact {
            // Ensure every tool call has a non-empty ID for strict OpenAI/DeepSeek tool_call_id replay pairing
            let normalizedTCs: [RecordedToolCall] = streamRes.toolCalls.enumerated().map { idx, tc in
                let id = tc.id.isEmpty ? "call_step_\(harnessContext.stepNumber)_\(idx)" : tc.id
                return RecordedToolCall(id: id, name: tc.name, arguments: tc.arguments)
            }
            return StepTurnArtifact(
                sentObservationText: sentObservationText,
                sentToolResultText: sentToolResultText,
                assistantContent: streamRes.rawAssistantContent,
                assistantThinking: finalThinking,
                toolCalls: normalizedTCs,
                reportedAppProfile: reportedAppProfile,
                reportedVisibleWindows: reportedVisibleWindows
            )
        }

        do {
            let (decision, adaptedXML) = try parseJSONWithMeta(AgentDecision.self, from: result.content)
            if adaptedXML && result.metrics.recoveryNote == nil {
                result.metrics.recoveryNote = "xml_adapted"
            }
            let artifact = makeArtifact(from: result, finalThinking: result.thinking)
            return (decision, result.metrics, display, result.thinking, cleanRaw, observationHeader, artifact)
        } catch {
            DiagnosticsLog.log("STEP[\(harnessContext.stepNumber)/\(harnessContext.stepBudget)] JSON parse fallback (backend=\(backendKind.rawValue) rawLen=\(result.content.count)) -> retrying once with preserved reasoning")
            var retryMessages = messages
            let retryPrompt = useCloudNativeTools
                ? "Invoke the `\(Self.helldiveActionToolName)` tool with ONE valid action."
                : "Output ONLY ONE valid JSON action object (no extra text, no second JSON object)."
            if !cleanThink.isEmpty {
                let snippet = cleanThink.count > 2400 ? "…" + String(cleanThink.suffix(2400)) : cleanThink
                retryMessages.append([
                    "role": "user",
                    "content": "Your reasoning for this turn:\n\(snippet)\n\n\(retryPrompt)",
                ])
            } else {
                retryMessages.append([
                    "role": "user",
                    "content": retryPrompt,
                ])
            }
            let isOpenCode = BrainBackendConfig.isOpenCodeHost(baseURL)
            var retry = try await streamChat(
                messages: retryMessages,
                reasoningEffort: "none",
                thinkingBudget: nil,
                maxTokens: isOpenCode ? 900 : 320,
                formatJSON: !useCloudNativeTools,
                maxThinkingChars: 0,
                tools: activeTools,
                parallelToolCalls: parallelToolCallsFlag,
                onThinkingUpdate: nil
            )
            retry.metrics.usedVisionCache = retry.cachedTokens > 250
            retry.metrics.backend = backendKind.rawValue
            retry.metrics.model = model
            retry.metrics.reasoningEffort = effort
            retry.metrics.recoveryNote = "json_retry"
            let retryRaw = retry.content.replacingOccurrences(of: "\n", with: " ")
            DiagnosticsLog.log("STEP[\(harnessContext.stepNumber)/\(harnessContext.stepBudget)] RETRY raw=\(retryRaw)")
            let decision = try parseJSON(AgentDecision.self, from: retry.content)
            let finalThinking = result.thinking.isEmpty ? retry.thinking : result.thinking
            let artifact = makeArtifact(from: retry, finalThinking: finalThinking)
            return (decision, retry.metrics, display, finalThinking, retryRaw, observationHeader, artifact)
        }
    }

    /// Real Deep-Agent LLM context compaction: summarizes older turns cleanly ONLY when prompt tokens grow large,
    /// preserving all factual coordinates, actions completed, discovered state, and dead-ends!
    public func compactHistory(
        goal: String,
        existingSummary: String?,
        turnsToCompact: [HarnessTurnRecord],
        workspaceNotes: String?
    ) async -> String? {
        guard !turnsToCompact.isEmpty else { return nil }
        isBusyWithCommand = true
        defer { isBusyWithCommand = false }

        var transcript: [String] = ["Goal: \(goal)"]
        if let existing = existingSummary, !existing.isEmpty {
            transcript.append("Previous compacted summary:\n\(existing)")
        }
        if let notes = workspaceNotes, !notes.isEmpty {
            transcript.append("Persistent workspace notes:\n\(notes)")
        }
        transcript.append("Turns to compact:")
        for t in turnsToCompact {
            var block = "Step \(t.stepNumber) [\(t.observationHeader)]"
            if !t.assistantThinking.isEmpty {
                block += "\n  Reasoning: \(t.assistantThinking.prefix(2400))"
            }
            block += "\n  Action: \(t.assistantJSON)"
            block += "\n  Result: \(t.resultSummary)"
            transcript.append(block)
        }

        let messages: [[String: Any]] = [
            [
                "role": "system",
                "content": "You compact a computer-use agent's older history into a dense, lossless factual summary. Preserve exact UI coordinates/mappings learned, all completed actions and game/app state transitions, failures/dead-ends already tried, and key context needed to continue. Plain concise bullet points only.",
            ],
            ["role": "user", "content": transcript.joined(separator: "\n\n")],
        ]

        do {
            let res = try await streamChat(
                messages: messages,
                reasoningEffort: "low",
                thinkingBudget: nil,
                maxTokens: 1200,
                formatJSON: false
            )
            let out = res.content.trimmingCharacters(in: .whitespacesAndNewlines)
            return out.isEmpty ? nil : out
        } catch {
            DiagnosticsLog.log("HARNESS_COMPACT failed: \(error.localizedDescription)")
            return nil
        }
    }

    /// 1:1 Foveated Zoom Lock-On (explicit opt-in via `refine: true` for unlabeled icons/graphics).
    /// Uses real reasoning (never blind `effort=none` anchor parroting!) with no literal numeric coordinates in the prompt example.
    public func refinePointInCrop(
        targetDescription: String,
        cropBase64: String,
        cropQuartzBounds: CGRect,
        cropPixelSize: Int = 440,
        roughQuartzPoint: CGPoint? = nil
    ) async -> CGPoint? {
        isBusyWithCommand = true
        defer { isBusyWithCommand = false }

        let sz = Double(cropPixelSize)
        let messages: [[String: Any]] = [
            [
                "role": "system",
                "content": "You locate a UI target inside a \(cropPixelSize)x\(cropPixelSize) px zoomed screenshot crop. Measure the exact pixel center (x in 0..\(cropPixelSize), y in 0..\(cropPixelSize), top-left 0,0) and respond with ONE JSON object containing keys \"found\" (bool), \"x\" (int), and \"y\" (int). If the target is not clearly visible, set \"found\" to false.",
            ],
            [
                "role": "user",
                "content": [
                    ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,\(cropBase64)"]],
                    ["type": "text", "text": "Image: \(cropPixelSize)x\(cropPixelSize) px zoomed crop. Return the exact pixel center of: \(targetDescription)"],
                ],
            ],
        ]

        struct PointJSON: Decodable {
            let found: Bool?
            let x: Double
            let y: Double
        }
        do {
            let refineEffort: String = {
                switch backendKind {
                case .cloud: return "max"
                case .ollama: return "low"
                case .local: return "minimal"
                }
            }()
            let refineBudget: Int? = (backendKind == .local) ? 24 : nil
            let refineMaxTokens: Int = {
                switch backendKind {
                case .cloud: return 1200
                case .ollama: return 640
                case .local: return 180
                }
            }()
            let result = try await streamChat(
                messages: messages,
                reasoningEffort: refineEffort,
                thinkingBudget: refineBudget,
                maxTokens: refineMaxTokens,
                formatJSON: true
            )
            let pt = try parseJSON(PointJSON.self, from: result.content)
            let targetShort = String(targetDescription.prefix(40))
            if pt.found == false {
                DiagnosticsLog.log(String(format: "FOVEATED_REFINE skipped (found=false) %.0fms target=\"%@\"", result.metrics.totalMs, targetShort))
                return nil
            }
            var px = pt.x, py = pt.y
            if px <= 1.0 && py <= 1.0 && (px > 0 || py > 0) { px *= sz; py *= sz }
            guard px >= 2, px <= sz - 2, py >= 2, py <= sz - 2 else { return nil }
            let qx = cropQuartzBounds.origin.x + CGFloat(px / sz) * cropQuartzBounds.width
            let qy = cropQuartzBounds.origin.y + CGFloat(py / sz) * cropQuartzBounds.height
            let refined = CGPoint(x: qx, y: qy)
            if let rough = roughQuartzPoint {
                let shiftX = refined.x - rough.x
                let shiftY = refined.y - rough.y
                let dist = hypot(shiftX, shiftY)
                if dist > 175.0 {
                    DiagnosticsLog.log(String(format: "FOVEATED_REFINE rejected (shift=%.0fpt > 175pt) target=\"%@\"", dist, targetShort))
                    return nil
                }
                DiagnosticsLog.log(String(format: "FOVEATED_REFINE %.0fms target=\"%@\" cropPx=(%.0f,%.0f)/%d shift=(%+.0f,%+.0f)pt", result.metrics.totalMs, targetShort, px, py, cropPixelSize, shiftX, shiftY))
            } else {
                DiagnosticsLog.log(String(format: "FOVEATED_REFINE %.0fms target=\"%@\" cropPx=(%.0f,%.0f)/%d -> quartz=(%.0f,%.0f)", result.metrics.totalMs, targetShort, px, py, cropPixelSize, qx, qy))
            }
            return refined
        } catch {
            DiagnosticsLog.log("FOVEATED_REFINE failed: \(error.localizedDescription)")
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

        let overlayEffort = (backendKind == .ollama) ? "low" : "minimal"
        let overlayBudget: Int? = (backendKind == .local) ? 180 : nil
        let overlayMaxTokens = (backendKind == .local) ? 900 : 1400
        let result = try await streamChat(
            messages: messages,
            reasoningEffort: overlayEffort,
            thinkingBudget: overlayBudget,
            maxTokens: overlayMaxTokens,
            formatJSON: true
        )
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

    // MARK: - Native Ollama & OpenAI-Compatible Streaming

    /// Maps Helldive effort strings (`none`, `minimal`, `low`, `medium`, `high`, `max`, `xhigh`) to a clean display label
    /// matching local Ollama model capabilities (e.g. `muse-glimmer-1.5` supports `low`, `medium`, `high`, `xhigh`, plus `false`).
    public static func normalizedOllamaEffortLabel(_ level: String, model: String) -> String {
        switch level.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) {
        case "off", "none", "false":
            return "none"
        case "minimal", "low":
            return "low"
        case "medium", "med":
            return "medium"
        case "high":
            return "high"
        case "max", "xhigh":
            return model.lowercased().contains("muse-glimmer") ? "xhigh" : "high"
        default:
            return "low"
        }
    }

    /// Produces the exact JSON value for Ollama `/api/chat`'s `think` field (`Bool` `false` or level `String`).
    public static func ollamaThinkParameter(for level: String, model: String) -> Any {
        let label = normalizedOllamaEffortLabel(level, model: model)
        if label == "none" { return false }
        return label
    }

    /// Converts OpenAI-style multimodal messages (`content: [{type:image_url}, {type:text}]`, `reasoning_content`)
    /// into Ollama's native `/api/chat` message format (`images: [base64]`, `content: String`, `thinking: String`).
    public static func convertMessagesForOllama(_ messages: [[String: Any]]) -> [[String: Any]] {
        var out: [[String: Any]] = []
        out.reserveCapacity(messages.count)
        for msg in messages {
            let role = (msg["role"] as? String) ?? "user"
            var converted: [String: Any] = ["role": role]

            if let textContent = msg["content"] as? String {
                converted["content"] = textContent
            } else if let parts = msg["content"] as? [[String: Any]] {
                var textPieces: [String] = []
                var images: [String] = []
                for part in parts {
                    let pType = (part["type"] as? String) ?? ""
                    if pType == "text", let t = part["text"] as? String {
                        textPieces.append(t)
                    } else if pType == "image_url",
                              let imgObj = part["image_url"] as? [String: Any],
                              let urlStr = imgObj["url"] as? String {
                        if let commaIdx = urlStr.firstIndex(of: ","), urlStr.hasPrefix("data:") {
                            images.append(String(urlStr[urlStr.index(after: commaIdx)...]))
                        } else if !urlStr.isEmpty {
                            images.append(urlStr)
                        }
                    }
                }
                converted["content"] = textPieces.joined(separator: "\n")
                if !images.isEmpty {
                    converted["images"] = images
                }
            } else {
                converted["content"] = ""
            }

            if let reasoning = (msg["reasoning_content"] as? String) ?? (msg["thinking"] as? String),
               !reasoning.isEmpty {
                converted["thinking"] = reasoning
            }
            out.append(converted)
        }
        return out
    }

    private static func readErrorBodyPreview(from bytes: URLSession.AsyncBytes, maxBytes: Int = 800) async -> String {
        var data = Data()
        do {
            for try await b in bytes {
                data.append(b)
                if data.count >= maxBytes { break }
            }
        } catch {}
        guard let text = String(data: data, encoding: .utf8) else { return "" }
        let cleaned = text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        if let jsonData = text.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] {
            if let errStr = obj["error"] as? String, !errStr.isEmpty {
                return errStr
            }
            if let errObj = obj["error"] as? [String: Any], let msg = errObj["message"] as? String, !msg.isEmpty {
                return msg
            }
        }
        return String(cleaned.prefix(320))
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
        var rawAssistantContent: String
        var thinking: String
        var toolCalls: [RecordedToolCall]
        var finishReason: String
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
        tools: [[String: Any]]? = nil,
        parallelToolCalls: Bool? = nil,
        onThinkingUpdate: (@Sendable (String) -> Void)? = nil
    ) async throws -> StreamResult {
        if backendKind == .ollama {
            return try await streamOllamaChat(
                messages: messages,
                reasoningEffort: reasoningEffort,
                maxTokens: maxTokens,
                maxThinkingChars: maxThinkingChars,
                onThinkingUpdate: onThinkingUpdate
            )
        }
        return try await streamOpenAIChat(
            messages: messages,
            reasoningEffort: reasoningEffort,
            thinkingBudget: thinkingBudget,
            maxTokens: maxTokens,
            formatJSON: formatJSON,
            maxThinkingChars: maxThinkingChars,
            tools: tools,
            parallelToolCalls: parallelToolCalls,
            onThinkingUpdate: onThinkingUpdate
        )
    }

    /// Native local Ollama `/api/chat` NDJSON streaming lane.
    /// Exposes exact `options.num_ctx`, `keep_alive`, model-aware `think` levels, and full Ollama hardware telemetry
    /// (`load_duration`, `prompt_eval_count`, `prompt_eval_cached_count`, `prompt_eval_duration`, `eval_count`, `eval_duration`).
    private func streamOllamaChat(
        messages: [[String: Any]],
        reasoningEffort: String,
        maxTokens: Int,
        maxThinkingChars: Int = 0,
        onThinkingUpdate: (@Sendable (String) -> Void)? = nil
    ) async throws -> StreamResult {
        let url = BrainBackendConfig.ollamaChatURL(from: baseURL)
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Helldive/1.0", forHTTPHeaderField: "User-Agent")
        if !apiKey.isEmpty && apiKey != "helldive-local" && apiKey != "ollama" {
            req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }

        let ollamaMessages = Self.convertMessagesForOllama(messages)
        let thinkParam = Self.ollamaThinkParameter(for: reasoningEffort, model: model)
        let payload: [String: Any] = [
            "model": model,
            "messages": ollamaMessages,
            "stream": true,
            "think": thinkParam,
            "keep_alive": "15m",
            "options": [
                "num_ctx": numCtx,
                "temperature": 0.1,
                "num_predict": maxTokens,
            ],
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])

        let t0 = CFAbsoluteTimeGetCurrent()
        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await session.bytes(for: req)
        } catch let err as URLError where err.code == .cancelled {
            throw CancellationError()
        } catch {
            DiagnosticsLog.log("OLLAMA_CONNECT_ERROR url=\(url.absoluteString) model=\(model) err=\(error.localizedDescription)")
            throw NSError(
                domain: "Helldive.Ollama",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "Cannot reach local Ollama at \(url.absoluteString): \(error.localizedDescription)"]
            )
        }

        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            let bodyPreview = await Self.readErrorBodyPreview(from: bytes)
            let detail = bodyPreview.isEmpty ? "HTTP \(http.statusCode)" : "HTTP \(http.statusCode): \(bodyPreview)"
            DiagnosticsLog.log("OLLAMA_HTTP_ERROR url=\(url.absoluteString) model=\(model) \(detail)")
            throw NSError(
                domain: "Helldive.Ollama",
                code: http.statusCode,
                userInfo: [NSLocalizedDescriptionKey: "Ollama returned \(detail)"]
            )
        }

        var ttftMs: Double?
        var content = ""
        var thinking = ""
        var finishReason = "unknown"
        var toolCallName = ""
        var toolCallArgs = ""
        var recoveryNote: String? = nil
        var lastSnippetEmit = 0.0
        var promptTokens = 0
        var cachedTokens = 0
        var completionTokens = 0
        var loadMs = 0.0
        var promptEvalMs = 0.0
        var evalMs = 0.0

        do {
            for try await rawLine in bytes.lines {
                try Task.checkCancellation()
                let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty,
                      let data = trimmed.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    continue
                }

                if let errMsg = obj["error"] as? String, !errMsg.isEmpty {
                    DiagnosticsLog.log("OLLAMA_STREAM_ERROR model=\(model) err=\(errMsg)")
                    throw NSError(
                        domain: "Helldive.Ollama",
                        code: 500,
                        userInfo: [NSLocalizedDescriptionKey: "Ollama error: \(errMsg)"]
                    )
                }

                if let msg = obj["message"] as? [String: Any] {
                    let th = (msg["thinking"] as? String) ?? ""
                    let ct = (msg["content"] as? String) ?? ""
                    if let tcs = msg["tool_calls"] as? [[String: Any]], let firstTC = tcs.first,
                       let fn = firstTC["function"] as? [String: Any] {
                        if let name = fn["name"] as? String, !name.isEmpty {
                            toolCallName = name
                        }
                        if let argsStr = fn["arguments"] as? String, !argsStr.isEmpty {
                            toolCallArgs.append(argsStr)
                        } else if let argsDict = fn["arguments"] as? [String: Any],
                                  let argsData = try? JSONSerialization.data(withJSONObject: argsDict),
                                  let argsJSON = String(data: argsData, encoding: .utf8) {
                            toolCallArgs = argsJSON
                        }
                    }

                    if ttftMs == nil, (!th.isEmpty || !ct.isEmpty || !toolCallName.isEmpty || !toolCallArgs.isEmpty) {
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

                if (obj["done"] as? Bool) == true {
                    if let dr = obj["done_reason"] as? String, !dr.isEmpty {
                        finishReason = dr
                    } else {
                        finishReason = "stop"
                    }
                    promptTokens = (obj["prompt_eval_count"] as? Int) ?? promptTokens
                    cachedTokens = (obj["prompt_eval_cached_count"] as? Int) ?? cachedTokens
                    completionTokens = (obj["eval_count"] as? Int) ?? completionTokens
                    if let loadNs = obj["load_duration"] as? NSNumber {
                        loadMs = loadNs.doubleValue / 1_000_000.0
                    }
                    if let peNs = obj["prompt_eval_duration"] as? NSNumber {
                        promptEvalMs = peNs.doubleValue / 1_000_000.0
                    }
                    if let evNs = obj["eval_duration"] as? NSNumber {
                        evalMs = evNs.doubleValue / 1_000_000.0
                    }
                    break
                }
            }
        } catch let err as URLError where err.code == .cancelled {
            throw CancellationError()
        }
        try Task.checkCancellation()

        let rawAssistantContent = content
        if content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           (!toolCallArgs.isEmpty || !toolCallName.isEmpty) {
            if let synthesized = Self.synthesizeJSONFromToolCall(name: toolCallName, arguments: toolCallArgs) {
                DiagnosticsLog.log("TOOL_CALL_ADAPTED backend=ollama name=\(toolCallName) argsLen=\(toolCallArgs.count) -> 0-retry JSON")
                content = synthesized
                recoveryNote = "tool_call_adapted"
            }
        }

        let totalMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
        let firstMs = ttftMs ?? totalMs
        let decodeSec = evalMs > 1.0 ? (evalMs / 1000.0) : max((totalMs - firstMs) / 1000.0, 0.001)
        let effectivePE = promptEvalMs > 0 ? promptEvalMs : firstMs
        let metrics = LatencyMetrics(
            ttftMs: firstMs,
            totalMs: totalMs,
            promptEvalMs: effectivePE,
            loadMs: loadMs,
            promptTokens: promptTokens,
            cachedTokens: cachedTokens,
            decodeTokens: completionTokens,
            decodeTokPerSec: completionTokens > 0 ? Double(completionTokens) / decodeSec : 0,
            thinkingChars: thinking.count,
            usedVisionCache: cachedTokens > 250,
            finishReason: finishReason,
            backend: backendKind.rawValue,
            model: model,
            reasoningEffort: Self.normalizedOllamaEffortLabel(reasoningEffort, model: model),
            recoveryNote: recoveryNote
        )
        return StreamResult(
            content: content,
            rawAssistantContent: rawAssistantContent,
            thinking: thinking,
            toolCalls: [],
            finishReason: finishReason,
            cachedTokens: cachedTokens,
            metrics: metrics
        )
    }

    /// Sanitizes `reasoning_effort` for OpenCode Go models whose supported effort enums vary per model
    /// (e.g. `deepseek-v4.1-flash` accepts `low|high|max`, `grok-4.7` accepts `low|medium|high|xhigh`,
    /// `gemini-4-argon` accepts `low|medium|high`, and `jev-*`/`*-decision*` are non-reasoning).
    /// Returns `nil` when `reasoning_effort` should be omitted from the request payload.
    public static func sanitizedOpenAIReasoningEffort(_ effort: String, model: String, isOpenCode: Bool) -> String? {
        let e = effort.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard isOpenCode else { return e.isEmpty ? nil : e }

        let m = model.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        // Non-reasoning or toggle-only models without an effort enum: omit `reasoning_effort` cleanly
        if m.hasPrefix("jev-") || m.contains("-decision") || m.hasPrefix("mimo-")
            || m == "minimax-m3" || m.hasPrefix("longcat-") || m.hasPrefix("qwen3.7-") {
            return nil
        }
        // `deepseek-v4.1-flash*`, `glm-5.*`, `kimi-k3.1*`, `subq-savant*`: ["low", "high", "max"]
        if m.hasPrefix("deepseek-v4.1-flash") || m.hasPrefix("glm-5") || m.hasPrefix("kimi-k3.1") || m.hasPrefix("subq-savant") {
            switch e {
            case "none", "off", "minimal", "low": return "low"
            case "medium", "med", "high": return "high"
            case "max", "xhigh": return "max"
            default: return "high"
            }
        }
        // `deepseek-v4-pro`: ["high", "max"]
        if m.hasPrefix("deepseek-v4-pro") {
            return (e == "max" || e == "xhigh") ? "max" : "high"
        }
        // `kimi-k3` (non-3.1): ["max"]
        if m == "kimi-k3" {
            return "max"
        }
        // `grok-4.*`: ["low", "medium", "high", "xhigh"]
        if m.hasPrefix("grok-4") {
            switch e {
            case "none", "off", "minimal", "low": return "low"
            case "medium", "med": return "medium"
            case "high": return "high"
            case "max", "xhigh": return "xhigh"
            default: return "high"
            }
        }
        // `qwen4-*`: ["low", "high", "xhigh"]
        if m.hasPrefix("qwen4-") {
            switch e {
            case "none", "off", "minimal", "low": return "low"
            case "medium", "med", "high": return "high"
            case "max", "xhigh": return "xhigh"
            default: return "high"
            }
        }
        // `qwen3.8-*`: ["low", "medium", "xhigh"]
        if m.hasPrefix("qwen3.8-") {
            switch e {
            case "none", "off", "minimal", "low": return "low"
            case "medium", "med": return "medium"
            case "high", "max", "xhigh": return "xhigh"
            default: return "medium"
            }
        }
        // `gemini-4-*`: ["low", "medium", "high"]
        if m.hasPrefix("gemini-4") {
            switch e {
            case "none", "off", "minimal", "low": return "low"
            case "medium", "med": return "medium"
            case "high", "max", "xhigh": return "high"
            default: return "high"
            }
        }
        // `hy4*`: ["none", "high"]
        if m.hasPrefix("hy4") {
            return (e == "none" || e == "off" || e == "minimal" || e == "low") ? "none" : "high"
        }
        // `gpt-*` (`gpt-5.6-luna`, `gpt-6-luna`): ["none", "low", "medium", "high", "xhigh", "max"]
        if m.hasPrefix("gpt-") {
            if e == "minimal" { return "low" }
            return e.isEmpty ? "high" : e
        }
        // `muse-ember-*`: ["minimal", "low", "medium", "high", "xhigh", "max"]
        if m.hasPrefix("muse-ember") {
            return (e == "none" || e == "off") ? "minimal" : (e.isEmpty ? "high" : e)
        }
        // `claude-*`, `minimax-m3.1*`, `minimax-m4*`, `step-5*`, and general OpenCode Go reasoning models: ["low", "medium", "high", "xhigh", "max"]
        switch e {
        case "none", "off", "minimal": return "low"
        case "": return "high"
        default: return e
        }
    }

    private func streamOpenAIChat(
        messages: [[String: Any]],
        reasoningEffort: String,
        thinkingBudget: Int? = nil,
        maxTokens: Int,
        formatJSON: Bool = true,
        maxThinkingChars: Int = 0,
        tools: [[String: Any]]? = nil,
        parallelToolCalls: Bool? = nil,
        onThinkingUpdate: (@Sendable (String) -> Void)? = nil
    ) async throws -> StreamResult {
        let url = BrainBackendConfig.chatCompletionsURL(from: baseURL)
        let isOpenCode = BrainBackendConfig.isOpenCodeHost(url)
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("Helldive/1.0", forHTTPHeaderField: "User-Agent")
        if isOpenCode {
            req.setValue(
                BrainBackendConfig.openCodeSessionHeaderValue(sessionID: activeSessionID),
                forHTTPHeaderField: "x-opencode-session"
            )
        }

        var payload: [String: Any] = [
            "model": model,
            "messages": messages,
            "stream": true,
            "stream_options": ["include_usage": true],
            "temperature": 0.05,
            "max_tokens": maxTokens,
        ]
        if let tools, !tools.isEmpty {
            payload["tools"] = tools
            if let parallelToolCalls {
                payload["parallel_tool_calls"] = parallelToolCalls
            }
        }
        if let sanitizedEffort = Self.sanitizedOpenAIReasoningEffort(reasoningEffort, model: model, isOpenCode: isOpenCode) {
            payload["reasoning_effort"] = sanitizedEffort
        }
        if !isCloudBackend, let budget = thinkingBudget {
            payload["thinking_budget"] = budget
        }
        // Note: Omit `response_format` because oMLX's VLM lane has no grammar compiler and falls back to
        // injecting extra prompt tokens + logging warnings on every request.
        // Always serialize with `.sortedKeys` so tool schemas & message dicts produce 100% deterministic
        // byte prefixes across turns for maximum server-side KV cache hit rates.
        _ = formatJSON
        req.httpBody = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])

        let t0 = CFAbsoluteTimeGetCurrent()
        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await session.bytes(for: req)
        } catch let err as URLError where err.code == .cancelled {
            throw CancellationError()
        }

        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            let bodyPreview = await Self.readErrorBodyPreview(from: bytes)
            let label = isCloudBackend ? "Cloud API" : "oMLX"
            let detail = bodyPreview.isEmpty ? "HTTP \(http.statusCode)" : "HTTP \(http.statusCode): \(bodyPreview)"
            DiagnosticsLog.log("API_HTTP_ERROR backend=\(backendKind.rawValue) url=\(url.absoluteString) model=\(model) \(detail)")
            throw NSError(
                domain: isCloudBackend ? "Helldive.CloudAPI" : "Helldive.oMLX",
                code: http.statusCode,
                userInfo: [NSLocalizedDescriptionKey: "\(label) returned \(detail)"]
            )
        }

        var ttftMs: Double?
        var content = ""
        var thinking = ""
        var finishReason = "unknown"
        var streamedToolCalls: [Int: (id: String, name: String, arguments: String)] = [:]
        var recoveryNote: String? = nil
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
                   let first = choices.first {
                    if let fr = first["finish_reason"] as? String, !fr.isEmpty {
                        finishReason = fr
                    }
                    if let delta = first["delta"] as? [String: Any] {
                        let th = (delta["reasoning_content"] as? String)
                            ?? (delta["reasoning"] as? String)
                            ?? ""
                        let ct = (delta["content"] as? String) ?? ""
                        var sawToolDelta = false
                        if let tcs = delta["tool_calls"] as? [[String: Any]] {
                            for tc in tcs {
                                let idx = (tc["index"] as? Int) ?? 0
                                var entry = streamedToolCalls[idx] ?? (id: "", name: "", arguments: "")
                                if let tcID = tc["id"] as? String, !tcID.isEmpty {
                                    entry.id.append(tcID)
                                    sawToolDelta = true
                                }
                                if let fn = tc["function"] as? [String: Any] {
                                    if let name = fn["name"] as? String, !name.isEmpty {
                                        entry.name.append(name)
                                        sawToolDelta = true
                                    }
                                    if let args = fn["arguments"] as? String, !args.isEmpty {
                                        entry.arguments.append(args)
                                        sawToolDelta = true
                                    }
                                }
                                streamedToolCalls[idx] = entry
                            }
                        }
                        if ttftMs == nil, (!th.isEmpty || !ct.isEmpty || sawToolDelta) {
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
            }
        } catch let err as URLError where err.code == .cancelled {
            throw CancellationError()
        }
        try Task.checkCancellation()

        let rawAssistantContent = content
        let orderedToolCalls: [RecordedToolCall] = streamedToolCalls.keys.sorted().compactMap { idx in
            guard let e = streamedToolCalls[idx], (!e.name.isEmpty || !e.arguments.isEmpty) else { return nil }
            return RecordedToolCall(id: e.id, name: e.name, arguments: e.arguments)
        }
        let nativeToolsEnabled = (tools?.isEmpty == false)

        // Decode primary tool call into action JSON while preserving `rawAssistantContent` & `orderedToolCalls` verbatim!
        if let primary = orderedToolCalls.first {
            if let synthesized = Self.synthesizeJSONFromToolCall(name: primary.name, arguments: primary.arguments) {
                content = synthesized
                if !nativeToolsEnabled {
                    DiagnosticsLog.log("TOOL_CALL_ADAPTED name=\(primary.name) argsLen=\(primary.arguments.count) -> 0-retry JSON")
                    recoveryNote = "tool_call_adapted"
                }
            }
        }

        let totalMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
        let firstMs = ttftMs ?? totalMs
        let genSec = max((totalMs - firstMs) / 1000.0, 0.001)
        let metrics = LatencyMetrics(
            ttftMs: firstMs,
            totalMs: totalMs,
            promptEvalMs: firstMs,
            loadMs: 0,
            promptTokens: promptTokens,
            cachedTokens: cachedTokens,
            decodeTokens: completionTokens,
            decodeTokPerSec: completionTokens > 0 ? Double(completionTokens) / genSec : 0,
            thinkingChars: thinking.count,
            usedVisionCache: cachedTokens > 400,
            finishReason: finishReason,
            backend: backendKind.rawValue,
            model: model,
            reasoningEffort: reasoningEffort,
            recoveryNote: recoveryNote
        )
        return StreamResult(
            content: content,
            rawAssistantContent: rawAssistantContent,
            thinking: thinking,
            toolCalls: orderedToolCalls,
            finishReason: finishReason,
            cachedTokens: cachedTokens,
            metrics: metrics
        )
    }

    /// Adapts an OpenAI `delta.tool_calls` emission (`name` + `arguments` JSON) back into our unified action JSON.
    /// When a model names the tool `"action"` (generic wrapper), infers the real `AgentActionKind` cleanly from the fields.
    public static func synthesizeJSONFromToolCall(name: String, arguments: String) -> String? {
        let trimmedArgs = arguments.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let validActions: Set<String> = [
            "click", "double_click", "right_click", "middle_click", "drag", "hover", "point",
            "type", "key", "scroll", "window_action", "focus_app", "quit_app", "wait_for_change",
            "inspect_region", "clear_region", "full_screen", "write_notes",
            "draw", "clear_drawings",
            "dismiss_overlays", "annotate", "explain", "wait", "done",
        ]
        let drawAliasToShape: [String: String] = [
            "draw_circle": "circle", "circle": "circle",
            "draw_ellipse": "ellipse", "ellipse": "ellipse",
            "draw_rect": "rect", "draw_box": "rect", "rect": "rect",
            "draw_highlight": "highlight", "highlight": "highlight",
            "draw_arrow": "arrow", "arrow": "arrow",
            "draw_line": "line", "line": "line",
            "draw_path": "path", "draw_freehand": "path", "sketch": "path",
            "draw_shape": "", "draw_shapes": "", "markup": "",
        ]
        if !trimmedArgs.isEmpty,
           let data = trimmedArgs.data(using: .utf8),
           var obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let existingAction = (obj["action"] as? String)?.lowercased()
            if existingAction == nil || existingAction == "action" || existingAction == Self.helldiveActionToolName {
                let loweredName = trimmedName.lowercased()
                if validActions.contains(loweredName) {
                    obj["action"] = loweredName
                } else if let mappedShape = drawAliasToShape[loweredName] {
                    obj["action"] = "draw"
                    if !mappedShape.isEmpty && obj["shape"] == nil && obj["shapes"] == nil {
                        obj["shape"] = mappedShape
                    }
                } else if ["sleep", "timer", "wake_timer", "set_timer", "delay", "wait_timer"].contains(loweredName) {
                    obj["action"] = "wait"
                } else if ["wait_change", "watch"].contains(loweredName) {
                    obj["action"] = "wait_for_change"
                } else if ["quit", "close_app", "kill_app", "terminate_app", "quit_apps", "close_apps"].contains(loweredName) {
                    obj["action"] = "quit_app"
                } else if ["clear_draw", "clear_shapes", "clear_markup", "erase", "erase_drawings"].contains(loweredName) {
                    obj["action"] = "clear_drawings"
                } else if obj["shapes"] != nil || obj["shape"] != nil || obj["points"] != nil || obj["radius"] != nil || obj["r"] != nil || obj["rx"] != nil || obj["ry"] != nil {
                    obj["action"] = "draw"
                } else if obj["seconds"] != nil || obj["wait_s"] != nil || obj["delay_s"] != nil || obj["wake_on_change"] != nil {
                    obj["action"] = "wait"
                } else if obj["keys"] != nil || obj["key"] != nil {
                    obj["action"] = "key"
                } else if obj["end_x"] != nil || obj["end_y"] != nil {
                    obj["action"] = "drag"
                } else if obj["apps"] != nil {
                    obj["action"] = "quit_app"
                } else if obj["app"] != nil {
                    obj["action"] = "focus_app"
                } else if obj["scroll_dir"] != nil || obj["scroll_dy"] != nil || obj["scroll_dx"] != nil {
                    obj["action"] = "scroll"
                } else if obj["window_preset"] != nil {
                    obj["action"] = "window_action"
                } else if obj["timeout_s"] != nil {
                    obj["action"] = (obj["box"] != nil) ? "wait_for_change" : "wait"
                } else if obj["box"] != nil {
                    obj["action"] = "inspect_region"
                } else if obj["x"] != nil && obj["y"] != nil {
                    if obj["text"] != nil {
                        let isDoneTrue = (obj["done"] as? Bool) == true
                        let looksLikeAnnotate = (obj["duration_s"] != nil || obj["duration"] != nil || obj["box"] != nil || obj["tag"] != nil)
                            || (isDoneTrue && obj["then_keys"] == nil && obj["target"] == nil)
                        obj["action"] = looksLikeAnnotate ? "annotate" : "type"
                    } else {
                        obj["action"] = "click"
                    }
                } else if obj["text"] != nil {
                    obj["action"] = "type"
                } else if obj["done"] as? Bool == true {
                    obj["action"] = "done"
                }
            }
            // Reject empty/action-less tool arguments (e.g. name="action", args="{}") so recovery preserves thinking cleanly
            guard let finalAction = obj["action"] as? String, !finalAction.isEmpty else {
                return nil
            }
            if let out = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]),
               let str = String(data: out, encoding: .utf8) {
                return str
            }
        }
        if !trimmedName.isEmpty && trimmedArgs.isEmpty && validActions.contains(trimmedName.lowercased()) {
            return "{\"action\":\"\(trimmedName.lowercased())\"}"
        }
        if !trimmedName.isEmpty && trimmedArgs.isEmpty && ["clear_draw", "clear_shapes", "clear_markup", "erase", "erase_drawings"].contains(trimmedName.lowercased()) {
            return "{\"action\":\"clear_drawings\"}"
        }
        return nil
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
        try parseJSONWithMeta(type, from: raw).value
    }

    private func parseJSONWithMeta<T: Decodable>(_ type: T.Type, from raw: String) throws -> (value: T, adaptedXML: Bool) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)

        // Balanced JSON object extraction (handles prose + JSON, markdown fences, AND accidental double-JSON!)
        if T.self != [OverlayPlanItem].self {
            let candidates = Self.extractBalancedJSONObjects(from: trimmed)
            var lastError: Error?
            for candidate in candidates {
                if let data = candidate.data(using: .utf8) {
                    do {
                        return (try JSONDecoder().decode(T.self, from: data), false)
                    } catch {
                        lastError = error
                    }
                }
            }
            // Zero-retry XML-tag fallback (handles occasional `<action>click</action> <x>960</x> <y>500</y>` emissions!)
            if let xmlJSON = Self.synthesizeJSONFromXMLTags(from: trimmed),
               let data = xmlJSON.data(using: .utf8),
               let decoded = try? JSONDecoder().decode(T.self, from: data) {
                DiagnosticsLog.log("XML_ACTION_ADAPTED -> 0-retry JSON: \(xmlJSON.prefix(120))")
                return (decoded, true)
            }
            if let err = lastError {
                throw NSError(
                    domain: "Helldive.Parse",
                    code: 2,
                    userInfo: [NSLocalizedDescriptionKey: "JSON parse failed: \(err.localizedDescription) | raw: \(trimmed.prefix(160))"]
                )
            }
        }

        var cleaned = trimmed
        if cleaned.hasPrefix("```") {
            let lines = cleaned.components(separatedBy: .newlines)
            cleaned = lines.dropFirst().dropLast(lines.last?.hasPrefix("```") == true ? 1 : 0).joined(separator: "\n")
        }
        if let startArr = cleaned.firstIndex(of: "["), let endArr = cleaned.lastIndex(of: "]") {
            cleaned = String(cleaned[startArr...endArr])
        }
        guard let data = cleaned.data(using: .utf8) else {
            throw NSError(domain: "Helldive.Parse", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid UTF-8 JSON"])
        }
        do {
            return (try JSONDecoder().decode(T.self, from: data), false)
        } catch {
            throw NSError(
                domain: "Helldive.Parse",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "JSON parse failed: \(error.localizedDescription) | raw: \(cleaned.prefix(160))"]
            )
        }
    }

    /// Zero-retry adapter for occasional XML-style tool outputs (e.g. `<action>click</action> <x>960</x> <y>500</y>`
    /// or `<action>type</action> <text>in:sent</text>`), avoiding a 1.5s retry round-trip!
    public static func synthesizeJSONFromXMLTags(from text: String) -> String? {
        guard text.contains("<action>") && text.contains("</action>") else { return nil }
        let pattern = "<([a-zA-Z_][a-zA-Z0-9_]*)>([\\s\\S]*?)</\\1>"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return nil }

        let numericKeys: Set<String> = ["x", "y", "end_x", "end_y", "radius", "rx", "ry", "width", "height", "seconds", "timeout_s", "duration_s", "scroll_dy", "scroll_dx"]
        let boolKeys: Set<String> = ["done", "refine", "sticky", "clear_region", "wake_on_change", "append", "filled", "dashed", "closed", "brackets", "clear_existing"]

        var obj: [String: Any] = [:]
        for m in matches {
            guard m.numberOfRanges >= 3 else { continue }
            let key = ns.substring(with: m.range(at: 1)).lowercased()
            let val = ns.substring(with: m.range(at: 2)).trimmingCharacters(in: .whitespacesAndNewlines)
            if numericKeys.contains(key), let num = Double(val) {
                obj[key] = num
            } else if boolKeys.contains(key) {
                if val.lowercased() == "true" { obj[key] = true }
                else if val.lowercased() == "false" { obj[key] = false }
            } else if (key == "keys" || key == "then_keys" || key == "box" || key == "modifiers" || key == "dismiss_overlays" || key == "apps"),
                      val.hasPrefix("["),
                      let arrData = val.data(using: .utf8),
                      let arr = try? JSONSerialization.jsonObject(with: arrData) {
                obj[key] = arr
            } else {
                obj[key] = val
            }
        }
        guard obj["action"] != nil,
              let outData = try? JSONSerialization.data(withJSONObject: obj),
              let outStr = String(data: outData, encoding: .utf8) else {
            return nil
        }
        return outStr
    }

    /// Extracts every top-level balanced `{...}` JSON substring, respecting string quotes and backslash escapes.
    private static func extractBalancedJSONObjects(from text: String) -> [String] {
        var results: [String] = []
        var depth = 0
        var inString = false
        var escaped = false
        var startIdx: String.Index?

        var idx = text.startIndex
        while idx < text.endIndex {
            let ch = text[idx]
            if inString {
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    inString = false
                }
            } else {
                if ch == "\"" {
                    inString = true
                } else if ch == "{" {
                    if depth == 0 { startIdx = idx }
                    depth += 1
                } else if ch == "}" {
                    if depth > 0 {
                        depth -= 1
                        if depth == 0, let s = startIdx {
                            results.append(String(text[s...idx]))
                            startIdx = nil
                        }
                    }
                }
            }
            idx = text.index(after: idx)
        }
        return results
    }
}
