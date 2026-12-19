import CoreGraphics
import Foundation

public struct LayoutCardRequest: Sendable {
    public let id: UUID
    public let anchorQuartzPoint: CGPoint
    public let highlightQuartzRect: CGRect?
    public let cardSize: CGSize
    public let previousQuartzRect: CGRect?
}

public struct LayoutCardPlacement: Sendable {
    public let id: UUID
    public let targetQuartzRect: CGRect
    public let occlusionScore: Float
    public let isRetreating: Bool
}

public struct LayoutDebugGrid: Sendable {
    public let display: DisplayGeometry
    public let cols: Int
    public let rows: Int
    /// Normalized 0...1 heat values for optional debug visualization
    public let heat: [Float]
    public let ocrRects: [CGRect]
    public let readingZoneRect: CGRect?
    public let mouseBubbleCenter: CGPoint
    public let mouseBubbleRadius: CGFloat
    public let solveLatencyMs: Double
}

public struct LayoutSolveOutput: Sendable {
    public let placements: [UUID: LayoutCardPlacement]
    public let debugGrid: LayoutDebugGrid
    public let solveLatencyMs: Double
}

/// Sub-2ms 2D Integral-Image (Summed-Area Table) non-occluding overlay placement solver.
/// Combines OS signals only: Vision OCR text blocks, Vision attention saliency,
/// AX caret/selection corridor, active window reading bias, and live mouse cursor/dwell tracking.
public final class NonOccludingLayoutEngine: @unchecked Sendable {
    private let cols = 64
    private let rows = 36

    // Cached static layer derived from latest VisionAnalysis
    private var lastVisionFrameID: UInt64 = 0
    private var baseStaticGrid: [Float]
    private var lastOCRRects: [CGRect] = []

    // Mouse velocity / dwell tracking
    private var lastMousePos: CGPoint?
    private var lastMouseTime: CFAbsoluteTime = 0
    private var smoothedSpeed: CGFloat = 0

    public init() {
        self.baseStaticGrid = [Float](repeating: 0, count: 64 * 36)
    }

