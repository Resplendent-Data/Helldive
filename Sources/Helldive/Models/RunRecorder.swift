import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Zero-overhead visual Flight Recorder for Helldive test runs.
/// Writes per-step annotated JPEGs (with exact red click crosshairs, green drag arrows, cyan boxes, and HUD telemetry)
/// plus a structured `trace.jsonl` (including full VLM reasoning, raw JSON, pixel/Quartz mappings, and settle results)
/// into `~/Library/Logs/Helldive-runs/<timestamp>-<sessionID>/` (with a `latest` symlink, auto-pruning older runs).
public final class RunRecorder: @unchecked Sendable {
    public static let shared = RunRecorder()

    private let queue = DispatchQueue(label: "com.helldive.runrecorder", qos: .utility)
    private let rootDir: URL
    private let maxKeptRuns = 15

    private struct SummaryRow {
        var step: Int
        var action: String
        var app: String
        var imageSize: String
        var loadMs: Int
        var promptEvalMs: Int
        var ttftMs: Int
        var totalMs: Int
        var promptTokens: Int
        var cachedTokens: Int
        var decodeTokens: Int
        var tokPerSec: Double
        var finishReason: String
        var recoveryNote: String
        var lockNote: String
        var effectNote: String
    }

    private var currentRunDir: URL?
    private var currentSessionID: String = ""
    private var currentRunMeta: [String: String] = [:]
    private var summaryRows: [SummaryRow] = []
    private var summaryEvents: [String] = []

    private init() {
        rootDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/Helldive-runs", isDirectory: true)
    }

    public func startRun(
        sessionID: String,
        goal: String,
        backend: String = "",
        model: String = "",
        host: String = "",
        reasoningEffort: String = "",
        contextWindowTokens: Int = 0
    ) {
        queue.async { [weak self] in
            guard let self else { return }
            let fm = FileManager.default
            try? fm.createDirectory(at: self.rootDir, withIntermediateDirectories: true)

            let df = DateFormatter()
            df.dateFormat = "yyyyMMdd-HHmmss"
            let shortID = String(sessionID.prefix(6))
            let folderName = "\(df.string(from: Date()))-\(shortID)"
            let runDir = self.rootDir.appendingPathComponent(folderName, isDirectory: true)
            try? fm.createDirectory(at: runDir, withIntermediateDirectories: true)

            self.currentRunDir = runDir
            self.currentSessionID = shortID
            self.currentRunMeta = [
                "sessionID": shortID,
                "goal": goal,
                "backend": backend,
                "model": model,
                "host": host,
                "effort": reasoningEffort,
                "numCtx": contextWindowTokens > 0 ? "\(contextWindowTokens)" : "",
                "startedAt": ISO8601DateFormatter().string(from: Date()),
            ]
            self.summaryRows.removeAll(keepingCapacity: true)
            self.summaryEvents.removeAll(keepingCapacity: true)

            // Update `latest` symlink atomically
            let latestLink = self.rootDir.appendingPathComponent("latest")
            try? fm.removeItem(at: latestLink)
            try? fm.createSymbolicLink(at: latestLink, withDestinationURL: runDir)

            // Write run header line into trace.jsonl
            var header: [String: Any] = [
                "type": "run_start",
                "timestamp": ISO8601DateFormatter().string(from: Date()),
                "sessionID": shortID,
                "goal": goal,
                "runDir": runDir.path,
            ]
            if !backend.isEmpty { header["backend"] = backend }
            if !model.isEmpty { header["model"] = model }
            if !host.isEmpty { header["host"] = host }
            if !reasoningEffort.isEmpty { header["reasoningEffort"] = reasoningEffort }
            if contextWindowTokens > 0 { header["contextWindowTokens"] = contextWindowTokens }
            self.appendJSONLineLocked(header, to: runDir)
            self.writeSummaryLocked(to: runDir)

            // Auto-prune old run folders (keep newest `maxKeptRuns`)
            self.pruneOldRunsLocked()
            DiagnosticsLog.log("FLIGHT_RECORDER started backend=\(backend) model=\(model) -> \(runDir.path)")
        }
    }

