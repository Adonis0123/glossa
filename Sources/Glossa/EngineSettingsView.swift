import GlossaCore
import SwiftUI

struct EngineSettingsView: View {
    @Bindable var store: SettingsStore
    let environment: AppEnvironment
    var openOnboarding: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @ViewState private var selection: EngineKind?
    @ViewState private var statuses: [EngineKind: EngineStatus] = [:]
    @ViewState private var checkedSettings: EngineSettings?
    @ViewState private var packRevision = 0
    @ViewState private var checkingPacks = true
    @ViewState private var signedIn = false
    @ViewState private var apiKey = ""
    @ViewState private var googleKey = ""
    // "Stored" means anything is stored, even a blank key saved by an older build:
    // that keeps the Remove button available while the engine status says it needs setup.
    @ViewState private var hasAPIKey = false
    @ViewState private var hasGoogleKey = false
    @ViewState private var accountBusy = false
    @ViewState private var accountError = false
    @ViewState private var saving: SecretKey?
    @ViewState private var confirmingRemoval: SecretKey?
    @ViewState private var feedback: (key: SecretKey, message: String, failed: Bool)?

    private var selected: EngineKind { selection ?? store.settings.engines.preferred }

    private struct StatusCheck: Equatable {
        let engines: EngineSettings
        let packRevision: Int
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ThemedSection {
                HStack {
                    Picker(UIStrings.text("Configure", "配置引擎"), selection: Binding(
                        get: { selected }, set: { selection = $0; confirmingRemoval = nil })) {
                        ForEach(EngineKind.allCases, id: \.self) { engine in
                            Text(UIStrings.Engines.name(engine)).tag(engine)
                        }
                    }
                    .labelsHidden()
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
                            .disabled(statuses[selected] != .ready || (selected == .apple && checkingPacks))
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
        }
        .animation(reducedMotion ? nil : Theme.Motion.feedback, value: selected)
        .animation(reducedMotion ? nil : Theme.Motion.touch, value: store.settings.engines.preferred)
        .task(id: StatusCheck(engines: store.settings.engines, packRevision: packRevision)) {
            let settings = store.settings.engines
            // A manual pack refresh only needs the local Apple status.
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
        case .chatGPT: UIStrings.text("Sign in with your own account. Text is sent to ChatGPT.", "请登录自己的账号。待翻译文字会发给 ChatGPT。")
        case .claudeCode: UIStrings.text("Glossa sends text to your signed-in Claude Code app for translation. Leave the path blank to detect it automatically.",
                                        "通过已登录的 Claude Code 发送待译文字。路径留空时自动查找。")
        case .apiKey: UIStrings.text("Only use a service you trust with this key and your text. Provider charges may apply.",
                                     "请仅使用你信任的服务来接收密钥和待译文字。服务商可能会收费。")
        case .googleCloud: UIStrings.text("Text is sent to Google Cloud Translation. Google Cloud rates may apply.",
                                         "待翻译文字会发给 Google Cloud Translation。Google Cloud 可能会计费。")
        }
    }

    @ViewBuilder
    private var configuration: some View {
        switch selected {
        case .apple:
            AppleLanguagePacks(status: statuses[.apple], checking: checkingPacks, openOnboarding: openOnboarding) {
                checkingPacks = true
                packRevision += 1
            }
        case .chatGPT:
            ThemedRow(statuses[.chatGPT] == nil ? UIStrings.Settings.checking :
                        (signedIn ? UIStrings.Settings.signedIn : UIStrings.Settings.notSignedIn)) {
                if accountBusy { ProgressView().controlSize(.small) }
                Button(accountBusy ? UIStrings.Settings.working : (signedIn ? UIStrings.Settings.signOut : UIStrings.Settings.signIn)) {
                    toggleChatGPT()
                }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(accountBusy || statuses[.chatGPT] == nil)
            }
            if accountError {
                Text(UIStrings.Settings.accountFailed).font(.system(size: Theme.FontSize.sm)).foregroundStyle(Theme.dangerText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            field(UIStrings.Settings.model, text: $store.settings.engines.chatGPTModel, prompt: UIStrings.Settings.modelPlaceholder)
        case .apiKey:
            field(UIStrings.Settings.baseURL, text: $store.settings.engines.apiKey.baseURL, prompt: "https://api.openai.com/v1")
            field(UIStrings.Settings.model, text: $store.settings.engines.apiKey.model, prompt: UIStrings.Settings.modelPlaceholder)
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
            field(UIStrings.Settings.model, text: $store.settings.engines.claudeCodeModel, prompt: UIStrings.Settings.modelPlaceholder)
        case .googleCloud:
            secretRow(UIStrings.Settings.googleKey, text: $googleKey, stored: hasGoogleKey, key: .googleCloudKey)
        }
    }

    private func field(_ label: String, text: Binding<String>, prompt: String) -> some View {
        ThemedRow(label) {
            TextField(label, text: text, prompt: Text(prompt))
                .labelsHidden()
                .frame(width: 278)
        }
    }

    @ViewBuilder
    private func statusText(_ kind: EngineKind) -> some View {
        switch statuses[kind] {
        case .ready:
            Label {
                Text(UIStrings.Settings.ready).foregroundStyle(Theme.foreground)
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
        case .apple: return "请安装中英文语言包。"
        case .claudeCode: return "请安装并登录 Claude Code，或检查下方路径。"
        case .chatGPT: return "登录 ChatGPT 后即可翻译。"
        case .googleCloud: return "请输入 Google Cloud Translation 密钥。"
        case .apiKey: return detail.contains("endpoint") ? "请检查服务地址与模型名称。" : "请输入服务商 API 密钥。"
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
                .disabled(saving != nil || text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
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
                if key == .apiKey { apiKey = "" } else { googleKey = "" }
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
        Task {
            defer { accountBusy = false }
            do {
                let statuses = try await (signedIn ? setup.signOutChatGPT() : setup.signInChatGPT())
                update(statuses)
            } catch {
                accountError = true
            }
        }
    }

    private func update(_ statuses: [EngineKind: EngineStatus]) {
        guard !statuses.isEmpty else { return }
        self.statuses = statuses
        signedIn = statuses[.chatGPT] == .ready
        hasAPIKey = ((try? environment.secrets.secret(for: .apiKey)) ?? nil) != nil
        hasGoogleKey = ((try? environment.secrets.secret(for: .googleCloudKey)) ?? nil) != nil
    }
}

/// Gemini's free tier lets Google use requests to improve its products, so the API key
/// engine warns about it only when it points at Google's Gemini endpoint.
enum GeminiNotice {
    static let host = "generativelanguage.googleapis.com"

    static func applies(toBaseURL baseURL: String) -> Bool {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let withScheme = trimmed.contains("://") ? trimmed : "https://" + trimmed
        guard let host = URLComponents(string: withScheme)?.host?.lowercased() else { return false }
        return host == Self.host || host.hasSuffix("." + Self.host)
    }
}
