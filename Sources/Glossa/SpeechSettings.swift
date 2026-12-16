import AVFAudio
import SwiftUI

struct SpeechSettings: View {
    let store: SettingsStore
    let playback: SpeechPlayback
    @ViewState private var language = "en"
    @ViewState private var voices: SpeechVoices?

    private var tag: String { SpeechVoice.tag(for: language) }
    private var preferred: String? { store.speechVoices[tag].flatMap { $0.isEmpty ? nil : $0 } }
    private var phase: SpeechPlayback.Phase { playback.phase(for: store, side: .original) }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            ThemedSection {
                let title = UIStrings.text("Language", "语言")
                ThemedRow(title) {
                    Picker(title, selection: Binding(get: { language }, set: { value in
                        guard language != value else { return }
                        playback.stop(for: store)
                        voices = nil
                        language = value
                    })) {
                        ForEach(LanguageCatalog.all, id: \.self) { Text(LanguageCatalog.displayName($0)).tag($0) }
                    }.labelsHidden().fixedSize()
                }
                Divider().overlay(Theme.border)
                let voiceTitle = UIStrings.text("Voice", "声音")
                ThemedRow(voiceTitle) {
                    if let voices {
                        voicePicker(voiceTitle, voices: voices)
                    } else {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text(UIStrings.text("Loading voices…", "正在载入声音…"))
                                .font(.system(size: Theme.FontSize.sm)).foregroundStyle(Theme.mutedForeground)
                        }
                    }
                }
                .frame(minHeight: 24)
                if let voices, let preferred, voices.automatic != nil, voices.selected(preferred)?.id != preferred {
                    Text(UIStrings.text("The saved voice is unavailable. Using Automatic until it returns.",
                                        "所选声音暂不可用。恢复前将自动选择声音。"))
                        .font(.system(size: Theme.FontSize.sm)).foregroundStyle(Theme.warningText)
                }
            }
            ThemedSection(UIStrings.text("Preview", "试听")) {
                HStack(spacing: 16) {
                    Text(sample).font(.system(size: Theme.FontSize.md))
                    Spacer()
                    Button {
                        guard let request = SpeechRequest(sample, language: language) else { return }
                        playback.toggle(request, for: store, side: .original, preferences: store.speechVoices)
                    } label: {
                        Label(phase.active ? UIStrings.text("Stop", "停止") : UIStrings.text("Play", "播放"),
                              systemImage: phase.active ? "stop.fill" : "speaker.wave.2")
                            .frame(minWidth: 54)
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(voices?.automatic == nil)
                }
                if let message = phase.errorMessage ?? (voices?.choices.isEmpty == true ? SpeechPlayback.Phase.unavailable.errorMessage : nil) {
                    Text(message).font(.system(size: Theme.FontSize.sm)).foregroundStyle(Theme.warningText)
                }
            }
            Text(UIStrings.text("Choose a voice for each language. Add more voices in System Settings → Accessibility → Read & Speak.",
                                "每种语言可单独选声音。在“系统设置 → 辅助功能 → 阅读与朗读”中添加更多声音。"))
                .font(.system(size: Theme.FontSize.sm)).foregroundStyle(Theme.mutedForeground)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            playback.refreshVoices()
        }
        .task(id: [tag, String(playback.voiceRevision)]) {
            let choices = await playback.availableVoices(language: tag)
            guard !Task.isCancelled else { return }
            voices = choices
        }
        .onDisappear { playback.stop(for: store) }
    }

    private func voicePicker(_ title: String, voices: SpeechVoices) -> some View {
        let automatic = UIStrings.text("Automatic", "自动")
        return Picker(title, selection: Binding(get: { preferred ?? "" }, set: { id in
            playback.stop(for: store)
            store.speechVoices[tag] = id.isEmpty ? nil : id
        })) {
            Text(voices.automatic.map { "\(automatic) · \($0.name)" } ?? automatic).tag("")
            if let preferred, voices.selected(preferred)?.id != preferred {
                Text(UIStrings.text("Saved voice unavailable", "所选声音不可用")).tag(preferred).disabled(true)
            }
            Divider()
            ForEach(voices.choices) { voice in Text(label(voice)).tag(voice.id) }
        }
        .labelsHidden()
        .disabled(voices.choices.isEmpty && preferred == nil)
        .frame(maxWidth: 365, alignment: .trailing)
    }

    private func label(_ voice: SpeechVoice) -> String {
        let locale = Locale(identifier: UIStrings.chinese ? "zh-Hans" : "en")
        let region = Locale.Language(identifier: voice.language).region?.identifier
        let country = region.flatMap { locale.localizedString(forRegionCode: $0) }
        let quality = switch voice.quality {
        case .premium: UIStrings.text("Premium", "优质")
        case .enhanced: UIStrings.text("Enhanced", "增强")
        default: UIStrings.text("Standard", "标准")
        }
        return [voice.name, country, quality].compactMap { $0 }.joined(separator: " · ")
    }

    private var sample: String {
        switch language {
        case "zh-Hans": "我可以预订靠窗的座位吗？"
        case "zh-Hant": "我可以預訂靠窗的座位嗎？"
        case "ja": "窓側の席を予約できますか？"
        case "ko": "창가 좌석을 예약할 수 있을까요?"
        case "fr": "Puis-je réserver une place côté fenêtre ?"
        case "de": "Kann ich einen Fensterplatz buchen?"
        case "es": "¿Puedo reservar un asiento junto a la ventana?"
        case "it": "Posso prenotare un posto vicino al finestrino?"
        case "pt-BR": "Posso reservar um assento na janela?"
        case "ru": "Можно забронировать место у окна?"
        case "ar": "هل يمكنني حجز مقعد بجانب النافذة؟"
        case "vi": "Tôi có thể đặt chỗ ngồi cạnh cửa sổ không?"
        case "th": "จองที่นั่งริมหน้าต่างได้ไหม"
        case "id": "Bisakah saya memesan kursi di dekat jendela?"
        case "tr": "Cam kenarında bir koltuk ayırtabilir miyim?"
        case "nl": "Kan ik een stoel bij het raam reserveren?"
        case "pl": "Czy mogę zarezerwować miejsce przy oknie?"
        case "uk": "Чи можна забронювати місце біля вікна?"
        case "hi": "क्या मैं खिड़की के पास की सीट बुक कर सकता हूँ?"
        default: "Can I book a window seat?"
        }
    }
}
