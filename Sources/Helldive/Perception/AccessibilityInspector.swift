import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

/// Fast 1-5ms macOS Accessibility Tree inspector.
/// Captures interactive controls, focused text caret/selection bounds, and active window geometry
/// for the frontmost non-Helldive application, and supports zero-cursor-hijack AXPress execution.
public final class AccessibilityInspector: @unchecked Sendable {
    private let lock = NSLock()
    private var lastTargetApp: NSRunningApplication?
    private var elementCache: [String: AXUIElement] = [:]

    private let interactiveRoles: Set<String> = [
        "AXButton", "AXLink", "AXTextField", "AXTextArea", "AXComboBox",
        "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton",
        "AXMenuItem", "AXTab", "AXSlider", "AXDisclosureTriangle",
        "AXSearchField", "AXIncrementor", "AXSegmentedControl", "AXToolbarButton",
    ]

    private let editableRoles: Set<String> = [
        "AXTextField", "AXTextArea", "AXComboBox", "AXSearchField",
    ]

    public init() {}

    public static func isTrusted(prompt: Bool = false) -> Bool {
        if prompt {
            let key = "AXTrustedCheckOptionPrompt" as CFString
            let options = [key: kCFBooleanTrue!] as CFDictionary
            return AXIsProcessTrustedWithOptions(options)
        }
        return AXIsProcessTrusted()
    }

    /// Record whenever another app becomes frontmost so opening our command bar doesn't lose target context.
    public func noteFrontmostApplication(_ app: NSRunningApplication?) {
        guard let app, app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        lock.lock()
        lastTargetApp = app
        lock.unlock()
    }

