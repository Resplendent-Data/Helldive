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

private enum TETheme {
    static let chassis = Color(red: 0.949, green: 0.945, blue: 0.925)       // #F2F1EC
    static let surfaceRaised = Color(red: 0.965, green: 0.961, blue: 0.945) // #F6F5F1
    static let well = Color(red: 0.898, green: 0.890, blue: 0.859)          // #E5E3DB
    static let wellDeep = Color(red: 0.855, green: 0.847, blue: 0.816)      // #DAD8D0
    static let ink = Color(red: 0.110, green: 0.110, blue: 0.102)           // #1C1C1A
    static let inkMuted = Color(red: 0.420, green: 0.416, blue: 0.392)      // #6B6A64
    static let orange = Color(red: 1.000, green: 0.310, blue: 0.000)        // #FF4F00
    static let orangeDeep = Color(red: 0.800, green: 0.235, blue: 0.000)    // #CC3C00
    static let ledGreen = Color(red: 0.122, green: 0.659, blue: 0.400)      // #1FA866
    static let ledRed = Color(red: 0.898, green: 0.180, blue: 0.180)        // #E52E2E
    static let ledOchre = Color(red: 0.898, green: 0.584, blue: 0.000)      // #E59500
}

@MainActor
private final class CommandBarModel: ObservableObject {
    @Published var text: String = ""
    @Published var voiceActive: Bool = false
    @Published var dryRun: Bool = false
    @Published var showMask: Bool = false
    @Published var brainLabel: String = "CLOUD · DEEPSEEK"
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
        field.font = NSFont.systemFont(ofSize: 15.0, weight: .regular)
        field.textColor = NSColor(calibratedRed: 0.110, green: 0.110, blue: 0.102, alpha: 1.0)
        field.placeholderAttributedString = NSAttributedString(
            string: "Type an instruction or press ⌥⇧V to talk…",
            attributes: [
                .foregroundColor: NSColor(calibratedRed: 0.420, green: 0.416, blue: 0.392, alpha: 0.62),
                .font: NSFont.systemFont(ofSize: 14.5, weight: .regular),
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

/// Tactile Teenage Engineering neumorphic hardware switch key (sinks inward + lights LED when active).
private struct TEHardwareKey: View {
    let label: String
    let isActive: Bool
    let ledColor: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                // Recessed LED pip
                ZStack {
                    Circle()
                        .fill(TETheme.wellDeep)
                        .frame(width: 8, height: 8)
                    Circle()
                        .fill(isActive ? ledColor : TETheme.ink.opacity(0.20))
                        .frame(width: 5.5, height: 5.5)
                }

                Text(label)
                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                    .tracking(0.6)
                    .foregroundStyle(isActive ? TETheme.ink : TETheme.inkMuted)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isActive ? TETheme.well : TETheme.surfaceRaised)
                    .shadow(
                        color: isActive ? .clear : Color.white.opacity(0.90),
                        radius: 1.5, x: -1, y: -1
                    )
                    .shadow(
                        color: isActive ? .clear : Color.black.opacity(0.11),
                        radius: 2.5, x: 0, y: 2
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(
                        isActive ? ledColor.opacity(0.45) : TETheme.ink.opacity(0.11),
                        lineWidth: 1
                    )
            )
            .offset(y: isActive ? 0.8 : 0)
        }
        .buttonStyle(.plain)
    }
}

/// Recessed industrial keycap legend hint.
private struct TEKeycapLegend: View {
    let key: String
    let label: String

    var body: some View {
        HStack(spacing: 4) {
            Text(key)
                .font(.system(size: 9.2, weight: .bold, design: .monospaced))
                .foregroundStyle(TETheme.ink.opacity(0.76))
                .padding(.horizontal, 5)
                .padding(.vertical, 2.5)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(TETheme.well)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(TETheme.ink.opacity(0.10), lineWidth: 0.75)
                )
            Text(label.uppercased())
                .font(.system(size: 8.8, weight: .medium, design: .monospaced))
                .tracking(0.4)
                .foregroundStyle(TETheme.inkMuted.opacity(0.82))
        }
    }
}

/// Subtle speaker-grille dot array motif inspired by Teenage Engineering hardware chassis.
private struct TEDotGrille: View {
    let columns: Int
    let rows: Int

    var body: some View {
        VStack(spacing: 2.8) {
            ForEach(0..<rows, id: \.self) { _ in
                HStack(spacing: 3.2) {
                    ForEach(0..<columns, id: \.self) { _ in
                        Circle()
                            .fill(TETheme.ink.opacity(0.18))
                            .frame(width: 2.0, height: 2.0)
                    }
                }
            }
        }
    }
}

private struct CommandBarView: View {
    @ObservedObject var model: CommandBarModel
    let onSubmit: () -> Void
    let onCancel: () -> Void
    let onToggleVoice: () -> Void
    let onToggleDryRun: (Bool) -> Void
    let onToggleMask: (Bool) -> Void
    let onClearOverlays: () -> Void