    public func solve(
        requests: [LayoutCardRequest],
        display: DisplayGeometry,
        vision: VisionAnalysis?,
        caretQuartzFrame: CGRect?,
        activeWindowQuartzFrame: CGRect?,
        mouseQuartzPosition: CGPoint,
        extraObstacleRects: [CGRect] = []
    ) -> LayoutSolveOutput {
        let t0 = CFAbsoluteTimeGetCurrent()
        let bounds = display.quartzBounds
        guard bounds.width > 0, bounds.height > 0 else {
            return LayoutSolveOutput(
                placements: [:],
                debugGrid: LayoutDebugGrid(
                    display: display, cols: cols, rows: rows, heat: [],
                    ocrRects: [], readingZoneRect: nil, mouseBubbleCenter: mouseQuartzPosition,
                    mouseBubbleRadius: 95, solveLatencyMs: 0
                ),
                solveLatencyMs: 0
            )
        }

        // 1. Rebuild static OCR + Saliency layer only when VisionAnalysis updates
        if let v = vision, v.frameID != lastVisionFrameID {
            rebuildStaticGrid(vision: v, bounds: bounds)
            lastVisionFrameID = v.frameID
            lastOCRRects = v.ocrBoxes.map(\.quartzFrame)
        }

        // Start live working grid from cached static base
        var grid = baseStaticGrid

        // 2. Apply active window upper-middle reading bias (pushes notes to gutters/margins)
        if let win = activeWindowQuartzFrame, win.width > 200, win.height > 200 {
            let readingBand = CGRect(
                x: win.origin.x + win.width * 0.12,
                y: win.origin.y + win.height * 0.14,
                width: win.width * 0.76,
                height: win.height * 0.52
            )
            addRectCost(readingBand, cost: 1.8, to: &grid, bounds: bounds)
        }

        // 3. Apply hard reading corridor around active text caret / selection
        var readingZoneRect: CGRect?
        if let caret = caretQuartzFrame {
            let corridor = CGRect(
                x: caret.midX - 260,
                y: caret.midY - 125,
                width: 520,
                height: 250
            )
            readingZoneRect = corridor
            addRectCost(corridor, cost: 24.0, to: &grid, bounds: bounds)
        }

        // 4. Update mouse speed / dwell state & stamp circular pointer exclusion zone
        let now = CFAbsoluteTimeGetCurrent()
        if let prev = lastMousePos {
            let dt = max(now - lastMouseTime, 0.008)
            let speed = hypot(mouseQuartzPosition.x - prev.x, mouseQuartzPosition.y - prev.y) / CGFloat(dt)
            smoothedSpeed = smoothedSpeed * 0.72 + speed * 0.28
        }
        lastMousePos = mouseQuartzPosition
        lastMouseTime = now

        let isDwelling = smoothedSpeed < 130.0
        let mouseRadius: CGFloat = isDwelling ? 135.0 : 95.0
        // Only repel from the mouse cursor on initial card spawn so already-placed cards never flee when hovered!
        let hasUnplacedCard = requests.contains { $0.previousQuartzRect == nil }
        if hasUnplacedCard {
            let mouseCost: Float = isDwelling ? 28.0 : 20.0
            addCircleCost(center: mouseQuartzPosition, radius: mouseRadius, cost: mouseCost, to: &grid, bounds: bounds)
        }

        // 5. Protect all anchor UI elements themselves and active screen drawings so cards dodge them
        for req in requests {
            if let hr = req.highlightQuartzRect {
                addRectCost(hr.insetBy(dx: -12, dy: -12), cost: 18.0, to: &grid, bounds: bounds)
            } else {
                addCircleCost(center: req.anchorQuartzPoint, radius: 42.0, cost: 16.0, to: &grid, bounds: bounds)
            }
        }
        for obsRect in extraObstacleRects where obsRect.width > 2 && obsRect.height > 2 {
            addRectCost(obsRect.insetBy(dx: -8, dy: -8), cost: 20.0, to: &grid, bounds: bounds)
        }

        // 6. Build 2D Summed-Area Table (Integral Image) for O(1) candidate rectangle evaluation
        let sat = buildSummedAreaTable(grid: grid)

        // 7. Solve each card placement sequentially (avoiding previously placed cards too)
        let cellW = bounds.width / CGFloat(cols)
        let cellH = bounds.height / CGFloat(rows)
        let diag = max(hypot(bounds.width, bounds.height), 1.0)
        let topSafeRow = max(2, Int(ceil(148.0 / cellH)))
        let edgePadCols = 1
        let edgePadRows = 1

        var placedRects: [CGRect] = []
        var placements: [UUID: LayoutCardPlacement] = [:]

        for req in requests {
            let cardCols = max(2, min(cols - 2, Int(ceil(req.cardSize.width / cellW))))
            let cardRows = max(2, min(rows - topSafeRow - 1, Int(ceil(req.cardSize.height / cellH))))

            let maxC = max(edgePadCols, cols - edgePadCols - cardCols)
            let maxR = max(topSafeRow, rows - edgePadRows - cardRows)

            var bestCost = Float.greatestFiniteMagnitude
            var bestRect = fallbackRect(for: req, bounds: bounds)
            var bestOcc: Float = 0

            for r in topSafeRow...maxR {
                let y = bounds.origin.y + CGFloat(r) * cellH
                let centerY = y + req.cardSize.height * 0.5
                for c in edgePadCols...maxC {
                    let x = bounds.origin.x + CGFloat(c) * cellW
                    let candRect = CGRect(x: x, y: y, width: req.cardSize.width, height: req.cardSize.height)

                    // O(1) average occupancy lookup via integral image
                    let occMean = queryMean(sat: sat, c0: c, r0: r, c1: c + cardCols, r1: r + cardRows)

                    // Hard non-overlap constraint between sibling Helldive callout cards (16pt gutter)
                    var siblingPenalty: Float = 0
                    for placed in placedRects {
                        let inter = candRect.insetBy(dx: -16, dy: -16).intersection(placed)
                        if !inter.isNull {
                            siblingPenalty += 600.0
                        }
                    }

                    // Prefer proximity to anchor element so leader lines stay short and visually scannable
                    let centerX = x + req.cardSize.width * 0.5
                    let distNorm = Float(hypot(centerX - req.anchorQuartzPoint.x, centerY - req.anchorQuartzPoint.y) / diag)
                    // Slight penalty if card sits *too* close (overlapping anchor dot)
                    let distScore = distNorm * 9.5

                    // Gentle preference for right/left margins over dead center
                    let total = occMean + distScore + siblingPenalty
                    if total < bestCost {
                        bestCost = total
                        bestRect = candRect
                        bestOcc = occMean
                    }
                }
            }

            // Temporal hysteresis + immediate spring retreat if cursor/caret intrudes on previous card
            var finalRect = bestRect
            var finalOcc = bestOcc
            var retreating = false

            if let prev = req.previousQuartzRect {
                // Annotations stay put when the user moves the mouse over them (so they can read or click X),
                // and only retreat if the active typing caret or a sibling card collides with them.
                let caretIntruding = readingZoneRect.map { prev.intersects($0) } ?? false
                let siblingIntruding = placedRects.contains { prev.insetBy(dx: -14, dy: -14).intersects($0) }

                if caretIntruding || siblingIntruding {
                    retreating = true
                    finalRect = bestRect
                    finalOcc = bestOcc
                } else {
                    let prevOcc = rectMeanCost(prev, sat: sat, bounds: bounds)
                    let prevDist = Float(hypot(prev.midX - req.anchorQuartzPoint.x, prev.midY - req.anchorQuartzPoint.y) / diag) * 9.5
                    let prevTotal = prevOcc + prevDist
                    // Only move a steady card if the new spot is substantially cleaner (>22% better + 0.8 margin)
                    if bestCost >= prevTotal * 0.78 - 0.8 {
                        finalRect = prev
                        finalOcc = prevOcc
                    }
                }
            }

            placedRects.append(finalRect)
            placements[req.id] = LayoutCardPlacement(
                id: req.id,
                targetQuartzRect: finalRect,
                occlusionScore: finalOcc,
                isRetreating: retreating
            )
        }

        // Normalize heat values for optional debug mask visualization
        var normHeat = [Float](repeating: 0, count: grid.count)
        for i in 0..<grid.count {
            normHeat[i] = min(grid[i] / 24.0, 1.0)
        }

        let elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
        let debug = LayoutDebugGrid(
            display: display,
            cols: cols,
            rows: rows,
            heat: normHeat,
            ocrRects: lastOCRRects,
            readingZoneRect: readingZoneRect,
            mouseBubbleCenter: mouseQuartzPosition,
            mouseBubbleRadius: mouseRadius,
            solveLatencyMs: elapsedMs
        )
        return LayoutSolveOutput(placements: placements, debugGrid: debug, solveLatencyMs: elapsedMs)
    }

