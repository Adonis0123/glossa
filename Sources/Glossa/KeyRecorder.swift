import AppKit
import GlossaCore
import SwiftUI

enum KeyChordFormatter {
    static func string(for chord: KeyChord) -> String {
        var result = ""
        if chord.modifiers.contains(.control) { result += "⌃" }
        if chord.modifiers.contains(.option) { result += "⌥" }
        if chord.modifiers.contains(.shift) { result += "⇧" }
        if chord.modifiers.contains(.command) { result += "⌘" }
        return result + keyName(chord.keyCode)
    }

    static func modifiers(from flags: NSEvent.ModifierFlags) -> KeyChord.Modifiers {
        var modifiers: KeyChord.Modifiers = []
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.control) { modifiers.insert(.control) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.command) { modifiers.insert(.command) }
        return modifiers
    }

    static func keyName(_ code: UInt16) -> String {
        names[code] ?? "Key \(code)"
    }

    // WHY: Menus draw shortcuts in their own column, but only for a character, never for a key code.
    static func menuCharacter(_ code: UInt16) -> String? {
        switch code {
        case 0x31: return " "
        case 0x24: return "\r"
        case 0x30: return "\t"
        case 0x35: return "\u{1B}"
        case 0x33: return "\u{8}"
        default: break
        }
        guard let name = names[code] else { return nil }
        if name.count > 1, let number = Int(name.dropFirst()) {
            return UnicodeScalar(NSF1FunctionKey + number - 1).map { String(Character($0)) }
        }
        return name.lowercased()
    }

    // macOS virtual key codes (kVK_*) for an ANSI layout.
    private static let names: [UInt16: String] = [
        0x00: "A", 0x0B: "B", 0x08: "C", 0x02: "D", 0x0E: "E", 0x03: "F", 0x05: "G", 0x04: "H", 0x22: "I",
        0x26: "J", 0x28: "K", 0x25: "L", 0x2E: "M", 0x2D: "N", 0x1F: "O", 0x23: "P", 0x0C: "Q", 0x0F: "R",
        0x01: "S", 0x11: "T", 0x20: "U", 0x09: "V", 0x0D: "W", 0x07: "X", 0x10: "Y", 0x06: "Z",
        0x1D: "0", 0x12: "1", 0x13: "2", 0x14: "3", 0x15: "4", 0x17: "5", 0x16: "6", 0x1A: "7", 0x1C: "8", 0x19: "9",
        0x31: "Space", 0x24: "↩", 0x30: "⇥", 0x35: "⎋", 0x33: "⌫",
        0x7A: "F1", 0x78: "F2", 0x63: "F3", 0x76: "F4", 0x60: "F5", 0x61: "F6",
        0x62: "F7", 0x64: "F8", 0x65: "F9", 0x6D: "F10", 0x67: "F11", 0x6F: "F12",
        0x2B: ",", 0x2F: ".", 0x2C: "/", 0x29: ";", 0x27: "'", 0x21: "[", 0x1E: "]", 0x2A: "\\", 0x1B: "-", 0x18: "=", 0x32: "`",
    ]
}

extension NSMenuItem {
    func show(_ chord: KeyChord?) {
        let character = chord.flatMap { KeyChordFormatter.menuCharacter($0.keyCode) }
        allowsAutomaticKeyEquivalentLocalization = false
        keyEquivalent = character ?? ""
        keyEquivalentModifierMask = character == nil ? [] : NSEvent.ModifierFlags(rawValue: UInt(chord?.modifiers.rawValue ?? 0))
    }
}

// WHY: Pause the global tap during recording so it cannot swallow a conflicting shortcut.
struct KeyRecorder: View {
    @Binding var chord: KeyChord?
    let title: String
    let help: String?
    var addLabel: String?
    var canRecord = true
    var taken: [KeyChord] = []
    var conflict: ShortcutConflict?
    var ignoreConflict: () -> Void = {}
    let recordingChanged: (Bool) -> Void
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @ViewState private var issue: String?
    @MainActor private static var stopActive: (() -> Void)?
    @ViewState private var recording = false
    @ViewState private var monitor: Any?

