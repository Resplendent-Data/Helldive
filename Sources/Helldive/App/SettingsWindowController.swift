import AppKit
import SwiftUI

/// Borderless NSPanel subclass for the Resplendent Tactile Settings window.
/// Explicitly accepts keyboard focus and standard Edit shortcuts (⌘V/⌘C/⌘X/⌘A/⌘Z/⌘W) in `.accessory` apps.
private final class SettingsKeyablePanel: NSPanel {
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
                case "w":
                    onEscape?()
                    return true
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

private enum SettingsTheme {
    static let chassis = Color(red: 0.953, green: 0.953, blue: 0.976)       // #F3F3F9
    static let surfaceKey = Color.white                                    // #FFFFFF
    static let keyWall = Color(red: 0.851, green: 0.851, blue: 0.898)      // #D9D9E5
    static let well = Color(red: 0.925, green: 0.925, blue: 0.965)         // #ECECF6
    static let wellBacklit = Color(red: 0.973, green: 0.973, blue: 0.992)  // #F8F8FD
    static let hairline = Color(red: 0.784, green: 0.784, blue: 0.871)     // #C8C8DE
    static let ink = Color(red: 0.082, green: 0.082, blue: 0.173)          // #15152C
    static let inkSecondary = Color(red: 0.227, green: 0.227, blue: 0.369) // #3A3A5E
    static let inkMuted = Color(red: 0.459, green: 0.459, blue: 0.604)     // #75759A

    static let violetLift = Color(red: 0.635, green: 0.498, blue: 0.969)   // #A27FF7
    static let violet = Color(red: 0.478, green: 0.298, blue: 0.949)       // #7A4CF2
    static let violetDeep = Color(red: 0.396, green: 0.224, blue: 0.847)   // #6539D8
    static let violetWall = Color(red: 0.310, green: 0.169, blue: 0.702)   // #4F2BB3
    static let statusSuccess = Color(red: 0.000, green: 0.839, blue: 0.561)// #00D68F
    static let statusDanger = Color(red: 1.000, green: 0.239, blue: 0.443) // #FF3D71
    static let matrixTube = Color(red: 0.016, green: 0.024, blue: 0.047)   // #04060C
}

@MainActor
private final class SettingsModel: ObservableObject {
    @Published var isCloud: Bool = true
    @Published var apiURL: String = ""
    @Published var apiKey: String = ""
    @Published var modelName: String = ""
    @Published var reasoningEffort: String = "high"
    @Published var revealAPIKey: Bool = false
    @Published var errorMessage: String? = nil
    @Published var focusRequestID: Int = 0
}

/// AppKit-backed NSTextField / NSSecureTextField inside SwiftUI so focus & ⌘V paste always work in `.accessory` apps.
private struct SettingsTextField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let isSecure: Bool
    let isMonospace: Bool
    let focusRequestID: Int
    let shouldAutoFocus: Bool
    let onSubmit: () -> Void
    let onCancel: () -> Void

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: SettingsTextField
        var lastHandledFocusID: Int = -1

        init(parent: SettingsTextField) {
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
        let field: NSTextField = isSecure ? NSSecureTextField() : NSTextField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = isMonospace
            ? NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)
            : NSFont.systemFont(ofSize: 13.5, weight: .regular)
        field.textColor = NSColor(calibratedRed: 0.082, green: 0.082, blue: 0.173, alpha: 1.0)
        field.placeholderAttributedString = NSAttributedString(
            string: placeholder,
            attributes: [
                .foregroundColor: NSColor(calibratedRed: 0.459, green: 0.459, blue: 0.604, alpha: 0.72),
                .font: field.font ?? NSFont.systemFont(ofSize: 13.0),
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
        if shouldAutoFocus && context.coordinator.lastHandledFocusID != focusRequestID {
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

/// Recessed 18x18 obsidian 5x5 Voxel Matrix emblem matching Helldive's HUD & Command Deck.
private struct SettingsMatrixEmblem: View {
    var body: some View {
        let liftRGB = (0.635, 0.498, 0.969)
        ZStack {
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

                ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(SettingsTheme.matrixTube))
                for row in 0..<5 {
                    let dy = Double(row) - 2.0
                    for col in 0..<5 {
                        let dx = Double(col) - 2.0
                        let level: Double = (col == 2 && row == 2) ? 0.95 : ((abs(col - 2) + abs(row - 2) == 1) ? 0.30 : 0.0)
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
                        let topRect = CGRect(x: x, y: top, width: b, height: b)
                        ctx.fill(Path(roundedRect: topRect, cornerRadius: radius * scale), with: .color(Color(red: r1, green: g1, blue: b1)))
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 4.5, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                    .strokeBorder(Color.black.opacity(0.88), lineWidth: 1.0)
            )
        }
        .frame(width: 18, height: 18)
    }
}

private struct TactileSegmentKey: View {
    let label: String
    let isActive: Bool
    let accentColor: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(isActive ? accentColor : SettingsTheme.hairline)
                    .frame(width: 3, height: 10)
                Text(label)
                    .font(.system(size: 10.2, weight: .bold, design: .monospaced))
                    .tracking(0.55)
                    .foregroundStyle(isActive ? SettingsTheme.ink : SettingsTheme.inkSecondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 7)
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(SettingsTheme.keyWall)
                        .offset(y: isActive ? 0.8 : 2.0)
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(isActive ? SettingsTheme.well : SettingsTheme.surfaceKey)
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(
                                    isActive ? accentColor.opacity(0.52) : SettingsTheme.ink.opacity(0.12),
                                    lineWidth: 0.95
                                )
                        )
                }
            )
            .shadow(color: isActive ? .clear : SettingsTheme.ink.opacity(0.12), radius: 2.5, x: 0, y: 1.8)
            .offset(y: isActive ? 1.1 : 0)
        }
        .buttonStyle(.plain)
    }
}

