import CoreGraphics
import Foundation

/// Describes the captured display (or cropped window/region) in global Quartz coordinates (top-left of primary screen = 0,0).
public struct DisplayGeometry: Sendable, Equatable {
    public let displayID: CGDirectDisplayID
    public let quartzBounds: CGRect
    public let scaleFactor: CGFloat
    /// Exact pixel dimensions of the image sent to the VLM (e.g. 1280x760), used as a safety net
    /// if the model ever emits direct image pixel coordinates (e.g. x=1068 on a 1280px image) instead of 0..1000!
    public let imagePixelSize: CGSize?

    public init(displayID: CGDirectDisplayID, quartzBounds: CGRect, scaleFactor: CGFloat, imagePixelSize: CGSize? = nil) {
        self.displayID = displayID
        self.quartzBounds = quartzBounds
        self.scaleFactor = scaleFactor
        self.imagePixelSize = imagePixelSize
    }

    /// Convert Inkling-2-Mini native image-pixel coordinates (`x in 0..IMG_W, y in 0..IMG_H`) to global Quartz point.
    /// Automatically supports `0.0..1.0` fractions, and falls back to `0..1000` ONLY when `imagePixelSize == nil` (e.g. Clef AX fast path).
    public func quartzPoint(fromModelX mx: Double, y my: Double) -> CGPoint {
        if mx >= 0, mx <= 1.0, my >= 0, my <= 1.0, (mx > 0 || my > 0) {
            return CGPoint(
                x: quartzBounds.origin.x + CGFloat(mx) * quartzBounds.size.width,
                y: quartzBounds.origin.y + CGFloat(my) * quartzBounds.size.height
            )
        }
        if let imgSz = imagePixelSize, imgSz.width > 1, imgSz.height > 1 {
            let fx = min(max(mx / Double(imgSz.width), 0.0), 1.0)
            let fy = min(max(my / Double(imgSz.height), 0.0), 1.0)
            return CGPoint(
                x: quartzBounds.origin.x + CGFloat(fx) * quartzBounds.size.width,
                y: quartzBounds.origin.y + CGFloat(fy) * quartzBounds.size.height
            )
        }
        return quartzPoint(fromNormalizedX: mx, y: my)
    }

    /// Convert Inkling-2-Mini native image-pixel box `[x1, y1, x2, y2]` (`0..IMG_W, 0..IMG_H`) to global Quartz CGRect.
    /// Automatically supports `0.0..1.0` fractions and falls back to `0..1000` when `imagePixelSize == nil`.
    public func quartzRect(fromModelBox box: [Double], anchor: (x: Double, y: Double)? = nil) -> CGRect? {
        guard box.count == 4 else { return nil }
        var v0 = box[0], v1 = box[1], v2 = box[2], v3 = box[3]
        if v0 <= 1.0, v1 <= 1.0, v2 <= 1.0, v3 <= 1.0, (v2 > 0 || v3 > 0) {
            let maxW = Double(imagePixelSize?.width ?? 1000.0)
            let maxH = Double(imagePixelSize?.height ?? 1000.0)
            v0 *= maxW; v1 *= maxH; v2 *= maxW; v3 *= maxH
        }
        guard let imgSz = imagePixelSize, imgSz.width > 1, imgSz.height > 1 else {
            return quartzRect(fromNormalizedBox: box, anchorNorm: anchor)
        }
        let maxW = Double(imgSz.width)
        let maxH = Double(imgSz.height)
        guard v0 >= 0, v1 >= 0, (v2 > 0 || v3 > 0) else { return nil }

        let x1 = min(max(v0, 0), maxW)
        let y1 = min(max(v1, 0), maxH)
        var w = (v2 > x1 + 1.0) ? (v2 - x1) : v2
        var h = (v3 > y1 + 1.0) ? (v3 - y1) : v3
        w = min(w, maxW - x1)
        h = min(h, maxH - y1)
        guard w >= 4.0, h >= 4.0 else { return nil }

        return CGRect(
            x: quartzBounds.origin.x + CGFloat(x1 / maxW) * quartzBounds.width,
            y: quartzBounds.origin.y + CGFloat(y1 / maxH) * quartzBounds.height,
            width: CGFloat(w / maxW) * quartzBounds.width,
            height: CGFloat(h / maxH) * quartzBounds.height
        )
    }

