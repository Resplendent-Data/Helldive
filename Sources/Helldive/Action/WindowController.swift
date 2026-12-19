import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

/// Native macOS AXUIElement window mover/resizer supporting maximize, tiling, relative adjustments,
/// and exact normalized target rectangles — zero fragile edge-dragging!
public enum WindowController {
    public static func adjustFrontmostWindow(
        preset: String,
        targetApp: NSRunningApplication?,
        display: DisplayGeometry,
        customBox: CGRect?,
        dryRun: Bool
    ) -> String {
        guard let app = targetApp else {
            return "No active window to adjust"
        }
        let appName = app.localizedName ?? "App"
        let mode = preset.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        let appEl = AXUIElementCreateApplication(app.processIdentifier)
        var winRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(appEl, kAXFocusedWindowAttribute as CFString, &winRef) != .success {
            _ = AXUIElementCopyAttributeValue(appEl, kAXMainWindowAttribute as CFString, &winRef)
        }
        guard let rawWin = winRef, CFGetTypeID(rawWin) == AXUIElementGetTypeID() else {
            return "Could not access \(appName) window via Accessibility"
        }
        let win = rawWin as! AXUIElement

        // ALWAYS resolve the real physical display bounds (never `display.quartzBounds`, which is the cropped
        // active window frame during Pure-Vision capture and would shrink the window inside itself!).
        let physicalBounds: CGRect = {
            var displayCount: UInt32 = 0
            var activeDisplays = [CGDirectDisplayID](repeating: 0, count: 16)
            if CGGetActiveDisplayList(16, &activeDisplays, &displayCount) == .success, displayCount > 0 {
                let ids = Array(activeDisplays.prefix(Int(displayCount)))
                if let winFrame = currentFrame(of: win) {
                    let center = CGPoint(x: winFrame.midX, y: winFrame.midY)
                    if let hit = ids.first(where: { CGDisplayBounds($0).contains(center) }) {
                        return CGDisplayBounds(hit)
                    }
                    // Fallback: display with largest intersection area
                    if let best = ids.max(by: {
                        let a = CGDisplayBounds($0).intersection(winFrame)
                        let b = CGDisplayBounds($1).intersection(winFrame)
                        return (a.isNull ? 0 : a.width * a.height) < (b.isNull ? 0 : b.width * b.height)
                    }), !CGDisplayBounds(best).intersection(winFrame).isNull {
                        return CGDisplayBounds(best)
                    }
                }
                if ids.contains(display.displayID) {
                    return CGDisplayBounds(display.displayID)
                }
            }
            let byID = CGDisplayBounds(display.displayID)
            if byID.width >= 300, byID.height >= 200 {
                return byID
            }
            return CGDisplayBounds(CGMainDisplayID())
        }()

        // Current window frame
        let curFrame = currentFrame(of: win) ?? CGRect(
            x: physicalBounds.origin.x + 120,
            y: physicalBounds.origin.y + 80,
            width: physicalBounds.width * 0.65,
            height: physicalBounds.height * 0.72
        )

        // Usable display bounds (below menu bar, slight margin)
        let menuBarH: CGFloat = 32
        let usable = CGRect(
            x: physicalBounds.origin.x,
            y: physicalBounds.origin.y + menuBarH,
            width: physicalBounds.width,
            height: physicalBounds.height - menuBarH
        )

        let nextRect: CGRect
        if let custom = customBox, mode == "custom" || mode.isEmpty {
            nextRect = clamp(custom, inside: usable)
        } else {
            switch mode {
            case "maximize", "full", "expand", "fill":
                nextRect = usable.insetBy(dx: 6, dy: 6)
            case "left", "left_half", "tile_left":
                nextRect = CGRect(x: usable.minX + 6, y: usable.minY + 6, width: usable.width * 0.5 - 9, height: usable.height - 12)
            case "right", "right_half", "tile_right":
                nextRect = CGRect(x: usable.midX + 3, y: usable.minY + 6, width: usable.width * 0.5 - 9, height: usable.height - 12)
            case "top_half", "top":
                nextRect = CGRect(x: usable.minX + 6, y: usable.minY + 6, width: usable.width - 12, height: usable.height * 0.5 - 9)
            case "bottom_half", "bottom":
                nextRect = CGRect(x: usable.minX + 6, y: usable.midY + 3, width: usable.width - 12, height: usable.height * 0.5 - 9)
            case "center":
                let w = min(curFrame.width, usable.width * 0.85)
                let h = min(curFrame.height, usable.height * 0.85)
                nextRect = CGRect(x: usable.midX - w * 0.5, y: usable.midY - h * 0.5, width: w, height: h)
            case "wider", "bigger", "larger":
                let w = min(usable.width - 12, curFrame.width * 1.25)
                let h = mode == "wider" ? curFrame.height : min(usable.height - 12, curFrame.height * 1.2)
                let x = curFrame.midX - w * 0.5
                let y = curFrame.midY - h * 0.5
                nextRect = clamp(CGRect(x: x, y: y, width: w, height: h), inside: usable)
            case "narrower", "smaller":
                let w = max(420, curFrame.width * 0.78)
                let h = mode == "narrower" ? curFrame.height : max(320, curFrame.height * 0.82)
                let x = curFrame.midX - w * 0.5
                let y = curFrame.midY - h * 0.5
                nextRect = clamp(CGRect(x: x, y: y, width: w, height: h), inside: usable)
            case "taller":
                let h = min(usable.height - 12, curFrame.height * 1.25)
                let y = curFrame.midY - h * 0.5
                nextRect = clamp(CGRect(x: curFrame.minX, y: y, width: curFrame.width, height: h), inside: usable)
            case "shorter":
                let h = max(320, curFrame.height * 0.78)
                let y = curFrame.midY - h * 0.5
                nextRect = clamp(CGRect(x: curFrame.minX, y: y, width: curFrame.width, height: h), inside: usable)
            default:
                if let custom = customBox {
                    nextRect = clamp(custom, inside: usable)
                } else {
                    nextRect = usable.insetBy(dx: 80, dy: 50)
                }
            }
        }

        if dryRun {
            return "Dry-run window \(mode) for \(appName) -> \(Int(nextRect.width))×\(Int(nextRect.height))"
        }

        var origin = nextRect.origin
        var size = nextRect.size
        if let posVal = AXValueCreate(.cgPoint, &origin) {
            _ = AXUIElementSetAttributeValue(win, kAXPositionAttribute as CFString, posVal)
        }
        if let sizeVal = AXValueCreate(.cgSize, &size) {
            _ = AXUIElementSetAttributeValue(win, kAXSizeAttribute as CFString, sizeVal)
        }
        // Re-apply position once after size in case macOS clamped pre-resize position
        if let posVal = AXValueCreate(.cgPoint, &origin) {
            _ = AXUIElementSetAttributeValue(win, kAXPositionAttribute as CFString, posVal)
        }

        DiagnosticsLog.log("WindowController \(appName) preset=\(mode) -> \(nextRect)")
        return "Adjusted \(appName) window (\(mode.isEmpty ? "custom" : mode))"
    }

    private static func currentFrame(of win: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(win, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(win, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let pv = posRef, let sv = sizeRef,
              CFGetTypeID(pv) == AXValueGetTypeID(), CFGetTypeID(sv) == AXValueGetTypeID() else {
            return nil
        }
        var pt = CGPoint.zero
        var sz = CGSize.zero
        guard AXValueGetValue(pv as! AXValue, .cgPoint, &pt),
              AXValueGetValue(sv as! AXValue, .cgSize, &sz) else {
            return nil
        }
        return CGRect(origin: pt, size: sz)
    }

    private static func clamp(_ rect: CGRect, inside usable: CGRect) -> CGRect {
        let w = min(max(rect.width, 360), usable.width - 8)
        let h = min(max(rect.height, 260), usable.height - 8)
        let x = min(max(rect.minX, usable.minX + 4), usable.maxX - w - 4)
        let y = min(max(rect.minY, usable.minY + 4), usable.maxY - h - 4)
        return CGRect(x: x, y: y, width: w, height: h)
    }
}
