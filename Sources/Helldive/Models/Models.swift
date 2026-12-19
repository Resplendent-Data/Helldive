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

    /// Convert model-space width/height (`0..IMG_W, 0..IMG_H`, or `0..1` fractions, or `0..1000` fallback) to Quartz points.
    public func quartzSize(fromModelWidth mw: Double, height mh: Double) -> CGSize {
        if mw > 0, mw <= 1.0, mh > 0, mh <= 1.0 {
            return CGSize(
                width: CGFloat(mw) * quartzBounds.width,
                height: CGFloat(mh) * quartzBounds.height
            )
        }
        if let imgSz = imagePixelSize, imgSz.width > 1, imgSz.height > 1 {
            return CGSize(
                width: CGFloat(mw / Double(imgSz.width)) * quartzBounds.width,
                height: CGFloat(mh / Double(imgSz.height)) * quartzBounds.height
            )
        }
        return CGSize(
            width: CGFloat(mw / 1000.0) * quartzBounds.width,
            height: CGFloat(mh / 1000.0) * quartzBounds.height
        )
    }

    /// Convert a model-space radius into isotropic Quartz points (keeps circles circular across aspect ratios).
    public func quartzRadius(fromModelRadius r: Double) -> CGFloat {
        guard r > 0 else { return 0 }
        if r <= 1.0 {
            return CGFloat(r) * min(quartzBounds.width, quartzBounds.height)
        }
        if let imgSz = imagePixelSize, imgSz.width > 1, imgSz.height > 1 {
            let sx = quartzBounds.width / imgSz.width
            let sy = quartzBounds.height / imgSz.height
            return CGFloat(r) * ((sx + sy) * 0.5)
        }
        return CGFloat(r / 1000.0) * min(quartzBounds.width, quartzBounds.height)
    }

    /// Convert an array of model-space `[x, y]` coordinate pairs to global Quartz points.
    public func quartzPoints(fromModelPoints pts: [[Double]]) -> [CGPoint] {
        pts.compactMap { pair in
            guard pair.count >= 2 else { return nil }
            return quartzPoint(fromModelX: pair[0], y: pair[1])
        }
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

public enum OverlayDrawingKind: String, Codable, Sendable {
    case circle
    case ellipse
    case rect
    case highlight
    case arrow
    case line
    case path

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        if let parsed = Self.parse(raw) {
            self = parsed
            return
        }
        throw DecodingError.dataCorruptedError(
            in: container,
            debugDescription: "Unknown OverlayDrawingKind: \(raw)"
        )
    }

    public static func parse(_ raw: String) -> OverlayDrawingKind? {
        let norm = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "-", with: "_")
            .replacingOccurrences(of: " ", with: "_")
        if let exact = OverlayDrawingKind(rawValue: norm) {
            return exact
        }
        switch norm {
        case "ring", "draw_circle":
            return .circle
        case "oval", "draw_ellipse":
            return .ellipse
        case "rectangle", "box", "rounded_rect", "rounded_box", "frame", "brackets", "viewfinder", "draw_rect", "draw_box":
            return .rect
        case "marker", "highlighter", "text_highlight", "band", "draw_highlight":
            return .highlight
        case "pointer", "vector", "draw_arrow":
            return .arrow
        case "segment", "rule", "divider", "draw_line":
            return .line
        case "freehand", "pen", "stroke", "polyline", "scribble", "curve", "freeform", "draw_path", "draw_freehand", "sketch":
            return .path
        default:
            return nil
        }
    }
}

private struct FlexibleXYObj: Decodable {
    let x: Double
    let y: Double
}

private func firstPresent<T>(_ values: T?...) -> T? {
    for v in values {
        if let v { return v }
    }
    return nil
}

/// Decodes a Double even when a model occasionally quotes numeric coordinates as strings (e.g. `{"x":"250","y":78}`).
private func decodeFlexibleDouble<K: CodingKey>(from container: KeyedDecodingContainer<K>, key: K) -> Double? {
    if let d = try? container.decodeIfPresent(Double.self, forKey: key) {
        return d
    }
    if let s = try? container.decodeIfPresent(String.self, forKey: key) {
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if let d = Double(trimmed) { return d }
    }
    return nil
}

/// Decodes a `[String]` array even if a model emitted a single string OR a stringified/malformed JSON array
/// (e.g. `keys: "[\"cmd+a\", \"type:hello\"],\n\"speak\": \"...\""` from broken tool-call arguments).
private func decodeFlexibleStringArray<K: CodingKey>(from container: KeyedDecodingContainer<K>, key: K) -> [String]? {
    if let arr = try? container.decodeIfPresent([String].self, forKey: key) {
        return arr
    }
    guard let raw = try? container.decodeIfPresent(String.self, forKey: key) else { return nil }
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    if let parsed = extractLeadingJSONStringArray(from: trimmed) {
        return parsed
    }
    return [trimmed]
}