    /// Convert a global Quartz point back to model image-pixel coordinates (or `0..1000` if `imagePixelSize == nil`).
    public func modelPoint(fromQuartz point: CGPoint) -> (x: Int, y: Int) {
        guard quartzBounds.width > 0, quartzBounds.height > 0 else { return (0, 0) }
        let maxW = Double(imagePixelSize?.width ?? 1000.0)
        let maxH = Double(imagePixelSize?.height ?? 1000.0)
        let px = Int(((point.x - quartzBounds.origin.x) / quartzBounds.width * CGFloat(maxW)).rounded())
        let py = Int(((point.y - quartzBounds.origin.y) / quartzBounds.height * CGFloat(maxH)).rounded())
        return (min(max(px, 0), Int(maxW)), min(max(py, 0), Int(maxH)))
    }

    /// Convert normalized coordinates (0...1000, 0...1000) to global Quartz point (used by Clef AX fast path & System 2 OCR/AX overlays).
    public func quartzPoint(fromNormalizedX nx: Double, y ny: Double) -> CGPoint {
        var ax = nx
        var ay = ny
        if ax >= 0, ax <= 1.0, ay >= 0, ay <= 1.0, (ax > 0 || ay > 0) {
            ax *= 1000.0
            ay *= 1000.0
        } else if let imgSz = imagePixelSize, imgSz.width > 1000, (ax > 1000.0 || ay > 1000.0) {
            // Model slipped into direct image pixel coordinates (e.g. 1068,60 on 1280x760) — rescale accurately instead of clamping!
            ax = (ax / Double(imgSz.width)) * 1000.0
            ay = (ay / Double(imgSz.height)) * 1000.0
        }
        let clampedX = min(max(ax, 0.0), 1000.0) / 1000.0
        let clampedY = min(max(ay, 0.0), 1000.0) / 1000.0
        return CGPoint(
            x: quartzBounds.origin.x + CGFloat(clampedX) * quartzBounds.size.width,
            y: quartzBounds.origin.y + CGFloat(clampedY) * quartzBounds.size.height
        )
    }