private struct RecessedInputWell<Content: View>: View {
    let label: String
    let hint: String?
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(label)
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .tracking(0.85)
                    .foregroundStyle(SettingsTheme.inkSecondary)
                    .shadow(color: Color.white.opacity(0.85), radius: 0, x: 0, y: 0.8)
                Spacer()
                if let hint {
                    Text(hint)
                        .font(.system(size: 9.2, weight: .medium, design: .monospaced))
                        .foregroundStyle(SettingsTheme.inkMuted)
                }
            }

            ZStack {
                RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                    .fill(Color.white.opacity(0.86))
                    .offset(y: 1.0)
                RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                    .fill(SettingsTheme.wellBacklit)
                    .overlay(
                        LinearGradient(
                            colors: [SettingsTheme.ink.opacity(0.07), Color.clear],
                            startPoint: .top,
                            endPoint: UnitPoint(x: 0.5, y: 0.28)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 8.5, style: .continuous))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                            .strokeBorder(SettingsTheme.ink.opacity(0.16), lineWidth: 0.95)
                    )
                content()
            }
            .frame(height: 36)
        }
    }
}

private struct SettingsWindowView: View {
    @ObservedObject var model: SettingsModel
    let onSave: () -> Void
    let onClose: () -> Void

    private let effortOptions: [(id: String, label: String)] = [
        ("none", "OFF"),
        ("low", "LOW"),
        ("medium", "MED"),
        ("high", "HIGH"),
        ("max", "MAX"),
    ]

    private let hotkeyRows: [(key: String, label: String)] = [
        ("⌥Space", "Command Deck"),
        ("⌥⇧V", "Voice / Mute Mic"),
        ("⌥⇧P", "Pause / Resume"),
        ("⌥⇧X", "Clear Overlays"),
        ("Esc×2", "Emergency Abort"),
        ("⌘,", "Open Settings"),
    ]

    var body: some View {
        ZStack {
            SettingsTheme.chassis

            VStack(spacing: 0) {
                // Header strip
                HStack(spacing: 8.5) {
                    SettingsMatrixEmblem()
                    Text("HELLDIVE // SETTINGS")
                        .font(.system(size: 10.0, weight: .bold, design: .monospaced))
                        .tracking(1.05)
                        .foregroundStyle(SettingsTheme.inkMuted)
                        .shadow(color: Color.white.opacity(0.88), radius: 0, x: 0, y: 0.9)

                    Spacer()

                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 10.0, weight: .bold))
                            .foregroundStyle(SettingsTheme.inkSecondary)
                            .frame(width: 24, height: 24)
                            .background(
                                ZStack {
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(SettingsTheme.keyWall)
                                        .offset(y: 1.5)
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(SettingsTheme.surfaceKey)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                .strokeBorder(SettingsTheme.ink.opacity(0.13), lineWidth: 0.85)
                                        )
                                }
                            )
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 18)
                .padding(.top, 14)
                .padding(.bottom, 12)

                // Engraved seam
                VStack(spacing: 0) {
                    Rectangle().fill(SettingsTheme.ink.opacity(0.13)).frame(height: 0.85)
                    Rectangle().fill(Color.white.opacity(0.88)).frame(height: 0.85)
                }

