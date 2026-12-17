import AppKit
import CoreGraphics
import Foundation

/// 120 Hz flipped CoreGraphics canvas rendering:
/// - Dedicated glowing AI cursor + comet trail + click ripples + element highlights
/// - Spring-animated non-occluding tethered callout cards that retreat smoothly from your mouse & caret
/// - Optional live Layout Cost Mask debug visualizer (OCR boxes + saliency + mouse/caret exclusion zones)
/// - Top-center translucent latency HUD pill
@MainActor
public final class OverlayCanvasView: NSView {
    public override var isFlipped: Bool { true }

    public var screenQuartzOrigin: CGPoint = .zero
    public var showHUD: Bool = true
    public var showDebugMask: Bool = false {
        didSet { needsDisplay = true }
    }

    // AI Cursor spring state (local view coordinates)
    private var cursorVisible: Bool = false
    private var cursorPos: CGPoint = CGPoint(x: 400, y: 300)
    private var cursorVelocity: CGPoint = .zero
    private var cursorTarget: CGPoint = CGPoint(x: 400, y: 300)
    private var cursorBadgeText: String = ""
    private var cursorAlpha: CGFloat = 0.0
    private var trailPoints: [(point: CGPoint, time: CFAbsoluteTime)] = []

    // Active click ripples
    private struct Ripple {
        let center: CGPoint
        let startTime: CFAbsoluteTime
        let color: NSColor
    }
    private var ripples: [Ripple] = []

    // Active highlight box (static — cleared by one-shot timer instead of spinning 120Hz full-6K redraws!)
    private var highlightRect: CGRect?
    private var highlightExpiry: CFAbsoluteTime = 0
    private var highlightClearTimer: Timer?

    // Spring-animated non-occluding callout cards
    private struct AnimatedCard {
        var annotation: OverlayAnnotation
        var size: CGSize
        var titleHeight: CGFloat
        var bodyHeight: CGFloat
        var currentOrigin: CGPoint
        var velocity: CGPoint
        var targetOrigin: CGPoint
        var alpha: CGFloat
        var targetAlpha: CGFloat
        var isRetreating: Bool
        var hasPlacedInitial: Bool
    }
    private var cards: [AnimatedCard] = []

    // Optional live debug grid from NonOccludingLayoutEngine
    private var debugGrid: LayoutDebugGrid?

    // Telemetry pill state
    private var telemetry = TelemetryState()

    // 60 Hz animation timer (runs ONLY during active spring glides / ripples)
    private var animTimer: Timer?
    private var lastTickTime: CFAbsoluteTime = 0
    private var lastDynamicDirtyRect: CGRect = .zero

    private var hudDirtyRect: CGRect {
        let w = min(bounds.width, 1320)
        return CGRect(x: (bounds.width - w) * 0.5, y: 12, width: w, height: 84)
    }

    private static let cardWidth: CGFloat = 310
    private static let cardPad: CGFloat = 13