    /// Convert Qwen4 normalized box [x1, y1, x2, y2] (native corner format, 0...1000) to global Quartz CGRect.
    /// Includes smart safeguards if a model ever slips into [x, y, w, h] or [x1, y1, x2, h] or 0...1 floats.
    public func quartzRect(fromNormalizedBox box: [Double], anchorNorm: (x: Double, y: Double)? = nil) -> CGRect? {
        guard box.count == 4 else { return nil }
        var v0 = box[0], v1 = box[1], v2 = box[2], v3 = box[3]
        if v0 <= 1.0, v1 <= 1.0, v2 <= 1.0, v3 <= 1.0, (v2 > 0 || v3 > 0) {
            v0 *= 1000.0; v1 *= 1000.0; v2 *= 1000.0; v3 *= 1000.0
        } else if let imgSz = imagePixelSize, imgSz.width > 1000,
                  (v0 > 1000.0 || v1 > 1000.0 || v2 > 1000.0 || v3 > 1000.0) {
            v0 = (v0 / Double(imgSz.width)) * 1000.0
            v1 = (v1 / Double(imgSz.height)) * 1000.0
            v2 = (v2 / Double(imgSz.width)) * 1000.0
            v3 = (v3 / Double(imgSz.height)) * 1000.0
        }
        guard v0 >= 0, v1 >= 0, (v2 > 0 || v3 > 0) else { return nil }

        // Compute width: native format is [x1, y1, x2, y2] so w = x2 - x1 when v2 > v0.
        // If v2 <= v0 (unlikely for corners), treat v2 as width.
        let x1 = min(max(v0, 0), 1000)
        let y1 = min(max(v1, 0), 1000)

        var w: Double
        if v2 > x1 + 1.0 {
            let cornerW = v2 - x1
            // Cross-check against anchor X if provided to prevent accidental huge widths
            if let ax = anchorNorm?.x, ax >= x1 - 5, ax <= v2 + 5 {
                w = cornerW
            } else if v2 > 1000 {
                w = max(0, 1000 - x1)
            } else {
                w = cornerW
            }
        } else {
            w = v2
        }

        // Compute height: native format is y2 > y1, fallback to height if v3 <= y1 (e.g. Qwen's [x1, y1, x2, h] mix!)
        var h: Double
        if v3 > y1 + 1.0 {
            h = v3 - y1
        } else {
            h = v3
        }

        // Clamp within 0...1000 display bounds and reject empty placeholder boxes
        w = min(w, 1000.0 - x1)
        h = min(h, 1000.0 - y1)
        guard w >= 3.0, h >= 3.0 else { return nil }

        let x = quartzBounds.origin.x + CGFloat(x1 / 1000.0) * quartzBounds.width
        let y = quartzBounds.origin.y + CGFloat(y1 / 1000.0) * quartzBounds.height
        let rw = CGFloat(w / 1000.0) * quartzBounds.width
        let rh = CGFloat(h / 1000.0) * quartzBounds.height
        return CGRect(x: x, y: y, width: rw, height: rh)
    }

    /// Convert a global Quartz point to normalized (0...1000) coordinates on this display.
    public func normalizedPoint(fromQuartz point: CGPoint) -> (x: Int, y: Int) {
        guard quartzBounds.width > 0, quartzBounds.height > 0 else { return (0, 0) }
        let nx = Int(((point.x - quartzBounds.origin.x) / quartzBounds.width * 1000.0).rounded())
        let ny = Int(((point.y - quartzBounds.origin.y) / quartzBounds.height * 1000.0).rounded())
        return (min(max(nx, 0), 1000), min(max(ny, 0), 1000))
    }

    /// Convert a global Quartz rect to Qwen4-native normalized corner box [x1, y1, x2, y2] (0...1000).
    public func normalizedBox(fromQuartz rect: CGRect) -> [Int] {
        guard quartzBounds.width > 0, quartzBounds.height > 0 else { return [0, 0, 0, 0] }
        let x1 = Int(((rect.minX - quartzBounds.origin.x) / quartzBounds.width * 1000.0).rounded())
        let y1 = Int(((rect.minY - quartzBounds.origin.y) / quartzBounds.height * 1000.0).rounded())
        let x2 = Int(((rect.maxX - quartzBounds.origin.x) / quartzBounds.width * 1000.0).rounded())
        let y2 = Int(((rect.maxY - quartzBounds.origin.y) / quartzBounds.height * 1000.0).rounded())
        return [
            min(max(x1, 0), 1000),
            min(max(y1, 0), 1000),
            min(max(x2, 0), 1000),
            min(max(y2, 0), 1000),
        ]
    }
}

public struct AXElementInfo: Sendable {
    public let id: String
    public let role: String
    public let title: String
    public let valuePreview: String?
    public let quartzFrame: CGRect
    public let isClickable: Bool
    public let isEditable: Bool
}

public struct AXSnapshot: Sendable {
    public let timestamp: Date
    public let appName: String
    public let pid: pid_t
    public let bundleID: String
    public let windowTitle: String
    public let windowFrame: CGRect?
    public let caretFrame: CGRect?
    public let mousePosition: CGPoint
    public let elements: [AXElementInfo]
    public let captureLatencyMs: Double