    public func recordStep(
        step: Int,
        appName: String,
        windowTitle: String,
        zoomed: Bool,
        frame: ScreenFrameSnapshot?,
        display: DisplayGeometry,
        decision: AgentDecision,
        thinking: String,
        rawJSON: String,
        metrics: LatencyMetrics,
        targetQuartzPoint: CGPoint?,
        endQuartzPoint: CGPoint?,
        targetQuartzRect: CGRect?,
        preLockModelXY: [Double]? = nil,
        preLockQuartzPoint: CGPoint? = nil,
        visionLockShiftPt: CGPoint? = nil,
        visionLockNote: String? = nil
    ) {
        let jpegB64 = frame?.jpegBase64
        let frameW = frame?.width ?? Int(display.imagePixelSize?.width ?? 0)
        let frameH = frame?.height ?? Int(display.imagePixelSize?.height ?? 0)
        let bounds = display.quartzBounds

        queue.async { [weak self] in
            guard let self, let runDir = self.currentRunDir else { return }

            let safeAction = decision.action.rawValue.replacingOccurrences(of: "/", with: "_")
            let imageFileName = String(format: "step-%02d-%@.jpg", step, safeAction)
            var savedImagePath: String?

            // Map final Quartz point back into the exact image pixel coordinates for crosshair rendering
            var mappedPx: CGPoint?
            if let q = targetQuartzPoint, bounds.width > 0, bounds.height > 0, frameW > 0, frameH > 0 {
                mappedPx = CGPoint(
                    x: ((q.x - bounds.minX) / bounds.width) * CGFloat(frameW),
                    y: ((q.y - bounds.minY) / bounds.height) * CGFloat(frameH)
                )
            }
            var mappedPreLockPx: CGPoint?
            if let q = preLockQuartzPoint, bounds.width > 0, bounds.height > 0, frameW > 0, frameH > 0 {
                mappedPreLockPx = CGPoint(
                    x: ((q.x - bounds.minX) / bounds.width) * CGFloat(frameW),
                    y: ((q.y - bounds.minY) / bounds.height) * CGFloat(frameH)
                )
            }
            var mappedEndPx: CGPoint?
            if let q = endQuartzPoint, bounds.width > 0, bounds.height > 0, frameW > 0, frameH > 0 {
                mappedEndPx = CGPoint(
                    x: ((q.x - bounds.minX) / bounds.width) * CGFloat(frameW),
                    y: ((q.y - bounds.minY) / bounds.height) * CGFloat(frameH)
                )
            }
            var mappedBoxPx: CGRect?
            if let r = targetQuartzRect, bounds.width > 0, bounds.height > 0, frameW > 0, frameH > 0 {
                mappedBoxPx = CGRect(
                    x: ((r.minX - bounds.minX) / bounds.width) * CGFloat(frameW),
                    y: ((r.minY - bounds.minY) / bounds.height) * CGFloat(frameH),
                    width: (r.width / bounds.width) * CGFloat(frameW),
                    height: (r.height / bounds.height) * CGFloat(frameH)
                )
            }

            if let b64 = jpegB64, let rawData = Data(base64Encoded: b64) {
                let rawTag: String = {
                    if let rx = decision.x, let ry = decision.y {
                        if let ex = decision.endX, let ey = decision.endY, decision.action == .drag {
                            return "raw=(\(Int(rx)),\(Int(ry)))->(\(Int(ex)),\(Int(ey)))"
                        }
                        if let pre = preLockModelXY, pre.count == 2 {
                            return "model=(\(Int(pre[0])),\(Int(pre[1])))->lock=(\(Int(rx)),\(Int(ry)))"
                        }
                        return "raw=(\(Int(rx)),\(Int(ry)))"
                    }
                    if let b = decision.box, b.count == 4 {
                        return "box=[\(b.map { String(Int($0)) }.joined(separator: ","))]"
                    }
                    return "no-xy"
                }()
                let qTag = targetQuartzPoint.map { "quartz=(\(Int($0.x)),\(Int($0.y)))" } ?? ""
                let backendTag = metrics.backend.isEmpty ? "" : "\(metrics.backend) "
                let hud = "STEP \(step) | \(backendTag)\(decision.action.rawValue) | \(rawTag) img=\(frameW)x\(frameH) \(qTag) | \(Int(metrics.totalMs))ms \(String(format: "%.0f", metrics.decodeTokPerSec))t/s | \(decision.speak ?? "")"
                let outURL = runDir.appendingPathComponent(imageFileName)
                if let annotated = Self.renderAnnotatedJPEG(
                    jpegData: rawData,
                    hudLine: hud,
                    clickPx: mappedPx,
                    preLockPx: mappedPreLockPx,
                    endPx: mappedEndPx,
                    boxPx: mappedBoxPx,
                    rawLabel: decision.x != nil && decision.y != nil ? "(\(Int(decision.x!)),\(Int(decision.y!)))" : nil
                ) {
                    try? annotated.write(to: outURL)
                    savedImagePath = imageFileName
                } else {
                    try? rawData.write(to: outURL)
                    savedImagePath = imageFileName
                }
            }

            var entry: [String: Any] = [
                "type": "step",
                "step": step,
                "timestamp": ISO8601DateFormatter().string(from: Date()),
                "app": appName,
                "windowTitle": windowTitle,
                "zoomed": zoomed,
                "imageSize": [frameW, frameH],
                "quartzBounds": [Int(bounds.minX), Int(bounds.minY), Int(bounds.width), Int(bounds.height)],
                "action": decision.action.rawValue,
                "speak": decision.speak ?? "",
                "thinking": thinking,
                "rawJSON": rawJSON,
                "loadMs": Int(metrics.loadMs),
                "promptEvalMs": Int(metrics.promptEvalMs),
                "ttftMs": Int(metrics.ttftMs),
                "totalMs": Int(metrics.totalMs),
                "tokPerSec": (metrics.decodeTokPerSec * 10).rounded() / 10,
                "promptTokens": metrics.promptTokens,
                "cachedTokens": metrics.cachedTokens,
                "decodeTokens": metrics.decodeTokens,
                "thinkingChars": metrics.thinkingChars,
                "usedVisionCache": metrics.usedVisionCache,
            ]
            if !metrics.backend.isEmpty { entry["backend"] = metrics.backend }
            if !metrics.model.isEmpty { entry["model"] = metrics.model }
            if !metrics.reasoningEffort.isEmpty { entry["reasoningEffort"] = metrics.reasoningEffort }
            if !metrics.finishReason.isEmpty { entry["finishReason"] = metrics.finishReason }
            if let rec = metrics.recoveryNote, !rec.isEmpty { entry["recoveryNote"] = rec }
            if let target = decision.target, !target.isEmpty { entry["target"] = target }
            if let preXY = preLockModelXY { entry["modelRawXY"] = preXY }
            if let shift = visionLockShiftPt {
                entry["visionLockShiftPt"] = [Int(shift.x.rounded()), Int(shift.y.rounded())]
            }
            if let ln = visionLockNote, !ln.isEmpty { entry["visionLockNote"] = ln }
            if let rx = decision.x, let ry = decision.y { entry["rawXY"] = [rx, ry] }
            if let ex = decision.endX, let ey = decision.endY { entry["rawEndXY"] = [ex, ey] }
            if let box = decision.box { entry["rawBox"] = box }
            if decision.action == .draw {
                let specs = decision.resolvedDrawSpecs()
                entry["drawCount"] = specs.count
                entry["drawShapes"] = specs.map { $0.inferredKind().rawValue }
            }
            if decision.action == .wait || decision.action == .waitForChange {
                if let sec = decision.timeoutSeconds ?? decision.durationSeconds {
                    entry["waitSeconds"] = sec
                }
                if let woc = decision.wakeOnChange {
                    entry["wakeOnChange"] = woc
                }
            }
            if let mp = mappedPx { entry["mappedImagePx"] = [Int(mp.x.rounded()), Int(mp.y.rounded())] }
            if let qp = targetQuartzPoint { entry["mappedQuartzPt"] = [Int(qp.x.rounded()), Int(qp.y.rounded())] }
            if let imgFile = savedImagePath { entry["imageFile"] = imgFile }

            self.appendJSONLineLocked(entry, to: runDir)

            let lockSummary: String = {
                if let shift = visionLockShiftPt {
                    return String(format: "(%+.0f,%+.0f)pt", shift.x, shift.y)
                }
                return "-"
            }()
            self.summaryRows.append(SummaryRow(
                step: step,
                action: decision.action.rawValue,
                app: appName,
                imageSize: "\(frameW)x\(frameH)",
                loadMs: Int(metrics.loadMs),
                promptEvalMs: Int(metrics.promptEvalMs),
                ttftMs: Int(metrics.ttftMs),
                totalMs: Int(metrics.totalMs),
                promptTokens: metrics.promptTokens,
                cachedTokens: metrics.cachedTokens,
                decodeTokens: metrics.decodeTokens,
                tokPerSec: metrics.decodeTokPerSec,
                finishReason: metrics.finishReason.isEmpty ? "-" : metrics.finishReason,
                recoveryNote: metrics.recoveryNote ?? "-",
                lockNote: lockSummary,
                effectNote: "-"
            ))
            self.writeSummaryLocked(to: runDir)
        }
    }

