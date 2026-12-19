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

private enum ResplendentTheme {
    static let chassis = Color(red: 0.953, green: 0.953, blue: 0.976)          // #F3F3F9 (basic-200)
    static let surfaceKey = Color.white                                       // #FFFFFF (basic-100)
    static let keyWall = Color(red: 0.851, green: 0.851, blue: 0.898)         // #D9D9E5 (14% dark wall)
    static let well = Color(red: 0.925, green: 0.925, blue: 0.965)            // #ECECF6 (basic-300)
    static let wellBacklit = Color(red: 0.973, green: 0.973, blue: 0.992)     // #F8F8FD (focused backlit display)
    static let wellDeep = Color(red: 0.878, green: 0.878, blue: 0.937)        // #E0E0EF (basic-400)
    static let hairline = Color(red: 0.784, green: 0.784, blue: 0.871)        // #C8C8DE (basic-500)
    static let ink = Color(red: 0.082, green: 0.082, blue: 0.173)             // #15152C (basic-800)
    static let inkSecondary = Color(red: 0.227, green: 0.227, blue: 0.369)    // #3A3A5E (basic-700)
    static let inkMuted = Color(red: 0.459, green: 0.459, blue: 0.604)        // #75759A (basic-600)

    static let violetLift = Color(red: 0.635, green: 0.498, blue: 0.969)      // #A27FF7 (matrix lit)
    static let violet = Color(red: 0.478, green: 0.298, blue: 0.949)          // #7A4CF2 (primary-500)
    static let violetDeep = Color(red: 0.396, green: 0.224, blue: 0.847)      // #6539D8 (primary-600 focus edge)
    static let violetWall = Color(red: 0.310, green: 0.169, blue: 0.702)      // #4F2BB3 (primary-700 wall)
    static let brandGold = Color(red: 0.980, green: 0.788, blue: 0.318)       // #FAC951
    static let statusSuccess = Color(red: 0.000, green: 0.839, blue: 0.561)   // #00D68F
    static let statusWarning = Color(red: 1.000, green: 0.667, blue: 0.000)   // #FFAA00
    static let statusDanger = Color(red: 1.000, green: 0.239, blue: 0.443)    // #FF3D71
    static let matrixTube = Color(red: 0.016, green: 0.024, blue: 0.047)      // #04060C
    static let matrixSuccessLift = Color(red: 0.173, green: 0.902, blue: 0.608) // #2CE69B
}