    // MARK: - Grid & Summed-Area Table Helpers

    private func rebuildStaticGrid(vision: VisionAnalysis, bounds: CGRect) {
        var g = [Float](repeating: 0, count: cols * rows)

        // 1. Attention saliency baseline (0...2.8)
        if vision.saliencyCols == cols, vision.saliencyRows == rows, vision.saliencyGrid.count == g.count {
            for i in 0..<g.count {
                g[i] += vision.saliencyGrid[i] * 2.8
            }
        }

        // 2. OCR text boxes (every text line gets strong protection + 10pt halo)
        for box in vision.ocrBoxes {
            addRectCost(box.quartzFrame.insetBy(dx: -10, dy: -8), cost: 5.5, maxCellValue: 11.5, to: &g, bounds: bounds)
        }

        // 3. Protect top menu bar + telemetry HUD pill and bottom Dock area
        let topBar = CGRect(x: bounds.origin.x, y: bounds.origin.y, width: bounds.width, height: 76)
        addRectCost(topBar, cost: 36.0, to: &g, bounds: bounds)

        let dockStrip = CGRect(x: bounds.origin.x, y: bounds.maxY - 56, width: bounds.width, height: 56)
        addRectCost(dockStrip, cost: 7.0, to: &g, bounds: bounds)

        baseStaticGrid = g
    }

    private func addRectCost(
        _ rect: CGRect,
        cost: Float,
        maxCellValue: Float? = nil,
        to grid: inout [Float],
        bounds: CGRect
    ) {
        let cellW = bounds.width / CGFloat(cols)
        let cellH = bounds.height / CGFloat(rows)
        let c0 = max(0, min(cols - 1, Int(floor((rect.minX - bounds.origin.x) / cellW))))
        let c1 = max(0, min(cols - 1, Int(floor((rect.maxX - bounds.origin.x) / cellW))))
        let r0 = max(0, min(rows - 1, Int(floor((rect.minY - bounds.origin.y) / cellH))))
        let r1 = max(0, min(rows - 1, Int(floor((rect.maxY - bounds.origin.y) / cellH))))
        guard c0 <= c1, r0 <= r1 else { return }

        for r in r0...r1 {
            let rowOff = r * cols
            for c in c0...c1 {
                let next = grid[rowOff + c] + cost
                grid[rowOff + c] = maxCellValue.map { min(next, $0) } ?? next
            }
        }
    }