    public func currentTargetApplication() -> NSRunningApplication? {
        if let front = NSWorkspace.shared.frontmostApplication,
           front.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            noteFrontmostApplication(front)
            return front
        }
        lock.lock()
        defer { lock.unlock() }
        return lastTargetApp
    }

    /// Ultra-fast (<0.5 ms) frontmost app + active window title identity check (zero AX tree crawl).
    /// Used by human-style visual settling and mid-thinking stale-frame invalidation to detect
    /// browser tab/page navigation or app switches the instant the OS knows about them.
    public func currentWindowIdentity() -> String {
        guard Self.isTrusted(prompt: false),
              let app = currentTargetApplication() else {
            return ""
        }
        let appName = app.localizedName ?? ""
        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        let focusedWindow = copyElement(appElement, attribute: kAXFocusedWindowAttribute)
            ?? copyElement(appElement, attribute: kAXMainWindowAttribute)
        let title = focusedWindow.flatMap { copyString($0, attribute: kAXTitleAttribute) } ?? ""
        return "\(appName)|\(title)"
    }

    /// Capture an AX snapshot within a strict time budget (default 25 ms) so giant Electron DOMs never stall the reflex loop.
    public func captureSnapshot(display: DisplayGeometry, timeBudgetMs: Double = 25.0, maxElements: Int = 120) -> AXSnapshot {
        let t0 = CFAbsoluteTimeGetCurrent()
        let mousePos = CGEvent(source: nil)?.location ?? .zero

        guard Self.isTrusted(prompt: false),
              let app = currentTargetApplication() else {
            return AXSnapshot(
                timestamp: Date(),
                appName: "Unknown",
                pid: 0,
                bundleID: "",
                windowTitle: "",
                windowFrame: nil,
                caretFrame: nil,
                mousePosition: mousePos,
                elements: [],
                captureLatencyMs: (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
            )
        }

        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        let focusedWindow = copyElement(appElement, attribute: kAXFocusedWindowAttribute)
            ?? copyElement(appElement, attribute: kAXMainWindowAttribute)

        let windowTitle = focusedWindow.flatMap { copyString($0, attribute: kAXTitleAttribute) } ?? ""
        let windowFrame = focusedWindow.flatMap { copyFrame($0) }
        let caretFrame = extractFocusedCaretFrame(appElement: appElement)

        var results: [AXElementInfo] = []
        var newCache: [String: AXUIElement] = [:]

        if let root = focusedWindow {
            var queue: [(AXUIElement, Int)] = [(root, 0)]
            var head = 0
            var visited = 0
            let deadline = t0 + (timeBudgetMs / 1000.0)

            while head < queue.count, visited < 800, results.count < maxElements {
                if CFAbsoluteTimeGetCurrent() > deadline { break }
                let (node, depth) = queue[head]
                head += 1
                visited += 1

                let role = copyString(node, attribute: kAXRoleAttribute) ?? ""
                if interactiveRoles.contains(role), let frame = copyFrame(node) {
                    if frame.width >= 6, frame.height >= 6,
                       display.quartzBounds.intersects(frame) {
                        let title = bestLabel(for: node)
                        let val = editableRoles.contains(role) ? copyString(node, attribute: kAXValueAttribute) : nil
                        if !title.isEmpty || editableRoles.contains(role) {
                            let id = "e\(results.count)"
                            results.append(AXElementInfo(
                                id: id,
                                role: role,
                                title: title.isEmpty ? role : title,
                                valuePreview: val,
                                quartzFrame: frame,
                                isClickable: true,
                                isEditable: editableRoles.contains(role)
                            ))
                            newCache[id] = node
                        }
                    }
                }

                if depth < 10, let children = copyChildren(node) {
                    for child in children.prefix(80) {
                        queue.append((child, depth + 1))
                    }
                }
            }
        }

        lock.lock()
        elementCache = newCache
        lock.unlock()

        let elapsed = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
        return AXSnapshot(
            timestamp: Date(),
            appName: app.localizedName ?? "App",
            pid: app.processIdentifier,
            bundleID: app.bundleIdentifier ?? "",
            windowTitle: windowTitle,
            windowFrame: windowFrame,
            caretFrame: caretFrame,
            mousePosition: mousePos,
            elements: results,
            captureLatencyMs: elapsed
        )
    }

    /// Try to press an element directly via Accessibility (zero hardware cursor movement!).
    /// Never uses AXPress on editable text fields/address bars (Chrome/Electron return .success without focusing keyboard input!).
    public func performAXPress(elementID: String) -> Bool {
        lock.lock()
        let element = elementCache[elementID]
        lock.unlock()
        guard let element else { return false }
        if let role = copyString(element, attribute: kAXRoleAttribute), editableRoles.contains(role) {
            return false
        }
        let err = AXUIElementPerformAction(element, kAXPressAction as CFString)
        return err == .success
    }

    public func elementFrame(for elementID: String) -> CGRect? {
        lock.lock()
        let element = elementCache[elementID]
        lock.unlock()
        guard let element else { return nil }
        return copyFrame(element)
    }

    /// Returns names of regular visible GUI apps currently running on macOS.
    public func runningRegularAppNames() -> [String] {
        let myPID = ProcessInfo.processInfo.processIdentifier
        return NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.processIdentifier != myPID }
            .compactMap { $0.localizedName }
            .sorted()
    }

    /// Activates a running app matching `query` (exact or fuzzy substring match), returning its resolved name.
    @discardableResult
    public func activateApp(named query: String) -> String? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        let myPID = ProcessInfo.processInfo.processIdentifier
        let candidates = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.processIdentifier != myPID }

        let matched = candidates.first(where: { ($0.localizedName ?? "").lowercased() == lower })
            ?? candidates.first(where: { ($0.localizedName ?? "").lowercased().contains(lower) })
            ?? candidates.first(where: { ($0.bundleIdentifier ?? "").lowercased().contains(lower) })

        if let app = matched {
            app.unhide()
            app.activate()
            noteFrontmostApplication(app)
            return app.localizedName ?? trimmed
        }
        return nil
    }

    // MARK: - AX Attribute Helpers

    /// Returns `true` when the frontmost application's focused AX element is a password / secure text field.
    public func isFocusedElementSecureTextField() -> Bool {
        guard let front = NSWorkspace.shared.frontmostApplication else { return false }
        let appEl = AXUIElementCreateApplication(front.processIdentifier)
        guard let focused = copyElement(appEl, attribute: kAXFocusedUIElementAttribute) else { return false }
        let role = copyString(focused, attribute: kAXRoleAttribute) ?? ""
        let subrole = copyString(focused, attribute: kAXSubroleAttribute) ?? ""
        return role == "AXSecureTextField" || subrole == "AXSecureTextField"
    }

    private func extractFocusedCaretFrame(appElement: AXUIElement) -> CGRect? {
        guard let focused = copyElement(appElement, attribute: kAXFocusedUIElementAttribute) else {
            return nil
        }
        var rangeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(focused, kAXSelectedTextRangeAttribute as CFString, &rangeRef) == .success,
              let rangeVal = rangeRef else {
            return nil
        }
        var boundsRef: CFTypeRef?
        let status = AXUIElementCopyParameterizedAttributeValue(
            focused,
            kAXBoundsForRangeParameterizedAttribute as CFString,
            rangeVal,
            &boundsRef
        )
        guard status == .success, let boundsVal = boundsRef, CFGetTypeID(boundsVal) == AXValueGetTypeID() else {
            return nil
        }
        var rect = CGRect.zero
        if AXValueGetValue(boundsVal as! AXValue, .cgRect, &rect), rect.width >= 0, rect.height > 0 {
            return rect
        }
        return nil
    }

    private func bestLabel(for element: AXUIElement) -> String {
        for attr in [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute, kAXPlaceholderValueAttribute] {
            if let s = copyString(element, attribute: attr)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !s.isEmpty {
                return s
            }
        }
        return ""
    }

    private func copyElement(_ element: AXUIElement, attribute: String) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let v = value, CFGetTypeID(v) == AXUIElementGetTypeID() else {
            return nil
        }
        return (v as! AXUIElement)
    }

    private func copyChildren(_ element: AXUIElement) -> [AXUIElement]? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success,
              let arr = value as? [AXUIElement] else {
            return nil
        }
        return arr
    }

    private func copyString(_ element: AXUIElement, attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let str = value as? String else {
            return nil
        }
        return str
    }

    private func copyFrame(_ element: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let pVal = posRef, let sVal = sizeRef,
              CFGetTypeID(pVal) == AXValueGetTypeID(), CFGetTypeID(sVal) == AXValueGetTypeID() else {
            return nil
        }
        var pt = CGPoint.zero
        var sz = CGSize.zero
        guard AXValueGetValue(pVal as! AXValue, .cgPoint, &pt),
              AXValueGetValue(sVal as! AXValue, .cgSize, &sz) else {
            return nil
        }
        return CGRect(origin: pt, size: sz)
    }
}
