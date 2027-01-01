import GlossaCore
import SwiftUI

@MainActor
protocol SpeechSource: AnyObject {
    var speech: SpeechPlayback { get }
    var speechVoices: [String: String] { get }
    var speechPreferences: SpeechPreferences { get }
    var engineSettings: EngineSettings { get }
    func toggleSpeechRate()
    func speechRequest(_ side: SpeechSide) -> SpeechRequest?
}

extension SpeechSource {
    func toggleSpeech(_ side: SpeechSide) {
        guard let request = speechRequest(side) else { return }
        speech.toggle(
            request,
            for: self,
            side: side,
            preferences: speechVoices,
            speechPreferences: speechPreferences,
            engineSettings: engineSettings
        )
    }
}

struct SpeechButton: View {
    let controller: any SpeechSource
    let side: SpeechSide

    var body: some View {
        let request = controller.speechRequest(side)
        let phase = controller.speech.phase(for: controller, side: side)
        let active = phase.active
        let failed = phase == .unavailable || phase == .failed
        let shortcut = side == .original ? "⌘L" : "⌘⇧L"
        let baseTitle: String = if request?.isSelection == true {
            UIStrings.Popover.readSelection
        } else {
            side == .original
                ? UIStrings.text("Read Original Aloud", "朗读原文")
                : UIStrings.text("Read Translation Aloud", "朗读译文")
        }
        let title = "\(baseTitle) · \(shortcut)"
        let stop = phase == .preparing
            ? UIStrings.text("Preparing voice… Click to stop", "正在准备声音，点击停止")
            : "\(UIStrings.Popover.stopReading) · \(shortcut)"
        IconAction(active ? stop : title, active ? "stop.fill" : "speaker.wave.2",
                   selected: active, feedback: failed ? false : nil) {
            controller.toggleSpeech(side)
        }
        .disabled(request == nil)
    }
}

struct SpeechSpeedButton: View {
    let controller: any SpeechSource

    var body: some View {
        let slow = controller.speechPreferences.rate == .slow
        let title = slow
            ? "\(UIStrings.Popover.slowSpeech) · ⌘⌥L"
            : "\(UIStrings.Popover.normalSpeech) · ⌘⌥L"
        Button(action: controller.toggleSpeechRate) {
            Text(controller.speechPreferences.rate.label)
                .font(.system(size: Theme.FontSize.xs, weight: .semibold))
                .monospacedDigit()
                .padding(.horizontal, 6)
                .frame(height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(ToolButtonStyle(selected: slow, capsule: true))
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(slow ? .isSelected : [])
    }
}

struct SpeechNotice: View {
    let controller: any SpeechSource

    var body: some View {
        let original = controller.speech.phase(for: controller, side: .original)
        let translation = controller.speech.phase(for: controller, side: .translation)
        if let message = (original == .idle ? translation : original).errorMessage {
            Label(message, systemImage: "speaker.slash")
                .font(.system(size: Theme.FontSize.sm))
                .foregroundStyle(Theme.warningText)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
        } else if let fallback = controller.speech.notice(for: controller) {
            Label(fallback, systemImage: "arrow.uturn.backward.circle")
                .font(.system(size: Theme.FontSize.sm))
                .foregroundStyle(Theme.mutedForeground)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 16)
                .padding(.bottom, 10)
        }
    }
}

extension SpeechPlayback.Phase {
    var active: Bool { self == .preparing || self == .speaking }

    var errorMessage: String? {
        switch self {
        case .unavailable:
            UIStrings.text("No voice available. Add one in System Settings → Read & Speak, then try again.",
                           "没有可用的声音。请在系统设置中搜索“阅读与朗读”，添加对应语言的声音后重试。")
        case .failed:
            UIStrings.text("Speech didn’t start. Click the speaker to try again.", "朗读未能开始。请点喇叭重试。")
        default: nil
        }
    }
}