                // Main configuration form
                VStack(alignment: .leading, spacing: 14) {
                    // Backend switch
                    VStack(alignment: .leading, spacing: 6) {
                        Text("BACKEND")
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .tracking(0.85)
                            .foregroundStyle(SettingsTheme.inkSecondary)
                            .shadow(color: Color.white.opacity(0.85), radius: 0, x: 0, y: 0.8)

                        HStack(spacing: 10) {
                            TactileSegmentKey(
                                label: "CLOUD API",
                                isActive: model.isCloud,
                                accentColor: SettingsTheme.violet,
                                action: {
                                    model.isCloud = true
                                    model.errorMessage = nil
                                }
                            )
                            TactileSegmentKey(
                                label: "LOCAL oMLX",
                                isActive: !model.isCloud,
                                accentColor: SettingsTheme.statusSuccess,
                                action: {
                                    model.isCloud = false
                                    model.errorMessage = nil
                                }
                            )
                        }
                    }

                    // API URL
                    RecessedInputWell(label: "API URL", hint: "OpenAI-compatible base URL") {
                        SettingsTextField(
                            text: $model.apiURL,
                            placeholder: "https://ollama.com  or  https://api.openai.com/v1",
                            isSecure: false,
                            isMonospace: true,
                            focusRequestID: model.focusRequestID,
                            shouldAutoFocus: true,
                            onSubmit: onSave,
                            onCancel: onClose
                        )
                        .padding(.horizontal, 11)
                        .frame(height: 22)
                    }

                    // API Key (masked by default with tactile SHOW/HIDE toggle)
                    RecessedInputWell(label: "API KEY", hint: "Stored locally (chmod 600)") {
                        HStack(spacing: 6) {
                            Group {
                                if model.revealAPIKey {
                                    SettingsTextField(
                                        text: $model.apiKey,
                                        placeholder: "Paste your API key",
                                        isSecure: false,
                                        isMonospace: true,
                                        focusRequestID: model.focusRequestID,
                                        shouldAutoFocus: false,
                                        onSubmit: onSave,
                                        onCancel: onClose
                                    )
                                } else {
                                    SettingsTextField(
                                        text: $model.apiKey,
                                        placeholder: "Paste your API key",
                                        isSecure: true,
                                        isMonospace: true,
                                        focusRequestID: model.focusRequestID,
                                        shouldAutoFocus: false,
                                        onSubmit: onSave,
                                        onCancel: onClose
                                    )
                                }
                            }
                            .frame(height: 22)

                            Button(action: { model.revealAPIKey.toggle() }) {
                                Text(model.revealAPIKey ? "HIDE" : "SHOW")
                                    .font(.system(size: 8.8, weight: .bold, design: .monospaced))
                                    .tracking(0.5)
                                    .foregroundStyle(SettingsTheme.inkSecondary)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 4)
                                    .background(
                                        ZStack {
                                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                                .fill(SettingsTheme.keyWall)
                                                .offset(y: 1.2)
                                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                                .fill(SettingsTheme.surfaceKey)
                                                .overlay(
                                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                                        .strokeBorder(SettingsTheme.ink.opacity(0.12), lineWidth: 0.75)
                                                )
                                        }
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.leading, 11)
                        .padding(.trailing, 6)
                    }

                    // Model name
                    RecessedInputWell(label: "MODEL", hint: "e.g. deepseek-v4.1-flash:1214") {
                        SettingsTextField(
                            text: $model.modelName,
                            placeholder: "deepseek-v4.1-flash:1214",
                            isSecure: false,
                            isMonospace: true,
                            focusRequestID: model.focusRequestID,
                            shouldAutoFocus: false,
                            onSubmit: onSave,
                            onCancel: onClose
                        )
                        .padding(.horizontal, 11)
                        .frame(height: 22)
                    }

                    // Thinking effort selector
                    VStack(alignment: .leading, spacing: 6) {
                        Text("THINKING EFFORT")
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .tracking(0.85)
                            .foregroundStyle(SettingsTheme.inkSecondary)
                            .shadow(color: Color.white.opacity(0.85), radius: 0, x: 0, y: 0.8)

                        HStack(spacing: 7) {
                            ForEach(effortOptions, id: \.id) { opt in
                                TactileSegmentKey(
                                    label: opt.label,
                                    isActive: model.reasoningEffort == opt.id,
                                    accentColor: SettingsTheme.violet,
                                    action: { model.reasoningEffort = opt.id }
                                )
                            }
                        }
                    }

                    // Tactile Hotkeys reference card
                    VStack(alignment: .leading, spacing: 6) {
                        Text("HOTKEYS")
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .tracking(0.85)
                            .foregroundStyle(SettingsTheme.inkSecondary)
                            .shadow(color: Color.white.opacity(0.85), radius: 0, x: 0, y: 0.8)

                        let leftCol = Array(hotkeyRows.prefix(3))
                        let rightCol = Array(hotkeyRows.dropFirst(3))
                        HStack(alignment: .top, spacing: 14) {
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(leftCol, id: \.key) { item in
                                    hotkeyLegendRow(key: item.key, label: item.label)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)

                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(rightCol, id: \.key) { item in
                                    hotkeyLegendRow(key: item.key, label: item.label)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.horizontal, 11)
                        .padding(.vertical, 9)
                        .background(
                            ZStack {
                                RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                                    .fill(Color.white.opacity(0.84))
                                    .offset(y: 1.0)
                                RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                                    .fill(SettingsTheme.well)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                                            .strokeBorder(SettingsTheme.ink.opacity(0.11), lineWidth: 0.85)
                                    )
                            }
                        )
                    }

                    if let err = model.errorMessage {
                        HStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: 1.5)
                                .fill(SettingsTheme.statusDanger)
                                .frame(width: 3, height: 14)
                            Text(err)
                                .font(.system(size: 11.2, weight: .medium))
                                .foregroundStyle(SettingsTheme.statusDanger)
                                .lineLimit(2)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(SettingsTheme.statusDanger.opacity(0.08))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .strokeBorder(SettingsTheme.statusDanger.opacity(0.28), lineWidth: 0.85)
                                )
                        )
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 14)

                Spacer(minLength: 0)

                // Engraved seam
                VStack(spacing: 0) {
                    Rectangle().fill(SettingsTheme.ink.opacity(0.13)).frame(height: 0.85)
                    Rectangle().fill(Color.white.opacity(0.88)).frame(height: 0.85)
                }

                // Footer key deck
                HStack(spacing: 10) {
                    Text("brain-config.json")
                        .font(.system(size: 9.2, weight: .semibold, design: .monospaced))
                        .foregroundStyle(SettingsTheme.inkMuted)
                        .shadow(color: Color.white.opacity(0.85), radius: 0, x: 0, y: 0.8)

                    Spacer()

                    Button(action: onClose) {
                        Text("CANCEL")
                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                            .tracking(0.65)
                            .foregroundStyle(SettingsTheme.inkSecondary)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(
                                ZStack {
                                    RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                                        .fill(SettingsTheme.keyWall)
                                        .offset(y: 2.0)
                                    RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                                        .fill(SettingsTheme.surfaceKey)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                                                .strokeBorder(SettingsTheme.ink.opacity(0.13), lineWidth: 0.95)
                                        )
                                }
                            )
                            .shadow(color: SettingsTheme.ink.opacity(0.12), radius: 2.5, x: 0, y: 1.8)
                    }
                    .buttonStyle(.plain)

                    Button(action: onSave) {
                        Text("SAVE & APPLY")
                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                            .tracking(0.75)
                            .foregroundStyle(Color.white)
                            .shadow(color: Color.black.opacity(0.24), radius: 0, x: 0, y: -0.8)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                            .background(
                                ZStack {
                                    RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                                        .fill(SettingsTheme.violetWall)
                                        .offset(y: 2.5)
                                    RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                                        .fill(SettingsTheme.violet)
                                        .overlay(
                                            LinearGradient(
                                                colors: [Color.white.opacity(0.14), Color.black.opacity(0.05)],
                                                startPoint: .top,
                                                endPoint: .bottom
                                            )
                                            .clipShape(RoundedRectangle(cornerRadius: 7.5, style: .continuous))
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                                                .strokeBorder(Color.white.opacity(0.30), lineWidth: 0.95)
                                        )
                                }
                            )
                            .shadow(color: SettingsTheme.ink.opacity(0.22), radius: 4.0, x: 0, y: 2.2)
                    }
                    .buttonStyle(.plain)
                    .offset(y: -0.5)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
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
                .strokeBorder(SettingsTheme.ink.opacity(0.16), lineWidth: 1.0)
        )
        .frame(width: 520, height: 596)
    }

    @ViewBuilder
    private func hotkeyLegendRow(key: String, label: String) -> some View {
        HStack(spacing: 8) {
            Text(key)
                .font(.system(size: 9.6, weight: .bold, design: .monospaced))
                .foregroundStyle(SettingsTheme.ink)
                .frame(minWidth: 50)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(
                    ZStack {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(SettingsTheme.keyWall)
                            .offset(y: 1.3)
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(SettingsTheme.surfaceKey)
                            .overlay(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .strokeBorder(SettingsTheme.ink.opacity(0.12), lineWidth: 0.75)
                            )
                    }
                )
            Text(label)
                .font(.system(size: 11.2, weight: .medium))
                .foregroundStyle(SettingsTheme.inkSecondary)
                .lineLimit(1)
        }
    }
}

