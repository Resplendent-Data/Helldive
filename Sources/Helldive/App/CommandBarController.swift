import AppKit
import SwiftUI

/// Borderless NSPanel subclass that explicitly accepts keyboard focus AND standard Edit shortcuts (⌘V/⌘C/⌘X/⌘A/⌘Z)
/// in `.accessory` (`LSUIElement`) menu-bar apps where macOS doesn't provide a default Edit menu.
private final class KeyablePanel: NSPanel {
    var onEscape: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown {
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
            if flags == .command {
                switch key {
                case "v":
                    if NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: self) { return true }
                case "c":
                    if NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: self) { return true }
                case "x":
                    if NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: self) { return true }
                case "a":
                    if NSApp.sendAction(#selector(NSResponder.selectAll(_:)), to: nil, from: self) { return true }
                case "z":
                    if NSApp.sendAction(Selector(("undo:")), to: nil, from: self) { return true }
                default:
                    break
                }
            } else if flags == [.command, .shift], key == "z" {
                if NSApp.sendAction(Selector(("redo:")), to: nil, from: self) { return true }
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor
private final class CommandBarModel: ObservableObject {
    @Published var text: String = ""
    @Published var dryRun: Bool = false
    @Published var showMask: Bool = false
    @Published var focusRequestID: Int = 0
}

/// AppKit-backed NSTextField inside SwiftUI for rock-solid first-responder focus in `.accessory` apps.
private struct FocusableCommandField: NSViewRepresentable {
    @Binding var text: String
    let focusRequestID: Int
    let onSubmit: () -> Void
    let onCancel: () -> Void

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: FocusableCommandField
        var lastHandledFocusID: Int = -1

        init(parent: FocusableCommandField) {
            self.parent = parent
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            parent.text = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                parent.onSubmit()
                return true
            }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                parent.onCancel()
                return true
            }
            return false
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = NSFont.systemFont(ofSize: 16.5, weight: .regular)
        field.textColor = .white
        field.placeholderAttributedString = NSAttributedString(
            string: "Tell Helldive what to do… (e.g. “point at search”, “click Export”)",
            attributes: [
                .foregroundColor: NSColor.white.withAlphaComponent(0.36),
                .font: NSFont.systemFont(ofSize: 16.0, weight: .regular),
            ]
        )
        field.delegate = context.coordinator
        field.lineBreakMode = .byTruncatingHead
        field.usesSingleLineMode = true
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text {
            field.stringValue = text
        }
        if context.coordinator.lastHandledFocusID != focusRequestID {
            context.coordinator.lastHandledFocusID = focusRequestID
            DispatchQueue.main.async {
                guard let window = field.window else { return }
                window.makeFirstResponder(field)
                if let editor = field.currentEditor() {
                    editor.selectedRange = NSRange(location: field.stringValue.utf16.count, length: 0)
                }
            }
        }
    }
}

private struct VisualEffectBlur: NSViewRepresentable {
    let material: NSVisualEffectView.Material
    let blendingMode: NSVisualEffectView.BlendingMode

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
    }
}

private struct KeycapHint: View {
    let key: String
    let label: String

    var body: some View {
        HStack(spacing: 4) {
            Text(key)
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white.opacity(0.72))
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(.white.opacity(0.10))
                )
            Text(label)
                .font(.system(size: 10.5, weight: .regular))
                .foregroundStyle(.white.opacity(0.45))
        }
    }
}

private struct CommandBarView: View {
    @ObservedObject var model: CommandBarModel
    let onSubmit: () -> Void
    let onCancel: () -> Void
    let onToggleDryRun: (Bool) -> Void
    let onToggleMask: (Bool) -> Void
    let onClearOverlays: () -> Void

