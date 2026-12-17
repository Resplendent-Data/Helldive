import CoreGraphics
import CoreVideo
import Foundation
import Vision

public struct OCRTextBox: Sendable {
    public let text: String
    public let quartzFrame: CGRect
    public let confidence: Float
}

public struct VisionAnalysis: Sendable {
    public let frameID: UInt64
    public let display: DisplayGeometry
    public let ocrBoxes: [OCRTextBox]
    public let saliencyCols: Int
    public let saliencyRows: Int
    /// Row-major (top-to-bottom, left-to-right) normalized saliency values in 0...1.
    public let saliencyGrid: [Float]
    public let latencyMs: Double
}

/// Runs Apple Vision OCR (`VNRecognizeTextRequest`) and Attention Saliency (`VNGenerateAttentionBasedSaliencyImageRequest`)
/// asynchronously on the Apple Neural Engine (ANE), leaving the Metal GPU 100% free for Qwen4.
public final class VisionAnalyzer: @unchecked Sendable {
    private let gridCols = 64
    private let gridRows = 36

    public init() {}

    /// Analyze immutable JPEG image bytes synchronously on the caller's background queue (typical ~40-150 ms on M4 Max ANE).
    public func analyze(jpegData: Data, frameID: UInt64, display: DisplayGeometry) -> VisionAnalysis {
        let t0 = CFAbsoluteTimeGetCurrent()

        let textReq = VNRecognizeTextRequest()
        textReq.recognitionLevel = .accurate
        textReq.usesLanguageCorrection = true
        textReq.automaticallyDetectsLanguage = false
        textReq.recognitionLanguages = ["en-US"]
        textReq.minimumTextHeight = 0.0

        let saliencyReq = VNGenerateAttentionBasedSaliencyImageRequest()

        let handler = VNImageRequestHandler(data: jpegData, options: [:])
        do {
            try handler.perform([textReq, saliencyReq])
        } catch {
            DiagnosticsLog.log("VisionANE perform error: \(error.localizedDescription)")
        }

        // 1. Convert Vision OCR bounding boxes (bottom-left normalized) -> Quartz top-left coordinates
        var boxes: [OCRTextBox] = []
        if let observations = textReq.results {
            boxes.reserveCapacity(observations.count)
            for obs in observations {
                guard let candidate = obs.topCandidates(1).first else { continue }
                let str = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !str.isEmpty else { continue }
                let vb = obs.boundingBox
                let qx = display.quartzBounds.origin.x + vb.origin.x * display.quartzBounds.width
                let qy = display.quartzBounds.origin.y + (1.0 - vb.origin.y - vb.size.height) * display.quartzBounds.height
                let qw = vb.size.width * display.quartzBounds.width
                let qh = vb.size.height * display.quartzBounds.height
                guard qw >= 4, qh >= 4 else { continue }
                boxes.append(OCRTextBox(
                    text: str,
                    quartzFrame: CGRect(x: qx, y: qy, width: qw, height: qh),
                    confidence: candidate.confidence
                ))
            }
        }

        // 2. Sample attention saliency heatmap into top-left 64x36 grid
        var grid = [Float](repeating: 0, count: gridCols * gridRows)
        if let salObs = saliencyReq.results?.first {
            let map = salObs.pixelBuffer
            CVPixelBufferLockBaseAddress(map, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(map, .readOnly) }

            let mw = CVPixelBufferGetWidth(map)
            let mh = CVPixelBufferGetHeight(map)
            let bpr = CVPixelBufferGetBytesPerRow(map)
            if let base = CVPixelBufferGetBaseAddress(map), mw > 0, mh > 0 {
                let fmt = CVPixelBufferGetPixelFormatType(map)
                if fmt == kCVPixelFormatType_OneComponent32Float {
                    for r in 0..<gridRows {
                        // Vision saliency buffer has bottom-left origin -> flip Y for Quartz top-left
                        let srcY = min(mh - 1, max(0, mh - 1 - (r * mh) / gridRows))
                        let rowPtr = base.advanced(by: srcY * bpr).assumingMemoryBound(to: Float.self)
                        for c in 0..<gridCols {
                            let srcX = min(mw - 1, (c * mw) / gridCols)
                            grid[r * gridCols + c] = min(max(rowPtr[srcX], 0), 1)
                        }
                    }
                } else if fmt == kCVPixelFormatType_OneComponent8 {
                    for r in 0..<gridRows {
                        let srcY = min(mh - 1, max(0, mh - 1 - (r * mh) / gridRows))
                        let rowPtr = base.advanced(by: srcY * bpr).assumingMemoryBound(to: UInt8.self)
                        for c in 0..<gridCols {
                            let srcX = min(mw - 1, (c * mw) / gridCols)
                            grid[r * gridCols + c] = Float(rowPtr[srcX]) / 255.0
                        }
                    }
                }
            }
        }

        let elapsed = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
        return VisionAnalysis(
            frameID: frameID,
            display: display,
            ocrBoxes: boxes,
            saliencyCols: gridCols,
            saliencyRows: gridRows,
            saliencyGrid: grid,
            latencyMs: elapsed
        )
    }

