import GlossaCore
import SwiftUI

struct EngineSettingsView: View {
    @Bindable var store: SettingsStore
    let environment: AppEnvironment
    var openOnboarding: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @Binding var selection: EngineKind?
    @ViewState private var statuses: [EngineKind: EngineStatus] = [:]
    @ViewState private var checkedSettings: EngineSettings?
    @ViewState private var statusRevision = 0
    @ViewState private var checkingPacks = true
    @ViewState private var signedIn = false
    @ViewState private var apiKey = ""
    @ViewState private var googleKey = ""
    @ViewState private var geminiKey = ""
    @ViewState private var acceptedGeminiTerms = false
    // WHY: Even a blank stored key must remain removable when the engine reports missing setup.
    @ViewState private var hasAPIKey = false
    @ViewState private var hasGoogleKey = false
    @ViewState private var hasGeminiKey = false
    @ViewState private var accountBusy = false
    @ViewState private var accountError = false
    @ViewState private var signInTask: Task<Void, Never>?
    @ViewState private var saving: SecretKey?
    @ViewState private var confirmingRemoval: SecretKey?
    @ViewState private var feedback: (key: SecretKey, message: String, failed: Bool)?
    @ViewState private var fetchedModels: [EngineKind: [String]] = [:]
    @ViewState private var customMode: [EngineKind: Bool] = [:]
    @ViewState private var customDrafts: [EngineKind: String] = [:]
    @ViewState private var refreshingModels = false
    @ViewState private var modelRefreshGeneration = 0
    @ViewState private var modelRefreshTask: Task<Void, Never>?
    @ViewState private var modelRefreshTimeoutTask: Task<Void, Never>?
    @ViewState private var modelRefreshFeedback: (message: String, failed: Bool, succeeded: Bool)?

    private var selected: EngineKind { selection ?? store.settings.engines.preferred }
    private var invalidGeminiKey: Bool { !geminiKey.isEmpty && !SecretKey.validGeminiKey(geminiKey) }

    private var showsTrial: Bool {
        guard statuses[selected] == .ready,
              saving == nil, confirmingRemoval == nil, !accountBusy else { return false }
        switch selected {
        case .apple: return !checkingPacks
        case .gemini: return geminiKey.isEmpty
        case .googleCloud: return googleKey.isEmpty
        case .apiKey: return apiKey.isEmpty
        default: return true
        }
    }

    private var canUseSelection: Bool {
        checkedSettings == store.settings.engines && showsTrial
    }

