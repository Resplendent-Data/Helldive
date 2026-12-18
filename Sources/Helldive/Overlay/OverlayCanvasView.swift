import AppKit
import CoreGraphics
import Foundation

/// Teenage Engineering x Neumorphism hardware palette (OP-1 Field / TP-7 inspired):
/// Matte warm off-white surfaces, crisp charcoal ink, machined hairlines, and International Signal Orange accents.
private enum TEPalette {
    static let chassisLight = NSColor(calibratedRed: 0.953, green: 0.949, blue: 0.929, alpha: 1.0)    // #F3F2ED
    static let chassisCard = NSColor(calibratedRed: 0.957, green: 0.953, blue: 0.933, alpha: 0.98)    // #F4F3EE
    static let chassisWell = NSColor(calibratedRed: 0.886, green: 0.878, blue: 0.847, alpha: 1.0)     // #E2E0D8
    static let inkPrimary = NSColor(calibratedRed: 0.110, green: 0.110, blue: 0.102, alpha: 1.0)      // #1C1C1A
    static let inkMuted = NSColor(calibratedRed: 0.420, green: 0.416, blue: 0.392, alpha: 1.0)        // #6B6A64
    static let signalOrange = NSColor(calibratedRed: 1.000, green: 0.310, blue: 0.000, alpha: 1.0)    // #FF4F00
    static let ledLive = NSColor(calibratedRed: 0.122, green: 0.659, blue: 0.400, alpha: 1.0)         // #1FA866
    static let ledRecord = NSColor(calibratedRed: 0.898, green: 0.180, blue: 0.180, alpha: 1.0)       // #E52E2E
    static let ledCaution = NSColor(calibratedRed: 0.898, green: 0.584, blue: 0.000, alpha: 1.0)      // #E59500
    static let dropShadow = NSColor(calibratedRed: 0.110, green: 0.110, blue: 0.094, alpha: 0.19)
    static let bevelHighlight = NSColor.white.withAlphaComponent(0.86)
    static let hairline = NSColor(calibratedRed: 0.110, green: 0.110, blue: 0.094, alpha: 0.13)
}

