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

    static func resolveDrawingColor(_ name: String) -> (accent: NSColor, halo: NSColor) {
        let key = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .replacingOccurrences(of: "-", with: "_")
            .replacingOccurrences(of: " ", with: "_")
        switch key {
        case "", "orange", "signal", "signal_orange", "accent":
            return (signalOrange, chassisLight)
        case "red", "crimson", "record":
            return (ledRecord, chassisLight)
        case "amber", "yellow", "ochre", "gold", "caution":
            return (ledCaution, chassisLight)
        case "green", "live", "emerald":
            return (ledLive, chassisLight)
        case "charcoal", "ink", "black", "dark":
            return (inkPrimary, chassisLight)
        case "gray", "grey", "warm_gray", "muted":
            return (inkMuted, chassisLight)
        case "white", "offwhite", "off_white", "chalk", "light":
            return (chassisLight, inkPrimary)
        default:
            if key.hasPrefix("#"), key.count == 7,
               let hex = UInt32(key.dropFirst(), radix: 16) {
                let r = CGFloat((hex >> 16) & 0xFF) / 255.0
                let g = CGFloat((hex >> 8) & 0xFF) / 255.0
                let b = CGFloat(hex & 0xFF) / 255.0
                let col = NSColor(calibratedRed: r, green: g, blue: b, alpha: 1.0)
                let luma = 0.299 * r + 0.587 * g + 0.114 * b
                return (col, luma > 0.72 ? inkPrimary : chassisLight)
            }
            return (signalOrange, chassisLight)
        }
    }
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

    // Programmatic vector drawings (circles, ellipses, rects, highlights, arrows, lines, freehand paths)
    private var drawings: [OverlayDrawing] = []
    private var drawingWakeTimer: Timer?
    private static let drawingRevealSeconds: CFAbsoluteTime = 0.28
    private static let drawingFadeOutSeconds: CFAbsoluteTime = 0.75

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
        let w = min(bounds.width, 540)
        return CGRect(x: (bounds.width - w) * 0.5, y: 14, width: w, height: 108)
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
    public var hasDrawings: Bool { !drawings.isEmpty }

    public func currentAnnotations() -> [OverlayAnnotation] {
        cards.map(\.annotation)
    }

    public func currentDrawings() -> [OverlayDrawing] {
        drawings
    }

    public func currentDrawingBoundsQuartz() -> [CGRect] {
        drawings.map(\.boundingQuartzRect).filter { $0.width > 1 && $0.height > 1 }
    }

    public func addDrawings(_ items: [OverlayDrawing], replaceExisting: Bool = false) {
        if replaceExisting {
            drawings.removeAll()
        } else {
            let explicitTags = Set(items.map { $0.tag.lowercased() }.filter { !$0.hasPrefix("d") || $0.count > 4 })
            if !explicitTags.isEmpty {
                drawings.removeAll { explicitTags.contains($0.tag.lowercased()) }
            }
        }
        drawings.append(contentsOf: items)
        if drawings.count > 48 {
            drawings.removeFirst(drawings.count - 48)
        }
        needsDisplay = true
        if !drawings.isEmpty {
            ensureAnimating()
        }
    }

    public func dismissDrawings(tags: [String], fadeOut: Bool = false) {
        let lowered = Set(tags.map { $0.lowercased() })
        let clearAll = lowered.isEmpty || lowered.contains("all") || lowered.contains("*") || lowered.contains("drawings")
        if !fadeOut {
            if clearAll {
                clearDrawings()
            } else {
                drawings.removeAll { lowered.contains($0.tag.lowercased()) }
                scheduleNextDrawingWake(now: CFAbsoluteTimeGetCurrent())
                needsDisplay = true
            }
            return
        }
        let now = CFAbsoluteTimeGetCurrent()
        var changed = false
        drawings = drawings.map { d in
            guard clearAll || lowered.contains(d.tag.lowercased()) else { return d }
            changed = true
            let elapsed = max(0, now - d.createdAt)
            return OverlayDrawing(
                id: d.id,
                tag: d.tag,
                kind: d.kind,
                quartzRect: d.quartzRect,
                centerQuartz: d.centerQuartz,
                radiusX: d.radiusX,
                radiusY: d.radiusY,
                startQuartz: d.startQuartz,
                endQuartz: d.endQuartz,
                pointsQuartz: d.pointsQuartz,
                colorName: d.colorName,
                strokeWidth: d.strokeWidth,
                cornerRadius: d.cornerRadius,
                filled: d.filled,
                dashed: d.dashed,
                closed: d.closed,
                brackets: d.brackets,
                label: d.label,
                sourceBundleID: d.sourceBundleID,
                createdAt: d.createdAt,
                duration: elapsed + 0.35
            )
        }
        if changed {
            ensureAnimating()
        }
    }

    public func clearDrawings() {
        drawingWakeTimer?.invalidate()
        drawingWakeTimer = nil
        if !drawings.isEmpty {
            drawings.removeAll()
            needsDisplay = true
        }
    }

    public func pruneDrawingsNotMatching(bundleID: String) -> Int {
        let before = drawings.count
        drawings.removeAll { d in
            guard let src = d.sourceBundleID, !src.isEmpty else { return false }
            return src != bundleID
        }
        let removed = before - drawings.count
        if removed > 0 {
            scheduleNextDrawingWake(now: CFAbsoluteTimeGetCurrent())
            needsDisplay = true
        }
        return removed
    }

    public func dismissAnnotations(tags: [String]) {
        let tagSet = Set(tags.map { $0.lowercased() })
        if tagSet.contains("all") || tagSet.contains("*") {
            clearAnnotations()
            clearDrawings()
            return
        }
        if tagSet.contains("drawings") {
            clearDrawings()
        }
        cards.removeAll { tagSet.contains($0.annotation.tag.lowercased()) }
        let beforeDrawings = drawings.count
        drawings.removeAll { tagSet.contains($0.tag.lowercased()) }
        if drawings.count != beforeDrawings {
            scheduleNextDrawingWake(now: CFAbsoluteTimeGetCurrent())
        }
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

        // 4. Programmatic drawings draw-in and smooth fade-out lifecycle
        var drawingsAnimating = false
        if !drawings.isEmpty {
            let beforeCount = drawings.count
            drawings.removeAll { d in
                guard let dur = d.duration else { return false }
                return (now - d.createdAt) >= dur
            }
            if drawings.count != beforeCount {
                drawingsAnimating = true
            }
            for d in drawings {
                let age = now - d.createdAt
                if age < Self.drawingRevealSeconds + 0.04 {
                    drawingsAnimating = true
                    if age < Self.drawingRevealSeconds {
                        stillNeedsAnim = true
                    }
                    break
                }
                if let dur = d.duration {
                    let fadeLen = min(Self.drawingFadeOutSeconds, dur * 0.35)
                    let remaining = dur - age
                    if remaining <= fadeLen + 0.04 {
                        drawingsAnimating = true
                        stillNeedsAnim = true
                        break
                    }
                }
            }
        }

        if highlightRect != nil && now > highlightExpiry {
            let expired = highlightRect!
            highlightRect = nil
            setNeedsDisplay(expired.insetBy(dx: -28, dy: -28))
        }

        if !cards.isEmpty || showDebugMask || drawingsAnimating {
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
            scheduleNextDrawingWake(now: now)
        }
    }

    /// Schedules a single zero-idle-CPU one-shot wake timer right when the earliest active drawing begins fading out.
    private func scheduleNextDrawingWake(now: CFAbsoluteTime) {
        drawingWakeTimer?.invalidate()
        drawingWakeTimer = nil

        var earliestWake: CFAbsoluteTime?
        for d in drawings {
            guard let dur = d.duration else { continue }
            let fadeLen = min(Self.drawingFadeOutSeconds, dur * 0.35)
            let wakeAt = d.createdAt + max(0, dur - fadeLen)
            if earliestWake == nil || wakeAt < earliestWake! {
                earliestWake = wakeAt
            }
        }
        guard let wake = earliestWake else { return }
        let delay = max(0.02, wake - now)
        drawingWakeTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.drawingWakeTimer = nil
                if !self.drawings.isEmpty {
                    self.ensureAnimating()
                }
            }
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
        if !drawings.isEmpty {
            drawDrawings(in: ctx, now: now)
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

    // MARK: - Programmatic Screen Drawing Primitives (Teenage Engineering Drafting Style)

    private func toLocalRect(_ quartzRect: CGRect) -> CGRect {
        CGRect(
            x: quartzRect.origin.x - screenQuartzOrigin.x,
            y: quartzRect.origin.y - screenQuartzOrigin.y,
            width: quartzRect.width,
            height: quartzRect.height
        )
    }

    private func drawDrawings(in ctx: CGContext, now: CFAbsoluteTime) {
        for d in drawings {
            let age = max(0.0, now - d.createdAt)
            let rawReveal = CGFloat(min(age / Self.drawingRevealSeconds, 1.0))
            let reveal = 1.0 - pow(1.0 - rawReveal, 3.0)
            let enterAlpha = CGFloat(min(age / 0.09, 1.0))

            var fadeAlpha: CGFloat = 1.0
            if let dur = d.duration {
                let remaining = dur - age
                guard remaining > 0 else { continue }
                let fadeLen = min(Self.drawingFadeOutSeconds, dur * 0.35)
                if remaining < fadeLen {
                    let t = CGFloat(max(0, remaining / max(fadeLen, 0.001)))
                    fadeAlpha = t * t * (3.0 - 2.0 * t)
                }
            }
            let alpha = enterAlpha * fadeAlpha
            guard alpha > 0.01 else { continue }

            let (accent, halo) = TEPalette.resolveDrawingColor(d.colorName)
            let lineW = max(1.2, min(d.strokeWidth, 14.0))

            switch d.kind {
            case .circle, .ellipse:
                drawEllipsePrimitive(d, accent: accent, halo: halo, lineW: lineW, reveal: reveal, alpha: alpha, in: ctx)
            case .rect:
                drawRectPrimitive(d, accent: accent, halo: halo, lineW: lineW, reveal: reveal, alpha: alpha, in: ctx)
            case .highlight:
                drawHighlightPrimitive(d, accent: accent, halo: halo, reveal: reveal, alpha: alpha, in: ctx)
            case .arrow:
                drawArrowPrimitive(d, accent: accent, halo: halo, lineW: lineW, reveal: reveal, alpha: alpha, in: ctx)
            case .line:
                drawLinePrimitive(d, accent: accent, halo: halo, lineW: lineW, reveal: reveal, alpha: alpha, in: ctx)
            case .path:
                drawFreehandPathPrimitive(d, accent: accent, halo: halo, lineW: lineW, reveal: reveal, alpha: alpha, in: ctx)
            }
        }
    }

    private func drawEllipsePrimitive(
        _ d: OverlayDrawing,
        accent: NSColor,
        halo: NSColor,
        lineW: CGFloat,
        reveal: CGFloat,
        alpha: CGFloat,
        in ctx: CGContext
    ) {
        let localRect: CGRect
        if let qr = d.quartzRect, qr.width > 2, qr.height > 2 {
            localRect = toLocalRect(qr)
        } else if let c = d.centerQuartz {
            let lc = toLocal(c)
            let rx = max(d.radiusX, 6.0)
            let ry = max(d.radiusY > 0 ? d.radiusY : d.radiusX, 6.0)
            localRect = CGRect(x: lc.x - rx, y: lc.y - ry, width: rx * 2, height: ry * 2)
        } else {
            return
        }

        ctx.saveGState()

        // Subtle translucent tint wash
        let fillOpacity: CGFloat = d.filled ? 0.17 : 0.06
        ctx.setFillColor(accent.withAlphaComponent(fillOpacity * alpha * reveal).cgColor)
        ctx.fillEllipse(in: localRect)

        // Progressive clockwise radial sweep starting at 12 o'clock (-pi/2)
        let cx = localRect.midX
        let cy = localRect.midY
        let rx = max(localRect.width * 0.5, 1.0)
        let ry = max(localRect.height * 0.5, 1.0)
        let sweep = CGFloat.pi * 2.0 * min(max(reveal, 0.02), 1.0)
        let steps = max(24, Int(ceil(72.0 * reveal)))

        let path = CGMutablePath()
        for i in 0...steps {
            let frac = CGFloat(i) / CGFloat(steps)
            let theta = -CGFloat.pi * 0.5 + sweep * frac
            let pt = CGPoint(x: cx + cos(theta) * rx, y: cy + sin(theta) * ry)
            if i == 0 {
                path.move(to: pt)
            } else {
                path.addLine(to: pt)
            }
        }
        if reveal >= 0.999 {
            path.closeSubpath()
        }

        strokeWithIndustrialHalo(path: path, accent: accent, halo: halo, lineW: lineW, dashed: d.dashed, alpha: alpha, in: ctx)
        ctx.restoreGState()

        if let label = d.label, !label.isEmpty {
            drawDrawingLabel(label, aboveRect: localRect, accent: accent, alpha: alpha * reveal, in: ctx)
        }
    }

    private func drawRectPrimitive(
        _ d: OverlayDrawing,
        accent: NSColor,
        halo: NSColor,
        lineW: CGFloat,
        reveal: CGFloat,
        alpha: CGFloat,
        in ctx: CGContext
    ) {
        guard let qr = d.quartzRect, qr.width > 2, qr.height > 2 else { return }
        let localRect = toLocalRect(qr)

        if d.brackets {
            drawViewfinderBrackets(around: localRect, color: accent, alpha: alpha * reveal, in: ctx)
            if let label = d.label, !label.isEmpty {
                drawDrawingLabel(label, aboveRect: localRect.insetBy(dx: -4, dy: -4), accent: accent, alpha: alpha * reveal, in: ctx)
            }
            return
        }

        // Subtle crisp settle-in scale from 1.025 -> 1.0
        let scale = 1.0 + (1.0 - reveal) * 0.025
        let w = localRect.width * scale
        let h = localRect.height * scale
        let animRect = CGRect(x: localRect.midX - w * 0.5, y: localRect.midY - h * 0.5, width: w, height: h)
        let cr = min(max(0, d.cornerRadius), min(animRect.width, animRect.height) * 0.45)
        let rectPath = CGPath(roundedRect: animRect, cornerWidth: cr, cornerHeight: cr, transform: nil)

        ctx.saveGState()
        let fillOpacity: CGFloat = d.filled ? 0.17 : 0.055
        ctx.addPath(rectPath)
        ctx.setFillColor(accent.withAlphaComponent(fillOpacity * alpha * reveal).cgColor)
        ctx.fillPath()

        strokeWithIndustrialHalo(path: rectPath, accent: accent, halo: halo, lineW: lineW, dashed: d.dashed, alpha: alpha * reveal, in: ctx)
        ctx.restoreGState()

        if let label = d.label, !label.isEmpty {
            drawDrawingLabel(label, aboveRect: animRect, accent: accent, alpha: alpha * reveal, in: ctx)
        }
    }

    private func drawHighlightPrimitive(
        _ d: OverlayDrawing,
        accent: NSColor,
        halo: NSColor,
        reveal: CGFloat,
        alpha: CGFloat,
        in ctx: CGContext
    ) {
        guard let qr = d.quartzRect, qr.width > 2, qr.height > 2 else { return }
        let padded = toLocalRect(qr).insetBy(dx: -3.0, dy: -2.0)
        let cr = min(4.5, min(padded.width, padded.height) * 0.35)

        ctx.saveGState()
        // Smooth left-to-right highlighter wipe-in
        let wipeW = max(2.0, padded.width * reveal)
        let clipRect = CGRect(x: padded.minX - 2, y: padded.minY - 3, width: wipeW + 4, height: padded.height + 8)
        ctx.clip(to: clipRect)

        let bandPath = CGPath(roundedRect: padded, cornerWidth: cr, cornerHeight: cr, transform: nil)
        let fillOpacity: CGFloat = d.filled ? 0.30 : 0.22
        ctx.addPath(bandPath)
        ctx.setFillColor(accent.withAlphaComponent(fillOpacity * alpha).cgColor)
        ctx.fillPath()

        // Delicate perimeter frame so highlight remains clear on white & dark surfaces
        ctx.addPath(bandPath)
        ctx.setStrokeColor(accent.withAlphaComponent(0.34 * alpha).cgColor)
        ctx.setLineWidth(0.95)
        ctx.strokePath()

        // Crisp drafting marker underline along the bottom edge
        let ulY = padded.maxY + 0.5
        let ulPath = CGMutablePath()
        ulPath.move(to: CGPoint(x: padded.minX + 1.5, y: ulY))
        ulPath.addLine(to: CGPoint(x: padded.maxX - 1.5, y: ulY))

        ctx.addPath(ulPath)
        ctx.setStrokeColor(halo.withAlphaComponent(0.68 * alpha).cgColor)
        ctx.setLineWidth(3.6)
        ctx.setLineCap(.round)
        ctx.strokePath()

        ctx.addPath(ulPath)
        ctx.setStrokeColor(accent.withAlphaComponent(0.96 * alpha).cgColor)
        ctx.setLineWidth(1.9)
        ctx.setLineCap(.round)
        ctx.strokePath()

        ctx.restoreGState()

        if let label = d.label, !label.isEmpty {
            drawDrawingLabel(label, aboveRect: padded, accent: accent, alpha: alpha * reveal, in: ctx)
        }
    }

    private func drawArrowPrimitive(
        _ d: OverlayDrawing,
        accent: NSColor,
        halo: NSColor,
        lineW: CGFloat,
        reveal: CGFloat,
        alpha: CGFloat,
        in ctx: CGContext
    ) {
        let localPts: [CGPoint]
        if d.pointsQuartz.count >= 2 {
            localPts = d.pointsQuartz.map(toLocal)
        } else if let s = d.startQuartz, let e = d.endQuartz {
            localPts = [toLocal(s), toLocal(e)]
        } else {
            return
        }
        guard localPts.count >= 2 else { return }

        let sampled = localPts.count >= 3 ? Self.sampleSmoothedPolyline(localPts, closed: false) : localPts
        let trimmed = Self.trimPolyline(sampled, fraction: reveal)
        guard trimmed.count >= 2, let startPt = trimmed.first, let tipPt = trimmed.last else { return }

        // Compute final tangent angle over last few points
        let prevPt = trimmed[trimmed.count - 2]
        let vx = tipPt.x - prevPt.x
        let vy = tipPt.y - prevPt.y
        let segLen = hypot(vx, vy)
        guard segLen > 0.5 else { return }
        let angle = atan2(vy, vx)

        let headLen = max(12.0, lineW * 4.4)
        let headHalfAngle: CGFloat = 0.44 // ~25 deg crisp geometric chevron
        let notchLen = headLen * 0.72

        // Shorten shaft slightly before tip so line cap doesn't poke through sharp arrowhead
        let ux = cos(angle)
        let uy = sin(angle)
        var shaftPts = trimmed
        let pullBack = min(notchLen * 0.85, segLen * 0.65)
        shaftPts[shaftPts.count - 1] = CGPoint(x: tipPt.x - ux * pullBack, y: tipPt.y - uy * pullBack)

        let shaftPath = CGMutablePath()
        shaftPath.move(to: shaftPts[0])
        for p in shaftPts.dropFirst() {
            shaftPath.addLine(to: p)
        }

        // Geometric drafting chevron arrowhead
        let leftWing = CGPoint(
            x: tipPt.x - headLen * cos(angle - headHalfAngle),
            y: tipPt.y - headLen * sin(angle - headHalfAngle)
        )
        let rightWing = CGPoint(
            x: tipPt.x - headLen * cos(angle + headHalfAngle),
            y: tipPt.y - headLen * sin(angle + headHalfAngle)
        )
        let notchPt = CGPoint(
            x: tipPt.x - notchLen * ux,
            y: tipPt.y - notchLen * uy
        )
        let headPath = CGMutablePath()
        headPath.move(to: tipPt)
        headPath.addLine(to: leftWing)
        headPath.addLine(to: notchPt)
        headPath.addLine(to: rightWing)
        headPath.closeSubpath()

        ctx.saveGState()
        strokeWithIndustrialHalo(path: shaftPath, accent: accent, halo: halo, lineW: lineW, dashed: d.dashed, alpha: alpha, in: ctx)

        // Arrowhead halo + crisp fill
        ctx.addPath(headPath)
        ctx.setStrokeColor(halo.withAlphaComponent(0.76 * alpha).cgColor)
        ctx.setLineWidth(2.6)
        ctx.setLineJoin(.round)
        ctx.strokePath()

        ctx.addPath(headPath)
        ctx.setFillColor(accent.withAlphaComponent(0.98 * alpha).cgColor)
        ctx.fillPath()

        // Machined origin anchor pin at tail (matching TE spec card pins)
        let pinOuter = CGRect(x: startPt.x - 4.4, y: startPt.y - 4.4, width: 8.8, height: 8.8)
        ctx.setFillColor(TEPalette.chassisLight.withAlphaComponent(0.96 * alpha).cgColor)
        ctx.fillEllipse(in: pinOuter)
        ctx.setStrokeColor(TEPalette.inkPrimary.withAlphaComponent(0.72 * alpha).cgColor)
        ctx.setLineWidth(1.15)
        ctx.strokeEllipse(in: pinOuter)
        ctx.setFillColor(accent.withAlphaComponent(0.98 * alpha).cgColor)
        ctx.fillEllipse(in: CGRect(x: startPt.x - 2.0, y: startPt.y - 2.0, width: 4.0, height: 4.0))

        ctx.restoreGState()

        if let label = d.label, !label.isEmpty {
            let tailBox = CGRect(x: startPt.x - 6, y: startPt.y - 6, width: 12, height: 12)
            drawDrawingLabel(label, aboveRect: tailBox, accent: accent, alpha: alpha * reveal, in: ctx)
        }
    }

    private func drawLinePrimitive(
        _ d: OverlayDrawing,
        accent: NSColor,
        halo: NSColor,
        lineW: CGFloat,
        reveal: CGFloat,
        alpha: CGFloat,
        in ctx: CGContext
    ) {
        let localPts: [CGPoint]
        if d.pointsQuartz.count >= 2 {
            localPts = d.pointsQuartz.map(toLocal)
        } else if let s = d.startQuartz, let e = d.endQuartz {
            localPts = [toLocal(s), toLocal(e)]
        } else {
            return
        }
        let trimmed = Self.trimPolyline(localPts, fraction: reveal)
        guard trimmed.count >= 2 else { return }

        let path = CGMutablePath()
        path.move(to: trimmed[0])
        for p in trimmed.dropFirst() {
            path.addLine(to: p)
        }

        ctx.saveGState()
        strokeWithIndustrialHalo(path: path, accent: accent, halo: halo, lineW: lineW, dashed: d.dashed, alpha: alpha, in: ctx)

        // Subtle crisp endpoint pins
        for endPt in [trimmed.first!, trimmed.last!] {
            let r: CGFloat = max(2.8, lineW * 1.05)
            ctx.setFillColor(halo.withAlphaComponent(0.85 * alpha).cgColor)
            ctx.fillEllipse(in: CGRect(x: endPt.x - r - 1.1, y: endPt.y - r - 1.1, width: (r + 1.1) * 2, height: (r + 1.1) * 2))
            ctx.setFillColor(accent.withAlphaComponent(0.96 * alpha).cgColor)
            ctx.fillEllipse(in: CGRect(x: endPt.x - r, y: endPt.y - r, width: r * 2, height: r * 2))
        }
        ctx.restoreGState()

        if let label = d.label, !label.isEmpty, let first = localPts.first, let last = localPts.last {
            let midRect = CGRect(x: (first.x + last.x) * 0.5 - 6, y: min(first.y, last.y) - 4, width: 12, height: 12)
            drawDrawingLabel(label, aboveRect: midRect, accent: accent, alpha: alpha * reveal, in: ctx)
        }
    }

    private func drawFreehandPathPrimitive(
        _ d: OverlayDrawing,
        accent: NSColor,
        halo: NSColor,
        lineW: CGFloat,
        reveal: CGFloat,
        alpha: CGFloat,
        in ctx: CGContext
    ) {
        let localPts = d.pointsQuartz.map(toLocal)
        guard localPts.count >= 2 else { return }

        let smoothed = Self.sampleSmoothedPolyline(localPts, closed: d.closed)
        let trimmed = Self.trimPolyline(smoothed, fraction: reveal)
        guard trimmed.count >= 2 else { return }

        let path = CGMutablePath()
        path.move(to: trimmed[0])
        for p in trimmed.dropFirst() {
            path.addLine(to: p)
        }
        if d.closed && reveal >= 0.999 {
            path.closeSubpath()
        }

        ctx.saveGState()
        if d.closed && d.filled {
            ctx.addPath(path)
            ctx.setFillColor(accent.withAlphaComponent(0.14 * alpha * reveal).cgColor)
            ctx.fillPath()
        }
        strokeWithIndustrialHalo(path: path, accent: accent, halo: halo, lineW: lineW, dashed: d.dashed, alpha: alpha, in: ctx)
        ctx.restoreGState()

        if let label = d.label, !label.isEmpty, let first = localPts.first {
            var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
            for p in localPts.dropFirst() {
                minX = min(minX, p.x); maxX = max(maxX, p.x)
                minY = min(minY, p.y); maxY = max(maxY, p.y)
            }
            let exactRect = CGRect(x: minX, y: minY, width: max(maxX - minX, 8), height: max(maxY - minY, 8))
            drawDrawingLabel(label, aboveRect: exactRect, accent: accent, alpha: alpha * reveal, in: ctx)
        }
    }

    /// Dual-contrast industrial drafting stroke: subtle grounded shadow + matte halo + crisp accent ink (zero neon glow).
    private func strokeWithIndustrialHalo(
        path: CGPath,
        accent: NSColor,
        halo: NSColor,
        lineW: CGFloat,
        dashed: Bool,
        alpha: CGFloat,
        in ctx: CGContext
    ) {
        ctx.saveGState()
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        if dashed {
            ctx.setLineDash(phase: 0, lengths: [max(6, lineW * 2.6), max(4, lineW * 1.9)])
        }

        // Crisp matte under-halo with soft physical shadow (readable on both light and dark apps)
        ctx.setShadow(
            offset: CGSize(width: 0, height: -1.5),
            blur: 3.5,
            color: NSColor(calibratedRed: 0.08, green: 0.08, blue: 0.07, alpha: 0.16 * alpha).cgColor
        )
        ctx.addPath(path)
        ctx.setStrokeColor(halo.withAlphaComponent(0.72 * alpha).cgColor)
        ctx.setLineWidth(lineW + 2.5)
        ctx.strokePath()

        // Crisp foreground stroke
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        ctx.addPath(path)
        ctx.setStrokeColor(accent.withAlphaComponent(0.97 * alpha).cgColor)
        ctx.setLineWidth(lineW)
        ctx.strokePath()
        ctx.restoreGState()
    }

    /// Compact Teenage Engineering machined monospace pill tag attached cleanly beside a drawn primitive.
    private func drawDrawingLabel(_ text: String, aboveRect rect: CGRect, accent: NSColor, alpha: CGFloat, in ctx: CGContext) {
        let clean = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(34)).uppercased()
        guard !clean.isEmpty else { return }

        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 9.5, weight: .semibold),
            .foregroundColor: TEPalette.inkPrimary.withAlphaComponent(0.94 * alpha),
            .kern: 0.45,
        ]
        let nsStr = clean as NSString
        let sz = nsStr.size(withAttributes: attrs)
        let tagW = sz.width + 22.0
        let tagH = sz.height + 7.5

        var tagX = min(max(rect.midX - tagW * 0.5, 16.0), max(16.0, bounds.width - tagW - 16.0))
        var tagY = rect.minY - tagH - 8.0
        if tagY < 108.0 {
            tagY = min(rect.maxY + 8.0, bounds.height - tagH - 16.0)
        }
        if tagX + tagW > bounds.width - 12.0 {
            tagX = max(12.0, bounds.width - tagW - 12.0)
        }

        let tagRect = CGRect(x: tagX, y: tagY, width: tagW, height: tagH)
        let tagPath = CGPath(roundedRect: tagRect, cornerWidth: 5.5, cornerHeight: 5.5, transform: nil)

        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -2.5),
            blur: 8.0,
            color: TEPalette.dropShadow.withAlphaComponent(0.24 * alpha).cgColor
        )
        ctx.addPath(tagPath)
        ctx.setFillColor(TEPalette.chassisLight.withAlphaComponent(0.97 * alpha).cgColor)
        ctx.fillPath()

        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        let bevelPath = CGPath(roundedRect: tagRect.insetBy(dx: 0.75, dy: 0.75), cornerWidth: 4.8, cornerHeight: 4.8, transform: nil)
        ctx.addPath(bevelPath)
        ctx.setStrokeColor(TEPalette.bevelHighlight.withAlphaComponent(0.80 * alpha).cgColor)
        ctx.setLineWidth(0.9)
        ctx.strokePath()

        ctx.addPath(tagPath)
        ctx.setStrokeColor(TEPalette.inkPrimary.withAlphaComponent(0.16 * alpha).cgColor)
        ctx.setLineWidth(1.0)
        ctx.strokePath()

        let pipRect = CGRect(x: tagRect.minX + 6.5, y: tagRect.midY - 2.25, width: 4.5, height: 4.5)
        ctx.setFillColor(accent.withAlphaComponent(0.96 * alpha).cgColor)
        ctx.fillEllipse(in: pipRect)

        nsStr.draw(at: CGPoint(x: tagRect.minX + 14.5, y: tagRect.minY + 3.4), withAttributes: attrs)
        ctx.restoreGState()
    }

    /// Quadratic-midpoint Bezier smoothing so even sparse model-emitted paths read as fluid hand-drawn pen strokes.
    private static func sampleSmoothedPolyline(_ pts: [CGPoint], closed: Bool) -> [CGPoint] {
        guard pts.count >= 3 else { return pts }
        var out: [CGPoint] = []
        let subSteps = 8

        func appendQuad(from p0: CGPoint, control c: CGPoint, to p1: CGPoint) {
            for s in 1...subSteps {
                let t = CGFloat(s) / CGFloat(subSteps)
                let mt = 1.0 - t
                let x = mt * mt * p0.x + 2.0 * mt * t * c.x + t * t * p1.x
                let y = mt * mt * p0.y + 2.0 * mt * t * c.y + t * t * p1.y
                out.append(CGPoint(x: x, y: y))
            }
        }

        if closed {
            let firstMid = CGPoint(x: (pts.last!.x + pts[0].x) * 0.5, y: (pts.last!.y + pts[0].y) * 0.5)
            out.append(firstMid)
            var prevMid = firstMid
            for i in 0..<pts.count {
                let curr = pts[i]
                let next = pts[(i + 1) % pts.count]
                let nextMid = CGPoint(x: (curr.x + next.x) * 0.5, y: (curr.y + next.y) * 0.5)
                appendQuad(from: prevMid, control: curr, to: nextMid)
                prevMid = nextMid
            }
        } else {
            out.append(pts[0])
            var prev = pts[0]
            for i in 1..<(pts.count - 1) {
                let curr = pts[i]
                let next = pts[i + 1]
                let mid = CGPoint(x: (curr.x + next.x) * 0.5, y: (curr.y + next.y) * 0.5)
                appendQuad(from: prev, control: curr, to: mid)
                prev = mid
            }
            out.append(pts.last!)
        }
        return out
    }

    /// Arclength-parameterized polyline prefix trim for silky progressive stroke draw-in animations.
    private static func trimPolyline(_ pts: [CGPoint], fraction: CGFloat) -> [CGPoint] {
        guard pts.count >= 2 else { return pts }
        if fraction >= 0.999 { return pts }
        let clamped = max(0.02, min(fraction, 1.0))

        var totalLen: CGFloat = 0
        var segLens: [CGFloat] = []
        segLens.reserveCapacity(pts.count - 1)
        for i in 0..<(pts.count - 1) {
            let d = hypot(pts[i + 1].x - pts[i].x, pts[i + 1].y - pts[i].y)
            segLens.append(d)
            totalLen += d
        }
        guard totalLen > 0.5 else { return pts }

        let targetLen = totalLen * clamped
        var accum: CGFloat = 0
        var result: [CGPoint] = [pts[0]]
        for i in 0..<segLens.count {
            let seg = segLens[i]
            if accum + seg >= targetLen {
                let t = seg > 0.0001 ? (targetLen - accum) / seg : 1.0
                let p0 = pts[i]
                let p1 = pts[i + 1]
                result.append(CGPoint(x: p0.x + (p1.x - p0.x) * t, y: p0.y + (p1.y - p0.y) * t))
                break
            }
            accum += seg
            result.append(pts[i + 1])
        }
        return result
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

    /// Fixed-size floating Helldive hardware pill at top-center (constant 172x30 pt, never resizes)
    /// paired with a separate fixed-width (460x30 pt) content readout tray directly underneath for
    /// thoughts, status, countdown timers, and live voice transcription.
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
                modeCode = "HLD"
                isActiveWork = false
            case .error:
                ledColor = TEPalette.ledRecord
                modeCode = "ERR"
                isActiveWork = false
            }
        }

        // MARK: 1. Top Fixed-Size Floating Helldive Pill (ALWAYS 172 x 30 pt — never resizes!)
        let pillW: CGFloat = 172.0
        let pillH: CGFloat = 30.0
        let pillRect = CGRect(x: (bounds.width - pillW) * 0.5, y: 32.0, width: pillW, height: pillH)
        let cornerR: CGFloat = pillH * 0.5
        let pillPath = CGPath(roundedRect: pillRect, cornerWidth: cornerR, cornerHeight: cornerR, transform: nil)

        ctx.saveGState()

        ctx.setShadow(
            offset: CGSize(width: 0, height: -4),
            blur: isActiveWork ? 13 : 9,
            color: TEPalette.dropShadow.withAlphaComponent(isActiveWork ? 0.24 : 0.18).cgColor
        )
        ctx.addPath(pillPath)
        ctx.setFillColor(TEPalette.chassisLight.withAlphaComponent(0.96).cgColor)
        ctx.fillPath()

        // Top-left neumorphic light bevel
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        let bevelPath = CGPath(roundedRect: pillRect.insetBy(dx: 0.85, dy: 0.85), cornerWidth: cornerR - 0.85, cornerHeight: cornerR - 0.85, transform: nil)
        ctx.addPath(bevelPath)
        ctx.setStrokeColor(TEPalette.bevelHighlight.cgColor)
        ctx.setLineWidth(1.0)
        ctx.strokePath()

        // Crisp machined outer border
        let pillBorderColor: NSColor
        if isVoiceSpeakingNow {
            pillBorderColor = TEPalette.ledRecord.withAlphaComponent(0.48)
        } else if isActiveWork {
            pillBorderColor = TEPalette.signalOrange.withAlphaComponent(0.42)
        } else {
            pillBorderColor = TEPalette.inkPrimary.withAlphaComponent(0.15)
        }
        ctx.addPath(pillPath)
        ctx.setStrokeColor(pillBorderColor.cgColor)
        ctx.setLineWidth(1.05)
        ctx.strokePath()

        // Recessed circular hardware LED socket on left
        let socketCenter = CGPoint(x: pillRect.minX + 17.5, y: pillRect.midY)
        let socketRect = CGRect(x: socketCenter.x - 6.0, y: socketCenter.y - 6.0, width: 12.0, height: 12.0)
        ctx.setFillColor(TEPalette.chassisWell.cgColor)
        ctx.fillEllipse(in: socketRect)
        ctx.setStrokeColor(TEPalette.inkPrimary.withAlphaComponent(0.14).cgColor)
        ctx.setLineWidth(0.8)
        ctx.strokeEllipse(in: socketRect)

        // Crisp matte indicator LED inside socket
        let ledRect = CGRect(x: socketCenter.x - 3.3, y: socketCenter.y - 3.3, width: 6.6, height: 6.6)
        ctx.setFillColor(ledColor.cgColor)
        ctx.fillEllipse(in: ledRect)
        ctx.setFillColor(NSColor.white.withAlphaComponent(0.55).cgColor)
        ctx.fillEllipse(in: CGRect(x: socketCenter.x - 1.6, y: socketCenter.y - 1.8, width: 1.7, height: 1.7))

        // Helldive brand wordmark (fixed position & width)
        let brandAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 9.8, weight: .bold),
            .foregroundColor: TEPalette.inkPrimary.withAlphaComponent(0.92),
            .kern: 1.1,
        ]
        let nsBrand = "HELLDIVE" as NSString
        let brandSize = nsBrand.size(withAttributes: brandAttrs)
        let brandX = socketRect.maxX + 8.5
        nsBrand.draw(
            at: CGPoint(x: brandX, y: pillRect.midY - brandSize.height * 0.5 + 0.4),
            withAttributes: brandAttrs
        )

        // Vertical hairline divider
        let divX = pillRect.maxX - 54.0
        ctx.setStrokeColor(TEPalette.inkPrimary.withAlphaComponent(0.12).cgColor)
        ctx.setLineWidth(1.0)
        ctx.beginPath()
        ctx.move(to: CGPoint(x: divX, y: pillRect.minY + 7.5))
        ctx.addLine(to: CGPoint(x: divX, y: pillRect.maxY - 7.5))
        ctx.strokePath()

        // Fixed 3-character uppercase monospace mode code
        let modeAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 9.2, weight: .bold),
            .foregroundColor: (isVoiceSpeakingNow || isActiveWork || telemetry.mode == .error) ? ledColor : TEPalette.inkMuted,
            .kern: 0.6,
        ]
        let nsMode = modeCode as NSString
        let modeSize = nsMode.size(withAttributes: modeAttrs)
        nsMode.draw(
            at: CGPoint(x: divX + 8.0, y: pillRect.midY - modeSize.height * 0.5 + 0.4),
            withAttributes: modeAttrs
        )

        // Subtle 2x2 tactile hardware grille on right end
        ctx.setFillColor(TEPalette.inkPrimary.withAlphaComponent(0.19).cgColor)
        let grilleX = pillRect.maxX - 15.5
        let grilleY = pillRect.midY - 2.6
        for col in 0..<2 {
            for row in 0..<2 {
                ctx.fillEllipse(in: CGRect(x: grilleX + CGFloat(col) * 4.0, y: grilleY + CGFloat(row) * 3.8, width: 1.6, height: 1.6))
            }
        }

        ctx.restoreGState()

        // MARK: 2. Separate Fixed-Size Content Readout Tray Underneath (NEVER resizes!)
        let rawStatus = telemetry.statusMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        let isPassiveIdleCopy = !isVoiceSpeakingNow && !isActiveWork && telemetry.mode == .idle && !showDebugMask && !telemetry.dryRunMode && (
            rawStatus.isEmpty
                || rawStatus.hasPrefix("Ready")
                || rawStatus.hasPrefix("Watching screen")
                || rawStatus.hasPrefix("Voice off")
                || rawStatus.hasPrefix("Listening ·")
                || rawStatus.hasPrefix("Cleared")
                || rawStatus.hasPrefix("Context cleared")
        )
        guard !isPassiveIdleCopy else { return }

        var contentText: String
        var channelTag: String
        var channelColor: NSColor
        var truncateHead = false

        if isVoiceSpeakingNow {
            channelTag = "VOICE"
            channelColor = TEPalette.ledRecord
            if !telemetry.voiceTranscript.isEmpty {
                contentText = "“\(telemetry.voiceTranscript)”"
                truncateHead = true
            } else {
                contentText = "Listening…"
            }
        } else {
            contentText = rawStatus.isEmpty ? (telemetry.voiceActive ? "Listening · just talk" : "Ready") : rawStatus
            if contentText.contains("Waiting ") || contentText.contains("Watching ") {
                channelTag = "WAIT"
                channelColor = TEPalette.signalOrange
            } else if contentText.hasPrefix("✓") {
                channelTag = "DONE"
                channelColor = TEPalette.ledLive
            } else if telemetry.mode == .error {
                channelTag = "ERR"
                channelColor = TEPalette.ledRecord
            } else if telemetry.mode == .paused || telemetry.mode == .humanOverride || telemetry.mode == .aborted {
                channelTag = "HOLD"
                channelColor = TEPalette.ledCaution
            } else if isActiveWork {
                channelTag = "LIVE"
                channelColor = TEPalette.signalOrange
            } else {
                channelTag = "INFO"
                channelColor = TEPalette.inkMuted
            }
        }

        if telemetry.dryRunMode {
            contentText = "[DRY] " + contentText
        }
        if showDebugMask {
            var dbg: [String] = [telemetry.cacheStatus]
            if telemetry.lastOCRCount > 0 { dbg.append("OCR:\(telemetry.lastOCRCount)") }
            if let s1 = telemetry.lastSys1 {
                dbg.append(String(format: "LLM:%.0fms", s1.totalMs))
            }
            contentText += "  |  " + dbg.joined(separator: " · ")
        }

        // Constant readout tray geometry: fixed 460 x 30 pt (clamped only on ultra-narrow displays)
        let trayW: CGFloat = min(bounds.width - 80.0, 460.0)
        let trayH: CGFloat = 30.0
        let trayRect = CGRect(x: (bounds.width - trayW) * 0.5, y: pillRect.maxY + 7.0, width: trayW, height: trayH)
        let trayR: CGFloat = 8.5
        let trayPath = CGPath(roundedRect: trayRect, cornerWidth: trayR, cornerHeight: trayR, transform: nil)

        ctx.saveGState()

        ctx.setShadow(
            offset: CGSize(width: 0, height: -3.5),
            blur: 11.0,
            color: TEPalette.dropShadow.withAlphaComponent(0.20).cgColor
        )
        ctx.addPath(trayPath)
        ctx.setFillColor(TEPalette.chassisLight.withAlphaComponent(0.95).cgColor)
        ctx.fillPath()

        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        let trayBevel = CGPath(roundedRect: trayRect.insetBy(dx: 0.75, dy: 0.75), cornerWidth: trayR - 0.75, cornerHeight: trayR - 0.75, transform: nil)
        ctx.addPath(trayBevel)
        ctx.setStrokeColor(TEPalette.bevelHighlight.withAlphaComponent(0.85).cgColor)
        ctx.setLineWidth(0.9)
        ctx.strokePath()

        ctx.addPath(trayPath)
        ctx.setStrokeColor(TEPalette.inkPrimary.withAlphaComponent(0.13).cgColor)
        ctx.setLineWidth(1.0)
        ctx.strokePath()

        // Fixed-width channel label slot on left (50 pt)
        let chAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 8.8, weight: .bold),
            .foregroundColor: channelColor,
            .kern: 0.65,
        ]
        let nsCh = channelTag as NSString
        let chSize = nsCh.size(withAttributes: chAttrs)
        let chSlotEnd = trayRect.minX + 54.0
        nsCh.draw(
            at: CGPoint(x: trayRect.minX + 11.0, y: trayRect.midY - chSize.height * 0.5 + 0.3),
            withAttributes: chAttrs
        )

        // Subtle recessed inner readout well for the changing text
        let wellRect = CGRect(
            x: chSlotEnd,
            y: trayRect.minY + 3.5,
            width: max(40.0, trayRect.maxX - chSlotEnd - 5.0),
            height: trayRect.height - 7.0
        )
        let wellPath = CGPath(roundedRect: wellRect, cornerWidth: 5.5, cornerHeight: 5.5, transform: nil)
        ctx.addPath(wellPath)
        ctx.setFillColor(TEPalette.chassisWell.withAlphaComponent(0.62).cgColor)
        ctx.fillPath()
        ctx.addPath(wellPath)
        ctx.setStrokeColor(TEPalette.inkPrimary.withAlphaComponent(0.08).cgColor)
        ctx.setLineWidth(0.75)
        ctx.strokePath()

        // Single-line clipped text with clean ellipsis (head-truncate for live voice, tail-truncate for status/thoughts)
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = truncateHead ? .byTruncatingHead : .byTruncatingTail
        para.alignment = .left

        let contentAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11.8, weight: isVoiceSpeakingNow ? .medium : .regular),
            .foregroundColor: TEPalette.inkPrimary.withAlphaComponent(0.92),
            .paragraphStyle: para,
        ]
        let singleLineH = ceil(("Ag" as NSString).size(withAttributes: contentAttrs).height)
        let textInsetRect = CGRect(
            x: wellRect.minX + 9.0,
            y: wellRect.midY - singleLineH * 0.5,
            width: max(20.0, wellRect.width - 18.0),
            height: singleLineH
        )
        ctx.clip(to: wellRect.insetBy(dx: 4.0, dy: 1.0))
        (contentText as NSString).draw(in: textInsetRect, withAttributes: contentAttrs)

        ctx.restoreGState()
    }
}
