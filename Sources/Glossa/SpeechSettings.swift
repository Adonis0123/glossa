import AVFAudio
import GlossaCore
import SwiftUI

struct SpeechSettings: View {
    @Bindable var store: SettingsStore
    let environment: AppEnvironment
    var openEngineSettings: (EngineKind) -> Void = { _ in }

    @ViewState private var language = "en"
    @ViewState private var voices: SpeechVoices?
    @ViewState private var packStatuses: [SpeechPackStatus] = []
    @ViewState private var downloadingPackID: String?
    @ViewState private var downloadProgress: Double = 0
    @ViewState private var downloadError: (packID: String, message: String)?
    @ViewState private var downloadTask: Task<Void, Never>?
    @ViewState private var showMoreLanguages = false

    private var playback: SpeechPlayback { environment.speech }
    private var packManager: (any SpeechPackManaging)? { environment.engines.speechPackManager }
    private var tag: String { SpeechVoice.tag(for: language) }
    private var preferred: String? { store.speechVoices[tag].flatMap { $0.isEmpty ? nil : $0 } }
    private var phase: SpeechPlayback.Phase { playback.phase(for: store, side: .original) }
    private var installedCount: Int { packStatuses.filter(\.isInstalled).count }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            speedSection
            offlinePacksSection
            cloudSection
            systemFallbackSection
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            playback.refreshVoices()
            refreshPacks()
        }
        .task { refreshPacks() }
        .task(id: [tag, String(playback.voiceRevision)]) {
            let choices = await playback.availableVoices(language: tag)
            guard !Task.isCancelled else { return }
            voices = choices
        }
        .onDisappear {
            downloadTask?.cancel()
            playback.stop(for: store)
        }
    }

    private var speedSection: some View {
        ThemedSection {
            ThemedRow(UIStrings.Settings.speechSpeed) {
                ThemedSegments(UIStrings.Settings.speechSpeed, selection: $store.settings.speech.rate, options: [
                    (.normal, UIStrings.Settings.speechNormalSpeed), (.slow, UIStrings.Settings.speechSlowSpeed),
                ])
            }
            Text(UIStrings.text(
                "In popovers and image windows: ⌘L reads original or selection, ⌘⇧L reads translation, ⌘⌥L toggles 0.75×.",
                "在浮窗与截图窗口中：⌘L 朗读原文或选中内容，⌘⇧L 朗读译文，⌘⌥L 切换 0.75× 慢速。"
            ))
            .font(.system(size: Theme.FontSize.sm))
            .foregroundStyle(Theme.mutedForeground)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var offlinePacksSection: some View {
        let primaryPacks = packStatuses.filter { $0.pack.tier != .language }
        let languagePacks = packStatuses.filter { $0.pack.tier == .language }
        return ThemedSection(UIStrings.Settings.speechOfflinePacks) {
            if installedCount == 0 {
                Label(UIStrings.Settings.speechFallbackNote, systemImage: "laptopcomputer")
                    .font(.system(size: Theme.FontSize.sm))
                    .foregroundStyle(Theme.mutedForeground)
                    .fixedSize(horizontal: false, vertical: true)
                Divider().overlay(Theme.border)
            }
            ForEach(Array(primaryPacks.enumerated()), id: \.element.pack.id) { index, status in
                if index > 0 { Divider().overlay(Theme.border) }
                packRow(status)
                if status.pack.id == SpeechCatalog.highFidelityPackId,
                   status.isInstalled,
                   store.settings.speech.preferredPackId == status.pack.id {
                    kokoroVoiceRow
                }
            }
            if !languagePacks.isEmpty {
                Divider().overlay(Theme.border)
                DisclosureGroup(isExpanded: $showMoreLanguages) {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(Array(languagePacks.enumerated()), id: \.element.pack.id) { index, status in
                            if index > 0 { Divider().overlay(Theme.border) }
                            packRow(status)
                        }
                    }
                    .padding(.top, 10)
                } label: {
                    HStack(spacing: 8) {
                        Text(UIStrings.Settings.speechLanguagePacks)
                            .font(.system(size: Theme.FontSize.base, weight: .medium))
                        let installedExtra = languagePacks.filter(\.isInstalled).count
                        if installedExtra > 0 {
                            Text(UIStrings.text("\(installedExtra) installed", "已装 \(installedExtra) 个"))
                                .font(.system(size: Theme.FontSize.xs))
                                .foregroundStyle(Theme.successText)
                        }
                    }
                }
            }
        }
    }

    private func packRow(_ status: SpeechPackStatus) -> some View {
        let pack = status.pack
        let isDownloading = downloadingPackID == pack.id
        let isActive = status.isInstalled && store.settings.speech.preferredPackId == pack.id
        return VStack(alignment: .leading, spacing: 8) {
            ThemedRow(packTitle(pack), help: packDetail(pack)) {
                if isDownloading {
                    HStack(spacing: 8) {
                        ProgressView(value: downloadProgress).tint(Theme.control)
                            .frame(width: 72)
                        Text("\(Int((downloadProgress * 100).rounded()))%")
                            .font(.system(size: Theme.FontSize.xs))
                            .monospacedDigit()
                            .foregroundStyle(Theme.mutedForeground)
                            .frame(width: 32, alignment: .trailing)
                        Button(UIStrings.Popover.cancel) {
                            downloadTask?.cancel()
                            downloadingPackID = nil
                        }
                        .buttonStyle(SecondaryButtonStyle())
                    }
                } else if status.isInstalled {
                    HStack(spacing: 8) {
                        if isActive {
                            Label(UIStrings.text("Active", "使用中"), systemImage: "checkmark.circle.fill")
                                .font(.system(size: Theme.FontSize.sm, weight: .medium))
                                .foregroundStyle(Theme.successText)
                        } else if pack.tier != .language {
                            Button(UIStrings.text("Use", "设为默认")) {
                                store.settings.speech.preferredPackId = pack.id
                            }
                            .buttonStyle(SecondaryButtonStyle())
                        } else {
                            Label(UIStrings.Onboarding.installed, systemImage: "checkmark.circle.fill")
                                .font(.system(size: Theme.FontSize.sm, weight: .medium))
                                .foregroundStyle(Theme.successText)
                        }
                        Button(UIStrings.Settings.remove) { removePack(pack.id) }
                            .buttonStyle(SecondaryButtonStyle())
                    }
                } else {
                    Button(UIStrings.text("Download", "下载")) { startDownload(pack.id) }
                        .buttonStyle(SecondaryButtonStyle())
                        .disabled(downloadingPackID != nil)
                }
            }
            if let error = downloadError, error.packID == pack.id {
                HStack(spacing: 8) {
                    Label(error.message, systemImage: "exclamationmark.triangle")
                        .font(.system(size: Theme.FontSize.sm))
                        .foregroundStyle(Theme.warningText)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button(UIStrings.Popover.retry) { startDownload(pack.id) }
                        .buttonStyle(SecondaryButtonStyle())
                        .disabled(downloadingPackID != nil)
                }
            }
        }
    }

    private var kokoroVoiceRow: some View {
        let key = "neural:\(SpeechCatalog.highFidelityPackId)"
        let title = UIStrings.text("Kokoro speaker", "Kokoro 音色")
        let automatic = UIStrings.text("Auto by language (Heart / Xiaoxiao)", "按语种自动（Heart / 晓晓）")
        return ThemedRow(title) {
            ThemedPopUp(title, value: SpeechCatalog.kokoroVoices.first { $0.id == store.speechVoices[key] }?.name ?? automatic, selection: Binding(
                get: { store.speechVoices[key] ?? "" },
                set: { id in
                    playback.stop(for: store)
                    store.speechVoices[key] = id.isEmpty ? nil : id
                }
            )) {
                Text(automatic).tag("")
                Divider()
                ForEach(SpeechCatalog.kokoroVoices) { voice in
                    Text(voice.name).tag(voice.id)
                }
            }
            .fixedSize()
        }
    }

    private var cloudSection: some View {
        let provider = store.settings.speech.cloudProvider
        let ready = environment.engines.isCloudSpeechReady(provider: provider, settings: store.settings.engines)
        return ThemedSection(UIStrings.Settings.speechCloudSection) {
            ThemedRow(UIStrings.Settings.speechCloudToggle, help: UIStrings.Settings.speechCloudDisclosure) {
                Toggle(UIStrings.Settings.speechCloudToggle, isOn: $store.settings.speech.cloudEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(Theme.control)
            }
            if store.settings.speech.cloudEnabled {
                Divider().overlay(Theme.border)
                ThemedRow(UIStrings.Settings.speechCloudProvider) {
                    ThemedPopUp(UIStrings.Settings.speechCloudProvider, value: UIStrings.Engines.name(engineKind(for: provider)), selection: $store.settings.speech.cloudProvider) {
                        Text(UIStrings.Engines.name(.gemini)).tag(SpeechCloudProvider.gemini)
                        Text(UIStrings.Engines.name(.googleCloud)).tag(SpeechCloudProvider.googleCloud)
                        Text(UIStrings.Engines.name(.apiKey)).tag(SpeechCloudProvider.openAICompatible)
                    }
                    .fixedSize()
                }
                Divider().overlay(Theme.border)
                ThemedRow(UIStrings.Settings.status) {
                    if ready {
                        Label(UIStrings.Settings.configured, systemImage: "checkmark.circle.fill")
                            .font(.system(size: Theme.FontSize.sm, weight: .medium))
                            .foregroundStyle(Theme.successText)
                    } else {
                        HStack(spacing: 8) {
                            Label(UIStrings.Image.needsSetup, systemImage: "exclamationmark.triangle")
                                .font(.system(size: Theme.FontSize.sm))
                                .foregroundStyle(Theme.warningText)
                            Button(UIStrings.Errors.openEngineSettings) {
                                openEngineSettings(engineKind(for: provider))
                            }
                            .buttonStyle(SecondaryButtonStyle())
                        }
                    }
                }
            }
        }
    }

    private var systemFallbackSection: some View {
        ThemedSection(UIStrings.text("System voice & preview", "系统保底语音与试听")) {
            let title = UIStrings.text("Language", "语言")
            ThemedRow(title) {
                ThemedPopUp(title, value: LanguageCatalog.displayName(language), selection: Binding(get: { language }, set: { value in
                    guard language != value else { return }
                    playback.stop(for: store)
                    voices = nil
                    language = value
                })) {
                    ForEach(LanguageCatalog.all, id: \.self) { Text(LanguageCatalog.displayName($0)).tag($0) }
                }
                .fixedSize()
            }
            Divider().overlay(Theme.border)
            let voiceTitle = UIStrings.text("System fallback voice", "系统保底声音")
            ThemedRow(voiceTitle) {
                if let voices {
                    voicePicker(voiceTitle, voices: voices)
                } else {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(UIStrings.text("Loading voices…", "正在载入声音…"))
                            .font(.system(size: Theme.FontSize.sm))
                            .foregroundStyle(Theme.mutedForeground)
                    }
                }
            }
            .frame(minHeight: 24)
            if let voices, let preferred, voices.automatic != nil, voices.selected(preferred)?.id != preferred {
                Text(UIStrings.text("The saved voice is unavailable. Using Automatic until it returns.",
                                    "所选声音暂不可用。恢复前将自动选择声音。"))
                    .font(.system(size: Theme.FontSize.sm))
                    .foregroundStyle(Theme.warningText)
            }
            Divider().overlay(Theme.border)
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(sample).font(.system(size: Theme.FontSize.md))
                    Text(activeRouteSummary)
                        .font(.system(size: Theme.FontSize.xs))
                        .foregroundStyle(Theme.mutedForeground)
                }
                Spacer()
                Button {
                    guard let request = SpeechRequest(sample, language: language) else { return }
                    playback.toggle(
                        request,
                        for: store,
                        side: .original,
                        preferences: store.speechVoices,
                        speechPreferences: store.settings.speech,
                        engineSettings: store.settings.engines
                    )
                } label: {
                    Label(phase.active ? UIStrings.text("Stop", "停止") : UIStrings.text("Play", "试听"),
                          systemImage: phase.active ? "stop.fill" : "speaker.wave.2")
                        .frame(minWidth: 54)
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(voices?.automatic == nil && installedCount == 0 && !store.settings.speech.cloudEnabled)
            }
            if let message = phase.errorMessage ?? (installedCount == 0 && voices?.choices.isEmpty == true ? SpeechPlayback.Phase.unavailable.errorMessage : nil) {
                Text(message).font(.system(size: Theme.FontSize.sm)).foregroundStyle(Theme.warningText)
            } else if let fallback = playback.notice(for: store) {
                Text(fallback).font(.system(size: Theme.FontSize.sm)).foregroundStyle(Theme.mutedForeground)
            }
        }
    }

    private var activeRouteSummary: String {
        let installedIDs = packStatuses.filter(\.isInstalled).map(\.pack.id)
        let cloudReady = store.settings.speech.cloudEnabled
            && environment.engines.isCloudSpeechReady(provider: store.settings.speech.cloudProvider, settings: store.settings.engines)
        let plan = SpeechRoutingPolicy.plan(
            cloudSpeechEnabled: store.settings.speech.cloudEnabled,
            cloudProviderReady: cloudReady,
            installedPackIDs: installedIDs,
            preferredPackID: store.settings.speech.preferredPackId,
            language: tag
        )
        switch plan.primary {
        case .cloud:
            return UIStrings.text("Active route: Cloud · \(UIStrings.Engines.name(engineKind(for: store.settings.speech.cloudProvider)))",
                                  "当前路线：云端 · \(UIStrings.Engines.name(engineKind(for: store.settings.speech.cloudProvider)))")
        case .localNeural:
            let name = plan.neuralPackID ?? SpeechCatalog.defaultPackId
            return UIStrings.text("Active route: Offline neural (\(name))", "当前路线：离线神经语音（\(name)）")
        case .system:
            return UIStrings.text("Active route: System built-in voice (offline)", "当前路线：系统内置语音（纯离线）")
        }
    }

    private func refreshPacks() {
        if let packManager {
            packStatuses = packManager.statuses()
        } else {
            packStatuses = SpeechCatalog.offlinePacks.map {
                SpeechPackStatus(pack: $0, isInstalled: false, installedBytes: 0, directory: URL(fileURLWithPath: "/"))
            }
        }
    }

    private func startDownload(_ packID: String) {
        guard let packManager, downloadingPackID == nil else { return }
        downloadError = nil
        downloadingPackID = packID
        downloadProgress = 0
        downloadTask = Task {
            do {
                _ = try await packManager.installPack(packID) { fraction in
                    Task { @MainActor in
                        downloadProgress = max(0, min(1, fraction))
                    }
                }
                guard !Task.isCancelled else { return }
                downloadingPackID = nil
                downloadProgress = 1
                refreshPacks()
                if SpeechCatalog.pack(id: packID)?.tier != .language {
                    store.settings.speech.preferredPackId = packID
                }
                playback.notifyPacksChanged()
            } catch is CancellationError {
                downloadingPackID = nil
            } catch {
                downloadingPackID = nil
                downloadError = (packID, packErrorMessage(error))
            }
        }
    }

    private func removePack(_ packID: String) {
        guard let packManager else { return }
        playback.stop(for: store)
        Task {
            try? await packManager.removePack(packID)
            refreshPacks()
            if store.settings.speech.preferredPackId == packID {
                let remaining = packStatuses.first(where: { $0.isInstalled && $0.pack.tier != .language })?.pack.id
                store.settings.speech.preferredPackId = remaining ?? SpeechCatalog.defaultPackId
            }
            playback.notifyPacksChanged()
        }
    }

    private func packTitle(_ pack: SpeechPackDescriptor) -> String {
        switch pack.id {
        case "matcha-zh-en": UIStrings.Settings.speechDefaultPack
        case "kokoro-v1_0": UIStrings.Settings.speechHighFidelityPack
        case "piper-en-us": UIStrings.text("English (US) · Piper Lessac (67 MB)", "英语（美音）· Piper Lessac（67 MB）")
        case "piper-zh-cn": UIStrings.text("Chinese · Piper Huayan (67 MB)", "中文 · Piper Huayan（67 MB）")
        case "piper-fr-fr": UIStrings.text("French · Piper Siwis (21 MB)", "法语 · Piper Siwis（21 MB）")
        default: "\(pack.id) (\(pack.downloadMb) MB)"
        }
    }

    private func packDetail(_ pack: SpeechPackDescriptor) -> String {
        switch pack.id {
        case "matcha-zh-en": UIStrings.Settings.speechDefaultPackDetail
        case "kokoro-v1_0": UIStrings.Settings.speechHighFidelityPackDetail
        default: UIStrings.text("Lightweight offline VITS voice verified by SHA-256.", "轻量离线神经语音，SHA-256 校验后本机运行。")
        }
    }

    private func packErrorMessage(_ error: Error) -> String {
        if let err = error as? SpeechPackError {
            switch err {
            case .checksumMismatch, .sizeMismatch:
                return UIStrings.text("Download verification failed. Try again.", "下载校验未通过，请重试。")
            case .httpStatus(let code):
                return UIStrings.text("Server returned HTTP \(code). Check your connection and retry.", "下载失败（HTTP \(code)），请检查网络后重试。")
            default:
                return UIStrings.text("Couldn’t install voice pack. Check your connection and retry.", "语音包安装失败，请检查网络后重试。")
            }
        }
        return UIStrings.text("Download failed. Check your connection and retry.", "下载失败，请检查网络后重试。")
    }

    private func engineKind(for provider: SpeechCloudProvider) -> EngineKind {
        switch provider {
        case .gemini: .gemini
        case .googleCloud: .googleCloud
        case .openAICompatible: .apiKey
        }
    }

    private func voicePicker(_ title: String, voices: SpeechVoices) -> some View {
        let automatic = UIStrings.text("Automatic", "自动")
        let fallback = voices.automatic.map { "\(automatic) · \($0.name)" } ?? automatic
        let missing = UIStrings.text("Saved voice unavailable", "所选声音不可用")
        let chosen = preferred.map { id in voices.choices.first { $0.id == id }.map(label) ?? missing }
        return ThemedPopUp(title, value: chosen ?? fallback, selection: Binding(get: { preferred ?? "" }, set: { id in
            playback.stop(for: store)
            store.speechVoices[tag] = id.isEmpty ? nil : id
        })) {
            Text(fallback).tag("")
            if let preferred, voices.selected(preferred)?.id != preferred {
                Text(missing).tag(preferred).disabled(true)
            }
            Divider()
            ForEach(voices.choices) { voice in Text(label(voice)).tag(voice.id) }
        }
        .disabled(voices.choices.isEmpty && preferred == nil)
        .frame(maxWidth: 320, alignment: .trailing)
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