    private var hasInput: Bool {
        !model.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        ZStack {
            VisualEffectBlur(material: .hudWindow, blendingMode: .behindWindow)
                .overlay(Color(red: 0.05, green: 0.07, blue: 0.11).opacity(0.74))

            VStack(spacing: 0) {
                // Top input row
                HStack(spacing: 12) {
                    // Glowing cyan orb matching the AI cursor
                    ZStack {
                        Circle()
                            .fill(
                                RadialGradient(
                                    colors: [
                                        Color(red: 0.42, green: 0.88, blue: 1.0),
                                        Color(red: 0.14, green: 0.54, blue: 0.96),
                                    ],
                                    center: .center,
                                    startRadius: 1,
                                    endRadius: 10
                                )
                            )
                            .frame(width: 14, height: 14)
                            .shadow(color: Color(red: 0.20, green: 0.78, blue: 1.0).opacity(0.75), radius: 6)
                    }
                    .frame(width: 22, height: 22)

                    FocusableCommandField(
                        text: $model.text,
                        focusRequestID: model.focusRequestID,
                        onSubmit: onSubmit,
                        onCancel: onCancel
                    )
                    .frame(height: 26)

                    Button(action: onSubmit) {
                        HStack(spacing: 4) {
                            Text("Run")
                                .font(.system(size: 12, weight: .semibold))
                            Text("↵")
                                .font(.system(size: 12, weight: .bold))
                        }
                        .foregroundStyle(hasInput ? Color.black.opacity(0.92) : Color.white.opacity(0.35))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(
                            Capsule(style: .continuous)
                                .fill(
                                    hasInput
                                        ? Color(red: 0.30, green: 0.84, blue: 1.0)
                                        : Color.white.opacity(0.08)
                                )
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(!hasInput)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 15)

                Rectangle()
                    .fill(.white.opacity(0.08))
                    .frame(height: 1)

                // Clean bottom toolbar
                HStack(spacing: 10) {
                    // Sleek Dry-Run pill toggle
                    Button {
                        model.dryRun.toggle()
                        onToggleDryRun(model.dryRun)
                    } label: {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(
                                    model.dryRun
                                        ? Color(red: 1.0, green: 0.76, blue: 0.24)
                                        : Color.white.opacity(0.28)
                                )
                                .frame(width: 7, height: 7)
                            Text(model.dryRun ? "Dry-Run ON" : "Dry-Run")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(
                                    model.dryRun
                                        ? Color(red: 1.0, green: 0.84, blue: 0.42)
                                        : Color.white.opacity(0.62)
                                )
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(
                            Capsule(style: .continuous)
                                .fill(
                                    model.dryRun
                                        ? Color(red: 1.0, green: 0.72, blue: 0.16).opacity(0.16)
                                        : Color.white.opacity(0.06)
                                )
                        )
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(
                                    model.dryRun
                                        ? Color(red: 1.0, green: 0.76, blue: 0.24).opacity(0.45)
                                        : Color.white.opacity(0.09),
                                    lineWidth: 1
                                )
                        )
                    }
                    .buttonStyle(.plain)

                    // Debug Cost Mask pill toggle
                    Button {
                        model.showMask.toggle()
                        onToggleMask(model.showMask)
                    } label: {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(
                                    model.showMask
                                        ? Color(red: 0.30, green: 0.90, blue: 0.58)
                                        : Color.white.opacity(0.28)
                                )
                                .frame(width: 7, height: 7)
                            Text(model.showMask ? "Mask ON" : "Mask")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(
                                    model.showMask
                                        ? Color(red: 0.48, green: 0.96, blue: 0.72)
                                        : Color.white.opacity(0.62)
                                )
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(
                            Capsule(style: .continuous)
                                .fill(
                                    model.showMask
                                        ? Color(red: 0.24, green: 0.86, blue: 0.54).opacity(0.16)
                                        : Color.white.opacity(0.06)
                                )
                        )
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(
                                    model.showMask
                                        ? Color(red: 0.32, green: 0.90, blue: 0.58).opacity(0.45)
                                        : Color.white.opacity(0.09),
                                    lineWidth: 1
                                )
                        )
                    }
                    .buttonStyle(.plain)

                    // Clear overlays pill
                    Button(action: onClearOverlays) {
                        Text("Clear")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.62))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(.white.opacity(0.06))
                            )
                            .overlay(
                                Capsule(style: .continuous)
                                    .strokeBorder(.white.opacity(0.09), lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)

                    Spacer()

                    HStack(spacing: 12) {
                        KeycapHint(key: "esc", label: "close")
                        KeycapHint(key: "esc×2", label: "stop")
                        KeycapHint(key: "mouse", label: "takeover")
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            Color(red: 0.35, green: 0.84, blue: 1.0).opacity(0.55),
                            Color.white.opacity(0.14),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1.0
                )
        )
        .frame(width: 640, height: 104)
    }
}

/// Floating Spotlight-style command bar (toggled with Option+Space) for Experiment 1 testing
/// before the live voice daemon is wired in Experiment 3.
@MainActor
public final class CommandBarController: NSObject, NSWindowDelegate {
    public var onSubmitCommand: ((String) -> Void)?
    public var onToggleDryRun: ((Bool) -> Void)?
    public var onToggleMask: ((Bool) -> Void)?
    public var onClearOverlays: (() -> Void)?

    private let panel: KeyablePanel
    private let model = CommandBarModel()

    public var isVisible: Bool { panel.isVisible }

    public override init() {
        let width: CGFloat = 640
        let height: CGFloat = 104
        let screenFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let origin = NSPoint(
            x: screenFrame.midX - width * 0.5,
            y: screenFrame.minY + screenFrame.height * 0.18
        )

        let p = KeyablePanel(
            contentRect: NSRect(origin: origin, size: NSSize(width: width, height: height)),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.hasShadow = true
        p.hidesOnDeactivate = false
        p.isMovableByWindowBackground = true
        self.panel = p

        super.init()

        p.delegate = self
        p.onEscape = { [weak self] in
            self?.hide()
        }

        let rootView = CommandBarView(
            model: model,
            onSubmit: { [weak self] in self?.submitCurrentText() },
            onCancel: { [weak self] in self?.hide() },
            onToggleDryRun: { [weak self] enabled in self?.onToggleDryRun?(enabled) },
            onToggleMask: { [weak self] enabled in self?.onToggleMask?(enabled) },
            onClearOverlays: { [weak self] in self?.onClearOverlays?() }
        )
        let hosting = NSHostingView(rootView: rootView)
        hosting.frame = NSRect(x: 0, y: 0, width: width, height: height)
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        p.contentView = hosting
    }

    public func toggle() {
        if panel.isVisible {
            hide()
        } else {
            show()
        }
    }

    public func show() {
        if let screen = activeMouseScreen() ?? NSScreen.main {
            let vf = screen.visibleFrame
            let frame = panel.frame
            panel.setFrameOrigin(NSPoint(
                x: vf.midX - frame.width * 0.5,
                y: vf.minY + vf.height * 0.15
            ))
        }
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()
        model.focusRequestID &+= 1
    }

    public func hide() {
        panel.orderOut(nil)
    }

    public func setDryRun(_ enabled: Bool) {
        model.dryRun = enabled
    }

    public func setShowMask(_ enabled: Bool) {
        model.showMask = enabled
    }

    public func windowDidResignKey(_ notification: Notification) {
        hide()
    }

    private func submitCurrentText() {
        let cmd = model.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cmd.isEmpty else { return }
        model.text = ""
        hide()
        onSubmitCommand?(cmd)
    }

    private func activeMouseScreen() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) }
    }
}