    private var hasInput: Bool {
        !model.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        ZStack {
            // Matte warm off-white hardware chassis
            TETheme.chassis

            VStack(spacing: 0) {
                // Micro industrial header strip
                HStack(spacing: 8) {
                    Circle()
                        .fill(TETheme.orange)
                        .frame(width: 6.5, height: 6.5)

                    Text("HELLDIVE // CMD-01")
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .tracking(1.1)
                        .foregroundStyle(TETheme.inkMuted)

                    TEDotGrille(columns: 5, rows: 2)
                        .padding(.leading, 4)

                    Spacer()

                    Text(model.brainLabel)
                        .font(.system(size: 9.0, weight: .bold, design: .monospaced))
                        .tracking(0.6)
                        .foregroundStyle(TETheme.inkMuted)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(TETheme.well)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .strokeBorder(TETheme.ink.opacity(0.08), lineWidth: 0.75)
                        )
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 7)

                // Recessed neumorphic input well + chunky International Orange RUN keycap
                HStack(spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(TETheme.well)
                            .overlay(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .stroke(Color.black.opacity(0.13), lineWidth: 1.1)
                                    .blur(radius: 1.0)
                                    .offset(x: 0.5, y: 1.0)
                                    .mask(RoundedRectangle(cornerRadius: 9, style: .continuous))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.75), lineWidth: 0.8)
                            )

                        FocusableCommandField(
                            text: $model.text,
                            focusRequestID: model.focusRequestID,
                            onSubmit: onSubmit,
                            onCancel: onCancel
                        )
                        .padding(.horizontal, 12)
                        .frame(height: 24)
                    }
                    .frame(height: 38)

                    // Chunky International Signal Orange tactile keycap
                    Button(action: onSubmit) {
                        HStack(spacing: 4) {
                            Text("RUN")
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                .tracking(0.8)
                            Text("↵")
                                .font(.system(size: 11.5, weight: .bold))
                        }
                        .foregroundStyle(hasInput ? Color.white : TETheme.inkMuted.opacity(0.65))
                        .frame(width: 68, height: 36)
                        .background(
                            ZStack {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(hasInput ? TETheme.orangeDeep : TETheme.wellDeep)
                                    .offset(y: 2)
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(hasInput ? TETheme.orange : TETheme.surfaceRaised)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .strokeBorder(
                                                hasInput ? Color.white.opacity(0.28) : TETheme.ink.opacity(0.10),
                                                lineWidth: 1
                                            )
                                    )
                            }
                        )
                        .shadow(color: Color.black.opacity(hasInput ? 0.16 : 0.06), radius: 3, x: 0, y: 2)
                    }
                    .buttonStyle(.plain)
                    .disabled(!hasInput)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 12)

                // Machined horizontal seam (dark groove + white highlight edge)
                VStack(spacing: 0) {
                    Rectangle().fill(TETheme.ink.opacity(0.10)).frame(height: 0.75)
                    Rectangle().fill(Color.white.opacity(0.75)).frame(height: 0.75)
                }

                // Bottom tactile hardware switch deck
                HStack(spacing: 8) {
                    TEHardwareKey(
                        label: model.voiceActive ? "MIC ON" : "MIC",
                        isActive: model.voiceActive,
                        ledColor: TETheme.ledGreen,
                        action: onToggleVoice
                    )

                    TEHardwareKey(
                        label: "DRY",
                        isActive: model.dryRun,
                        ledColor: TETheme.ledOchre,
                        action: {
                            model.dryRun.toggle()
                            onToggleDryRun(model.dryRun)
                        }
                    )

                    TEHardwareKey(
                        label: "MASK",
                        isActive: model.showMask,
                        ledColor: TETheme.orange,
                        action: {
                            model.showMask.toggle()
                            onToggleMask(model.showMask)
                        }
                    )

                    // Momentary clear switch
                    Button(action: onClearOverlays) {
                        Text("CLR")
                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                            .tracking(0.6)
                            .foregroundStyle(TETheme.inkMuted)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(TETheme.surfaceRaised)
                                    .shadow(color: Color.white.opacity(0.90), radius: 1.5, x: -1, y: -1)
                                    .shadow(color: Color.black.opacity(0.10), radius: 2.0, x: 0, y: 1.5)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .strokeBorder(TETheme.ink.opacity(0.11), lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)

                    Spacer()

                    HStack(spacing: 10) {
                        TEKeycapLegend(key: "⌥⇧V", label: "voice")
                        TEKeycapLegend(key: "ESC×2", label: "stop")
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.85), lineWidth: 1.2)
                .padding(0.8)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(TETheme.ink.opacity(0.15), lineWidth: 1.0)
        )
        .frame(width: 660, height: 128)
    }
}

/// Floating Teenage Engineering hardware Command Deck (toggled with Option+Space).
@MainActor
public final class CommandBarController: NSObject, NSWindowDelegate {
    public var onSubmitCommand: ((String) -> Void)?
    public var onToggleVoiceMode: (() -> Void)?
    public var onToggleDryRun: ((Bool) -> Void)?
    public var onToggleMask: ((Bool) -> Void)?
    public var onClearOverlays: (() -> Void)?

    private let panel: KeyablePanel
    private let model = CommandBarModel()

    public var isVisible: Bool { panel.isVisible }

    public override init() {
        let width: CGFloat = 660
        let height: CGFloat = 128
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
            onToggleVoice: { [weak self] in self?.onToggleVoiceMode?() },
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

    public func setVoiceActive(_ active: Bool) {
        model.voiceActive = active
    }

    public func setBrainLabel(_ label: String) {
        model.brainLabel = label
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