    private func addCircleCost(center: CGPoint, radius: CGFloat, cost: Float, to grid: inout [Float], bounds: CGRect) {
        let cellW = bounds.width / CGFloat(cols)
        let cellH = bounds.height / CGFloat(rows)
        let c0 = max(0, min(cols - 1, Int(floor((center.x - radius - bounds.origin.x) / cellW))))
        let c1 = max(0, min(cols - 1, Int(floor((center.x + radius - bounds.origin.x) / cellW))))
        let r0 = max(0, min(rows - 1, Int(floor((center.y - radius - bounds.origin.y) / cellH))))
        let r1 = max(0, min(rows - 1, Int(floor((center.y + radius - bounds.origin.y) / cellH))))
        guard c0 <= c1, r0 <= r1 else { return }

        let rSq = radius * radius
        for r in r0...r1 {
            let cy = bounds.origin.y + (CGFloat(r) + 0.5) * cellH
            let dy = cy - center.y
            let rowOff = r * cols
            for c in c0...c1 {
                let cx = bounds.origin.x + (CGFloat(c) + 0.5) * cellW
                let dx = cx - center.x
                let d2 = dx * dx + dy * dy
                if d2 <= rSq {
                    // Smooth radial falloff from center to edge
                    let falloff = Float(1.0 - sqrt(d2) / radius)
                    grid[rowOff + c] += cost * (0.45 + 0.55 * falloff)
                }
            }
        }
    }

    private func buildSummedAreaTable(grid: [Float]) -> [Float] {
        let stride = cols + 1
        var sat = [Float](repeating: 0, count: (rows + 1) * stride)
        for r in 0..<rows {
            var rowSum: Float = 0
            let srcOff = r * cols
            let dstOff = (r + 1) * stride
            let prevOff = r * stride
            for c in 0..<cols {
                rowSum += grid[srcOff + c]
                sat[dstOff + c + 1] = sat[prevOff + c + 1] + rowSum
            }
        }
        return sat
    }

    private func queryMean(sat: [Float], c0: Int, r0: Int, c1: Int, r1: Int) -> Float {
        let stride = cols + 1
        let x0 = max(0, min(cols, c0))
        let x1 = max(x0 + 1, min(cols, c1))
        let y0 = max(0, min(rows, r0))
        let y1 = max(y0 + 1, min(rows, r1))
        let sum = sat[y1 * stride + x1] - sat[y0 * stride + x1] - sat[y1 * stride + x0] + sat[y0 * stride + x0]
        let count = Float((x1 - x0) * (y1 - y0))
        return sum / max(count, 1.0)
    }

    private func rectMeanCost(_ rect: CGRect, sat: [Float], bounds: CGRect) -> Float {
        let cellW = bounds.width / CGFloat(cols)
        let cellH = bounds.height / CGFloat(rows)
        let c0 = Int(floor((rect.minX - bounds.origin.x) / cellW))
        let c1 = Int(ceil((rect.maxX - bounds.origin.x) / cellW))
        let r0 = Int(floor((rect.minY - bounds.origin.y) / cellH))
        let r1 = Int(ceil((rect.maxY - bounds.origin.y) / cellH))
        return queryMean(sat: sat, c0: c0, r0: r0, c1: c1, r1: r1)
    }

    private func fallbackRect(for req: LayoutCardRequest, bounds: CGRect) -> CGRect {
        let x = min(max(req.anchorQuartzPoint.x + 40, bounds.minX + 24), bounds.maxX - req.cardSize.width - 24)
        let y = min(max(req.anchorQuartzPoint.y - req.cardSize.height * 0.4, bounds.minY + 148), max(bounds.minY + 148, bounds.maxY - req.cardSize.height - 24))
        return CGRect(x: x, y: y, width: req.cardSize.width, height: req.cardSize.height)
    }
}