/// Extracts and decodes the first balanced `[...]` JSON string array from a stringified array payload,
/// ignoring any stray trailing text (such as `,\n"speak": "..."`).
private func extractLeadingJSONStringArray(from text: String) -> [String]? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.hasPrefix("[") else { return nil }
    var depth = 0
    var inString = false
    var escaped = false
    var endIdx: String.Index?

    var idx = trimmed.startIndex
    while idx < trimmed.endIndex {
        let ch = trimmed[idx]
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
            } else if ch == "[" {
                depth += 1
            } else if ch == "]" {
                depth -= 1
                if depth == 0 {
                    endIdx = idx
                    break
                }
            }
        }
        idx = trimmed.index(after: idx)
    }
    guard let close = endIdx,
          let data = String(trimmed[trimmed.startIndex...close]).data(using: .utf8),
          let decoded = try? JSONDecoder().decode([String].self, from: data),
          !decoded.isEmpty else {
        return nil
    }
    return decoded
}

/// Decodes a `[Double]` array even if any elements were emitted as numeric strings (e.g. `["10","20","30","40"]`).
private func decodeFlexibleDoubleArray<K: CodingKey>(from container: KeyedDecodingContainer<K>, key: K) -> [Double]? {
    if let arr = try? container.decodeIfPresent([Double].self, forKey: key) {
        return arr
    }
    if let strs = try? container.decodeIfPresent([String].self, forKey: key) {
        let parsed = strs.compactMap { Double($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return parsed.count == strs.count && !parsed.isEmpty ? parsed : nil
    }
    return nil
}

/// Decodes point lists flexibly whether the VLM emits `[[x, y], ...]`, `[{"x": ..., "y": ...}, ...]`, or flat `[x1, y1, x2, y2, ...]`.
private func decodeFlexiblePoints<K: CodingKey>(from container: KeyedDecodingContainer<K>, key: K) -> [[Double]]? {
    if let nested = try? container.decodeIfPresent([[Double]].self, forKey: key) {
        let valid = nested.filter { $0.count >= 2 }
        return valid.isEmpty ? nil : valid
    }
    if let objs = try? container.decodeIfPresent([FlexibleXYObj].self, forKey: key) {
        let pairs = objs.map { [$0.x, $0.y] }
        return pairs.isEmpty ? nil : pairs
    }
    if let flat = try? container.decodeIfPresent([Double].self, forKey: key), flat.count >= 4 {
        var pairs: [[Double]] = []
        var i = 0
        while i + 1 < flat.count {
            pairs.append([flat[i], flat[i + 1]])
            i += 2
        }
        return pairs.isEmpty ? nil : pairs
    }
    return nil
}

/// Model-facing specification for one visual drawing primitive in image-pixel coordinates.
public struct DrawShapeSpec: Codable, Sendable {
    public let shape: OverlayDrawingKind?
    public let tag: String?
    public let target: String?
    public let x: Double?
    public let y: Double?
    public let endX: Double?
    public let endY: Double?
    public let radius: Double?
    public let rx: Double?
    public let ry: Double?
    public let width: Double?
    public let height: Double?
    public let box: [Double]?
    public let points: [[Double]]?
    public let color: String?
    public let strokeWidth: Double?
    public let cornerRadius: Double?
    public let filled: Bool?
    public let dashed: Bool?
    public let closed: Bool?
    public let brackets: Bool?
    public let label: String?
    public let durationSeconds: Double?

    public init(
        shape: OverlayDrawingKind? = nil,
        tag: String? = nil,
        target: String? = nil,
        x: Double? = nil,
        y: Double? = nil,
        endX: Double? = nil,
        endY: Double? = nil,
        radius: Double? = nil,
        rx: Double? = nil,
        ry: Double? = nil,
        width: Double? = nil,
        height: Double? = nil,
        box: [Double]? = nil,
        points: [[Double]]? = nil,
        color: String? = nil,
        strokeWidth: Double? = nil,
        cornerRadius: Double? = nil,
        filled: Bool? = nil,
        dashed: Bool? = nil,
        closed: Bool? = nil,
        brackets: Bool? = nil,
        label: String? = nil,
        durationSeconds: Double? = nil
    ) {
        self.shape = shape
        self.tag = tag
        self.target = target
        self.x = x
        self.y = y
        self.endX = endX
        self.endY = endY
        self.radius = radius
        self.rx = rx
        self.ry = ry
        self.width = width
        self.height = height
        self.box = box
        self.points = points
        self.color = color
        self.strokeWidth = strokeWidth
        self.cornerRadius = cornerRadius
        self.filled = filled
        self.dashed = dashed
        self.closed = closed
        self.brackets = brackets
        self.label = label
        self.durationSeconds = durationSeconds
    }

    enum CodingKeys: String, CodingKey {
        case shape, tag, target, x, y
        case endX = "end_x"
        case endY = "end_y"
        case radius, rx, ry, width, height, box, points, color
        case strokeWidth = "stroke_width"
        case cornerRadius = "corner_radius"
        case filled, dashed, closed, brackets, label
        case durationSeconds = "duration_s"
    }

    private enum AliasKeys: String, CodingKey {
        case type, kind
        case cx, cy, x1, y1, start_x, start_y, center, from, start
        case x2, y2, to_x, to_y, to, end
        case r, radius_x, radius_y, w, h
        case rect, bounds, bbox
        case path, stroke
        case line_width, thickness, fill
        case text, title
        case duration, ttl_s, fade_after_s
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let a = try decoder.container(keyedBy: AliasKeys.self)

        let rawShapeStr: String? = firstPresent(
            try? c.decodeIfPresent(String.self, forKey: .shape),
            try? a.decodeIfPresent(String.self, forKey: .type),
            try? a.decodeIfPresent(String.self, forKey: .kind)
        )
        self.shape = rawShapeStr.flatMap(OverlayDrawingKind.parse)

        self.tag = try c.decodeIfPresent(String.self, forKey: .tag)
        self.target = try c.decodeIfPresent(String.self, forKey: .target)

        let fromPair: [Double]? = firstPresent(
            decodeFlexibleDoubleArray(from: a, key: .from),
            decodeFlexibleDoubleArray(from: a, key: .start),
            decodeFlexibleDoubleArray(from: a, key: .center)
        )
        let toPair: [Double]? = firstPresent(
            decodeFlexibleDoubleArray(from: a, key: .to),
            decodeFlexibleDoubleArray(from: a, key: .end)
        )
        let fromX: Double? = (fromPair != nil && fromPair!.count >= 2) ? fromPair![0] : nil
        let fromY: Double? = (fromPair != nil && fromPair!.count >= 2) ? fromPair![1] : nil
        let toX: Double? = (toPair != nil && toPair!.count >= 2) ? toPair![0] : nil
        let toY: Double? = (toPair != nil && toPair!.count >= 2) ? toPair![1] : nil

        self.x = firstPresent(
            decodeFlexibleDouble(from: c, key: .x),
            decodeFlexibleDouble(from: a, key: .cx),
            decodeFlexibleDouble(from: a, key: .x1),
            decodeFlexibleDouble(from: a, key: .start_x),
            fromX
        )
        self.y = firstPresent(
            decodeFlexibleDouble(from: c, key: .y),
            decodeFlexibleDouble(from: a, key: .cy),
            decodeFlexibleDouble(from: a, key: .y1),
            decodeFlexibleDouble(from: a, key: .start_y),
            fromY
        )
        self.endX = firstPresent(
            decodeFlexibleDouble(from: c, key: .endX),
            decodeFlexibleDouble(from: a, key: .x2),
            decodeFlexibleDouble(from: a, key: .to_x),
            toX
        )
        self.endY = firstPresent(
            decodeFlexibleDouble(from: c, key: .endY),
            decodeFlexibleDouble(from: a, key: .y2),
            decodeFlexibleDouble(from: a, key: .to_y),
            toY
        )

        self.radius = firstPresent(
            decodeFlexibleDouble(from: c, key: .radius),
            decodeFlexibleDouble(from: a, key: .r)
        )
        self.rx = firstPresent(
            decodeFlexibleDouble(from: c, key: .rx),
            decodeFlexibleDouble(from: a, key: .radius_x)
        )
        self.ry = firstPresent(
            decodeFlexibleDouble(from: c, key: .ry),
            decodeFlexibleDouble(from: a, key: .radius_y)
        )
        self.width = firstPresent(
            decodeFlexibleDouble(from: c, key: .width),
            decodeFlexibleDouble(from: a, key: .w)
        )
        self.height = firstPresent(
            decodeFlexibleDouble(from: c, key: .height),
            decodeFlexibleDouble(from: a, key: .h)
        )

        self.box = firstPresent(
            decodeFlexibleDoubleArray(from: c, key: .box),
            decodeFlexibleDoubleArray(from: a, key: .rect),
            decodeFlexibleDoubleArray(from: a, key: .bounds),
            decodeFlexibleDoubleArray(from: a, key: .bbox)
        )

        self.points = firstPresent(
            decodeFlexiblePoints(from: c, key: .points),
            decodeFlexiblePoints(from: a, key: .path),
            decodeFlexiblePoints(from: a, key: .stroke)
        )

        self.color = try? c.decodeIfPresent(String.self, forKey: .color)
        self.strokeWidth = firstPresent(
            try? c.decodeIfPresent(Double.self, forKey: .strokeWidth),
            try? a.decodeIfPresent(Double.self, forKey: .line_width),
            try? a.decodeIfPresent(Double.self, forKey: .thickness)
        )
        self.cornerRadius = try? c.decodeIfPresent(Double.self, forKey: .cornerRadius)
        self.filled = firstPresent(
            try? c.decodeIfPresent(Bool.self, forKey: .filled),
            try? a.decodeIfPresent(Bool.self, forKey: .fill)
        )
        self.dashed = try? c.decodeIfPresent(Bool.self, forKey: .dashed)
        self.closed = try? c.decodeIfPresent(Bool.self, forKey: .closed)
        self.brackets = try? c.decodeIfPresent(Bool.self, forKey: .brackets)
        self.label = firstPresent(
            try? c.decodeIfPresent(String.self, forKey: .label),
            try? a.decodeIfPresent(String.self, forKey: .text),
            try? a.decodeIfPresent(String.self, forKey: .title)
        )
        self.durationSeconds = firstPresent(
            try? c.decodeIfPresent(Double.self, forKey: .durationSeconds),
            try? a.decodeIfPresent(Double.self, forKey: .duration),
            try? a.decodeIfPresent(Double.self, forKey: .ttl_s),
            try? a.decodeIfPresent(Double.self, forKey: .fade_after_s)
        )
    }

    /// Infer the most natural drawing primitive when `shape` was omitted.
    public func inferredKind() -> OverlayDrawingKind {
        if let s = shape { return s }
        if let pts = points, pts.count >= 3 { return .path }
        if rx != nil || ry != nil { return .ellipse }
        if radius != nil { return .circle }
        if endX != nil && endY != nil { return .arrow }
        if let pts = points, pts.count == 2 { return .arrow }
        if box != nil || (width != nil && height != nil) { return .rect }
        return .circle
    }
}

/// Resolved, global-Quartz drawing primitive ready for OverlayCanvasView rendering and lifecycle fade-out.
public struct OverlayDrawing: Identifiable, Sendable {
    public let id: UUID
    public let tag: String
    public let kind: OverlayDrawingKind
    public let quartzRect: CGRect?
    public let centerQuartz: CGPoint?
    public let radiusX: CGFloat
    public let radiusY: CGFloat
    public let startQuartz: CGPoint?
    public let endQuartz: CGPoint?
    public let pointsQuartz: [CGPoint]
    public let colorName: String
    public let strokeWidth: CGFloat
    public let cornerRadius: CGFloat
    public let filled: Bool
    public let dashed: Bool
    public let closed: Bool
    public let brackets: Bool
    public let label: String?
    public let sourceBundleID: String?
    public let createdAt: CFAbsoluteTime
    /// Duration in seconds before full fade-out completes; `nil` means persistent until explicitly cleared.
    public let duration: TimeInterval?

    public init(
        id: UUID = UUID(),
        tag: String = "d1",
        kind: OverlayDrawingKind,
        quartzRect: CGRect? = nil,
        centerQuartz: CGPoint? = nil,
        radiusX: CGFloat = 0,
        radiusY: CGFloat = 0,
        startQuartz: CGPoint? = nil,
        endQuartz: CGPoint? = nil,
        pointsQuartz: [CGPoint] = [],
        colorName: String = "violet",
        strokeWidth: CGFloat = 2.6,
        cornerRadius: CGFloat = 7.0,
        filled: Bool = false,
        dashed: Bool = false,
        closed: Bool = false,
        brackets: Bool = false,
        label: String? = nil,
        sourceBundleID: String? = nil,
        createdAt: CFAbsoluteTime = CFAbsoluteTimeGetCurrent(),
        duration: TimeInterval? = 12.0
    ) {
        self.id = id
        self.tag = tag
        self.kind = kind
        self.quartzRect = quartzRect
        self.centerQuartz = centerQuartz
        self.radiusX = radiusX
        self.radiusY = radiusY
        self.startQuartz = startQuartz
        self.endQuartz = endQuartz
        self.pointsQuartz = pointsQuartz
        self.colorName = colorName
        self.strokeWidth = strokeWidth
        self.cornerRadius = cornerRadius
        self.filled = filled
        self.dashed = dashed
        self.closed = closed
        self.brackets = brackets
        self.label = label
        self.sourceBundleID = sourceBundleID
        self.createdAt = createdAt
        self.duration = (duration != nil && duration! > 0) ? duration : nil
    }

    /// Global Quartz bounding rectangle enclosing the shape (including stroke margin & optional label tag).
    public var boundingQuartzRect: CGRect {
        let base: CGRect
        switch kind {
        case .circle, .ellipse:
            if let r = quartzRect, r.width > 1, r.height > 1 {
                base = r
            } else if let c = centerQuartz {
                let rx = max(radiusX, 6)
                let ry = max(radiusY > 0 ? radiusY : radiusX, 6)
                base = CGRect(x: c.x - rx, y: c.y - ry, width: rx * 2, height: ry * 2)
            } else {
                base = .zero
            }
        case .rect, .highlight:
            base = quartzRect ?? .zero
        case .arrow, .line:
            if pointsQuartz.count >= 2 {
                base = Self.boundsOf(pointsQuartz)
            } else if let s = startQuartz, let e = endQuartz {
                base = CGRect(
                    x: min(s.x, e.x),
                    y: min(s.y, e.y),
                    width: abs(e.x - s.x),
                    height: abs(e.y - s.y)
                )
            } else {
                base = .zero
            }
        case .path:
            base = Self.boundsOf(pointsQuartz)
        }
        let pad = max(24.0, strokeWidth * 3.0 + 16.0)
        let extraTop: CGFloat = (label?.isEmpty == false) ? 34.0 : 0.0
        return CGRect(
            x: base.minX - pad,
            y: base.minY - pad - extraTop,
            width: base.width + pad * 2 + ((label?.isEmpty == false) ? 140.0 : 0.0),
            height: base.height + pad * 2 + extraTop
        )
    }

    private static func boundsOf(_ pts: [CGPoint]) -> CGRect {
        guard let first = pts.first else { return .zero }
        var minX = first.x, maxX = first.x
        var minY = first.y, maxY = first.y
        for p in pts.dropFirst() {
            minX = min(minX, p.x); maxX = max(maxX, p.x)
            minY = min(minY, p.y); maxY = max(maxY, p.y)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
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
    case quitApp = "quit_app"
    case waitForChange = "wait_for_change"
    case inspectRegion = "inspect_region"
    case clearRegion = "clear_region"
    case fullScreen = "full_screen"
    case writeNotes = "write_notes"
    case draw
    case clearDrawings = "clear_drawings"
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
        case "draw_shape", "draw_shapes", "draw_circle", "draw_ellipse", "draw_rect", "draw_box",
             "draw_highlight", "highlight", "draw_arrow", "arrow", "draw_line", "draw_path",
             "draw_freehand", "sketch", "markup", "circle", "box":
            self = .draw
        case "clear_draw", "clear_shapes", "clear_markup", "erase", "erase_drawings", "remove_drawings":
            self = .clearDrawings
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
        case "quit", "close_app", "kill_app", "terminate_app", "quit_apps", "close_apps":
            self = .quitApp
        case "sleep", "timer", "wake_timer", "set_timer", "delay", "wait_timer":
            self = .wait
        case "wait_change", "watch":
            self = .waitForChange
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
    public let apps: [String]?
    public let button: String?         // "left" | "right" | "middle" (for drag)
    public let modifiers: [String]?    // e.g. ["shift"], ["cmd"], ["opt"] (for drag/click)
    public let x: Double?
    public let y: Double?
    public let endX: Double?           // drag / arrow / line destination x
    public let endY: Double?           // drag / arrow / line destination y
    public let box: [Double]?          // [x1, y1, x2, y2] (for inspect_region / wait_for_change / annotate / draw)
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
    // Agent Harness v1 fields (long-running state, dynamic reasoning, region zoom, zero-GPU wait / wake-up timer)
    public let timeoutSeconds: Double?
    public let wakeOnChange: Bool?
    public let stickyRegion: Bool?
    public let clearRegion: Bool?
    public let plan: String?
    public let memory: String?
    public let think: String?          // "fast" | "minimal" | "low" | "medium" | "high" | "max"
    public let append: Bool?           // for write_notes (append vs replace workspace scratchpad)
    // Visual drawing overlay fields (`draw` / `clear_drawings`)
    public let shape: OverlayDrawingKind?
    public let shapes: [DrawShapeSpec]?
    public let radius: Double?
    public let rx: Double?
    public let ry: Double?
    public let width: Double?
    public let height: Double?
    public let points: [[Double]]?
    public let color: String?
    public let strokeWidth: Double?
    public let cornerRadius: Double?
    public let filled: Bool?
    public let dashed: Bool?
    public let closed: Bool?
    public let brackets: Bool?
    public let label: String?
    public let durationSeconds: Double?
    public let clearExisting: Bool?
    public let tag: String?

    public init(
        action: AgentActionKind,
        done: Bool? = nil,
        refine: Bool? = nil,
        target: String? = nil,
        targetId: String? = nil,
        app: String? = nil,
        apps: [String]? = nil,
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
        wakeOnChange: Bool? = nil,
        stickyRegion: Bool? = nil,
        clearRegion: Bool? = nil,
        plan: String? = nil,
        memory: String? = nil,
        think: String? = nil,
        append: Bool? = nil,
        shape: OverlayDrawingKind? = nil,
        shapes: [DrawShapeSpec]? = nil,
        radius: Double? = nil,
        rx: Double? = nil,
        ry: Double? = nil,
        width: Double? = nil,
        height: Double? = nil,
        points: [[Double]]? = nil,
        color: String? = nil,
        strokeWidth: Double? = nil,
        cornerRadius: Double? = nil,
        filled: Bool? = nil,
        dashed: Bool? = nil,
        closed: Bool? = nil,
        brackets: Bool? = nil,
        label: String? = nil,
        durationSeconds: Double? = nil,
        clearExisting: Bool? = nil,
        tag: String? = nil
    ) {
        self.action = action
        self.done = done
        self.refine = refine
        self.target = target
        self.targetId = targetId
        self.app = app
        self.apps = apps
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
        self.wakeOnChange = wakeOnChange
        self.stickyRegion = stickyRegion
        self.clearRegion = clearRegion
        self.plan = plan
        self.memory = memory
        self.think = think
        self.append = append
        self.shape = shape
        self.shapes = shapes
        self.radius = radius
        self.rx = rx
        self.ry = ry
        self.width = width
        self.height = height
        self.points = points
        self.color = color
        self.strokeWidth = strokeWidth
        self.cornerRadius = cornerRadius
        self.filled = filled
        self.dashed = dashed
        self.closed = closed
        self.brackets = brackets
        self.label = label
        self.durationSeconds = durationSeconds
        self.clearExisting = clearExisting
        self.tag = tag
    }

    enum CodingKeys: String, CodingKey {
        case action, done, refine, target
        case targetId = "target_id"
        case app, apps, button, modifiers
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
        case wakeOnChange = "wake_on_change"
        case stickyRegion = "sticky"
        case clearRegion = "clear_region"
        case plan, memory, think, append
        case shape, shapes, radius, rx, ry, width, height, points, color
        case strokeWidth = "stroke_width"
        case cornerRadius = "corner_radius"
        case filled, dashed, closed, brackets, label
        case durationSeconds = "duration_s"
        case clearExisting = "clear_existing"
        case tag
    }

    private enum ExtraKeys: String, CodingKey {
        case type, kind, r, radius_x, radius_y, w, h
        case cx, cy, x1, y1, x2, y2, from, to, start, end, center
        case rect, bounds, bbox, path, stroke
        case line_width, thickness, fill, duration, ttl_s, fade_after_s, replace, tags
        case seconds, wait_s, delay_s, timeout, sec, secs
        case until_change, early_wake
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let e = try decoder.container(keyedBy: ExtraKeys.self)

        let rawActionStr = try? c.decodeIfPresent(String.self, forKey: .action)
        let decodedAction = try? c.decodeIfPresent(AgentActionKind.self, forKey: .action)
        self.done = try? c.decodeIfPresent(Bool.self, forKey: .done)
        self.refine = try? c.decodeIfPresent(Bool.self, forKey: .refine)
        self.target = try? c.decodeIfPresent(String.self, forKey: .target)
        self.targetId = try? c.decodeIfPresent(String.self, forKey: .targetId)
        self.app = try? c.decodeIfPresent(String.self, forKey: .app)
        self.apps = decodeFlexibleStringArray(from: c, key: .apps)
        self.button = try? c.decodeIfPresent(String.self, forKey: .button)
        self.modifiers = decodeFlexibleStringArray(from: c, key: .modifiers)

        let fromPair: [Double]? = firstPresent(
            decodeFlexibleDoubleArray(from: e, key: .from),
            decodeFlexibleDoubleArray(from: e, key: .start),
            decodeFlexibleDoubleArray(from: e, key: .center)
        )
        let toPair: [Double]? = firstPresent(
            decodeFlexibleDoubleArray(from: e, key: .to),
            decodeFlexibleDoubleArray(from: e, key: .end)
        )
        let fromX: Double? = (fromPair != nil && fromPair!.count >= 2) ? fromPair![0] : nil
        let fromY: Double? = (fromPair != nil && fromPair!.count >= 2) ? fromPair![1] : nil
        let toX: Double? = (toPair != nil && toPair!.count >= 2) ? toPair![0] : nil
        let toY: Double? = (toPair != nil && toPair!.count >= 2) ? toPair![1] : nil

        self.x = firstPresent(
            decodeFlexibleDouble(from: c, key: .x),
            decodeFlexibleDouble(from: e, key: .cx),
            decodeFlexibleDouble(from: e, key: .x1),
            fromX
        )
        self.y = firstPresent(
            decodeFlexibleDouble(from: c, key: .y),
            decodeFlexibleDouble(from: e, key: .cy),
            decodeFlexibleDouble(from: e, key: .y1),
            fromY
        )
        self.endX = firstPresent(
            decodeFlexibleDouble(from: c, key: .endX),
            decodeFlexibleDouble(from: e, key: .x2),
            toX
        )
        self.endY = firstPresent(
            decodeFlexibleDouble(from: c, key: .endY),
            decodeFlexibleDouble(from: e, key: .y2),
            toY
        )

        self.box = firstPresent(
            decodeFlexibleDoubleArray(from: c, key: .box),
            decodeFlexibleDoubleArray(from: e, key: .rect),
            decodeFlexibleDoubleArray(from: e, key: .bounds),
            decodeFlexibleDoubleArray(from: e, key: .bbox)
        )

        self.text = try? c.decodeIfPresent(String.self, forKey: .text)
        self.key = try? c.decodeIfPresent(String.self, forKey: .key)
        self.keys = decodeFlexibleStringArray(from: c, key: .keys)
        self.thenKeys = decodeFlexibleStringArray(from: c, key: .thenKeys)
        self.scrollDirection = try? c.decodeIfPresent(String.self, forKey: .scrollDirection)
        self.scrollDeltaY = decodeFlexibleDouble(from: c, key: .scrollDeltaY)
        self.scrollDeltaX = decodeFlexibleDouble(from: c, key: .scrollDeltaX)
        self.windowPreset = try? c.decodeIfPresent(String.self, forKey: .windowPreset)
        self.dismissOverlays = firstPresent(
            decodeFlexibleStringArray(from: c, key: .dismissOverlays),
            try? e.decodeIfPresent([String].self, forKey: .tags)
        )
        self.speak = try? c.decodeIfPresent(String.self, forKey: .speak)
        self.explainPrompt = try? c.decodeIfPresent(String.self, forKey: .explainPrompt)
        self.timeoutSeconds = firstPresent(
            decodeFlexibleDouble(from: c, key: .timeoutSeconds),
            decodeFlexibleDouble(from: e, key: .seconds),
            decodeFlexibleDouble(from: e, key: .wait_s),
            decodeFlexibleDouble(from: e, key: .delay_s),
            decodeFlexibleDouble(from: e, key: .timeout),
            decodeFlexibleDouble(from: e, key: .sec),
            decodeFlexibleDouble(from: e, key: .secs)
        )
        self.wakeOnChange = firstPresent(
            try? c.decodeIfPresent(Bool.self, forKey: .wakeOnChange),
            try? e.decodeIfPresent(Bool.self, forKey: .until_change),
            try? e.decodeIfPresent(Bool.self, forKey: .early_wake)
        )
        self.stickyRegion = try? c.decodeIfPresent(Bool.self, forKey: .stickyRegion)
        if let crBool = try? c.decodeIfPresent(Bool.self, forKey: .clearRegion) {
            self.clearRegion = crBool
        } else if c.contains(.clearRegion) {
            // Gracefully accept `{"action":"clear_region","clear_region":{}}` without throwing typeMismatch
            self.clearRegion = true
        } else {
            self.clearRegion = nil
        }
        self.plan = try? c.decodeIfPresent(String.self, forKey: .plan)
        self.memory = try? c.decodeIfPresent(String.self, forKey: .memory)
        self.think = try? c.decodeIfPresent(String.self, forKey: .think)
        self.append = try? c.decodeIfPresent(Bool.self, forKey: .append)

        let explicitShapeStr: String? = firstPresent(
            try? c.decodeIfPresent(String.self, forKey: .shape),
            try? e.decodeIfPresent(String.self, forKey: .type),
            try? e.decodeIfPresent(String.self, forKey: .kind)
        )
        self.shape = explicitShapeStr.flatMap(OverlayDrawingKind.parse)
            ?? rawActionStr.flatMap(OverlayDrawingKind.parse)
        self.shapes = try? c.decodeIfPresent([DrawShapeSpec].self, forKey: .shapes)
        self.radius = firstPresent(
            try? c.decodeIfPresent(Double.self, forKey: .radius),
            try? e.decodeIfPresent(Double.self, forKey: .r)
        )
        self.rx = firstPresent(
            try? c.decodeIfPresent(Double.self, forKey: .rx),
            try? e.decodeIfPresent(Double.self, forKey: .radius_x)
        )
        self.ry = firstPresent(
            try? c.decodeIfPresent(Double.self, forKey: .ry),
            try? e.decodeIfPresent(Double.self, forKey: .radius_y)
        )
        self.width = firstPresent(
            try? c.decodeIfPresent(Double.self, forKey: .width),
            try? e.decodeIfPresent(Double.self, forKey: .w)
        )
        self.height = firstPresent(
            try? c.decodeIfPresent(Double.self, forKey: .height),
            try? e.decodeIfPresent(Double.self, forKey: .h)
        )
        self.points = firstPresent(
            decodeFlexiblePoints(from: c, key: .points),
            decodeFlexiblePoints(from: e, key: .path),
            decodeFlexiblePoints(from: e, key: .stroke)
        )
        self.color = try? c.decodeIfPresent(String.self, forKey: .color)
        self.strokeWidth = firstPresent(
            try? c.decodeIfPresent(Double.self, forKey: .strokeWidth),
            try? e.decodeIfPresent(Double.self, forKey: .line_width),
            try? e.decodeIfPresent(Double.self, forKey: .thickness)
        )
        self.cornerRadius = try? c.decodeIfPresent(Double.self, forKey: .cornerRadius)
        self.filled = firstPresent(
            try? c.decodeIfPresent(Bool.self, forKey: .filled),
            try? e.decodeIfPresent(Bool.self, forKey: .fill)
        )
        self.dashed = try? c.decodeIfPresent(Bool.self, forKey: .dashed)
        self.closed = try? c.decodeIfPresent(Bool.self, forKey: .closed)
        self.brackets = try? c.decodeIfPresent(Bool.self, forKey: .brackets)
        self.label = try? c.decodeIfPresent(String.self, forKey: .label)
        self.durationSeconds = firstPresent(
            try? c.decodeIfPresent(Double.self, forKey: .durationSeconds),
            try? e.decodeIfPresent(Double.self, forKey: .duration),
            try? e.decodeIfPresent(Double.self, forKey: .ttl_s),
            try? e.decodeIfPresent(Double.self, forKey: .fade_after_s)
        )
        self.clearExisting = firstPresent(
            try? c.decodeIfPresent(Bool.self, forKey: .clearExisting),
            try? e.decodeIfPresent(Bool.self, forKey: .replace)
        )
        self.tag = try? c.decodeIfPresent(String.self, forKey: .tag)

        if let explicitAction = decodedAction {
            self.action = explicitAction
        } else if self.shapes != nil || self.shape != nil || self.points != nil || self.radius != nil || self.rx != nil || self.ry != nil {
            self.action = .draw
        } else if let a = self.apps, !a.isEmpty {
            self.action = .quitApp
        } else if self.app != nil {
            self.action = .focusApp
        } else if self.keys != nil || self.key != nil {
            self.action = .key
        } else if self.endX != nil && self.endY != nil {
            self.action = .drag
        } else if self.scrollDirection != nil || self.scrollDeltaY != nil || self.scrollDeltaX != nil {
            self.action = .scroll
        } else if self.windowPreset != nil {
            self.action = .windowAction
        } else if self.timeoutSeconds != nil {
            self.action = (self.box != nil || self.wakeOnChange == true) ? .waitForChange : .wait
        } else if self.clearRegion == true {
            self.action = .clearRegion
        } else if self.x != nil && self.y != nil {
            if self.text != nil {
                let looksLikeAnnotate = (self.durationSeconds != nil || self.box != nil || self.tag != nil)
                    || (self.done == true && self.thenKeys == nil && self.target == nil)
                self.action = looksLikeAnnotate ? .annotate : .type
            } else {
                self.action = .click
            }
        } else if self.text != nil {
            self.action = .type
        } else if self.done == true {
            self.action = .done
        } else {
            throw DecodingError.keyNotFound(
                CodingKeys.action,
                DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "Missing action and could not infer action from fields")
            )
        }
    }

    /// Returns the list of drawing specs from either batch `shapes: [...]` or top-level single-shape fields.
    public func resolvedDrawSpecs() -> [DrawShapeSpec] {
        if let batch = shapes, !batch.isEmpty {
            return batch.map { item in
                DrawShapeSpec(
                    shape: item.shape ?? self.shape,
                    tag: item.tag ?? self.tag,
                    target: item.target ?? self.target,
                    x: item.x,
                    y: item.y,
                    endX: item.endX,
                    endY: item.endY,
                    radius: item.radius,
                    rx: item.rx,
                    ry: item.ry,
                    width: item.width,
                    height: item.height,
                    box: item.box,
                    points: item.points,
                    color: item.color ?? self.color,
                    strokeWidth: item.strokeWidth ?? self.strokeWidth,
                    cornerRadius: item.cornerRadius ?? self.cornerRadius,
                    filled: item.filled ?? self.filled,
                    dashed: item.dashed ?? self.dashed,
                    closed: item.closed ?? self.closed,
                    brackets: item.brackets ?? self.brackets,
                    label: item.label,
                    durationSeconds: item.durationSeconds ?? self.durationSeconds
                )
            }
        }
        guard shape != nil || box != nil || points != nil || radius != nil || rx != nil || ry != nil || (x != nil && y != nil) else {
            return []
        }
        return [
            DrawShapeSpec(
                shape: shape,
                tag: tag,
                target: target,
                x: x,
                y: y,
                endX: endX,
                endY: endY,
                radius: radius,
                rx: rx,
                ry: ry,
                width: width,
                height: height,
                box: box,
                points: points,
                color: color,
                strokeWidth: strokeWidth,
                cornerRadius: cornerRadius,
                filled: filled,
                dashed: dashed,
                closed: closed,
                brackets: brackets,
                label: label ?? text,
                durationSeconds: durationSeconds
            ),
        ]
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

/// User-configurable default auto-dismiss timer for on-screen annotation cards.
public enum AnnotationTimerPreset: String, CaseIterable, Sendable {
    case auto = "auto"
    case seconds8 = "8"
    case seconds15 = "15"
    case seconds30 = "30"
    case seconds60 = "60"
    case manual = "off"

    private static let defaultsKey = "helldive.annotationTimerPreset"

    public static var current: AnnotationTimerPreset {
        get {
            guard let raw = UserDefaults.standard.string(forKey: defaultsKey),
                  let val = AnnotationTimerPreset(rawValue: raw) else {
                return .auto
            }
            return val
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: defaultsKey)
        }
    }

    public var menuTitle: String {
        switch self {
        case .auto: return "Auto (Reading Time · 14–35s)"
        case .seconds8: return "8 seconds"
        case .seconds15: return "15 seconds"
        case .seconds30: return "30 seconds"
        case .seconds60: return "60 seconds"
        case .manual: return "Off (Manual Close Only)"
        }
    }

    public func defaultDuration(for body: String) -> TimeInterval? {
        switch self {
        case .auto:
            let reading = 12.0 + Double(body.count) * 0.045
            return min(max(reading, 14.0), 35.0)
        case .seconds8: return 8.0
        case .seconds15: return 15.0
        case .seconds30: return 30.0
        case .seconds60: return 60.0
        case .manual: return nil
        }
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
    public let duration: TimeInterval?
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
        duration: TimeInterval? = nil,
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
        self.duration = duration
        self.isThinkingPlaceholder = isThinkingPlaceholder
    }

    /// Resolves effective auto-dismiss duration: honors explicit `duration_s` (>0 sets timer, 0 keeps manual),
    /// otherwise uses the user's configured `AnnotationTimerPreset`.
    public static func resolvedDuration(for body: String, explicitDurationSeconds: Double? = nil) -> TimeInterval? {
        if let explicit = explicitDurationSeconds {
            if explicit <= 0 { return nil }
            return min(max(explicit, 3.0), 180.0)
        }
        return AnnotationTimerPreset.current.defaultDuration(for: body)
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
    public var loadMs: Double = 0
    public var promptTokens: Int = 0
    public var cachedTokens: Int = 0
    public var decodeTokens: Int = 0
    public var decodeTokPerSec: Double = 0
    public var thinkingChars: Int = 0
    public var usedVisionCache: Bool = false
    public var finishReason: String = ""
    public var backend: String = ""
    public var model: String = ""
    public var reasoningEffort: String = ""
    public var recoveryNote: String? = nil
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
