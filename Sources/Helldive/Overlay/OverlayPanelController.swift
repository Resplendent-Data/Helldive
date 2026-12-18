import AppKit
import CoreGraphics
import Foundation

/// Manages borderless, click-through, non-activating full-screen NSPanels across connected displays.
@MainActor
public final class OverlayPanelController {
    private struct ScreenPanel {
        let displayID: CGDirectDisplayID
        let quartzBounds: CGRect
        let panel: NSPanel
        let canvas: OverlayCanvasView
    }

    private var panels: [ScreenPanel] = []
    private var hudVisible: Bool = true
    private var debugMaskVisible: Bool = false

    public var hasAnnotations: Bool {
        panels.contains { $0.canvas.hasAnnotations }
    }

    public var hasDrawings: Bool {
        panels.contains { $0.canvas.hasDrawings }
    }

    public var isDebugMaskVisible: Bool { debugMaskVisible }

    public init() {
        rebuildPanels()
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.rebuildPanels()
            }
        }
    }

    public func rebuildPanels() {
        for sp in panels {
            sp.panel.orderOut(nil)
        }
        panels.removeAll()

        let mainDisplayID = CGMainDisplayID()
        for screen in NSScreen.screens {
            guard let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                continue
            }
            let displayID = CGDirectDisplayID(num.uint32Value)
            let quartzBounds = CGDisplayBounds(displayID)

            let panel = NSPanel(
                contentRect: screen.frame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.level = .screenSaver
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            panel.ignoresMouseEvents = true
            panel.hidesOnDeactivate = false
            panel.becomesKeyOnlyIfNeeded = true

            let canvas = OverlayCanvasView(frame: NSRect(origin: .zero, size: screen.frame.size))
            canvas.screenQuartzOrigin = quartzBounds.origin
            canvas.showHUD = hudVisible && (displayID == mainDisplayID)
            canvas.showDebugMask = debugMaskVisible
            panel.contentView = canvas
            panel.orderFrontRegardless()

            panels.append(ScreenPanel(displayID: displayID, quartzBounds: quartzBounds, panel: panel, canvas: canvas))
        }
    }

    public func setHUDVisible(_ visible: Bool) {
        hudVisible = visible
        let mainID = CGMainDisplayID()
        for sp in panels {
            sp.canvas.showHUD = visible && (sp.displayID == mainID)
            sp.canvas.needsDisplay = true
        }
    }

    public func setDebugMaskVisible(_ visible: Bool) {
        debugMaskVisible = visible
        for sp in panels {
            sp.canvas.showDebugMask = visible
        }
    }

    public func currentLayoutRequests(forDisplay displayID: CGDirectDisplayID) -> [LayoutCardRequest] {
        panels.first(where: { $0.displayID == displayID })?.canvas.currentLayoutRequests() ?? []
    }

    public func applyLayoutOutput(_ output: LayoutSolveOutput) {
        for sp in panels where sp.displayID == output.debugGrid.display.displayID {
            sp.canvas.applyLayoutPlacements(output.placements)
            sp.canvas.updateDebugGrid(output.debugGrid)
        }
    }

    public func updateTelemetry(_ state: TelemetryState) {
        for sp in panels {
            sp.canvas.updateTelemetry(state)
        }
    }

    public func moveCursor(toQuartz point: CGPoint, badge: String = "", instant: Bool = false) {
        for sp in panels {
            if sp.quartzBounds.contains(point) {
                sp.canvas.moveCursor(toQuartz: point, badge: badge, instant: instant)
            } else {
                sp.canvas.hideCursor()
            }
        }
    }

    public func hideCursor() {
        for sp in panels {
            sp.canvas.hideCursor()
        }
    }

    public func triggerClickRipple(atQuartz point: CGPoint, isDryRun: Bool = false) {
        for sp in panels where sp.quartzBounds.contains(point) {
            sp.canvas.triggerClickRipple(atQuartz: point, isDryRun: isDryRun)
        }
    }

    public func showHighlight(quartzRect: CGRect, duration: TimeInterval = 3.5) {
        for sp in panels where sp.quartzBounds.intersects(quartzRect) {
            sp.canvas.showHighlight(quartzRect: quartzRect, duration: duration)
        }
    }

    public func setAnnotations(_ annotations: [OverlayAnnotation]) {
        for sp in panels {
            let matching = annotations.filter { sp.quartzBounds.contains($0.anchorQuartzPoint) }
            sp.canvas.setAnnotations(matching)
        }
    }

    public func activeAnnotations() -> [OverlayAnnotation] {
        panels.flatMap { $0.canvas.currentAnnotations() }
    }

    public func activeDrawings() -> [OverlayDrawing] {
        var seen = Set<UUID>()
        var result: [OverlayDrawing] = []
        for sp in panels {
            for d in sp.canvas.currentDrawings() where seen.insert(d.id).inserted {
                result.append(d)
            }
        }
        return result
    }

    public func activeDrawingBounds(forDisplay displayID: CGDirectDisplayID) -> [CGRect] {
        panels.first(where: { $0.displayID == displayID })?.canvas.currentDrawingBoundsQuartz() ?? []
    }

    public func addDrawings(_ drawings: [OverlayDrawing], replaceExisting: Bool = false) {
        if replaceExisting {
            for sp in panels {
                sp.canvas.clearDrawings()
            }
        }
        guard !drawings.isEmpty else { return }
        for sp in panels {
            let matching = drawings.filter { d in
                let b = d.boundingQuartzRect
                if b.width > 1 && b.height > 1 {
                    return sp.quartzBounds.intersects(b)
                }
                if let c = d.centerQuartz {
                    return sp.quartzBounds.contains(c)
                }
                return false
            }
            if !matching.isEmpty {
                sp.canvas.addDrawings(matching, replaceExisting: false)
            }
        }
    }

    public func dismissDrawings(tags: [String], fadeOut: Bool = false) {
        for sp in panels {
            sp.canvas.dismissDrawings(tags: tags, fadeOut: fadeOut)
        }
    }

    public func clearDrawings() {
        for sp in panels {
            sp.canvas.clearDrawings()
        }
    }

    @discardableResult
    public func pruneStaleDrawingsForActiveApp(bundleID: String) -> Int {
        var total = 0
        for sp in panels {
            total += sp.canvas.pruneDrawingsNotMatching(bundleID: bundleID)
        }
        return total
    }

    public func dismissAnnotations(tags: [String]) {
        for sp in panels {
            sp.canvas.dismissAnnotations(tags: tags)
        }
    }

    @discardableResult
    public func pruneStaleAnnotationsForActiveApp(bundleID: String) -> Int {
        var total = 0
        for sp in panels {
            total += sp.canvas.pruneAnnotationsNotMatching(bundleID: bundleID)
        }
        return total
    }

    public func clearAnnotations() {
        for sp in panels {
            sp.canvas.clearAnnotations()
        }
    }

    public func clearAllOverlays() {
        for sp in panels {
            sp.canvas.clearAnnotations()
            sp.canvas.clearDrawings()
        }
    }
}