    /// Ultra-compact (~3x fewer tokens than JSON) AX summary normalized to 0...1000, ranked by command relevance first.
    public func compactPromptJSON(display: DisplayGeometry, command: String = "", maxElements: Int = 14) -> String {
        let mouseNorm = display.normalizedPoint(fromQuartz: mousePosition)
        var header = "app=\"\(appName)\" win=\"\(windowTitle.prefix(44))\" mouse=[\(mouseNorm.x),\(mouseNorm.y)]"
        if let caret = caretFrame {
            let cb = display.normalizedBox(fromQuartz: caret)
            header += " caret=[\(cb[0]),\(cb[1]),\(cb[2]),\(cb[3])]"
        }

        let stopWords: Set<String> = ["the", "and", "for", "with", "that", "this", "from", "into", "please", "open", "close", "click", "press", "show", "make", "move", "can", "you"]
        let keywords = command.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 3 && !stopWords.contains($0) }

        let visible = elements.filter { display.quartzBounds.intersects($0.quartzFrame) }
        let ordered: [AXElementInfo]
        if !keywords.isEmpty {
            let scored = visible.enumerated().map { idx, el -> (AXElementInfo, Int, Int) in
                let hay = (el.title + " " + (el.valuePreview ?? "")).lowercased()
                var score = 0
                for kw in keywords {
                    if hay.contains(kw) { score += 20 }
                }
                if el.role == "AXRadioButton" || el.role == "AXTab" { score += 3 }
                return (el, score, idx)
            }
            let hits = scored.filter { $0.1 >= 20 }.sorted { ($0.1, -$0.2) > ($1.1, -$1.2) }.map(\.0)
            let hitIDs = Set(hits.map(\.id))
            let rest = scored.filter { !hitIDs.contains($0.0.id) }.sorted { ($0.1, -$0.2) > ($1.1, -$1.2) }.map(\.0)
            ordered = Array((hits + rest).prefix(maxElements))
        } else {
            ordered = Array(visible.prefix(maxElements))
        }

        if ordered.isEmpty { return header }
        let items = ordered.map { el -> String in
            let r = el.role.replacingOccurrences(of: "AX", with: "")
            let t = String(el.title.prefix(34)).replacingOccurrences(of: "\"", with: "'")
            let pt = display.normalizedPoint(fromQuartz: CGPoint(x: el.quartzFrame.midX, y: el.quartzFrame.midY))
            let v = (el.valuePreview?.isEmpty == false) ? "=\(el.valuePreview!.prefix(18))" : ""
            return "\(el.id):\(r)\"\(t)\"\(v)@\(pt.x),\(pt.y)"
        }.joined(separator: "; ")
        return "\(header) | \(items)"
    }
}

public struct ScreenFrameSnapshot: @unchecked Sendable {
    public let id: UInt64
    public let timestamp: Date
    public let display: DisplayGeometry
    public let jpegBase64: String
    public let cgImage: CGImage?
    public let width: Int
    public let height: Int
    public let byteCount: Int
    public let encodeLatencyMs: Double
    public let changedFraction: Double
}

public enum AgentActionKind: String, Codable, Sendable {
    case click
    case doubleClick = "double_click"
    case rightClick = "right_click"
    case middleClick = "middle_click"
    case drag
    case hover
    case point
    case type
    case key
    case scroll
    case windowAction = "window_action"
    case focusApp = "focus_app"
    case waitForChange = "wait_for_change"
    case inspectRegion = "inspect_region"
    case clearRegion = "clear_region"
    case fullScreen = "full_screen"
    case writeNotes = "write_notes"
    case dismissOverlays = "dismiss_overlays"
    case annotate
    case explain
    case wait
    case done

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "-", with: "_")
            .replacingOccurrences(of: " ", with: "_")
        if let exact = AgentActionKind(rawValue: raw) {
            self = exact
            return
        }
        switch raw {
        case "zoom_out", "unzoom", "reset_region", "reset_zoom", "view_window":
            self = .clearRegion
        case "fullscreen", "desktop", "full_desktop":
            self = .fullScreen
        case "save_notes", "update_notes", "append_notes", "scratchpad", "note":
            self = .writeNotes
        case "left_click", "tap", "press_button":
            self = .click
        case "drag_and_drop", "drag_drop", "move_piece":
            self = .drag
        case "press_key", "hotkey", "shortcut", "key_press", "keys":
            self = .key
        case "type_text", "input", "enter_text":
            self = .type
        case "open_app", "switch_app", "launch_app", "activate_app":
            self = .focusApp
        case "move_mouse", "move":
            self = .hover
        case "finish", "complete", "stop":
            self = .done
        default:
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unknown AgentActionKind: \(raw)"
            )
        }
    }
}