/// Floating Resplendent Data tactile Settings window for configuring API URL, API Key, Model, and Thinking Effort.
/// Deliberately stays open when switching apps so the user can copy an API key from a browser/password manager and paste it.
@MainActor
public final class SettingsWindowController: NSObject {
    public var onSaveConfig: ((BrainBackendConfig) -> Void)?

    private let panel: SettingsKeyablePanel
    private let model = SettingsModel()
    private var loadedConfig: BrainBackendConfig = BrainBackendConfig.load()

    public var isVisible: Bool { panel.isVisible }

    public override init() {
        let width: CGFloat = 520
        let height: CGFloat = 596
        let screenFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let origin = NSPoint(
            x: screenFrame.midX - width * 0.5,
            y: screenFrame.midY - height * 0.5
        )

        let p = SettingsKeyablePanel(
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

        p.onEscape = { [weak self] in
            self?.hide()
        }

        let rootView = SettingsWindowView(
            model: model,
            onSave: { [weak self] in self?.validateAndSave() },
            onClose: { [weak self] in self?.hide() }
        )
        let hosting = NSHostingView(rootView: rootView)
        hosting.frame = NSRect(x: 0, y: 0, width: width, height: height)
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        p.contentView = hosting
    }

    public func show(config: BrainBackendConfig) {
        loadedConfig = config
        model.isCloud = config.backend.lowercased() == "cloud"
        model.apiURL = config.baseURL ?? ""
        model.apiKey = config.apiKey ?? ""
        model.modelName = config.model ?? ""
        let rawEffort = (config.defaultReasoningEffort ?? "high").lowercased()
        model.reasoningEffort = ["none", "low", "medium", "high", "max"].contains(rawEffort) ? rawEffort : "high"
        model.revealAPIKey = false
        model.errorMessage = nil

        if let screen = activeMouseScreen() ?? NSScreen.main {
            let vf = screen.visibleFrame
            let frame = panel.frame
            panel.setFrameOrigin(NSPoint(
                x: vf.midX - frame.width * 0.5,
                y: vf.midY - frame.height * 0.5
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

    private func validateAndSave() {
        let normalizedURL = BrainBackendConfig.normalizedBaseURLString(model.apiURL)
        let trimmedKey = model.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedModel = model.modelName.trimmingCharacters(in: .whitespacesAndNewlines)

        if model.isCloud {
            guard !normalizedURL.isEmpty,
                  let parsed = URL(string: normalizedURL),
                  let scheme = parsed.scheme?.lowercased(),
                  (scheme == "http" || scheme == "https"),
                  parsed.host?.isEmpty == false else {
                model.errorMessage = "Enter a valid http:// or https:// API URL."
                return
            }
            guard !trimmedKey.isEmpty else {
                model.errorMessage = "Enter an API key to use Cloud API mode."
                return
            }
            guard !trimmedModel.isEmpty else {
                model.errorMessage = "Enter a model name (for example deepseek-v4.1-flash:1214)."
                return
            }
        } else if !normalizedURL.isEmpty {
            guard let parsed = URL(string: normalizedURL),
                  let scheme = parsed.scheme?.lowercased(),
                  (scheme == "http" || scheme == "https"),
                  parsed.host?.isEmpty == false else {
                model.errorMessage = "API URL must start with http:// or https:// (or leave blank)."
                return
            }
        }

        var updated = loadedConfig
        updated.backend = model.isCloud ? "cloud" : "local"
        updated.baseURL = normalizedURL.isEmpty ? nil : normalizedURL
        updated.apiKey = trimmedKey.isEmpty ? nil : trimmedKey
        updated.model = trimmedModel.isEmpty ? nil : trimmedModel
        updated.defaultReasoningEffort = model.reasoningEffort
        updated.save()

        loadedConfig = updated
        model.errorMessage = nil
        hide()
        onSaveConfig?(updated)
    }

    private func activeMouseScreen() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) }
    }
}