    private var label: String {
        if recording { return UIStrings.Settings.recordPrompt }
        return chord.map(KeyChordFormatter.string(for:)) ?? UIStrings.text("Not set", "未设置")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let addLabel, chord == nil, !recording {
                Button(action: start) {
                    Label(addLabel, systemImage: "plus")
                        .font(.system(size: Theme.FontSize.sm, weight: .medium))
                        .frame(minHeight: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.link)
            } else {
                row
            }
            if let conflict, !recording { ShortcutWarning(text: conflict.message, ignore: ignoreConflict).padding(.top, 6) }
        }
        .animation(reducedMotion ? nil : Theme.Motion.feedback, value: recording)
        .animation(reducedMotion ? nil : Theme.Motion.touch, value: issue)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in stop() }
        .onDisappear(perform: stop)
    }

    private var row: some View {
        ThemedRow(title, help: recording ? issue ?? UIStrings.Settings.cancelRecording : help,
                  helpColor: issue != nil ? Theme.warningText : recording ? Theme.accentForeground : Theme.mutedForeground) {
            HStack(spacing: 5) {
                Button { recording ? stop() : start() } label: {
                    HStack(spacing: 5) {
                        if chord == nil && !recording { Image(systemName: "plus").font(.system(size: Theme.FontSize.xs)) }
                        Text(label).lineLimit(1).minimumScaleFactor(0.82)
                    }
                    .font(.system(size: Theme.FontSize.sm, weight: .semibold, design: .rounded))
                    .padding(.horizontal, 6)
                    .frame(width: 114, height: 28)
                    .contentShape(Rectangle())
                }
                .buttonStyle(ShortcutStyle(recording: recording, unassigned: chord == nil, issue: issue != nil))
                .disabled(!canRecord)
                .accessibilityLabel(title)
                .accessibilityValue(label)
                .accessibilityHint(issue ?? UIStrings.Settings.cancelRecording)
                .help(UIStrings.text("Click to record. Delete clears. Esc cancels.",
                                     "点按后输入新快捷键，按删除键清除，Esc 取消。"))
                IconAction(UIStrings.text("Clear \(title) shortcut", "清除「\(title)」快捷键"),
                           "xmark.circle") {
                    Self.cancelRecording()
                    chord = nil
                }
                .disabled(chord == nil)
                .opacity(chord == nil ? 0 : 1)
                .accessibilityHidden(chord == nil)
                .animation(reducedMotion ? nil : Theme.Motion.feedback, value: chord == nil)
            }
        }
    }

    static func cancelRecording() { stopActive?() }

    private func start() {
        Self.stopActive?()
        issue = nil
        recording = true
        recordingChanged(true)
        Self.stopActive = stop
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let recorded = KeyChord(keyCode: event.keyCode, modifiers: KeyChordFormatter.modifiers(from: event.modifierFlags))
            if Self.clears(recorded) {
                chord = nil
            } else if let accepted = Self.accept(recorded, taken: taken) {
                chord = accepted
            } else if recorded.keyCode != 53 {
                issue = taken.contains(recorded) ? UIStrings.Settings.duplicateKey
                    : UIStrings.text("Add ⌘, ⌥, or ⌃ to this key.", "请同时按下 ⌘、⌥ 或 ⌃。")
                return nil
            }
            stop()
            return nil
        }
    }

    // WHY: Space, tab, both returns, deletes and navigation must still work in other apps.
    private static let navigation: Set<UInt16> = [36, 48, 49, 51, 76, 115, 116, 117, 119, 121, 123, 124, 125, 126]

    static func clears(_ key: KeyChord) -> Bool {
        key.isPlainKey && (key.keyCode == 51 || key.keyCode == 117)
    }

    static func accept(_ recorded: KeyChord, taken: [KeyChord]) -> KeyChord? {
        guard recorded.keyCode != 53, !taken.contains(recorded) else { return nil }
        if navigation.contains(recorded.keyCode),
           recorded.modifiers.intersection([.command, .option, .control]).isEmpty { return nil }
        return recorded
    }

    private func stop() {
        guard recording else { return }
        Self.stopActive = nil
        recording = false
        issue = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recordingChanged(false)
    }
}