public struct AgentDecision: Codable, Sendable {
    public let action: AgentActionKind
    public let done: Bool?
    public let refine: Bool?
    public let target: String?
    public let targetId: String?
    public let app: String?
    public let button: String?         // "left" | "right" | "middle" (for drag)
    public let modifiers: [String]?    // e.g. ["shift"], ["cmd"], ["opt"] (for drag/click)
    public let x: Double?
    public let y: Double?
    public let endX: Double?           // drag destination x (0..1000)
    public let endY: Double?           // drag destination y (0..1000)
    public let box: [Double]?          // [x1, y1, x2, y2] in 0..1000 (for inspect_region / wait_for_change / annotate)
    public let text: String?
    public let key: String?
    public let keys: [String]?         // Chained hotkeys/actions, e.g. ["shift+a", "m", "u"] or ["cmd+t", "type:stripe.com", "return"]
    public let thenKeys: [String]?     // Optional hotkeys fired right after click/focus, e.g. ["cmd+w"]
    public let scrollDirection: String?
    public let scrollDeltaY: Double?
    public let scrollDeltaX: Double?
    public let windowPreset: String?
    public let dismissOverlays: [String]?
    public let speak: String?
    public let explainPrompt: String?
    // Agent Harness v1 fields (long-running state, dynamic reasoning, region zoom, zero-GPU wait)
    public let timeoutSeconds: Double?
    public let stickyRegion: Bool?
    public let clearRegion: Bool?
    public let plan: String?
    public let memory: String?
    public let think: String?          // "fast" | "minimal" | "low" | "medium" | "high" | "max"
    public let append: Bool?           // for write_notes (append vs replace workspace scratchpad)

    public init(
        action: AgentActionKind,
        done: Bool? = nil,
        refine: Bool? = nil,
        target: String? = nil,
        targetId: String? = nil,
        app: String? = nil,
        button: String? = nil,
        modifiers: [String]? = nil,
        x: Double? = nil,
        y: Double? = nil,
        endX: Double? = nil,
        endY: Double? = nil,
        box: [Double]? = nil,
        text: String? = nil,
        key: String? = nil,
        keys: [String]? = nil,
        thenKeys: [String]? = nil,
        scrollDirection: String? = nil,
        scrollDeltaY: Double? = nil,
        scrollDeltaX: Double? = nil,
        windowPreset: String? = nil,
        dismissOverlays: [String]? = nil,
        speak: String? = nil,
        explainPrompt: String? = nil,
        timeoutSeconds: Double? = nil,
        stickyRegion: Bool? = nil,
        clearRegion: Bool? = nil,
        plan: String? = nil,
        memory: String? = nil,
        think: String? = nil,
        append: Bool? = nil
    ) {
        self.action = action
        self.done = done
        self.refine = refine
        self.target = target
        self.targetId = targetId
        self.app = app
        self.button = button
        self.modifiers = modifiers
        self.x = x
        self.y = y
        self.endX = endX
        self.endY = endY
        self.box = box
        self.text = text
        self.key = key
        self.keys = keys
        self.thenKeys = thenKeys
        self.scrollDirection = scrollDirection
        self.scrollDeltaY = scrollDeltaY
        self.scrollDeltaX = scrollDeltaX
        self.windowPreset = windowPreset
        self.dismissOverlays = dismissOverlays
        self.speak = speak
        self.explainPrompt = explainPrompt
        self.timeoutSeconds = timeoutSeconds
        self.stickyRegion = stickyRegion
        self.clearRegion = clearRegion
        self.plan = plan
        self.memory = memory
        self.think = think
        self.append = append
    }