    public func recordEffect(
        step: Int,
        action: String,
        diff: Double,
        settleMs: Int,
        titleChanged: Bool,
        newIdentity: String? = nil
    ) {
        queue.async { [weak self] in
            guard let self, let runDir = self.currentRunDir else { return }
            var entry: [String: Any] = [
                "type": "effect",
                "step": step,
                "timestamp": ISO8601DateFormatter().string(from: Date()),
                "action": action,
                "diff": (diff * 10000).rounded() / 10000,
                "settleMs": settleMs,
                "titleChanged": titleChanged,
            ]
            if let id = newIdentity, !id.isEmpty {
                entry["newIdentity"] = id
            }
            self.appendJSONLineLocked(entry, to: runDir)

            if let idx = self.summaryRows.lastIndex(where: { $0.step == step }) {
                let tc = titleChanged ? " title+" : ""
                self.summaryRows[idx].effectNote = String(format: "diff=%.3f %dms%@", diff, settleMs, tc)
                self.writeSummaryLocked(to: runDir)
            }
        }
    }

    public func recordEvent(type: String, step: Int, detail: String) {
        queue.async { [weak self] in
            guard let self, let runDir = self.currentRunDir else { return }
            self.appendJSONLineLocked([
                "type": type,
                "step": step,
                "timestamp": ISO8601DateFormatter().string(from: Date()),
                "detail": detail,
            ], to: runDir)
            self.summaryEvents.append("- Step \(step) [\(type)]: \(detail.replacingOccurrences(of: "\n", with: " "))")
            self.writeSummaryLocked(to: runDir)
        }
    }