@MainActor
private final class CommandBarModel: ObservableObject {
    @Published var text: String = ""
    @Published var voiceActive: Bool = false
    @Published var dryRun: Bool = false
    @Published var showMask: Bool = false
    @Published var brainLabel: String = "CLOUD · INKLING-2-SMALL"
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
        field.textColor = NSColor(calibratedRed: 0.082, green: 0.082, blue: 0.173, alpha: 1.0) // #15152C
        field.placeholderAttributedString = NSAttributedString(
            string: "Type an instruction or press ⌥⇧V to talk…",
            attributes: [
                .foregroundColor: NSColor(calibratedRed: 0.459, green: 0.459, blue: 0.604, alpha: 0.78), // #75759A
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

/// Recessed 18x18 obsidian 5x5 3D Voxel Matrix emblem matching Resplendent Data's Eric Matrix screen.
private struct ResplendentMatrixEmblem: View {
    let voiceActive: Bool

    var body: some View {
        let liftRGB: (Double, Double, Double) = voiceActive
            ? (0.173, 0.902, 0.608) // #2CE69B mint
            : (0.635, 0.498, 0.969) // #A27FF7 lifted violet

        ZStack {
            // Lit white bottom lip under the flush recessed socket
            RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                .fill(Color.white.opacity(0.90))
                .offset(y: 1.0)

            Canvas { ctx, size in
                let scale = size.width / 28.0
                let pitch = 28.0 / 6.0
                let brick = pitch * 0.74
                let riseMax = pitch * 0.60
                let drop = pitch * 0.25
                let radius = brick * 0.12

                let tube = (0.016, 0.024, 0.047)
                let base = (
                    tube.0 * 0.90 + liftRGB.0 * 0.10,
                    tube.1 * 0.90 + liftRGB.1 * 0.10,
                    tube.2 * 0.90 + liftRGB.2 * 0.10
                )

                ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(ResplendentTheme.matrixTube))

                // Standby voxel cluster: crisp center voxel + subtle inner cross
                for row in 0..<5 {
                    let dy = Double(row) - 2.0
                    for col in 0..<5 {
                        let dx = Double(col) - 2.0
                        let level: Double
                        if col == 2 && row == 2 {
                            level = 0.95
                        } else if abs(col - 2) + abs(row - 2) == 1 {
                            level = 0.28
                        } else {
                            level = 0.0
                        }

                        let x = (14.0 + dx * pitch - brick * 0.5) * scale
                        let y = (14.0 + drop + dy * pitch - brick * 0.5) * scale
                        let b = brick * scale
                        let rise = level * riseMax * scale
                        let top = y - rise

                        let r1 = base.0 * (1.0 - level) + liftRGB.0 * level
                        let g1 = base.1 * (1.0 - level) + liftRGB.1 * level
                        let b1 = base.2 * (1.0 - level) + liftRGB.2 * level

                        if rise > 0.05 {
                            let shade = 0.45 * level
                            let wallColor = Color(red: r1 * (1.0 - shade), green: g1 * (1.0 - shade), blue: b1 * (1.0 - shade))
                            ctx.fill(Path(CGRect(x: x, y: top + b, width: b, height: rise)), with: .color(wallColor))
                        }

                        let topColor = Color(red: r1, green: g1, blue: b1)
                        let topRect = CGRect(x: x, y: top, width: b, height: b)
                        ctx.fill(Path(roundedRect: topRect, cornerRadius: radius * scale), with: .color(topColor))

                        let edgeRect = CGRect(x: x + radius * scale, y: top, width: b - 2.0 * radius * scale, height: max(0.4, b * 0.11))
                        ctx.fill(Path(edgeRect), with: .color(Color.white.opacity(0.50 * (0.12 + 0.88 * level))))
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 4.5, style: .continuous))
            .overlay(
                LinearGradient(
                    colors: [Color.white.opacity(0.16), Color.clear],
                    startPoint: .topLeading,
                    endPoint: .center
                )
                .clipShape(RoundedRectangle(cornerRadius: 4.5, style: .continuous))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                    .strokeBorder(Color.black.opacity(0.88), lineWidth: 1.0)
            )
        }
        .frame(width: 18, height: 18)
    }
}

/// Resplendent Data tactile standing hardware key (`@mixin key` / `@mixin key-down`):
/// Stands proud on a 2 pt `#D9D9E5` bottom wall at rest and physically sinks into its wall when latched,
/// paired with Resplendent's signature crisp 3x10 upright status tick.
private struct ResplendentHardwareKey: View {
    let label: String
    let isActive: Bool
    let tickColor: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6.5) {
                // Crisp Resplendent upright 3x10 status tick (no round bezel or neon glow)
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(isActive ? tickColor : ResplendentTheme.hairline)
                    .frame(width: 3, height: 10)

                Text(label)
                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                    .tracking(0.6)
                    .foregroundStyle(isActive ? ResplendentTheme.ink : ResplendentTheme.inkSecondary)
                    .shadow(color: Color.white.opacity(0.85), radius: 0, x: 0, y: 0.8)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                ZStack {
                    // Physical bottom wall (compresses when latched down)
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(ResplendentTheme.keyWall)
                        .offset(y: isActive ? 0.8 : 2.0)

                    // Key face (pure white when standing, recessed cool well when latched)
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(isActive ? ResplendentTheme.well : ResplendentTheme.surfaceKey)
                        .overlay(
                            LinearGradient(
                                colors: isActive
                                    ? [ResplendentTheme.ink.opacity(0.11), Color.clear]
                                    : [Color.white.opacity(0.08), ResplendentTheme.ink.opacity(0.03)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(
                                    isActive ? tickColor.opacity(0.45) : ResplendentTheme.ink.opacity(0.12),
                                    lineWidth: 0.95
                                )
                        )
                }
            )
            .shadow(
                color: isActive ? .clear : ResplendentTheme.ink.opacity(0.14),
                radius: 3.0, x: 0, y: 2.0
            )
            .offset(y: isActive ? 1.2 : 0)
        }
        .buttonStyle(.plain)
    }
}

/// Standing mini white Resplendent keycap legend hint.
private struct ResplendentKeycapLegend: View {
    let key: String
    let label: String

    var body: some View {
        HStack(spacing: 5) {
            Text(key)
                .font(.system(size: 9.2, weight: .bold, design: .monospaced))
                .foregroundStyle(ResplendentTheme.inkSecondary)
                .padding(.horizontal, 5.5)
                .padding(.vertical, 2.5)
                .background(
                    ZStack {
                        RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                            .fill(ResplendentTheme.keyWall)
                            .offset(y: 1.4)
                        RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                            .fill(ResplendentTheme.surfaceKey)
                            .overlay(
                                RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                                    .strokeBorder(ResplendentTheme.ink.opacity(0.12), lineWidth: 0.75)
                            )
                    }
                )
            Text(label.uppercased())
                .font(.system(size: 8.8, weight: .semibold, design: .monospaced))
                .tracking(0.45)
                .foregroundStyle(ResplendentTheme.inkMuted)
                .shadow(color: Color.white.opacity(0.85), radius: 0, x: 0, y: 0.8)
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
    let onOpenSettings: () -> Void

    private var hasInput: Bool {
        !model.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        ZStack {
            // Indigo-tinted Resplendent tactile chassis (#F3F3F9)
            ResplendentTheme.chassis

            VStack(spacing: 0) {
                // Header strip: Recessed 5x5 Voxel Matrix emblem + engraved brand label + sunk brain badge
                HStack(spacing: 8.5) {
                    ResplendentMatrixEmblem(voiceActive: model.voiceActive)

                    Text("HELLDIVE // RESPLENDENT DATA")
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .tracking(1.05)
                        .foregroundStyle(ResplendentTheme.inkMuted)
                        .shadow(color: Color.white.opacity(0.88), radius: 0, x: 0, y: 0.9)

                    Spacer()

                    // Sunk well brain badge
                    Text(model.brainLabel)
                        .font(.system(size: 9.0, weight: .bold, design: .monospaced))
                        .tracking(0.55)
                        .foregroundStyle(ResplendentTheme.inkSecondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            ZStack {
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(Color.white.opacity(0.82))
                                    .offset(y: 1.0)
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(ResplendentTheme.well)
                                    .overlay(
                                        LinearGradient(
                                            colors: [ResplendentTheme.ink.opacity(0.08), Color.clear],
                                            startPoint: .top,
                                            endPoint: .center
                                        )
                                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                                            .strokeBorder(ResplendentTheme.ink.opacity(0.09), lineWidth: 0.75)
                                    )
                            }
                        )
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 8)

                // Backlit focused input well (#F8F8FD + crisp #6539D8 edge) + standing Violet RUN key
                HStack(spacing: 10) {
                    ZStack {
                        // Lit white bottom lip catching overhead light
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(Color.white.opacity(0.85))
                            .offset(y: 1.0)

                        // Backlit focused well floor
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(ResplendentTheme.wellBacklit)
                            .overlay(
                                LinearGradient(
                                    colors: [ResplendentTheme.ink.opacity(0.08), Color.clear],
                                    startPoint: .top,
                                    endPoint: UnitPoint(x: 0.5, y: 0.25)
                                )
                                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .strokeBorder(ResplendentTheme.violetDeep, lineWidth: 1.1)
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

                    // Standing Resplendent Brand Violet primary RUN key (3 pt #4F2BB3 physical wall)
                    Button(action: onSubmit) {
                        HStack(spacing: 4) {
                            Text("RUN")
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                .tracking(0.8)
                            Text("↵")
                                .font(.system(size: 11.5, weight: .bold))
                        }
                        .foregroundStyle(hasInput ? Color.white : ResplendentTheme.inkMuted.opacity(0.72))
                        .shadow(
                            color: hasInput ? Color.black.opacity(0.24) : Color.white.opacity(0.85),
                            radius: 0, x: 0, y: hasInput ? -0.9 : 0.8
                        )
                        .frame(width: 70, height: 35)
                        .background(
                            ZStack {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(hasInput ? ResplendentTheme.violetWall : ResplendentTheme.keyWall)
                                    .offset(y: hasInput ? 2.8 : 2.0)

                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(hasInput ? ResplendentTheme.violet : ResplendentTheme.surfaceKey)
                                    .overlay(
                                        LinearGradient(
                                            colors: [Color.white.opacity(hasInput ? 0.14 : 0.08), Color.black.opacity(0.04)],
                                            startPoint: .top,
                                            endPoint: .bottom
                                        )
                                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .strokeBorder(
                                                hasInput ? Color.white.opacity(0.30) : ResplendentTheme.ink.opacity(0.12),
                                                lineWidth: 1.0
                                            )
                                    )
                            }
                        )
                        .shadow(color: ResplendentTheme.ink.opacity(hasInput ? 0.24 : 0.10), radius: 4, x: 0, y: 2.5)
                    }
                    .buttonStyle(.plain)
                    .disabled(!hasInput)
                    .offset(y: -1.0)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 12)

                // Engraved Resplendent tactile seam (indigo groove + white lit lip)
                VStack(spacing: 0) {
                    Rectangle().fill(ResplendentTheme.ink.opacity(0.14)).frame(height: 0.85)
                    Rectangle().fill(Color.white.opacity(0.88)).frame(height: 0.85)
                }

                // Bottom standing hardware switch deck
                HStack(spacing: 8) {
                    ResplendentHardwareKey(
                        label: model.voiceActive ? "MIC ON" : "MIC",
                        isActive: model.voiceActive,
                        tickColor: ResplendentTheme.statusSuccess,
                        action: onToggleVoice
                    )

                    ResplendentHardwareKey(
                        label: "DRY",
                        isActive: model.dryRun,
                        tickColor: ResplendentTheme.statusWarning,
                        action: {
                            model.dryRun.toggle()
                            TactileSoundEngine.shared.play(model.dryRun ? .switchToggleOn : .switchToggleOff)
                            onToggleDryRun(model.dryRun)
                        }
                    )

                    ResplendentHardwareKey(
                        label: "MASK",
                        isActive: model.showMask,
                        tickColor: ResplendentTheme.violet,
                        action: {
                            model.showMask.toggle()
                            TactileSoundEngine.shared.play(model.showMask ? .switchToggleOn : .switchToggleOff)
                            onToggleMask(model.showMask)
                        }
                    )

                    // Momentary standing white clear key (AppDelegate.clearOverlays plays .softDismiss once)
                    Button(action: onClearOverlays) {
                        Text("CLR")
                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                            .tracking(0.6)
                            .foregroundStyle(ResplendentTheme.inkSecondary)
                            .shadow(color: Color.white.opacity(0.85), radius: 0, x: 0, y: 0.8)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                ZStack {
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(ResplendentTheme.keyWall)
                                        .offset(y: 2.0)
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(ResplendentTheme.surfaceKey)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                                .strokeBorder(ResplendentTheme.ink.opacity(0.12), lineWidth: 0.95)
                                        )
                                }
                            )
                            .shadow(color: ResplendentTheme.ink.opacity(0.13), radius: 2.5, x: 0, y: 2.0)
                    }
                    .buttonStyle(.plain)

                    // Momentary standing white settings key
                    Button(action: {
                        TactileSoundEngine.shared.play(.switchClick)
                        onOpenSettings()
                    }) {
                        Text("CFG")
                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                            .tracking(0.6)
                            .foregroundStyle(ResplendentTheme.inkSecondary)
                            .shadow(color: Color.white.opacity(0.85), radius: 0, x: 0, y: 0.8)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                ZStack {
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(ResplendentTheme.keyWall)
                                        .offset(y: 2.0)
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(ResplendentTheme.surfaceKey)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                                .strokeBorder(ResplendentTheme.ink.opacity(0.12), lineWidth: 0.95)
                                        )
                                }
                            )
                            .shadow(color: ResplendentTheme.ink.opacity(0.13), radius: 2.5, x: 0, y: 2.0)
                    }
                    .buttonStyle(.plain)

                    Spacer()

                    HStack(spacing: 8) {
                        ResplendentKeycapLegend(key: "⌥⇧V", label: "mic")
                        ResplendentKeycapLegend(key: "⌥⇧P", label: "pause")
                        ResplendentKeycapLegend(key: "⌥⇧X", label: "clear")
                        ResplendentKeycapLegend(key: "ESC×2", label: "abort")
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.90), lineWidth: 1.2)
                .padding(0.8)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(ResplendentTheme.ink.opacity(0.16), lineWidth: 1.0)
        )
        .frame(width: 710, height: 132)
    }
}

/// Floating Resplendent Data tactile Command Deck (toggled with Option+Space).
@MainActor
public final class CommandBarController: NSObject, NSWindowDelegate {
    public var onSubmitCommand: ((String) -> Void)?
    public var onToggleVoiceMode: (() -> Void)?
    public var onToggleDryRun: ((Bool) -> Void)?
    public var onToggleMask: ((Bool) -> Void)?
    public var onClearOverlays: (() -> Void)?
    public var onOpenSettings: (() -> Void)?

    private let panel: KeyablePanel
    private let model = CommandBarModel()

    public var isVisible: Bool { panel.isVisible }

    public override init() {
        let width: CGFloat = 710
        let height: CGFloat = 132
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
            TactileSoundEngine.shared.play(.softDismiss)
            self?.hide()
        }

        let rootView = CommandBarView(
            model: model,
            onSubmit: { [weak self] in self?.submitCurrentText() },
            onCancel: { [weak self] in
                TactileSoundEngine.shared.play(.softDismiss)
                self?.hide()
            },
            onToggleVoice: { [weak self] in self?.onToggleVoiceMode?() },
            onToggleDryRun: { [weak self] enabled in self?.onToggleDryRun?(enabled) },
            onToggleMask: { [weak self] enabled in self?.onToggleMask?(enabled) },
            onClearOverlays: { [weak self] in self?.onClearOverlays?() },
            onOpenSettings: { [weak self] in
                self?.hide()
                self?.onOpenSettings?()
            }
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
        TactileSoundEngine.shared.play(.primaryPress)
        model.text = ""
        hide()
        onSubmitCommand?(cmd)
    }

    private func activeMouseScreen() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) }
    }
}