    enum CodingKeys: String, CodingKey {
        case action, done, refine, target
        case targetId = "target_id"
        case app, button, modifiers
        case x, y
        case endX = "end_x"
        case endY = "end_y"
        case box, text, key, keys
        case thenKeys = "then_keys"
        case scrollDirection = "scroll_dir"
        case scrollDeltaY = "scroll_dy"
        case scrollDeltaX = "scroll_dx"
        case windowPreset = "window_preset"
        case dismissOverlays = "dismiss_overlays"
        case speak
        case explainPrompt = "explain_prompt"
        case timeoutSeconds = "timeout_s"
        case stickyRegion = "sticky"
        case clearRegion = "clear_region"
        case plan, memory, think, append
    }
}

public struct OverlayPlanItem: Codable, Sendable {
    public let targetId: String?
    public let x: Double?
    public let y: Double?
    public let box: [Double]?
    public let title: String
    public let body: String

    enum CodingKeys: String, CodingKey {
        case targetId = "target_id"
        case x, y, box, title, body
    }
}

public struct OverlayAnnotation: Identifiable, Sendable {
    public let id: UUID
    public let tag: String
    public let anchorQuartzPoint: CGPoint
    public let highlightQuartzRect: CGRect?
    public let title: String
    public let body: String
    public let sourceBundleID: String?
    public let createdAt: Date
    public let isThinkingPlaceholder: Bool

    public init(
        id: UUID = UUID(),
        tag: String = "n1",
        anchorQuartzPoint: CGPoint,
        highlightQuartzRect: CGRect? = nil,
        title: String,
        body: String,
        sourceBundleID: String? = nil,
        createdAt: Date = Date(),
        isThinkingPlaceholder: Bool = false
    ) {
        self.id = id
        self.tag = tag
        self.anchorQuartzPoint = anchorQuartzPoint
        self.highlightQuartzRect = highlightQuartzRect
        self.title = title
        self.body = body
        self.sourceBundleID = sourceBundleID
        self.createdAt = createdAt
        self.isThinkingPlaceholder = isThinkingPlaceholder
    }
}

public enum AgentMode: String, Sendable {
    case idle = "IDLE"
    case prewarming = "PRE-WARMING"
    case thinkingFast = "TIER 1 REFLEX"
    case thinkingDeep = "TIER 2 THINK"
    case multiStep = "TIER 2/3 GOAL"
    case acting = "GLIDING"
    case paused = "PAUSED"
    case humanOverride = "HUMAN TAKEOVER"
    case aborted = "STOPPED (ESC×2)"
    case error = "ERROR"
}

public struct LatencyMetrics: Sendable {
    public var ttftMs: Double = 0
    public var totalMs: Double = 0
    public var promptEvalMs: Double = 0
    public var promptTokens: Int = 0
    public var decodeTokens: Int = 0
    public var decodeTokPerSec: Double = 0
    public var thinkingChars: Int = 0
    public var usedVisionCache: Bool = false
}

public struct TelemetryState: Sendable {
    public var mode: AgentMode = .idle
    public var cacheStatus: String = "COLD"
    public var lastPrewarmMs: Double = 0
    public var lastAXMs: Double = 0
    public var lastOCRCount: Int = 0
    public var lastLayoutMs: Double = 0
    public var clefStatus: String = ""
    public var lastSys1: LatencyMetrics?
    public var lastSys2: LatencyMetrics?
    public var statusMessage: String = "Ready · ⌥Space type · ⌥⇧V voice"
    public var dryRunMode: Bool = false
    public var screenRecordingGranted: Bool = false
    public var accessibilityGranted: Bool = false
    public var voiceActive: Bool = false
    public var voiceListening: Bool = false
    public var voiceTranscript: String = ""
}