    public func saveWorkspaceFile(name: String, content: String) {
        queue.async { [weak self] in
            guard let self, let runDir = self.currentRunDir else { return }
            let url = runDir.appendingPathComponent(name)
            try? Data(content.utf8).write(to: url, options: .atomic)
        }
    }

    // MARK: - Private Helpers

    private func appendJSONLineLocked(_ obj: [String: Any], to runDir: URL) {
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]),
              var line = String(data: data, encoding: .utf8) else { return }
        line.append("\n")
        let traceURL = runDir.appendingPathComponent("trace.jsonl")
        if let fh = try? FileHandle(forWritingTo: traceURL) {
            _ = try? fh.seekToEnd()
            try? fh.write(contentsOf: Data(line.utf8))
            try? fh.close()
        } else {
            try? Data(line.utf8).write(to: traceURL)
        }
    }

    private func pruneOldRunsLocked() {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: rootDir,
            includingPropertiesForKeys: [.isDirectoryKey, .creationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        let dirs = entries.filter { url in
            url.lastPathComponent != "latest"
                && ((try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true)
        }.sorted { $0.lastPathComponent > $1.lastPathComponent }

        if dirs.count > maxKeptRuns {
            for old in dirs.dropFirst(maxKeptRuns) {
                try? fm.removeItem(at: old)
            }
        }
    }

    private func writeSummaryLocked(to runDir: URL) {
        var lines: [String] = []
        lines.append("# Helldive Run Diagnostics (\(currentRunMeta["sessionID"] ?? ""))")
        lines.append("")
        lines.append("- **Goal**: \(currentRunMeta["goal"] ?? "")")
        lines.append("- **Backend**: \(currentRunMeta["backend"] ?? "unknown") (`\(currentRunMeta["model"] ?? "unknown")`)")
        if let host = currentRunMeta["host"], !host.isEmpty {
            lines.append("- **Endpoint**: `\(host)`")
        }
        if let effort = currentRunMeta["effort"], !effort.isEmpty {
            let ctx = currentRunMeta["numCtx"].flatMap { $0.isEmpty ? nil : " | **Context**: \($0) tok" } ?? ""
            lines.append("- **Thinking Effort**: `\(effort)`\(ctx)")
        }
        lines.append("- **Started**: \(currentRunMeta["startedAt"] ?? "")")
        lines.append("")

        if !summaryRows.isEmpty {
            lines.append("| Step | Action | App | Image | Load | PE | TTFT | Total | Prompt (Cached) | Eval (tok/s) | Finish / Recovery | Lock Shift | Effect |")
            lines.append("|---:|---|---|---|---:|---:|---:|---:|---|---|---|---|---|")
            for r in summaryRows {
                let rec = (r.recoveryNote == "-") ? r.finishReason : "\(r.finishReason) / \(r.recoveryNote)"
                lines.append(String(
                    format: "| %d | %@ | %@ | %@ | %dms | %dms | %dms | %dms | %d (%d) | %d (%.1f) | %@ | %@ | %@ |",
                    r.step, r.action, r.app, r.imageSize,
                    r.loadMs, r.promptEvalMs, r.ttftMs, r.totalMs,
                    r.promptTokens, r.cachedTokens, r.decodeTokens, r.tokPerSec,
                    rec, r.lockNote, r.effectNote
                ))
            }
            lines.append("")
        }
        if !summaryEvents.isEmpty {
            lines.append("## Events & Errors")
            lines.append(contentsOf: summaryEvents)
            lines.append("")
        }
        let summaryURL = runDir.appendingPathComponent("summary.md")
        try? Data(lines.joined(separator: "\n").utf8).write(to: summaryURL, options: .atomic)
    }

    /// Draws bright crosshairs / drag arrows / boxes + HUD header directly onto the exact VLM image (top-left origin!).
    private static func renderAnnotatedJPEG(
        jpegData: Data,
        hudLine: String,
        clickPx: CGPoint?,
        preLockPx: CGPoint?,
        endPx: CGPoint?,
        boxPx: CGRect?,
        rawLabel: String?
    ) -> Data? {
        guard let src = CGImageSourceCreateWithData(jpegData as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        let w = cgImage.width
        let h = cgImage.height
        guard w > 0, h > 0 else { return nil }

        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        // Draw original image cleanly in default bottom-left CG coordinates
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))

        // Flip to top-left origin so (x,y) pixel overlays match screen & VLM coordinates 1:1
        ctx.saveGState()
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)

        // 1. Cyan box (inspect_region / wait_for_change / bbox)
        if let r = boxPx {
            ctx.setStrokeColor(CGColor(red: 0.0, green: 0.90, blue: 1.0, alpha: 0.95))
            ctx.setLineWidth(3.0)
            ctx.stroke(r)
        }

        // 2. Green drag arrow (start -> end)
        if let start = clickPx, let end = endPx {
            ctx.setStrokeColor(CGColor(red: 0.15, green: 1.0, blue: 0.35, alpha: 0.95))
            ctx.setLineWidth(3.5)
            ctx.move(to: start)
            ctx.addLine(to: end)
            ctx.strokePath()
            let endRing = CGRect(x: end.x - 14, y: end.y - 14, width: 28, height: 28)
            ctx.strokeEllipse(in: endRing)
        }

        // 2b. Cyan raw model guess marker + dashed shift vector when OCR / foveated lock shifted the click
        if let rawPt = preLockPx, let finalPt = clickPx, hypot(rawPt.x - finalPt.x, rawPt.y - finalPt.y) >= 2.0 {
            ctx.saveGState()
            ctx.setStrokeColor(CGColor(red: 0.0, green: 0.90, blue: 1.0, alpha: 0.92))
            ctx.setLineWidth(2.2)
            ctx.setLineDash(phase: 0, lengths: [5, 4])
            ctx.move(to: rawPt)
            ctx.addLine(to: finalPt)
            ctx.strokePath()
            ctx.setLineDash(phase: 0, lengths: [])
            ctx.strokeEllipse(in: CGRect(x: rawPt.x - 10, y: rawPt.y - 10, width: 20, height: 20))
            ctx.restoreGState()
        }

        // 3. Red + yellow high-contrast target crosshair at exact click pixel
        if let pt = clickPx {
            // White halo underneath for visibility on dark themes (like Chess.com!)
            ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.9))
            ctx.setLineWidth(5.0)
            ctx.strokeEllipse(in: CGRect(x: pt.x - 20, y: pt.y - 20, width: 40, height: 40))

            // Bright red ring + crosshair ticks
            ctx.setStrokeColor(CGColor(red: 1.0, green: 0.12, blue: 0.12, alpha: 1.0))
            ctx.setLineWidth(2.8)
            ctx.strokeEllipse(in: CGRect(x: pt.x - 20, y: pt.y - 20, width: 40, height: 40))
            ctx.move(to: CGPoint(x: pt.x - 32, y: pt.y)); ctx.addLine(to: CGPoint(x: pt.x - 7, y: pt.y))
            ctx.move(to: CGPoint(x: pt.x + 7, y: pt.y));  ctx.addLine(to: CGPoint(x: pt.x + 32, y: pt.y))
            ctx.move(to: CGPoint(x: pt.x, y: pt.y - 32)); ctx.addLine(to: CGPoint(x: pt.x, y: pt.y - 7))
            ctx.move(to: CGPoint(x: pt.x, y: pt.y + 7));  ctx.addLine(to: CGPoint(x: pt.x, y: pt.y + 32))
            ctx.strokePath()

            // Solid yellow center dot (exact 3px click point!)
            ctx.setFillColor(CGColor(red: 1.0, green: 0.92, blue: 0.1, alpha: 1.0))
            ctx.fillEllipse(in: CGRect(x: pt.x - 3.5, y: pt.y - 3.5, width: 7, height: 7))

            if let label = rawLabel {
                let lx = min(max(pt.x + 24, 8), CGFloat(w) - 110)
                let ly = min(max(pt.y - 12, 34), CGFloat(h) - 24)
                ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 0.82))
                ctx.fill(CGRect(x: lx - 4, y: ly - 2, width: 92, height: 20))
                Self.drawText(
                    label,
                    at: CGPoint(x: lx, y: ly),
                    in: ctx,
                    fontSize: 13,
                    color: CGColor(srgbRed: 1.0, green: 0.92, blue: 0.15, alpha: 1.0)
                )
            }
        }

        // 4. Compact translucent HUD strip at bottom edge (never covers top browser tabs/address bar!)
        let barH: CGFloat = 26
        ctx.setFillColor(CGColor(red: 0.05, green: 0.05, blue: 0.08, alpha: 0.84))
        ctx.fill(CGRect(x: 0, y: CGFloat(h) - barH, width: CGFloat(w), height: barH))
        Self.drawText(
            String(hudLine.prefix(150)),
            at: CGPoint(x: 10, y: CGFloat(h) - barH + 5),
            in: ctx,
            fontSize: 13,
            color: CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
        )

        ctx.restoreGState()

        guard let outCG = ctx.makeImage() else { return nil }
        let outData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(outData, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        let opts: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.82]
        CGImageDestinationAddImage(dest, outCG, opts as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return outData as Data
    }

    /// 100% thread-safe pure CoreText text renderer for offscreen flipped CGContext bitmaps
    /// (never touches main-thread-only AppKit / NSGraphicsContext / UIFoundation off-main).
    private static func drawText(_ text: String, at point: CGPoint, in ctx: CGContext, fontSize: CGFloat, color: CGColor) {
        guard !text.isEmpty else { return }
        let font = CTFontCreateWithName("Menlo-Bold" as CFString, fontSize, nil)
        let attrs: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: color,
        ]
        guard let attrStr = CFAttributedStringCreate(kCFAllocatorDefault, text as CFString, attrs as CFDictionary) else {
            return
        }
        let line = CTLineCreateWithAttributedString(attrStr)
        let ascent = CTFontGetAscent(font)

        ctx.saveGState()
        ctx.textMatrix = CGAffineTransform(scaleX: 1.0, y: -1.0)
        ctx.textPosition = CGPoint(x: point.x, y: point.y + ascent)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }
}