struct ShortcutWarning: View {
    let text: String
    var ignore: (() -> Void)?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: Theme.FontSize.xs)).accessibilityHidden(true)
            Text(text).fixedSize(horizontal: false, vertical: true)
            if let ignore {
                Spacer(minLength: 8)
                Button(UIStrings.text("Ignore", "忽略"), action: ignore).buttonStyle(.link)
                    .help(UIStrings.text("Keep this shortcut and stop warning about it", "继续用这个快捷键，不再提醒"))
            }
        }
        .font(.system(size: Theme.FontSize.sm))
        .foregroundStyle(Theme.warningText)
    }
}

@MainActor
enum ShortcutCapStyle {
    enum Interaction: CaseIterable { case rest, hovered, pressed }

    static func fill(recording: Bool = false, unassigned: Bool = false, interaction: Interaction) -> Color {
        if recording { return Theme.selected }
        if unassigned {
            return switch interaction {
            case .rest: Theme.muted
            case .hovered: Theme.hover
            case .pressed: Theme.selected
            }
        }
        return switch interaction {
        case .rest: Theme.hover
        case .hovered: Theme.selected
        case .pressed: Theme.ringHalo
        }
    }

    static func foreground(recording: Bool = false, unassigned: Bool = false) -> Color {
        recording ? Theme.accentForeground : unassigned ? Theme.mutedForeground : Theme.foreground
    }

    static func stroke(recording: Bool = false, unassigned: Bool = false, issue: Bool = false, highContrast: Bool = false) -> Color {
        issue ? Theme.warningText : recording ? Theme.ring : (unassigned || highContrast) ? Theme.input : .clear
    }
}

private struct ShortcutStyle: ButtonStyle {
    let recording: Bool
    let unassigned: Bool
    let issue: Bool
    func makeBody(configuration: Configuration) -> some View {
        Surface(configuration: configuration, recording: recording, unassigned: unassigned, issue: issue)
    }

    private struct Surface: View {
        let configuration: ButtonStyleConfiguration
        let recording: Bool
        let unassigned: Bool
        let issue: Bool
        @Environment(\.accessibilityReduceMotion) private var reducedMotion
        @Environment(\.colorSchemeContrast) private var colorSchemeContrast
        @Environment(\.isEnabled) private var enabled
        @ViewState private var hovering = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
            let active = hovering && enabled
            let highContrast = colorSchemeContrast == .increased || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            let interaction: ShortcutCapStyle.Interaction = configuration.isPressed ? .pressed : active ? .hovered : .rest
            // WHY: An assigned key reads as a filled cap with no outline at standard contrast, while Increase Contrast restores the 1 pt border.
            let fill = ShortcutCapStyle.fill(recording: recording, unassigned: unassigned, interaction: interaction)
            let stroke = ShortcutCapStyle.stroke(recording: recording, unassigned: unassigned, issue: issue, highContrast: highContrast)
            configuration.label
                .foregroundStyle(ShortcutCapStyle.foreground(recording: recording, unassigned: unassigned))
                .background(fill, in: shape)
                .overlay {
                    shape.strokeBorder(stroke,
                                       style: StrokeStyle(lineWidth: recording ? 1.5 : 1, dash: unassigned && !recording ? [3, 3] : []))
                }
                .opacity(enabled ? 1 : 0.5)
                .onHover { hovering = $0 }
                .animation(reducedMotion ? nil : Theme.Motion.touch, value: active)
                .animation(reducedMotion ? nil : Theme.Motion.touch, value: configuration.isPressed)
                .animation(reducedMotion ? nil : Theme.Motion.feedback, value: recording)
        }
    }
}