    /// Formats the most relevant OCR boxes (command keyword matches first, then evenly sampled UI labels)
    /// into compact 0..1000 normalized JSON for Qwen4.
    public static func compactOCRPromptJSON(
        analysis: VisionAnalysis?,
        command: String,
        maxItems: Int = 55
    ) -> String {
        guard let analysis, !analysis.ocrBoxes.isEmpty else { return "[]" }

        let tokens = command
            .lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 2 }

        let bounds = analysis.display.quartzBounds
        let topBarCutoffY = bounds.minY + bounds.height * 0.18
        let bottomBarCutoffY = bounds.minY + bounds.height * 0.86

        let scored: [(box: OCRTextBox, score: Int)] = analysis.ocrBoxes.map { box in
            let lower = box.text.lowercased()
            var score = 0
            for tok in tokens where lower.contains(tok) {
                score += (lower == tok ? 24 : 12)
            }
            // Strongly prioritize concise toolbar/tab/chrome labels in top 18% (e.g. CPU, Memory, Energy, Disk, Network, Search, tabs)
            // and bottom 14% player/status bars so critical navigation targets are ALWAYS surfaced with exact ANE OCR coords!
            if box.text.count <= 28 {
                score += 2
                if box.quartzFrame.midY <= topBarCutoffY {
                    score += 8
                } else if box.quartzFrame.midY >= bottomBarCutoffY {
                    score += 5
                }
            }
            return (box, score)
        }

        // Take top keyword + toolbar/chrome hits up to maxItems, then fill remaining slots with distributed labels
        let hits = scored.filter { $0.score >= 8 }.sorted { $0.score > $1.score }
        var chosen: [OCRTextBox] = hits.prefix(maxItems).map(\.box)
        let chosenSet = Set(chosen.map { "\($0.text)_\(Int($0.quartzFrame.minX))_\(Int($0.quartzFrame.minY))" })

        let remaining = analysis.ocrBoxes.filter { box in
            let key = "\(box.text)_\(Int(box.quartzFrame.minX))_\(Int(box.quartzFrame.minY))"
            return !chosenSet.contains(key)
        }
        let budget = max(0, maxItems - chosen.count)
        if budget > 0, !remaining.isEmpty {
            let strideStep = max(1, remaining.count / budget)
            var idx = 0
            while idx < remaining.count && chosen.count < maxItems {
                chosen.append(remaining[idx])
                idx += strideStep
            }
        }

        if chosen.isEmpty { return "none" }
        return chosen.map { b -> String in
            let t = String(b.text.prefix(36)).replacingOccurrences(of: "\"", with: "'")
            let pt = analysis.display.normalizedPoint(fromQuartz: CGPoint(x: b.quartzFrame.midX, y: b.quartzFrame.midY))
            return "\"\(t)\"@\(pt.x),\(pt.y)"
        }.joined(separator: "; ")
    }
}