    private static let titleAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 12.5, weight: .bold),
        .foregroundColor: NSColor(calibratedRed: 0.55, green: 0.90, blue: 1.0, alpha: 1.0),
    ]
    private static let bodyAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 12.0, weight: .regular),
        .foregroundColor: NSColor.white.withAlphaComponent(0.94),
    ]

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Public Controls

    public var hasAnnotations: Bool { !cards.isEmpty }

    public func currentAnnotations() -> [OverlayAnnotation] {
        cards.map(\.annotation)
    }

    public func dismissAnnotations(tags: [String]) {
        if tags.contains(where: { $0.lowercased() == "all" || $0 == "*" }) {
            clearAnnotations()
            return
        }
        let tagSet = Set(tags.map { $0.lowercased() })
        cards.removeAll { tagSet.contains($0.annotation.tag.lowercased()) }
        if cards.isEmpty {
            highlightRect = nil
        }
        needsDisplay = true
    }

    public func pruneAnnotationsNotMatching(bundleID: String) -> Int {
        let before = cards.count
        cards.removeAll { card in
            guard let src = card.annotation.sourceBundleID, !src.isEmpty else { return false }
            return src != bundleID
        }
        let removed = before - cards.count
        if removed > 0 {
            if cards.isEmpty { highlightRect = nil }
            needsDisplay = true
        }
        return removed
    }

    public func updateTelemetry(_ state: TelemetryState) {
        telemetry = state
        guard showHUD else { return }
        setNeedsDisplay(hudDirtyRect)
    }

    public func updateDebugGrid(_ grid: LayoutDebugGrid?) {
        debugGrid = grid
        if showDebugMask {
            needsDisplay = true
        }
    }

    public func moveCursor(toQuartz point: CGPoint, badge: String = "", instant: Bool = false) {
        let local = toLocal(point)
        if instant {
            cursorPos = local
            cursorVelocity = .zero
        } else if !cursorVisible {
            // Spawn near the physical cursor (or top-center) so the human visibly sees the AI cursor glide to the target!
            if let mouseLoc = CGEvent(source: nil)?.location {
                let startLocal = toLocal(mouseLoc)
                cursorPos = CGPoint(x: startLocal.x + 28, y: startLocal.y + 22)
            } else {
                cursorPos = CGPoint(x: bounds.midX, y: 100)
            }
            cursorVelocity = .zero
        }
        cursorTarget = local
        cursorBadgeText = badge
        cursorVisible = true
        ensureAnimating()
    }

    public func hideCursor() {
        cursorVisible = false
        cursorBadgeText = ""
        ensureAnimating()
    }

    public func triggerClickRipple(atQuartz point: CGPoint, isDryRun: Bool = false) {
        let local = toLocal(point)
        let color = isDryRun
            ? NSColor(calibratedRed: 1.0, green: 0.72, blue: 0.18, alpha: 1.0)
            : NSColor(calibratedRed: 0.20, green: 0.78, blue: 1.0, alpha: 1.0)
        ripples.append(Ripple(center: local, startTime: CFAbsoluteTimeGetCurrent(), color: color))
        ensureAnimating()
    }

    public func showHighlight(quartzRect: CGRect, duration: TimeInterval = 3.0) {
        if let prev = highlightRect {
            setNeedsDisplay(prev.insetBy(dx: -24, dy: -24))
        }
        let local = CGRect(
            x: quartzRect.origin.x - screenQuartzOrigin.x,
            y: quartzRect.origin.y - screenQuartzOrigin.y,
            width: quartzRect.width,
            height: quartzRect.height
        )
        highlightRect = local
        highlightExpiry = CFAbsoluteTimeGetCurrent() + duration
        setNeedsDisplay(local.insetBy(dx: -24, dy: -24))

        highlightClearTimer?.invalidate()
        highlightClearTimer = Timer.scheduledTimer(withTimeInterval: duration, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let r = self.highlightRect {
                    self.highlightRect = nil
                    self.setNeedsDisplay(r.insetBy(dx: -24, dy: -24))
                }
                self.highlightClearTimer = nil
            }
        }
    }

    public func setAnnotations(_ items: [OverlayAnnotation]) {
        let existingByID = Dictionary(uniqueKeysWithValues: cards.map { ($0.annotation.id, $0) })
        var updated: [AnimatedCard] = []

        for item in items {
            let measured = Self.measureCard(title: item.title, body: item.body)
            if var prev = existingByID[item.id] {
                prev.annotation = item
                prev.size = measured.size
                prev.titleHeight = measured.titleHeight
                prev.bodyHeight = measured.bodyHeight
                updated.append(prev)
            } else {
                let anchor = toLocal(item.anchorQuartzPoint)
                let initialOrigin = CGPoint(
                    x: min(max(anchor.x + 36, 20), max(20, bounds.width - measured.size.width - 20)),
                    y: min(max(anchor.y - measured.size.height * 0.5, 84), max(84, bounds.height - measured.size.height - 24))
                )
                updated.append(AnimatedCard(
                    annotation: item,
                    size: measured.size,
                    titleHeight: measured.titleHeight,
                    bodyHeight: measured.bodyHeight,
                    currentOrigin: initialOrigin,
                    velocity: .zero,
                    targetOrigin: initialOrigin,
                    alpha: 0.0,
                    targetAlpha: 1.0,
                    isRetreating: false,
                    hasPlacedInitial: false
                ))
            }
        }
        cards = updated
        needsDisplay = true
        if !cards.isEmpty {
            ensureAnimating()
        }
    }

    /// Build layout requests in global Quartz coordinates for NonOccludingLayoutEngine.
    public func currentLayoutRequests() -> [LayoutCardRequest] {
        cards.map { c in
            let prevQuartz: CGRect? = c.hasPlacedInitial
                ? CGRect(
                    x: c.targetOrigin.x + screenQuartzOrigin.x,
                    y: c.targetOrigin.y + screenQuartzOrigin.y,
                    width: c.size.width,
                    height: c.size.height
                )
                : nil
            return LayoutCardRequest(
                id: c.annotation.id,
                anchorQuartzPoint: c.annotation.anchorQuartzPoint,
                highlightQuartzRect: c.annotation.highlightQuartzRect,
                cardSize: c.size,
                previousQuartzRect: prevQuartz
            )
        }
    }

    /// Apply solved non-occluding card targets, triggering 120 Hz spring glides for retreats!
    public func applyLayoutPlacements(_ placements: [UUID: LayoutCardPlacement]) {
        var changed = false
        for i in cards.indices {
            let id = cards[i].annotation.id
            guard let p = placements[id] else { continue }
            let localOrigin = toLocal(p.targetQuartzRect.origin)
            if !cards[i].hasPlacedInitial {
                // Start slightly offset toward anchor for a crisp spring pop-in
                let anchor = toLocal(cards[i].annotation.anchorQuartzPoint)
                cards[i].currentOrigin = CGPoint(
                    x: localOrigin.x + (anchor.x - (localOrigin.x + cards[i].size.width * 0.5)) * 0.08,
                    y: localOrigin.y + (anchor.y - (localOrigin.y + cards[i].size.height * 0.5)) * 0.08
                )
                cards[i].hasPlacedInitial = true
                changed = true
            }
            if hypot(cards[i].targetOrigin.x - localOrigin.x, cards[i].targetOrigin.y - localOrigin.y) > 1.0 {
                cards[i].targetOrigin = localOrigin
                changed = true
            }
            cards[i].isRetreating = p.isRetreating
            // If forced over very high occupancy even after retreat, gently lower opacity so user can read through
            let desiredAlpha: CGFloat = p.occlusionScore > 14.0 ? 0.34 : 1.0
            if abs(cards[i].targetAlpha - desiredAlpha) > 0.01 {
                cards[i].targetAlpha = desiredAlpha
                changed = true
            }
        }
        if changed {
            ensureAnimating()
        }
    }

    public func clearAnnotations() {
        cards.removeAll()
        highlightRect = nil
        needsDisplay = true
    }

    // MARK: - Card Metrics

    private static func measureCard(title: String, body: String) -> (size: CGSize, titleHeight: CGFloat, bodyHeight: CGFloat) {
        let contentW = cardWidth - cardPad * 2
        let titleBox = (title as NSString).boundingRect(
            with: CGSize(width: contentW, height: 60),
            options: [.usesLineFragmentOrigin],
            attributes: titleAttrs
        )
        let bodyBox = (body as NSString).boundingRect(
            with: CGSize(width: contentW, height: 280),
            options: [.usesLineFragmentOrigin],
            attributes: bodyAttrs
        )
        let h = ceil(cardPad + titleBox.height + 6 + bodyBox.height + cardPad)
        return (CGSize(width: cardWidth, height: max(64, h)), ceil(titleBox.height), ceil(bodyBox.height))
    }

    // MARK: - Animation Loop (120 Hz)

    private func toLocal(_ quartzPoint: CGPoint) -> CGPoint {
        CGPoint(x: quartzPoint.x - screenQuartzOrigin.x, y: quartzPoint.y - screenQuartzOrigin.y)
    }

    private func ensureAnimating() {
        if animTimer != nil { return }
        lastTickTime = CFAbsoluteTimeGetCurrent()
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.stepAnimation()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        animTimer = timer
    }

    private func stepAnimation() {
        let now = CFAbsoluteTimeGetCurrent()
        let dt = CGFloat(min(max(now - lastTickTime, 1.0 / 240.0), 1.0 / 24.0))
        lastTickTime = now

        var stillNeedsAnim = false

        // 1. AI Cursor spring
        let stiffness: CGFloat = 420.0
        let damping: CGFloat = 34.0
        let dx = cursorTarget.x - cursorPos.x
        let dy = cursorTarget.y - cursorPos.y
        cursorVelocity.x += (stiffness * dx - damping * cursorVelocity.x) * dt
        cursorVelocity.y += (stiffness * dy - damping * cursorVelocity.y) * dt
        cursorPos.x += cursorVelocity.x * dt
        cursorPos.y += cursorVelocity.y * dt

        if dx * dx + dy * dy > 0.25 || cursorVelocity.x * cursorVelocity.x + cursorVelocity.y * cursorVelocity.y > 1.0 {
            stillNeedsAnim = true
            trailPoints.append((cursorPos, now))
        } else {
            cursorPos = cursorTarget
            cursorVelocity = .zero
        }

        trailPoints.removeAll { now - $0.time > 0.18 }
        if !trailPoints.isEmpty { stillNeedsAnim = true }

        let targetAlpha: CGFloat = cursorVisible ? 1.0 : 0.0
        if abs(targetAlpha - cursorAlpha) > 0.01 {
            cursorAlpha += (targetAlpha - cursorAlpha) * min(1.0, dt * 14.0)
            stillNeedsAnim = true
        } else {
            cursorAlpha = targetAlpha
        }

        // 2. Callout cards spring-retreat physics
        let cardStiff: CGFloat = 260.0
        let cardDamp: CGFloat = 27.0
        for i in cards.indices {
            let cdx = cards[i].targetOrigin.x - cards[i].currentOrigin.x
            let cdy = cards[i].targetOrigin.y - cards[i].currentOrigin.y
            cards[i].velocity.x += (cardStiff * cdx - cardDamp * cards[i].velocity.x) * dt
            cards[i].velocity.y += (cardStiff * cdy - cardDamp * cards[i].velocity.y) * dt
            cards[i].currentOrigin.x += cards[i].velocity.x * dt
            cards[i].currentOrigin.y += cards[i].velocity.y * dt

            if cdx * cdx + cdy * cdy > 0.5 || cards[i].velocity.x * cards[i].velocity.x + cards[i].velocity.y * cards[i].velocity.y > 1.5 {
                stillNeedsAnim = true
            } else {
                cards[i].currentOrigin = cards[i].targetOrigin
                cards[i].velocity = .zero
            }

            let ad = cards[i].targetAlpha - cards[i].alpha
            if abs(ad) > 0.01 {
                cards[i].alpha += ad * min(1.0, dt * 10.0)
                stillNeedsAnim = true
            } else {
                cards[i].alpha = cards[i].targetAlpha
            }

            if cards[i].annotation.isThinkingPlaceholder {
                stillNeedsAnim = true
            }
        }

        // 3. Ripples (highlightRect is now cleared via one-shot timer so it never spins full-screen 60Hz redraws!)
        ripples.removeAll { now - $0.startTime > 0.55 }
        if !ripples.isEmpty { stillNeedsAnim = true }

        if highlightRect != nil && now > highlightExpiry {
            let expired = highlightRect!
            highlightRect = nil
            setNeedsDisplay(expired.insetBy(dx: -24, dy: -24))
        }

        if !cards.isEmpty || showDebugMask {
            needsDisplay = true
        } else {
            // Dirty-rect invalidation ONLY around cursor + trail + ripples (saves ~98% of 6K pixel rasterization!)
            var dirty = CGRect(x: cursorPos.x - 110, y: cursorPos.y - 60, width: 320, height: 140)
            for tp in trailPoints {
                dirty = dirty.union(CGRect(x: tp.point.x - 24, y: tp.point.y - 24, width: 48, height: 48))
            }
            for rp in ripples {
                dirty = dirty.union(CGRect(x: rp.center.x - 75, y: rp.center.y - 75, width: 150, height: 150))
            }
            let combined = lastDynamicDirtyRect.isEmpty ? dirty : dirty.union(lastDynamicDirtyRect)
            lastDynamicDirtyRect = dirty
            setNeedsDisplay(combined.intersection(bounds))
        }

        if !stillNeedsAnim {
            animTimer?.invalidate()
            animTimer = nil
        }
    }

    // MARK: - Drawing

    public override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.clear(dirtyRect)
        let now = CFAbsoluteTimeGetCurrent()

        if showDebugMask, let dg = debugGrid {
            drawDebugMask(dg, in: ctx)
        }
        if highlightRect != nil {
            drawHighlight(in: ctx, now: now)
        }
        if !cards.isEmpty {
            drawCards(in: ctx, now: now)
        }
        if !ripples.isEmpty {
            drawRipples(in: ctx, now: now)
        }
        if cursorAlpha > 0.01 || !trailPoints.isEmpty {
            drawCursorAndTrail(in: ctx, now: now)
        }
        if showHUD && dirtyRect.intersects(hudDirtyRect) {
            drawTelemetryPill(in: ctx)
        }
    }

    private func drawDebugMask(_ dg: LayoutDebugGrid, in ctx: CGContext) {
        ctx.saveGState()
        let cellW = bounds.width / CGFloat(dg.cols)
        let cellH = bounds.height / CGFloat(dg.rows)

        // Heatmap grid: red/amber = high cost (do not occlude), transparent = safe whitespace
        for r in 0..<dg.rows {
            for c in 0..<dg.cols {
                let h = dg.heat[r * dg.cols + c]
                guard h > 0.04 else { continue }
                let rect = CGRect(x: CGFloat(c) * cellW, y: CGFloat(r) * cellH, width: cellW, height: cellH)
                let color: NSColor
                if h > 0.65 {
                    color = NSColor(calibratedRed: 1.0, green: 0.25, blue: 0.28, alpha: CGFloat(min(0.28, h * 0.30)))
                } else if h > 0.22 {
                    color = NSColor(calibratedRed: 1.0, green: 0.72, blue: 0.18, alpha: CGFloat(h * 0.24))
                } else {
                    color = NSColor(calibratedRed: 0.25, green: 0.85, blue: 0.65, alpha: CGFloat(h * 0.20))
                }
                ctx.setFillColor(color.cgColor)
                ctx.fill(rect)
            }
        }

        // Vision OCR bounding boxes
        ctx.setStrokeColor(NSColor(calibratedRed: 0.30, green: 0.92, blue: 0.52, alpha: 0.40).cgColor)
        ctx.setLineWidth(1.0)
        for qRect in dg.ocrRects {
            let lr = CGRect(
                x: qRect.origin.x - screenQuartzOrigin.x,
                y: qRect.origin.y - screenQuartzOrigin.y,
                width: qRect.width,
                height: qRect.height
            )
            ctx.stroke(lr)
        }

        // Caret reading corridor
        if let rz = dg.readingZoneRect {
            let lr = CGRect(
                x: rz.origin.x - screenQuartzOrigin.x,
                y: rz.origin.y - screenQuartzOrigin.y,
                width: rz.width,
                height: rz.height
            )
            ctx.setStrokeColor(NSColor(calibratedRed: 0.75, green: 0.45, blue: 1.0, alpha: 0.85).cgColor)
            ctx.setLineWidth(1.8)
            ctx.setLineDash(phase: 0, lengths: [6, 4])
            ctx.stroke(lr)
        }

        // Mouse exclusion bubble
        let mc = toLocal(dg.mouseBubbleCenter)
        let mr = dg.mouseBubbleRadius
        ctx.setStrokeColor(NSColor(calibratedRed: 0.25, green: 0.85, blue: 1.0, alpha: 0.75).cgColor)
        ctx.setLineWidth(1.5)
        ctx.setLineDash(phase: 0, lengths: [5, 5])
        ctx.strokeEllipse(in: CGRect(x: mc.x - mr, y: mc.y - mr, width: mr * 2, height: mr * 2))

        ctx.restoreGState()
    }

    private func drawHighlight(in ctx: CGContext, now: CFAbsoluteTime) {
        guard let rect = highlightRect else { return }
        let remaining = max(0, highlightExpiry - now)
        let alpha = CGFloat(min(1.0, remaining * 2.5))
        let padded = rect.insetBy(dx: -4, dy: -4)
        let path = CGPath(roundedRect: padded, cornerWidth: 8, cornerHeight: 8, transform: nil)

        ctx.saveGState()
        ctx.setFillColor(NSColor(calibratedRed: 0.18, green: 0.72, blue: 1.0, alpha: 0.12 * alpha).cgColor)
        ctx.addPath(path)
        ctx.fillPath()

        ctx.setStrokeColor(NSColor(calibratedRed: 0.25, green: 0.80, blue: 1.0, alpha: 0.90 * alpha).cgColor)
        ctx.setLineWidth(2.2)
        ctx.addPath(path)
        ctx.strokePath()
        ctx.restoreGState()
    }

    private func drawRipples(in ctx: CGContext, now: CFAbsoluteTime) {
        for r in ripples {
            let t = CGFloat((now - r.startTime) / 0.55)
            guard t >= 0, t <= 1 else { continue }
            let eased = 1.0 - pow(1.0 - t, 3)
            let radius = 8.0 + eased * 38.0
            let alpha = (1.0 - t) * 0.85
            let rect = CGRect(x: r.center.x - radius, y: r.center.y - radius, width: radius * 2, height: radius * 2)

            ctx.saveGState()
            ctx.setStrokeColor(r.color.withAlphaComponent(alpha).cgColor)
            ctx.setLineWidth(3.0 * (1.0 - t * 0.5))
            ctx.strokeEllipse(in: rect)
            ctx.restoreGState()
        }
    }

    private func drawCursorAndTrail(in ctx: CGContext, now: CFAbsoluteTime) {
        guard cursorAlpha > 0.01 else { return }
        ctx.saveGState()

        if trailPoints.count >= 2 {
            for i in 1..<trailPoints.count {
                let p0 = trailPoints[i - 1]
                let p1 = trailPoints[i]
                let age = CGFloat(now - p1.time) / 0.18
                let a = max(0, (1.0 - age)) * 0.35 * cursorAlpha
                ctx.setStrokeColor(NSColor(calibratedRed: 0.22, green: 0.78, blue: 1.0, alpha: a).cgColor)
                ctx.setLineWidth(max(1.0, 5.0 * (1.0 - age)))
                ctx.setLineCap(.round)
                ctx.beginPath()
                ctx.move(to: p0.point)
                ctx.addLine(to: p1.point)
                ctx.strokePath()
            }
        }

        ctx.translateBy(x: cursorPos.x, y: cursorPos.y)
        let arrow = CGMutablePath()
        arrow.move(to: CGPoint(x: 0, y: 0))
        arrow.addLine(to: CGPoint(x: 0, y: 22))
        arrow.addLine(to: CGPoint(x: 6.2, y: 17.0))
        arrow.addLine(to: CGPoint(x: 10.6, y: 25.0))
        arrow.addLine(to: CGPoint(x: 13.8, y: 23.3))
        arrow.addLine(to: CGPoint(x: 9.4, y: 15.2))
        arrow.addLine(to: CGPoint(x: 16.5, y: 15.0))
        arrow.closeSubpath()

        ctx.setShadow(
            offset: CGSize(width: 0, height: -2),
            blur: 8,
            color: NSColor(calibratedRed: 0.15, green: 0.75, blue: 1.0, alpha: 0.75 * cursorAlpha).cgColor
        )
        ctx.addPath(arrow)
        ctx.setFillColor(NSColor(calibratedRed: 0.16, green: 0.72, blue: 1.0, alpha: 0.96 * cursorAlpha).cgColor)
        ctx.fillPath()

        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        ctx.addPath(arrow)
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.95 * cursorAlpha).cgColor)
        ctx.setLineWidth(1.5)
        ctx.strokePath()

        if !cursorBadgeText.isEmpty {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
                .foregroundColor: NSColor.white.withAlphaComponent(cursorAlpha),
            ]
            let nsStr = cursorBadgeText as NSString
            let sz = nsStr.size(withAttributes: attrs)
            let pillRect = CGRect(x: 18, y: 18, width: sz.width + 14, height: sz.height + 6)
            let pillPath = CGPath(roundedRect: pillRect, cornerWidth: 7, cornerHeight: 7, transform: nil)
            ctx.addPath(pillPath)
            ctx.setFillColor(NSColor(calibratedRed: 0.08, green: 0.11, blue: 0.18, alpha: 0.88 * cursorAlpha).cgColor)
            ctx.fillPath()
            ctx.addPath(pillPath)
            ctx.setStrokeColor(NSColor(calibratedRed: 0.25, green: 0.80, blue: 1.0, alpha: 0.75 * cursorAlpha).cgColor)
            ctx.setLineWidth(1.0)
            ctx.strokePath()
            nsStr.draw(at: CGPoint(x: pillRect.minX + 7, y: pillRect.minY + 3), withAttributes: attrs)
        }

        ctx.restoreGState()
    }

    private func drawCards(in ctx: CGContext, now: CFAbsoluteTime) {
        for card in cards {
            guard card.alpha > 0.02 else { continue }
            let item = card.annotation
            let anchor = toLocal(item.anchorQuartzPoint)
            let cardRect = CGRect(origin: card.currentOrigin, size: card.size)

            ctx.saveGState()

            // Highlight target box if attached
            var tetherTarget = anchor
            if let qRect = item.highlightQuartzRect {
                let localRect = CGRect(
                    x: qRect.origin.x - screenQuartzOrigin.x,
                    y: qRect.origin.y - screenQuartzOrigin.y,
                    width: qRect.width,
                    height: qRect.height
                ).insetBy(dx: -3, dy: -3)
                let p = CGPath(roundedRect: localRect, cornerWidth: 7, cornerHeight: 7, transform: nil)
                ctx.setFillColor(NSColor(calibratedRed: 0.22, green: 0.78, blue: 1.0, alpha: 0.10 * card.alpha).cgColor)
                ctx.addPath(p)
                ctx.fillPath()
                ctx.setStrokeColor(NSColor(calibratedRed: 0.25, green: 0.84, blue: 1.0, alpha: 0.85 * card.alpha).cgColor)
                ctx.setLineWidth(1.8)
                ctx.addPath(p)
                ctx.strokePath()
                // Attach leader line to nearest point on highlight rect border
                tetherTarget = CGPoint(
                    x: min(max(cardRect.midX, localRect.minX), localRect.maxX),
                    y: min(max(cardRect.midY, localRect.minY), localRect.maxY)
                )
            }

            // Pick cleanest attachment edge on card facing anchor
            let attachPt: CGPoint
            let c1: CGPoint
            let c2: CGPoint
            let dx = tetherTarget.x - cardRect.midX
            let dy = tetherTarget.y - cardRect.midY
            if abs(dx) >= abs(dy) {
                let edgeX = dx >= 0 ? cardRect.maxX : cardRect.minX
                let edgeY = min(max(tetherTarget.y, cardRect.minY + 16), cardRect.maxY - 16)
                attachPt = CGPoint(x: edgeX, y: edgeY)
                let midX = (tetherTarget.x + attachPt.x) * 0.5
                c1 = CGPoint(x: midX, y: tetherTarget.y)
                c2 = CGPoint(x: midX, y: attachPt.y)
            } else {
                let edgeY = dy >= 0 ? cardRect.maxY : cardRect.minY
                let edgeX = min(max(tetherTarget.x, cardRect.minX + 18), cardRect.maxX - 18)
                attachPt = CGPoint(x: edgeX, y: edgeY)
                let midY = (tetherTarget.y + attachPt.y) * 0.5
                c1 = CGPoint(x: tetherTarget.x, y: midY)
                c2 = CGPoint(x: attachPt.x, y: midY)
            }

            // Curved glowing leader line
            ctx.setStrokeColor(NSColor(calibratedRed: 0.30, green: 0.84, blue: 1.0, alpha: 0.72 * card.alpha).cgColor)
            ctx.setLineWidth(1.6)
            ctx.beginPath()
            ctx.move(to: tetherTarget)
            ctx.addCurve(to: attachPt, control1: c1, control2: c2)
            ctx.strokePath()

            // Anchor dot + outer halo
            ctx.setFillColor(NSColor(calibratedRed: 0.25, green: 0.84, blue: 1.0, alpha: 0.26 * card.alpha).cgColor)
            ctx.fillEllipse(in: CGRect(x: tetherTarget.x - 8, y: tetherTarget.y - 8, width: 16, height: 16))
            ctx.setFillColor(NSColor(calibratedRed: 0.32, green: 0.88, blue: 1.0, alpha: 0.96 * card.alpha).cgColor)
            ctx.fillEllipse(in: CGRect(x: tetherTarget.x - 4, y: tetherTarget.y - 4, width: 8, height: 8))

            // Glass card body
            let pulse = item.isThinkingPlaceholder ? CGFloat(0.72 + 0.28 * sin(now * 6.0)) : 1.0
            let cardPath = CGPath(roundedRect: cardRect, cornerWidth: 14, cornerHeight: 14, transform: nil)
            ctx.setShadow(
                offset: CGSize(width: 0, height: -5),
                blur: 18,
                color: NSColor.black.withAlphaComponent(0.45 * card.alpha).cgColor
            )
            ctx.addPath(cardPath)
            ctx.setFillColor(NSColor(calibratedRed: 0.06, green: 0.08, blue: 0.13, alpha: 0.92 * card.alpha).cgColor)
            ctx.fillPath()

            ctx.setShadow(offset: .zero, blur: 0, color: nil)
            let borderColor = card.isRetreating
                ? NSColor(calibratedRed: 0.98, green: 0.78, blue: 0.30, alpha: 0.78 * card.alpha)
                : NSColor(calibratedRed: 0.32, green: 0.82, blue: 1.0, alpha: 0.58 * pulse * card.alpha)
            ctx.addPath(cardPath)
            ctx.setStrokeColor(borderColor.cgColor)
            ctx.setLineWidth(1.15)
            ctx.strokePath()

            // Draw card title & body
            let pad = Self.cardPad
            let contentW = cardRect.width - pad * 2
            var tAttrs = Self.titleAttrs
            tAttrs[.foregroundColor] = NSColor(calibratedRed: 0.55, green: 0.90, blue: 1.0, alpha: card.alpha)
            var bAttrs = Self.bodyAttrs
            bAttrs[.foregroundColor] = NSColor.white.withAlphaComponent(0.93 * card.alpha)

            (item.title as NSString).draw(
                in: CGRect(x: cardRect.minX + pad, y: cardRect.minY + pad, width: contentW, height: card.titleHeight + 2),
                withAttributes: tAttrs
            )
            (item.body as NSString).draw(
                in: CGRect(x: cardRect.minX + pad, y: cardRect.minY + pad + card.titleHeight + 6, width: contentW, height: card.bodyHeight + 4),
                withAttributes: bAttrs
            )

            ctx.restoreGState()
        }
    }

    private func drawTelemetryPill(in ctx: CGContext) {
        let isVoiceSpeakingNow = telemetry.voiceListening
        let isActiveWork: Bool
        let dotColor: NSColor
        if isVoiceSpeakingNow {
            dotColor = NSColor(calibratedRed: 1.0, green: 0.34, blue: 0.42, alpha: 1.0)
            isActiveWork = true
        } else {
            switch telemetry.mode {
            case .idle:
                dotColor = telemetry.voiceActive
                    ? NSColor(calibratedRed: 0.24, green: 0.90, blue: 0.68, alpha: 1.0)
                    : NSColor(calibratedRed: 0.28, green: 0.88, blue: 0.52, alpha: 1.0)
                isActiveWork = false
            case .prewarming:
                dotColor = NSColor(calibratedRed: 0.28, green: 0.88, blue: 0.52, alpha: 0.78)
                isActiveWork = false
            case .thinkingFast, .acting:
                dotColor = NSColor(calibratedRed: 0.22, green: 0.82, blue: 1.0, alpha: 1.0)
                isActiveWork = true
            case .thinkingDeep:
                dotColor = NSColor(calibratedRed: 0.72, green: 0.52, blue: 1.0, alpha: 1.0)
                isActiveWork = true
            case .multiStep:
                dotColor = NSColor(calibratedRed: 0.30, green: 0.86, blue: 1.0, alpha: 1.0)
                isActiveWork = true
            case .paused, .humanOverride, .aborted:
                dotColor = NSColor(calibratedRed: 1.0, green: 0.58, blue: 0.22, alpha: 1.0)
                isActiveWork = false
            case .error:
                dotColor = NSColor(calibratedRed: 1.0, green: 0.30, blue: 0.34, alpha: 1.0)
                isActiveWork = false
            }
        }

        // Keep the top pill crystal clear and human-readable: show live speech OR what Helldive is actively working on!
        var primaryText: String
        if isVoiceSpeakingNow {
            if !telemetry.voiceTranscript.isEmpty {
                primaryText = "🎙 “\(telemetry.voiceTranscript.suffix(76))”"
            } else {
                primaryText = "🎙 Listening…"
            }
        } else if !telemetry.statusMessage.isEmpty {
            primaryText = telemetry.voiceActive ? "🎙 " + telemetry.statusMessage : telemetry.statusMessage
        } else {
            primaryText = telemetry.voiceActive ? "🎙 Voice live · Just talk" : "Helldive · ⌥Space type · ⌥⇧Space voice"
        }
        if telemetry.dryRunMode {
            primaryText = "[DRY-RUN] " + primaryText
        }

        // Only append verbose engineering telemetry when the Layout/Debug Mask toggle is enabled
        if showDebugMask {
            var dbg: [String] = [telemetry.cacheStatus]
            if !telemetry.clefStatus.isEmpty { dbg.append("Clef:\(telemetry.clefStatus)") }
            if telemetry.lastOCRCount > 0 { dbg.append("OCR:\(telemetry.lastOCRCount)") }
            if let s1 = telemetry.lastSys1 {
                dbg.append(String(format: "LLM:%.0fms", s1.totalMs))
            }
            primaryText += "   │   " + dbg.joined(separator: " · ")
        }

        let fontSize: CGFloat = isActiveWork ? 13.0 : 12.0
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: fontSize, weight: isActiveWork ? .medium : .regular),
            .foregroundColor: NSColor.white.withAlphaComponent(isActiveWork ? 0.96 : 0.84),
        ]
        let nsText = primaryText as NSString
        let textSize = nsText.size(withAttributes: attrs)
        let pillW = min(bounds.width - 80, max(160, textSize.width + 46))
        let pillH: CGFloat = isActiveWork ? 34 : 28
        let pillRect = CGRect(x: (bounds.width - pillW) * 0.5, y: 34, width: pillW, height: pillH)
        let path = CGPath(roundedRect: pillRect, cornerWidth: pillH * 0.5, cornerHeight: pillH * 0.5, transform: nil)

        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -3),
            blur: isActiveWork ? 16 : 10,
            color: NSColor.black.withAlphaComponent(isActiveWork ? 0.45 : 0.30).cgColor
        )
        ctx.addPath(path)
        ctx.setFillColor(NSColor(calibratedRed: 0.06, green: 0.08, blue: 0.13, alpha: isActiveWork ? 0.92 : 0.78).cgColor)
        ctx.fillPath()

        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        ctx.addPath(path)
        let strokeColor = isActiveWork
            ? dotColor.withAlphaComponent(0.45)
            : NSColor.white.withAlphaComponent(0.14)
        ctx.setStrokeColor(strokeColor.cgColor)
        ctx.setLineWidth(isActiveWork ? 1.25 : 1.0)
        ctx.strokePath()

        // Glowing live status dot (pulses smoothly when actively working)
        let dotCenter = CGPoint(x: pillRect.minX + 18, y: pillRect.midY)
        if isActiveWork {
            let pulse = CGFloat(0.22 + 0.18 * sin(CFAbsoluteTimeGetCurrent() * 5.0))
            ctx.setFillColor(dotColor.withAlphaComponent(pulse).cgColor)
            ctx.fillEllipse(in: CGRect(x: dotCenter.x - 8, y: dotCenter.y - 8, width: 16, height: 16))
        }
        ctx.setFillColor(dotColor.cgColor)
        ctx.fillEllipse(in: CGRect(x: dotCenter.x - 4.5, y: dotCenter.y - 4.5, width: 9, height: 9))

        nsText.draw(
            in: CGRect(x: pillRect.minX + 32, y: pillRect.minY + (pillH - textSize.height) * 0.5, width: pillW - 44, height: textSize.height + 2),
            withAttributes: attrs
        )
        ctx.restoreGState()
    }
}