    private struct StatusCheck: Equatable {
        let engines: EngineSettings
        let statusRevision: Int
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ThemedSection {
                HStack {
                    ThemedPopUp(UIStrings.text("Configure", "配置引擎"), value: UIStrings.Engines.name(selected), engine: selected, selection: Binding(
                        get: { selected }, set: { selection = $0; confirmingRemoval = nil })) {
                        ForEach(EngineKind.allCases, id: \.self) { engine in
                            EngineLabel(kind: engine).tag(engine)
                        }
                    }
                    .fixedSize()
                    Spacer(minLength: 8)
                    if selected == store.settings.engines.preferred {
                        Label(UIStrings.Settings.preferredEngine, systemImage: "checkmark.circle.fill")
                            .foregroundStyle(Theme.successText)
                            .font(.system(size: Theme.FontSize.sm, weight: .medium))
                            .frame(height: 30)
                    } else {
                        Button(UIStrings.Popover.makeDefault) { store.chooseEngine(selected) }
                            .buttonStyle(SecondaryButtonStyle())
                            .disabled(!canUseSelection)
                    }
                }
                if selected != .apple {
                    statusText(selected)
                        .font(.system(size: Theme.FontSize.sm))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Divider().overlay(Theme.border)
                configuration
                    .transition(.asymmetric(insertion: .opacity, removal: .identity))
            }
            Label(reason, systemImage: selected == .apple ? "laptopcomputer" : "info.circle")
                .font(.system(size: Theme.FontSize.sm))
                .foregroundStyle(Theme.mutedForeground)
                .fixedSize(horizontal: false, vertical: true)
            if showsTrial {
                EngineTrialView(kind: selected, provider: environment.engines, settings: store.settings.engines, ready: canUseSelection)
                    .id(selected)
            }
        }
        .animation(reducedMotion ? nil : Theme.Motion.feedback, value: selected)
        .animation(reducedMotion ? nil : Theme.Motion.touch, value: store.settings.engines.preferred)
        .onChange(of: selected) {
            signInTask?.cancel()
            cancelModelRefresh()
            accountError = false
            apiKey = ""
            googleKey = ""
            geminiKey = ""
            acceptedGeminiTerms = false
            confirmingRemoval = nil
            feedback = nil
        }
        .onDisappear {
            signInTask?.cancel()
            modelRefreshTask?.cancel()
            modelRefreshTimeoutTask?.cancel()
        }
        .task(id: StatusCheck(engines: store.settings.engines, statusRevision: statusRevision)) {
            let settings = store.settings.engines
            if checkingPacks, checkedSettings == settings {
                let status = await environment.engines.status(of: .apple, settings: settings)
                guard !Task.isCancelled else { return }
                statuses[.apple] = status
                checkingPacks = false
                return
            }
            if !statuses.isEmpty {
                do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            }
            let statuses = await setup.refresh()
            guard !Task.isCancelled else { return }
            update(statuses)
            checkedSettings = settings
            if statuses.isEmpty { self.statuses[.apple] = nil }
            checkingPacks = false
        }
    }

    private var reason: String {
        switch selected {
        case .apple: UIStrings.text("Apple language packs are shared across apps. Removing one affects offline use of that language in other apps.",
                                    "Apple 语言包是全系统共用的。移除后会影响其他应用的离线翻译。")
        case .chatGPT: UIStrings.text("Sign in with your own account. Your text goes to ChatGPT.", "登录后，你要翻译的文字会发给 ChatGPT。")
        case .claudeCode: UIStrings.text("Keyling sends your text to the Claude Code app you’re signed into. Leave the path blank to find it automatically.",
                                        "原文会发给已登录的 Claude Code。路径留空，Keyling 会自动查找。")
        case .apiKey: UIStrings.text("Only use a service you trust with this key and your text. Provider charges may apply.",
                                     "服务商会收到密钥和原文，也可能收费。请只填写你信任的服务地址。")
        case .googleCloud: UIStrings.text("Keyling sends your text to Google Cloud Translation. Google Cloud rates may apply.",
                                         "原文会发给 Google Cloud Translation，可能产生费用。")
        case .gemini: UIStrings.text("Google receives your text, and charges may apply. On the free tier, people may review your text and translations to improve Google products. Don’t send sensitive text.",
                                     "原文会发给 Google，可能产生费用。使用免费额度时，Google 可能用原文和译文改进产品，也可能由人工审核。请勿发送敏感内容。")
        }
    }