/// 60 Hz active-only flipped CoreGraphics canvas rendering Helldive's Teenage Engineering x Neumorphism HUD:
/// - Precision matte off-white industrial pointer with International Orange core dot & crisp switch-click reticle
/// - Machined orange viewfinder corner brackets for highlighted target regions
/// - Spring-animated non-occluding tactile spec cards with drafting leader lines
/// - Top-center matte off-white hardware status strip with recessed LED socket & monospace mode tag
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

    // Active mechanical switch click rings
    private struct Ripple {
        let center: CGPoint
        let startTime: CFAbsoluteTime
        let color: NSColor
    }
    private var ripples: [Ripple] = []

    // Active highlight box (static, cleared by one-shot timer so idle CPU stays near 0%)
    private var highlightRect: CGRect?
    private var highlightExpiry: CFAbsoluteTime = 0
    private var highlightClearTimer: Timer?

    // Spring-animated non-occluding spec cards
    private struct AnimatedCard {
        var annotation: OverlayAnnotation
        var size: CGSize
        var headerHeight: CGFloat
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

    // Telemetry strip state
    private var telemetry = TelemetryState()

    // 60 Hz animation timer (runs ONLY during active spring glides / click switches)
    private var animTimer: Timer?
    private var lastTickTime: CFAbsoluteTime = 0
    private var lastDynamicDirtyRect: CGRect = .zero

    private var hudDirtyRect: CGRect {
        let w = min(bounds.width, 1360)
        return CGRect(x: (bounds.width - w) * 0.5, y: 12, width: w, height: 86)
    }

    private static let cardWidth: CGFloat = 316
    private static let cardPad: CGFloat = 14
    private static let cardHeaderHeight: CGFloat = 30

    private static let cardTitleAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedSystemFont(ofSize: 10.5, weight: .bold),
        .foregroundColor: TEPalette.inkPrimary,
        .kern: 0.6,
    ]
    private static let cardBodyAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 12.5, weight: .regular),
        .foregroundColor: TEPalette.inkPrimary.withAlphaComponent(0.90),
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
            if let mouseLoc = CGEvent(source: nil)?.location {
                let startLocal = toLocal(mouseLoc)
                cursorPos = CGPoint(x: startLocal.x + 24, y: startLocal.y + 18)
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
        let color = isDryRun ? TEPalette.ledCaution : TEPalette.signalOrange
        ripples.append(Ripple(center: local, startTime: CFAbsoluteTimeGetCurrent(), color: color))
        ensureAnimating()
    }

    public func showHighlight(quartzRect: CGRect, duration: TimeInterval = 3.0) {
        if let prev = highlightRect {
            setNeedsDisplay(prev.insetBy(dx: -28, dy: -28))
        }
        let local = CGRect(
            x: quartzRect.origin.x - screenQuartzOrigin.x,
            y: quartzRect.origin.y - screenQuartzOrigin.y,
            width: quartzRect.width,
            height: quartzRect.height
        )
        highlightRect = local
        highlightExpiry = CFAbsoluteTimeGetCurrent() + duration
        setNeedsDisplay(local.insetBy(dx: -28, dy: -28))

        highlightClearTimer?.invalidate()
        highlightClearTimer = Timer.scheduledTimer(withTimeInterval: duration, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let r = self.highlightRect {
                    self.highlightRect = nil
                    self.setNeedsDisplay(r.insetBy(dx: -28, dy: -28))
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
                prev.headerHeight = measured.headerHeight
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
                    headerHeight: measured.headerHeight,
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

    /// Apply solved non-occluding card targets, triggering smooth spring glides for retreats.
    public func applyLayoutPlacements(_ placements: [UUID: LayoutCardPlacement]) {
        var changed = false
        for i in cards.indices {
            let id = cards[i].annotation.id
            guard let p = placements[id] else { continue }
            let localOrigin = toLocal(p.targetQuartzRect.origin)
            if !cards[i].hasPlacedInitial {
                let anchor = toLocal(cards[i].annotation.anchorQuartzPoint)
                cards[i].currentOrigin = CGPoint(
                    x: localOrigin.x + (anchor.x - (localOrigin.x + cards[i].size.width * 0.5)) * 0.06,
                    y: localOrigin.y + (anchor.y - (localOrigin.y + cards[i].size.height * 0.5)) * 0.06
                )
                cards[i].hasPlacedInitial = true
                changed = true
            }
            if hypot(cards[i].targetOrigin.x - localOrigin.x, cards[i].targetOrigin.y - localOrigin.y) > 1.0 {
                cards[i].targetOrigin = localOrigin
                changed = true
            }
            cards[i].isRetreating = p.isRetreating
            let desiredAlpha: CGFloat = p.occlusionScore > 14.0 ? 0.38 : 1.0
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

    private static func measureCard(title: String, body: String) -> (size: CGSize, headerHeight: CGFloat, bodyHeight: CGFloat) {
        let contentW = cardWidth - cardPad * 2
        let bodyBox = (body as NSString).boundingRect(
            with: CGSize(width: contentW, height: 280),
            options: [.usesLineFragmentOrigin],
            attributes: cardBodyAttrs
        )
        let bodyH = ceil(max(18, bodyBox.height))
        let totalH = ceil(cardHeaderHeight + 10 + bodyH + cardPad)
        return (CGSize(width: cardWidth, height: max(74, totalH)), cardHeaderHeight, bodyH)
    }

    // MARK: - Animation Loop (60 Hz On-Demand)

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
        let stiffness: CGFloat = 460.0
        let damping: CGFloat = 36.0
        let dx = cursorTarget.x - cursorPos.x
        let dy = cursorTarget.y - cursorPos.y
        cursorVelocity.x += (stiffness * dx - damping * cursorVelocity.x) * dt
        cursorVelocity.y += (stiffness * dy - damping * cursorVelocity.y) * dt
        cursorPos.x += cursorVelocity.x * dt
        cursorPos.y += cursorVelocity.y * dt

        if dx * dx + dy * dy > 0.25 || cursorVelocity.x * cursorVelocity.x + cursorVelocity.y * cursorVelocity.y > 1.0 {
            stillNeedsAnim = true
            if let last = trailPoints.last {
                if hypot(cursorPos.x - last.point.x, cursorPos.y - last.point.y) >= 14.0 {
                    trailPoints.append((cursorPos, now))
                }
            } else {
                trailPoints.append((cursorPos, now))
            }
        } else {
            cursorPos = cursorTarget
            cursorVelocity = .zero
        }

        trailPoints.removeAll { now - $0.time > 0.13 }
        if trailPoints.count > 4 {
            trailPoints.removeFirst(trailPoints.count - 4)
        }
        if !trailPoints.isEmpty { stillNeedsAnim = true }

        let targetAlpha: CGFloat = cursorVisible ? 1.0 : 0.0
        if abs(targetAlpha - cursorAlpha) > 0.01 {
            cursorAlpha += (targetAlpha - cursorAlpha) * min(1.0, dt * 15.0)
            stillNeedsAnim = true
        } else {
            cursorAlpha = targetAlpha
        }

        // 2. Callout cards spring-retreat physics
        let cardStiff: CGFloat = 280.0
        let cardDamp: CGFloat = 28.0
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
                cards[i].alpha += ad * min(1.0, dt * 11.0)
                stillNeedsAnim = true
            } else {
                cards[i].alpha = cards[i].targetAlpha
            }

            if cards[i].annotation.isThinkingPlaceholder {
                stillNeedsAnim = true
            }
        }

        // 3. Click shutter rings
        ripples.removeAll { now - $0.startTime > 0.32 }
        if !ripples.isEmpty { stillNeedsAnim = true }

        if highlightRect != nil && now > highlightExpiry {
            let expired = highlightRect!
            highlightRect = nil
            setNeedsDisplay(expired.insetBy(dx: -28, dy: -28))
        }

        if !cards.isEmpty || showDebugMask {
            needsDisplay = true
        } else {
            var dirty = CGRect(x: cursorPos.x - 80, y: cursorPos.y - 50, width: 320, height: 120)
            for tp in trailPoints {
                dirty = dirty.union(CGRect(x: tp.point.x - 12, y: tp.point.y - 12, width: 24, height: 24))
            }
            for rp in ripples {
                dirty = dirty.union(CGRect(x: rp.center.x - 46, y: rp.center.y - 46, width: 92, height: 92))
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

        for r in 0..<dg.rows {
            for c in 0..<dg.cols {
                let h = dg.heat[r * dg.cols + c]
                guard h > 0.04 else { continue }
                let rect = CGRect(x: CGFloat(c) * cellW, y: CGFloat(r) * cellH, width: cellW, height: cellH)
                let color: NSColor
                if h > 0.65 {
                    color = TEPalette.signalOrange.withAlphaComponent(CGFloat(min(0.24, h * 0.26)))
                } else if h > 0.22 {
                    color = TEPalette.ledCaution.withAlphaComponent(CGFloat(h * 0.20))
                } else {
                    color = TEPalette.ledLive.withAlphaComponent(CGFloat(h * 0.16))
                }
                ctx.setFillColor(color.cgColor)
                ctx.fill(rect)
            }
        }

        ctx.setStrokeColor(TEPalette.inkPrimary.withAlphaComponent(0.28).cgColor)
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

        if let rz = dg.readingZoneRect {
            let lr = CGRect(
                x: rz.origin.x - screenQuartzOrigin.x,
                y: rz.origin.y - screenQuartzOrigin.y,
                width: rz.width,
                height: rz.height
            )
            ctx.setStrokeColor(TEPalette.signalOrange.withAlphaComponent(0.80).cgColor)
            ctx.setLineWidth(1.5)
            ctx.setLineDash(phase: 0, lengths: [5, 4])
            ctx.stroke(lr)
        }

        let mc = toLocal(dg.mouseBubbleCenter)
        let mr = dg.mouseBubbleRadius
        ctx.setStrokeColor(TEPalette.inkPrimary.withAlphaComponent(0.55).cgColor)
        ctx.setLineWidth(1.25)
        ctx.setLineDash(phase: 0, lengths: [4, 4])
        ctx.strokeEllipse(in: CGRect(x: mc.x - mr, y: mc.y - mr, width: mr * 2, height: mr * 2))

        ctx.restoreGState()
    }

    /// Industrial viewfinder corner brackets around target elements (replaces glowing cyan box).
    private func drawViewfinderBrackets(around rect: CGRect, color: NSColor, alpha: CGFloat, in ctx: CGContext) {
        let padded = rect.insetBy(dx: -4, dy: -4)
        let arm = min(14.0, min(padded.width, padded.height) * 0.38)

        ctx.saveGState()
        let fillPath = CGPath(roundedRect: padded, cornerWidth: 4, cornerHeight: 4, transform: nil)
        ctx.setFillColor(color.withAlphaComponent(0.055 * alpha).cgColor)
        ctx.addPath(fillPath)
        ctx.fillPath()

        ctx.setStrokeColor(color.withAlphaComponent(0.92 * alpha).cgColor)
        ctx.setLineWidth(2.0)
        ctx.setLineCap(.square)
        ctx.setLineJoin(.miter)

        let corners: [(CGPoint, CGPoint, CGPoint)] = [
            // Top-left
            (CGPoint(x: padded.minX, y: padded.minY + arm), CGPoint(x: padded.minX, y: padded.minY), CGPoint(x: padded.minX + arm, y: padded.minY)),
            // Top-right
            (CGPoint(x: padded.maxX - arm, y: padded.minY), CGPoint(x: padded.maxX, y: padded.minY), CGPoint(x: padded.maxX, y: padded.minY + arm)),
            // Bottom-right
            (CGPoint(x: padded.maxX, y: padded.maxY - arm), CGPoint(x: padded.maxX, y: padded.maxY), CGPoint(x: padded.maxX - arm, y: padded.maxY)),
            // Bottom-left
            (CGPoint(x: padded.minX + arm, y: padded.maxY), CGPoint(x: padded.minX, y: padded.maxY), CGPoint(x: padded.minX, y: padded.maxY - arm)),
        ]
        for (p0, p1, p2) in corners {
            ctx.beginPath()
            ctx.move(to: p0)
            ctx.addLine(to: p1)
            ctx.addLine(to: p2)
            ctx.strokePath()
        }
        ctx.restoreGState()
    }

    private func drawHighlight(in ctx: CGContext, now: CFAbsoluteTime) {
        guard let rect = highlightRect else { return }
        let remaining = max(0, highlightExpiry - now)
        let alpha = CGFloat(min(1.0, remaining * 2.5))
        drawViewfinderBrackets(around: rect, color: TEPalette.signalOrange, alpha: alpha, in: ctx)
    }

    /// Tactile mechanical click reticle: crisp expanding ring + 4 micro tick marks (no neon blur).
    private func drawRipples(in ctx: CGContext, now: CFAbsoluteTime) {
        for r in ripples {
            let t = CGFloat((now - r.startTime) / 0.32)
            guard t >= 0, t <= 1 else { continue }
            let eased = 1.0 - pow(1.0 - t, 3)
            let radius = 5.0 + eased * 21.0
            let alpha = (1.0 - t) * 0.90
            let rect = CGRect(x: r.center.x - radius, y: r.center.y - radius, width: radius * 2, height: radius * 2)

            ctx.saveGState()
            ctx.setStrokeColor(r.color.withAlphaComponent(alpha).cgColor)
            ctx.setLineWidth(1.8 * (1.0 - t * 0.35))
            ctx.strokeEllipse(in: rect)

            // 4 crisp drafting tick marks at N/E/S/W
            let tickLen: CGFloat = 4.5
            let inner = radius + 2.0
            let outer = inner + tickLen
            ctx.setLineWidth(1.4)
            ctx.setLineCap(.round)
            let dirs: [(CGFloat, CGFloat)] = [(0, -1), (1, 0), (0, 1), (-1, 0)]
            for (dx, dy) in dirs {
                ctx.beginPath()
                ctx.move(to: CGPoint(x: r.center.x + dx * inner, y: r.center.y + dy * inner))
                ctx.addLine(to: CGPoint(x: r.center.x + dx * outer, y: r.center.y + dy * outer))
                ctx.strokePath()
            }
            ctx.restoreGState()
        }
    }

    /// Clean Teenage Engineering precision pointer: matte off-white sculpted arrow, crisp charcoal outline,
    /// tiny International Orange core dot, soft physical shadow, and compact machined monospace action tag.
    private func drawCursorAndTrail(in ctx: CGContext, now: CFAbsoluteTime) {
        guard cursorAlpha > 0.01 else { return }
        ctx.saveGState()

        // Subtle physical dot breadcrumbs while gliding (replaces blurred cyan sci-fi ribbon)
        for tp in trailPoints {
            let age = CGFloat(now - tp.time) / 0.13
            guard age >= 0, age <= 1 else { continue }
            let a = (1.0 - age) * 0.42 * cursorAlpha
            let r = max(1.1, 2.4 * (1.0 - age * 0.6))
            ctx.setFillColor(TEPalette.signalOrange.withAlphaComponent(a).cgColor)
            ctx.fillEllipse(in: CGRect(x: tp.point.x - r, y: tp.point.y - r, width: r * 2, height: r * 2))
        }

        ctx.translateBy(x: cursorPos.x, y: cursorPos.y)

        // Crisp, balanced industrial arrow silhouette (20 pt tall)
        let arrow = CGMutablePath()
        arrow.move(to: CGPoint(x: 0.5, y: 0.5))
        arrow.addLine(to: CGPoint(x: 0.5, y: 19.5))
        arrow.addLine(to: CGPoint(x: 5.4, y: 15.1))
        arrow.addLine(to: CGPoint(x: 9.0, y: 22.0))
        arrow.addLine(to: CGPoint(x: 11.8, y: 20.6))
        arrow.addLine(to: CGPoint(x: 8.2, y: 13.7))
        arrow.addLine(to: CGPoint(x: 14.6, y: 13.4))
        arrow.closeSubpath()

        // Grounded soft physical shadow (never neon glow)
        ctx.setShadow(
            offset: CGSize(width: 0, height: -2.5),
            blur: 5.5,
            color: NSColor(calibratedRed: 0.08, green: 0.08, blue: 0.07, alpha: 0.28 * cursorAlpha).cgColor
        )
        ctx.addPath(arrow)
        ctx.setFillColor(TEPalette.chassisLight.withAlphaComponent(0.99 * cursorAlpha).cgColor)
        ctx.fillPath()

        // Sharp machined charcoal outline
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        ctx.addPath(arrow)
        ctx.setStrokeColor(TEPalette.inkPrimary.withAlphaComponent(0.92 * cursorAlpha).cgColor)
        ctx.setLineWidth(1.45)
        ctx.setLineJoin(.round)
        ctx.strokePath()

        // Signature Teenage Engineering recessed orange precision core dot on pointer body
        let dotRect = CGRect(x: 3.1, y: 8.6, width: 3.8, height: 3.8)
        ctx.setFillColor(TEPalette.signalOrange.withAlphaComponent(0.98 * cursorAlpha).cgColor)
        ctx.fillEllipse(in: dotRect)

        // Compact machined neumorphic action tag
        if !cursorBadgeText.isEmpty {
            let cleanLabel = String(cursorBadgeText.prefix(24)).uppercased()
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedSystemFont(ofSize: 9.5, weight: .semibold),
                .foregroundColor: TEPalette.inkPrimary.withAlphaComponent(0.92 * cursorAlpha),
                .kern: 0.4,
            ]
            let nsStr = cleanLabel as NSString
            let sz = nsStr.size(withAttributes: attrs)
            let tagRect = CGRect(x: 17, y: 17, width: sz.width + 22, height: sz.height + 7)
            let tagPath = CGPath(roundedRect: tagRect, cornerWidth: 5, cornerHeight: 5, transform: nil)

            ctx.setShadow(
                offset: CGSize(width: 0, height: -2.5),
                blur: 8,
                color: TEPalette.dropShadow.withAlphaComponent(0.22 * cursorAlpha).cgColor
            )
            ctx.addPath(tagPath)
            ctx.setFillColor(TEPalette.chassisLight.withAlphaComponent(0.97 * cursorAlpha).cgColor)
            ctx.fillPath()

            ctx.setShadow(offset: .zero, blur: 0, color: nil)
            // Subtle top bevel highlight
            let innerPath = CGPath(roundedRect: tagRect.insetBy(dx: 0.75, dy: 0.75), cornerWidth: 4.5, cornerHeight: 4.5, transform: nil)
            ctx.addPath(innerPath)
            ctx.setStrokeColor(TEPalette.bevelHighlight.withAlphaComponent(0.75 * cursorAlpha).cgColor)
            ctx.setLineWidth(0.9)
            ctx.strokePath()

            // Crisp hairline border
            ctx.addPath(tagPath)
            ctx.setStrokeColor(TEPalette.inkPrimary.withAlphaComponent(0.16 * cursorAlpha).cgColor)
            ctx.setLineWidth(1.0)
            ctx.strokePath()

            // Tiny orange LED pip
            let pipRect = CGRect(x: tagRect.minX + 6.5, y: tagRect.midY - 2.25, width: 4.5, height: 4.5)
            ctx.setFillColor(TEPalette.signalOrange.withAlphaComponent(0.95 * cursorAlpha).cgColor)
            ctx.fillEllipse(in: pipRect)

            nsStr.draw(at: CGPoint(x: tagRect.minX + 14.5, y: tagRect.minY + 3.2), withAttributes: attrs)
        }

        ctx.restoreGState()
    }

    /// Tactile off-white industrial spec cards with orange/charcoal header badge, speaker-grille dots,
    /// and drafting-style technical leader lines.
    private func drawCards(in ctx: CGContext, now: CFAbsoluteTime) {
        for (idx, card) in cards.enumerated() {
            guard card.alpha > 0.02 else { continue }
            let item = card.annotation
            let anchor = toLocal(item.anchorQuartzPoint)
            let cardRect = CGRect(origin: card.currentOrigin, size: card.size)

            ctx.saveGState()

            // Target highlight viewfinder brackets if attached
            var tetherTarget = anchor
            if let qRect = item.highlightQuartzRect {
                let localRect = CGRect(
                    x: qRect.origin.x - screenQuartzOrigin.x,
                    y: qRect.origin.y - screenQuartzOrigin.y,
                    width: qRect.width,
                    height: qRect.height
                )
                drawViewfinderBrackets(around: localRect, color: TEPalette.signalOrange, alpha: card.alpha, in: ctx)
                let padded = localRect.insetBy(dx: -4, dy: -4)
                tetherTarget = CGPoint(
                    x: min(max(cardRect.midX, padded.minX), padded.maxX),
                    y: min(max(cardRect.midY, padded.minY), padded.maxY)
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

            // Drafting-style technical leader line (subtle white halo underneath for legibility on dark apps)
            ctx.setStrokeColor(TEPalette.chassisLight.withAlphaComponent(0.75 * card.alpha).cgColor)
            ctx.setLineWidth(3.0)
            ctx.beginPath()
            ctx.move(to: tetherTarget)
            ctx.addCurve(to: attachPt, control1: c1, control2: c2)
            ctx.strokePath()

            ctx.setStrokeColor(TEPalette.inkPrimary.withAlphaComponent(0.55 * card.alpha).cgColor)
            ctx.setLineWidth(1.25)
            ctx.beginPath()
            ctx.move(to: tetherTarget)
            ctx.addCurve(to: attachPt, control1: c1, control2: c2)
            ctx.strokePath()

            // Machined target pin at anchor (off-white bezel + charcoal rim + orange center dot)
            let pinOuter = CGRect(x: tetherTarget.x - 5.5, y: tetherTarget.y - 5.5, width: 11, height: 11)
            ctx.setFillColor(TEPalette.chassisLight.withAlphaComponent(0.98 * card.alpha).cgColor)
            ctx.fillEllipse(in: pinOuter)
            ctx.setStrokeColor(TEPalette.inkPrimary.withAlphaComponent(0.78 * card.alpha).cgColor)
            ctx.setLineWidth(1.3)
            ctx.strokeEllipse(in: pinOuter)

            let pinCore = CGRect(x: tetherTarget.x - 2.25, y: tetherTarget.y - 2.25, width: 4.5, height: 4.5)
            ctx.setFillColor(TEPalette.signalOrange.withAlphaComponent(0.98 * card.alpha).cgColor)
            ctx.fillEllipse(in: pinCore)

            // Tactile matte off-white card chassis
            let cardPath = CGPath(roundedRect: cardRect, cornerWidth: 10, cornerHeight: 10, transform: nil)
            ctx.setShadow(
                offset: CGSize(width: 0, height: -5),
                blur: 16,
                color: TEPalette.dropShadow.withAlphaComponent(0.24 * card.alpha).cgColor
            )
            ctx.addPath(cardPath)
            ctx.setFillColor(TEPalette.chassisCard.withAlphaComponent(0.98 * card.alpha).cgColor)
            ctx.fillPath()

            // Top-left neumorphic light bevel
            ctx.setShadow(offset: .zero, blur: 0, color: nil)
            let bevelPath = CGPath(roundedRect: cardRect.insetBy(dx: 0.85, dy: 0.85), cornerWidth: 9.2, cornerHeight: 9.2, transform: nil)
            ctx.addPath(bevelPath)
            ctx.setStrokeColor(TEPalette.bevelHighlight.withAlphaComponent(0.85 * card.alpha).cgColor)
            ctx.setLineWidth(1.0)
            ctx.strokePath()

            // Outer machined hairline border
            let borderColor: NSColor
            if card.isRetreating {
                borderColor = TEPalette.ledCaution.withAlphaComponent(0.75 * card.alpha)
            } else if item.isThinkingPlaceholder {
                let pulse = CGFloat(0.45 + 0.45 * sin(now * 5.0))
                borderColor = TEPalette.signalOrange.withAlphaComponent(pulse * card.alpha)
            } else {
                borderColor = TEPalette.inkPrimary.withAlphaComponent(0.15 * card.alpha)
            }
            ctx.addPath(cardPath)
            ctx.setStrokeColor(borderColor.cgColor)
            ctx.setLineWidth(1.05)
            ctx.strokePath()

            // Header band: index badge + uppercase monospace title + 3-dot grille
            let pad = Self.cardPad
            let headerMidY = cardRect.minY + card.headerHeight * 0.5 + 1.0
            let badgeCode = item.tag == "reply" ? "HD" : String(format: "%02d", idx + 1)
            let badgeBg = (item.tag == "reply" || item.isThinkingPlaceholder) ? TEPalette.signalOrange : TEPalette.inkPrimary
            let badgeRect = CGRect(x: cardRect.minX + pad, y: headerMidY - 7.5, width: 24, height: 15)
            let badgePath = CGPath(roundedRect: badgeRect, cornerWidth: 3.5, cornerHeight: 3.5, transform: nil)
            ctx.addPath(badgePath)
            ctx.setFillColor(badgeBg.withAlphaComponent(0.95 * card.alpha).cgColor)
            ctx.fillPath()

            let badgeAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedSystemFont(ofSize: 8.8, weight: .bold),
                .foregroundColor: NSColor.white.withAlphaComponent(card.alpha),
                .kern: 0.4,
            ]
            let badgeStr = badgeCode as NSString
            let bSz = badgeStr.size(withAttributes: badgeAttrs)
            badgeStr.draw(
                at: CGPoint(x: badgeRect.midX - bSz.width * 0.5, y: badgeRect.midY - bSz.height * 0.5),
                withAttributes: badgeAttrs
            )

            // Uppercase monospace title
            var tAttrs = Self.cardTitleAttrs
            tAttrs[.foregroundColor] = TEPalette.inkPrimary.withAlphaComponent(card.alpha)
            let upperTitle = item.title.uppercased() as NSString
            let titleX = badgeRect.maxX + 8
            let titleW = max(40, cardRect.maxX - titleX - 34)
            upperTitle.draw(
                in: CGRect(x: titleX, y: headerMidY - 6.8, width: titleW, height: 15),
                withAttributes: tAttrs
            )

            // 3 tiny speaker-grille dots on top-right of header
            ctx.setFillColor(TEPalette.inkPrimary.withAlphaComponent(0.22 * card.alpha).cgColor)
            for d in 0..<3 {
                let gx = cardRect.maxX - pad - CGFloat(d) * 5.0 - 2.0
                ctx.fillEllipse(in: CGRect(x: gx, y: headerMidY - 1.1, width: 2.2, height: 2.2))
            }

            // Machined horizontal divider groove under header
            let divY = cardRect.minY + card.headerHeight + 2.0
            ctx.setStrokeColor(TEPalette.inkPrimary.withAlphaComponent(0.10 * card.alpha).cgColor)
            ctx.setLineWidth(0.75)
            ctx.beginPath()
            ctx.move(to: CGPoint(x: cardRect.minX + pad, y: divY))
            ctx.addLine(to: CGPoint(x: cardRect.maxX - pad, y: divY))
            ctx.strokePath()

            // Crisp dark charcoal body text
            var bAttrs = Self.cardBodyAttrs
            bAttrs[.foregroundColor] = TEPalette.inkPrimary.withAlphaComponent(0.90 * card.alpha)
            (item.body as NSString).draw(
                in: CGRect(x: cardRect.minX + pad, y: divY + 8, width: cardRect.width - pad * 2, height: card.bodyHeight + 4),
                withAttributes: bAttrs
            )

            ctx.restoreGState()
        }
    }

    /// Top-center matte off-white Teenage Engineering hardware status strip with recessed LED socket,
    /// uppercase monospace mode tag, hairline divider, dark charcoal copy, and subtle 3x2 grille dots.
    private func drawTelemetryPill(in ctx: CGContext) {
        let isVoiceSpeakingNow = telemetry.voiceListening
        let isActiveWork: Bool
        let ledColor: NSColor
        let modeCode: String

        if isVoiceSpeakingNow {
            ledColor = TEPalette.ledRecord
            modeCode = "REC"
            isActiveWork = true
        } else {
            switch telemetry.mode {
            case .idle:
                ledColor = telemetry.voiceActive ? TEPalette.ledLive : TEPalette.ledLive.withAlphaComponent(0.85)
                modeCode = telemetry.voiceActive ? "MIC" : "RDY"
                isActiveWork = false
            case .prewarming:
                ledColor = TEPalette.ledLive.withAlphaComponent(0.75)
                modeCode = "WRM"
                isActiveWork = false
            case .thinkingFast, .acting, .thinkingDeep, .multiStep:
                ledColor = TEPalette.signalOrange
                modeCode = "ACT"
                isActiveWork = true
            case .paused, .humanOverride, .aborted:
                ledColor = TEPalette.ledCaution
                modeCode = "HOLD"
                isActiveWork = false
            case .error:
                ledColor = TEPalette.ledRecord
                modeCode = "ERR"
                isActiveWork = false
            }
        }

        var primaryText: String
        if isVoiceSpeakingNow {
            if !telemetry.voiceTranscript.isEmpty {
                primaryText = "“\(telemetry.voiceTranscript.suffix(74))”"
            } else {
                primaryText = "Listening…"
            }
        } else if !telemetry.statusMessage.isEmpty {
            primaryText = telemetry.statusMessage
        } else {
            primaryText = telemetry.voiceActive ? "Listening · just talk" : "Ready · ⌥Space type · ⌥⇧V voice"
        }
        if telemetry.dryRunMode {
            primaryText = "[DRY] " + primaryText
        }

        if showDebugMask {
            var dbg: [String] = [telemetry.cacheStatus]
            if telemetry.lastOCRCount > 0 { dbg.append("OCR:\(telemetry.lastOCRCount)") }
            if let s1 = telemetry.lastSys1 {
                dbg.append(String(format: "LLM:%.0fms", s1.totalMs))
            }
            primaryText += "  |  " + dbg.joined(separator: " · ")
        }

        let tagAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 9.8, weight: .bold),
            .foregroundColor: (isVoiceSpeakingNow || isActiveWork) ? ledColor : TEPalette.inkMuted,
            .kern: 0.7,
        ]
        let textAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: isActiveWork ? 12.5 : 12.0, weight: isActiveWork ? .medium : .regular),
            .foregroundColor: TEPalette.inkPrimary.withAlphaComponent(isActiveWork ? 0.96 : 0.86),
        ]

        let nsTag = modeCode as NSString
        let tagSize = nsTag.size(withAttributes: tagAttrs)
        let nsText = primaryText as NSString
        let textSize = nsText.size(withAttributes: textAttrs)

        let leftSectionW: CGFloat = 12 + 14 + 8 + tagSize.width + 10 + 1 + 10
        let rightSectionW: CGFloat = 24
        let pillW = min(bounds.width - 80, max(190, leftSectionW + textSize.width + rightSectionW))
        let pillH: CGFloat = isActiveWork ? 34 : 30
        let pillRect = CGRect(x: (bounds.width - pillW) * 0.5, y: 34, width: pillW, height: pillH)
        let cornerR: CGFloat = 10.0
        let path = CGPath(roundedRect: pillRect, cornerWidth: cornerR, cornerHeight: cornerR, transform: nil)

        ctx.saveGState()

        // Grounded soft physical shadow (never neon glow)
        ctx.setShadow(
            offset: CGSize(width: 0, height: -4),
            blur: isActiveWork ? 14 : 10,
            color: TEPalette.dropShadow.withAlphaComponent(isActiveWork ? 0.24 : 0.18).cgColor
        )
        ctx.addPath(path)
        ctx.setFillColor(TEPalette.chassisLight.withAlphaComponent(isActiveWork ? 0.97 : 0.94).cgColor)
        ctx.fillPath()

        // Top-left neumorphic light bevel
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        let bevelPath = CGPath(roundedRect: pillRect.insetBy(dx: 0.8, dy: 0.8), cornerWidth: cornerR - 0.8, cornerHeight: cornerR - 0.8, transform: nil)
        ctx.addPath(bevelPath)
        ctx.setStrokeColor(TEPalette.bevelHighlight.cgColor)
        ctx.setLineWidth(1.0)
        ctx.strokePath()

        // Crisp machined outer border (subtle signal accent when active/recording)
        let borderColor: NSColor
        if isVoiceSpeakingNow {
            borderColor = TEPalette.ledRecord.withAlphaComponent(0.45)
        } else if isActiveWork {
            borderColor = TEPalette.signalOrange.withAlphaComponent(0.38)
        } else {
            borderColor = TEPalette.inkPrimary.withAlphaComponent(0.14)
        }
        ctx.addPath(path)
        ctx.setStrokeColor(borderColor.cgColor)
        ctx.setLineWidth(1.05)
        ctx.strokePath()

        // Recessed circular hardware LED socket
        let socketCenter = CGPoint(x: pillRect.minX + 19, y: pillRect.midY)
        let socketRect = CGRect(x: socketCenter.x - 6.5, y: socketCenter.y - 6.5, width: 13, height: 13)
        ctx.setFillColor(TEPalette.chassisWell.cgColor)
        ctx.fillEllipse(in: socketRect)
        ctx.setStrokeColor(TEPalette.inkPrimary.withAlphaComponent(0.14).cgColor)
        ctx.setLineWidth(0.8)
        ctx.strokeEllipse(in: socketRect)

        // Crisp matte indicator LED inside socket
        let ledRect = CGRect(x: socketCenter.x - 3.6, y: socketCenter.y - 3.6, width: 7.2, height: 7.2)
        ctx.setFillColor(ledColor.cgColor)
        ctx.fillEllipse(in: ledRect)
        // Tiny specular highlight dot on LED lens
        ctx.setFillColor(NSColor.white.withAlphaComponent(0.55).cgColor)
        ctx.fillEllipse(in: CGRect(x: socketCenter.x - 1.8, y: socketCenter.y - 2.0, width: 1.8, height: 1.8))

        // Uppercase monospace mode tag
        let tagX = socketRect.maxX + 8
        nsTag.draw(
            at: CGPoint(x: tagX, y: pillRect.midY - tagSize.height * 0.5 + 0.5),
            withAttributes: tagAttrs
        )

        // Machined vertical hairline divider
        let divX = tagX + tagSize.width + 9
        ctx.setStrokeColor(TEPalette.inkPrimary.withAlphaComponent(0.12).cgColor)
        ctx.setLineWidth(1.0)
        ctx.beginPath()
        ctx.move(to: CGPoint(x: divX, y: pillRect.minY + 7))
        ctx.addLine(to: CGPoint(x: divX, y: pillRect.maxY - 7))
        ctx.strokePath()

        // Primary readable status or live transcript
        let textX = divX + 10
        let maxTextW = max(40, pillRect.maxX - textX - rightSectionW)
        nsText.draw(
            in: CGRect(x: textX, y: pillRect.midY - textSize.height * 0.5, width: maxTextW, height: textSize.height + 2),
            withAttributes: textAttrs
        )

        // Subtle 2x3 Teenage Engineering tactile dot grille on right end
        ctx.setFillColor(TEPalette.inkPrimary.withAlphaComponent(0.18).cgColor)
        let grilleStartX = pillRect.maxX - 15.5
        let grilleStartY = pillRect.midY - 3.5
        for col in 0..<2 {
            for row in 0..<3 {
                let gx = grilleStartX + CGFloat(col) * 4.2
                let gy = grilleStartY + CGFloat(row) * 3.1
                ctx.fillEllipse(in: CGRect(x: gx, y: gy, width: 1.7, height: 1.7))
            }
        }

        ctx.restoreGState()
    }
}