    @ViewBuilder
    private var configuration: some View {
        switch selected {
        case .apple:
            AppleLanguagePacks(status: statuses[.apple], checking: checkingPacks, openOnboarding: openOnboarding) {
                checkingPacks = true
                statusRevision += 1
            }
        case .chatGPT:
            ThemedRow(statuses[.chatGPT] == nil ? UIStrings.Settings.checking :
                        (signedIn ? UIStrings.Settings.signedIn : UIStrings.Settings.notSignedIn)) {
                if accountBusy { ProgressView().controlSize(.small) }
                if let signInTask {
                    Button(UIStrings.Popover.cancel) { signInTask.cancel() }
                        .buttonStyle(SecondaryButtonStyle())
                } else {
                    Button(accountBusy ? UIStrings.Settings.working : (signedIn ? UIStrings.Settings.signOut : UIStrings.Settings.signIn)) {
                        toggleChatGPT()
                    }
                    .buttonStyle(SecondaryButtonStyle())
                    .disabled(accountBusy || statuses[.chatGPT] == nil)
                }
            }
            if accountError {
                Text(UIStrings.Settings.accountFailed).font(.system(size: Theme.FontSize.sm)).foregroundStyle(Theme.dangerText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            modelPickerSection(
                kind: .chatGPT,
                presets: ModelCatalog.chatGPTPresets,
                defaultWhenEmpty: "",
                model: $store.settings.engines.chatGPTModel,
                supportsRefresh: true,
                canRefresh: signedIn
            )
        case .apiKey:
            apiProviderRow
            field(UIStrings.Settings.baseURL, text: $store.settings.engines.apiKey.baseURL, prompt: "https://api.openai.com/v1")
                .onChange(of: store.settings.engines.apiKey.baseURL) {
                    cancelModelRefresh()
                    fetchedModels[.apiKey] = nil
                }
            modelPickerSection(
                kind: .apiKey,
                presets: ModelCatalog.matchApiProvider(baseURL: store.settings.engines.apiKey.baseURL)?.models ?? [],
                defaultWhenEmpty: "",
                model: $store.settings.engines.apiKey.model,
                supportsRefresh: true,
                canRefresh: canRefreshAPIKeyModels
            )
            secretRow(UIStrings.Settings.apiKey, text: $apiKey, stored: hasAPIKey, key: .apiKey)
            if GeminiNotice.applies(toBaseURL: store.settings.engines.apiKey.baseURL) {
                Label(UIStrings.Settings.geminiNote, systemImage: "exclamationmark.triangle")
                    .font(.system(size: Theme.FontSize.xs))
                    .foregroundStyle(Theme.warningText)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.warningSoft, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .claudeCode:
            field(UIStrings.Settings.claudePath, text: $store.settings.engines.claudeCodePath, prompt: UIStrings.Settings.claudePathPlaceholder)
            modelPickerSection(
                kind: .claudeCode,
                presets: ModelCatalog.claudeCodePresets,
                defaultWhenEmpty: "haiku",
                model: $store.settings.engines.claudeCodeModel,
                supportsRefresh: false,
                canRefresh: false
            )
        case .googleCloud:
            KeyPageLink(provider: "Google Cloud", address: "https://console.cloud.google.com/apis/credentials")
            secretRow(UIStrings.Settings.googleKey, text: $googleKey, stored: hasGoogleKey, key: .googleCloudKey)
        case .gemini:
            HStack {
                Spacer()
                KeyPageLink(provider: "Gemini", address: "https://aistudio.google.com/api-keys")
            }
            modelPickerSection(
                kind: .gemini,
                presets: ModelCatalog.geminiPresets,
                defaultWhenEmpty: ModelCatalog.defaultGeminiModel,
                model: $store.settings.engines.geminiModel,
                supportsRefresh: true,
                canRefresh: hasGeminiKey
            )
            secretRow(UIStrings.text("Gemini API key", "Gemini 密钥"), text: $geminiKey, stored: hasGeminiKey, key: .geminiKey)
            if invalidGeminiKey {
                Text(UIStrings.text("Paste just the key, without spaces or extra lines.",
                                    "请只粘贴密钥，去掉中间的空格和换行。"))
                    .font(.system(size: Theme.FontSize.sm)).foregroundStyle(Theme.dangerText)
            }
            if (statuses[.gemini] != nil && !hasGeminiKey) || !geminiKey.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Toggle(UIStrings.text("I’m 18 or older and meet the terms for professional or business use.",
                                          "我已满 18 岁，符合专业或商业用途的使用条件。"), isOn: $acceptedGeminiTerms)
                        .toggleStyle(.checkbox).tint(Theme.control)
                    Text(UIStrings.text("Only in supported regions. Paid service is required in the EEA, UK and Switzerland.",
                                        "仅限支持的地区。欧洲经济区、英国和瑞士仅限付费服务。"))
                        .foregroundStyle(Theme.mutedForeground)
                    GeminiTermsLinks()
                }
                .font(.system(size: Theme.FontSize.sm))
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func field(_ label: String, text: Binding<String>, prompt: String) -> some View {
        ThemedRow(label) {
            TextField(label, text: text, prompt: Text(prompt))
                .labelsHidden()
                .frame(width: 278)
        }
    }

    private var canRefreshAPIKeyModels: Bool {
        guard let url = ModelCatalog.validatedAPIEndpointURL(store.settings.engines.apiKey.baseURL),
              let host = url.host?.lowercased() else {
            return false
        }
        if ["localhost", "127.0.0.1", "::1"].contains(host) { return true }
        return hasAPIKey
    }

    private var apiProviderRow: some View {
        let preset = ModelCatalog.matchApiProvider(baseURL: store.settings.engines.apiKey.baseURL)
        return ThemedRow(UIStrings.Settings.providerPreset) {
            ThemedPopUp(UIStrings.Settings.providerPreset, value: preset?.name ?? UIStrings.Settings.providerCustom, selection: Binding(
                get: { ModelCatalog.matchApiProvider(baseURL: store.settings.engines.apiKey.baseURL)?.id ?? "" },
                set: { selectedID in
                    if selectedID.isEmpty {
                        if ModelCatalog.matchApiProvider(baseURL: store.settings.engines.apiKey.baseURL) != nil {
                            store.settings.engines.apiKey.baseURL = ""
                            store.settings.engines.apiKey.model = ""
                            customMode[.apiKey] = true
                            customDrafts[.apiKey] = ""
                            cancelModelRefresh()
                            fetchedModels[.apiKey] = nil
                        }
                        return
                    }
                    guard let preset = ModelCatalog.apiKeyProviderPresets.first(where: { $0.id == selectedID }) else { return }
                    store.settings.engines.apiKey.baseURL = preset.baseURL
                    let defaultModel = preset.models.first(where: { $0.isDefault })?.id ?? preset.models.first?.id ?? ""
                    store.settings.engines.apiKey.model = defaultModel
                    customMode[.apiKey] = false
                    customDrafts[.apiKey] = nil
                    cancelModelRefresh()
                    fetchedModels[.apiKey] = nil
                }
            )) {
                Text(UIStrings.Settings.providerCustom).tag("")
                ForEach(ModelCatalog.apiKeyProviderPresets, id: \.id) { preset in
                    Text(preset.name).tag(preset.id)
                }
            }
            .fixedSize()
        }
    }

    private func presetLabel(_ preset: ModelPreset) -> String {
        if preset.id.isEmpty { return UIStrings.Settings.modelAutoFastest }
        let tier: String
        switch preset.tier {
        case "fastest": tier = preset.isDefault ? UIStrings.Settings.modelTierFastestDefault : UIStrings.Settings.modelTierFastest
        case "balanced": tier = UIStrings.Settings.modelTierBalanced
        case "accurate": tier = UIStrings.Settings.modelTierAccurate
        case "lightweight": tier = UIStrings.Settings.modelTierLightweight
        default: tier = ""
        }
        return tier.isEmpty ? preset.name : "\(preset.name) · \(tier)"
    }

    private func customModelBinding(for kind: EngineKind, model: Binding<String>) -> Binding<String> {
        Binding(
            get: { customDrafts[kind] ?? model.wrappedValue },
            set: { next in
                // WHY: Keep the custom input open while clearing or editing a previously saved custom model.
                customMode[kind] = true
                customDrafts[kind] = next
                let trimmed = next.trimmingCharacters(in: .whitespacesAndNewlines)
                if model.wrappedValue != trimmed {
                    model.wrappedValue = trimmed
                }
            }
        )
    }

    private func currentModelValue(for kind: EngineKind) -> String {
        switch kind {
        case .chatGPT: return store.settings.engines.chatGPTModel.trimmingCharacters(in: .whitespacesAndNewlines)
        case .apiKey: return store.settings.engines.apiKey.model.trimmingCharacters(in: .whitespacesAndNewlines)
        case .claudeCode: return store.settings.engines.claudeCodeModel.trimmingCharacters(in: .whitespacesAndNewlines)
        case .gemini: return store.settings.engines.geminiModel.trimmingCharacters(in: .whitespacesAndNewlines)
        case .apple, .googleCloud: return ""
        }
    }

    @ViewBuilder
    private func modelPickerSection(
        kind: EngineKind,
        presets: [ModelPreset],
        defaultWhenEmpty: String,
        model: Binding<String>,
        supportsRefresh: Bool,
        canRefresh: Bool
    ) -> some View {
        let fetched = fetchedModels[kind] ?? []
        let presetIDs = Set(presets.map { $0.id.lowercased() })
        let extraFetched = fetched.filter { !presetIDs.contains($0.lowercased()) }
        let trimmed = model.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let effective = trimmed.isEmpty ? defaultWhenEmpty : trimmed
        let knownIDs = presets.map(\.id) + extraFetched
        let matchedKnown = knownIDs.first(where: { $0.caseInsensitiveCompare(effective) == .orderedSame })
        let isCustom = (customMode[kind] == true) || (matchedKnown == nil)
        let pickerTag = isCustom ? ModelCatalog.customSentinel : (matchedKnown ?? ModelCatalog.customSentinel)

        let shown = presets.first { $0.id == pickerTag }.map(presetLabel)
            ?? (pickerTag == ModelCatalog.customSentinel ? UIStrings.Settings.modelCustomOption : pickerTag)

        VStack(alignment: .leading, spacing: 6) {
            ThemedRow(UIStrings.Settings.model) {
                HStack(spacing: 6) {
                    ThemedPopUp(UIStrings.Settings.model, value: shown, selection: Binding(
                        get: { pickerTag },
                        set: { next in
                            if next == ModelCatalog.customSentinel {
                                customMode[kind] = true
                                customDrafts[kind] = trimmed
                            } else {
                                customMode[kind] = false
                                customDrafts[kind] = nil
                                model.wrappedValue = next
                            }
                        }
                    )) {
                        ForEach(presets, id: \.id) { preset in
                            Text(presetLabel(preset)).tag(preset.id)
                        }
                        ForEach(extraFetched, id: \.self) { id in
                            Text(id).tag(id)
                        }
                        Text(UIStrings.Settings.modelCustomOption).tag(ModelCatalog.customSentinel)
                    }
                    .frame(maxWidth: supportsRefresh ? 296 : 356, alignment: .trailing)

                    if supportsRefresh {
                        Button(refreshingModels ? UIStrings.Settings.refreshingModels : UIStrings.Settings.refreshModels) {
                            refreshModels(for: kind, canRefresh: canRefresh)
                        }
                        .buttonStyle(SecondaryButtonStyle())
                        .fixedSize()
                        .disabled(refreshingModels)
                    }
                }
            }

            if isCustom {
                HStack {
                    Spacer(minLength: 0)
                    TextField(UIStrings.Settings.customModelPlaceholder, text: customModelBinding(for: kind, model: model), prompt: Text(UIStrings.Settings.customModelPlaceholder))
                        .labelsHidden()
                        .frame(width: 278)
                }
            }

            if let modelRefreshFeedback {
                HStack {
                    Spacer(minLength: 0)
                    Text(modelRefreshFeedback.message)
                        .font(.system(size: Theme.FontSize.sm))
                        .foregroundStyle(modelRefreshFeedback.failed ? Theme.dangerText : (modelRefreshFeedback.succeeded ? Theme.successText : Theme.mutedForeground))
                        .frame(width: 278, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func cancelModelRefresh() {
        modelRefreshGeneration += 1
        modelRefreshTask?.cancel()
        modelRefreshTask = nil
        modelRefreshTimeoutTask?.cancel()
        modelRefreshTimeoutTask = nil
        refreshingModels = false
        modelRefreshFeedback = nil
    }

    private func refreshModels(for kind: EngineKind, canRefresh: Bool) {
        guard !refreshingModels else { return }
        guard canRefresh else {
            modelRefreshFeedback = (UIStrings.Settings.modelsFetchNeedsConfig, false, false)
            return
        }
        modelRefreshGeneration += 1
        let generation = modelRefreshGeneration
        modelRefreshTask?.cancel()
        modelRefreshTimeoutTask?.cancel()
        refreshingModels = true
        modelRefreshFeedback = nil
        let snapshot = store.settings.engines
        let initialModel = currentModelValue(for: kind)
        let initialDraft = customDrafts[kind]
        let engines = environment.engines

        // WHY: Timeout independently of shared in-flight catalog fetches so the UI always recovers at 15s.
        modelRefreshTimeoutTask = Task {
            do { try await Task.sleep(for: .seconds(15)) } catch { return }
            guard !Task.isCancelled, modelRefreshGeneration == generation, selected == kind else { return }
            modelRefreshGeneration += 1
            modelRefreshTask?.cancel()
            modelRefreshTask = nil
            modelRefreshTimeoutTask = nil
            refreshingModels = false
            modelRefreshFeedback = (UIStrings.Settings.modelsFetchFailed, true, false)
        }

        modelRefreshTask = Task {
            defer {
                if modelRefreshGeneration == generation {
                    modelRefreshTimeoutTask?.cancel()
                    modelRefreshTimeoutTask = nil
                    refreshingModels = false
                    modelRefreshTask = nil
                }
            }
            do {
                let ids = try await engines.availableModels(for: kind, settings: snapshot)
                guard !Task.isCancelled, modelRefreshGeneration == generation, selected == kind else { return }
                if ids.isEmpty {
                    fetchedModels[kind] = nil
                    modelRefreshFeedback = (UIStrings.Settings.modelsFetchEmpty, false, false)
                } else {
                    fetchedModels[kind] = ids
                    let editedDuringRefresh = currentModelValue(for: kind) != initialModel || customDrafts[kind] != initialDraft
                    if !editedDuringRefresh, !initialModel.isEmpty,
                       ids.contains(where: { $0.caseInsensitiveCompare(initialModel) == .orderedSame }) {
                        customMode[kind] = false
                        customDrafts[kind] = nil
                    }
                    modelRefreshFeedback = (UIStrings.Settings.modelsLoadedCount(ids.count), false, true)
                }
            } catch {
                guard !Task.isCancelled, modelRefreshGeneration == generation, selected == kind else { return }
                modelRefreshFeedback = (UIStrings.Settings.modelsFetchFailed, true, false)
            }
        }
    }

    @ViewBuilder
    private func statusText(_ kind: EngineKind) -> some View {
        switch statuses[kind] {
        case .ready:
            Label {
                Text(UIStrings.Settings.configured).foregroundStyle(Theme.foreground)
            } icon: {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.success)
            }
        case .needsSetup(let detail):
            Label(setupHint(kind, detail: detail), systemImage: "exclamationmark.circle")
                .foregroundStyle(Theme.warningText)
        case nil:
            HStack { ProgressView().controlSize(.small); Text(UIStrings.Settings.checking) }
                .foregroundStyle(Theme.mutedForeground)
        }
    }

    private func setupHint(_ kind: EngineKind, detail: String) -> String {
        guard UIStrings.chinese else { return detail }
        switch kind {
        case .apple: return "先安装中英文语言包。"
        case .claudeCode: return detail.contains("model") ? "请输入有效的 Claude Code 模型名称。" : "先安装并登录 Claude Code，或检查下面的路径。"
        case .chatGPT: return "登录 ChatGPT 就能开始翻译。"
        case .googleCloud: return "填入 Google Cloud Translation 密钥。"
        case .gemini: return detail.contains("model") ? "请输入有效的 Gemini 模型 ID。" : "填入你在 Google AI Studio 获取的 Gemini API 密钥。"
        case .apiKey: return detail.contains("endpoint") ? "检查一下服务地址和模型名称。" : "填入服务商 API 密钥。"
        }
    }

    private func secretRow(_ title: String, text: Binding<String>, stored: Bool, key: SecretKey) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.system(size: Theme.FontSize.base))
                Spacer(minLength: 12)
                SecureField(title, text: text, prompt: Text(UIStrings.Settings.keyPlaceholder))
                    .labelsHidden()
                    .frame(minWidth: 100, maxWidth: 190)
                    .disabled(saving == key)
                    .onChange(of: text.wrappedValue) {
                        if !text.wrappedValue.isEmpty, feedback?.key == key { feedback = nil }
                        if confirmingRemoval == key { confirmingRemoval = nil }
                    }
                Button(saving == key ? UIStrings.Settings.working : UIStrings.Settings.save) {
                    saveSecret(text.wrappedValue, key: key)
                }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(saving != nil || text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                          || (key == .geminiKey && (!acceptedGeminiTerms || invalidGeminiKey)))
                if stored {
                    Button(UIStrings.Settings.remove) { confirmingRemoval = key }
                        .buttonStyle(SecondaryButtonStyle())
                        .disabled(saving != nil || confirmingRemoval == key)
                }
            }
            if stored, confirmingRemoval == key {
                HStack(spacing: 8) {
                    Text(UIStrings.Settings.confirmRemoval)
                        .font(.system(size: Theme.FontSize.sm))
                        .foregroundStyle(Theme.dangerText)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button(UIStrings.Popover.cancel) { confirmingRemoval = nil }
                        .keyboardShortcut(.cancelAction)
                    Button(UIStrings.Settings.removeKey, role: .destructive) { saveSecret(nil, key: key) }
                        .disabled(saving != nil)
                }
                .buttonStyle(SecondaryButtonStyle())
            } else if let feedback, feedback.key == key {
                Text(feedback.message)
                    .font(.system(size: Theme.FontSize.sm))
                    .foregroundStyle(feedback.failed ? Theme.dangerText : Theme.successText)
                    .fixedSize(horizontal: false, vertical: true)
            } else if stored {
                Text(UIStrings.Settings.keyStored).font(.system(size: Theme.FontSize.sm)).foregroundStyle(Theme.mutedForeground)
            }
        }
    }

    private var setup: EngineSetup { EngineSetup(environment: environment, store: store) }

    private func saveSecret(_ value: String?, key: SecretKey) {
        guard saving == nil else { return }
        confirmingRemoval = nil
        saving = key
        feedback = nil
        Task {
            defer { saving = nil }
            do {
                let statuses = try await setup.saveSecret(value, for: key)
                switch key {
                case .apiKey:
                    apiKey = ""
                    if value == nil {
                        cancelModelRefresh()
                        fetchedModels[.apiKey] = nil
                    }
                case .googleCloudKey: googleKey = ""
                case .geminiKey:
                    geminiKey = ""
                    acceptedGeminiTerms = false
                    if value == nil {
                        cancelModelRefresh()
                        fetchedModels[.gemini] = nil
                    }
                case .chatGPTTokens: break
                }
                feedback = (key, value == nil ? UIStrings.Settings.removed : UIStrings.Settings.saved, false)
                update(statuses)
            } catch {
                feedback = (key, UIStrings.Settings.keyFailed, true)
            }
        }
    }

    private func toggleChatGPT() {
        guard !accountBusy else { return }
        accountBusy = true
        accountError = false
        let signingIn = !signedIn
        let operation = Task {
            defer {
                accountBusy = false
                signInTask = nil
                // WHY: The browser may finish sign-in just before cancellation.
                if Task.isCancelled { statusRevision += 1 }
            }
            do {
                try Task.checkCancellation()
                let statuses = try await (signingIn ? setup.signInChatGPT() : setup.signOutChatGPT())
                if !signingIn {
                    cancelModelRefresh()
                    fetchedModels[.chatGPT] = nil
                }
                update(statuses)
            } catch {
                accountError = !Task.isCancelled && selected == .chatGPT
            }
        }
        if signingIn { signInTask = operation }
    }

    private func update(_ statuses: [EngineKind: EngineStatus]) {
        guard !statuses.isEmpty else { return }
        self.statuses = statuses
        signedIn = statuses[.chatGPT] == .ready
        hasAPIKey = ((try? environment.secrets.secret(for: .apiKey)) ?? nil) != nil
        hasGoogleKey = ((try? environment.secrets.secret(for: .googleCloudKey)) ?? nil) != nil
        hasGeminiKey = ((try? environment.secrets.secret(for: .geminiKey)) ?? nil) != nil
    }
}

private struct KeyPageLink: View {
    let provider: String
    let address: String
    @ViewState private var opener = ExternalLinkOpener()

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Button {
                opener.open(address)
            } label: {
                HStack(spacing: 5) {
                    if opener.isOpening { ProgressView().controlSize(.small) }
                    Text(UIStrings.text("Get a \(provider) API key ↗", "获取 \(provider) 密钥 ↗"))
                }
            }
            .buttonStyle(.link).disabled(opener.isOpening).help(address)
            if let failed = opener.failedAddress {
                Text(UIStrings.text("Couldn’t open the browser. Copy this address:", "无法打开浏览器，请复制下方网址。"))
                    .foregroundStyle(Theme.warningText)
                Text(verbatim: failed).textSelection(.enabled)
            }
        }
        .font(.system(size: Theme.FontSize.sm))
        .fixedSize(horizontal: false, vertical: true)
        .onDisappear { opener.cancel() }
    }
}

private struct GeminiTermsLinks: View {
    private static let terms = "https://aistudio.google.com/docs/terms"
    private static let regions = "https://aistudio.google.com/docs/available-regions"
    @ViewState private var opener = ExternalLinkOpener()

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 14) {
                link(UIStrings.text("Gemini terms ↗", "Gemini 使用条款 ↗"), address: Self.terms)
                link(UIStrings.text("Available regions ↗", "支持的地区 ↗"), address: Self.regions)
            }
            if let failed = opener.failedAddress {
                Text(UIStrings.text("Couldn’t open the browser. Copy this address:", "无法打开浏览器，请复制下方网址。"))
                    .foregroundStyle(Theme.warningText)
                Text(verbatim: failed).textSelection(.enabled)
            }
        }
        .onDisappear { opener.cancel() }
    }

    private func link(_ title: String, address: String) -> some View {
        Button {
            opener.open(address)
        } label: {
            HStack(spacing: 5) {
                if opener.openingAddress == address { ProgressView().controlSize(.small) }
                Text(title)
            }
        }
        .buttonStyle(.link).disabled(opener.isOpening).help(address)
    }
}

// WHY: The Gemini data-use notice also applies to custom endpoints hosted by Google’s Gemini API.
enum GeminiNotice {
    static let host = "generativelanguage.googleapis.com"

    static func applies(toBaseURL baseURL: String) -> Bool {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let withScheme = trimmed.contains("://") ? trimmed : "https://" + trimmed
        guard let host = URLComponents(string: withScheme)?.host?.lowercased() else { return false }
        return host == Self.host || host.hasSuffix("." + Self.host)
    }
}
