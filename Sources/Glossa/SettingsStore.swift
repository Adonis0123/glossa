import Foundation
import GlossaCore
import Observation

/// Loads and saves `Settings` as JSON in UserDefaults. Secrets never go here.
@MainActor
@Observable
final class SettingsStore {
    static let settingsKey = "settings"
    private static let reuseKey = "reuseTranslations"

    private static let copyKey = "copyCapturedImage"
    private static let copyTextKey = "copyCapturedText"
    private static let keepKey = "keepLastCapture"
    @ObservationIgnored var onForgetCapture: (() -> Void)?
    @ObservationIgnored var onResetRecognition: ((Bool) -> Void)? {
        didSet { onResetRecognition?(reusesTranslations && keepsLastCapture) }
    }

    private static let themeKey = "colorTheme"
    @ObservationIgnored var onThemeChange: ((ColorTheme) -> Void)?
    var colorTheme: ColorTheme {
        didSet {
            guard oldValue != colorTheme else { return }
            defaults.set(colorTheme.rawValue, forKey: Self.themeKey)
            onThemeChange?(colorTheme)
        }
    }

    @ObservationIgnored var onLanguageChange: ((InterfaceLanguage) -> Void)?
    var interfaceLanguage: InterfaceLanguage {
        didSet {
            guard oldValue != interfaceLanguage else { return }
            if !installationOnly { defaults.set(interfaceLanguage.rawValue, forKey: "interfaceLanguage") }
            onLanguageChange?(interfaceLanguage)
        }
    }

    var imageViewMode: ImageViewMode {
        didSet { defaults.set(imageViewMode.rawValue, forKey: "imageViewMode") }
    }

    var copiesCaptures: Bool {
        didSet { defaults.set(copiesCaptures, forKey: Self.copyKey) }
    }

    var copiesCapturedText: Bool {
        didSet { defaults.set(copiesCapturedText, forKey: Self.copyTextKey) }
    }

    var keepsLastCapture: Bool {
        didSet {
            guard keepsLastCapture != oldValue else { return }
            defaults.set(keepsLastCapture, forKey: Self.keepKey)
            if !keepsLastCapture { onForgetCapture?() }
            onResetRecognition?(reusesTranslations && keepsLastCapture)
            onShortcutChange?()
        }
    }
    @ObservationIgnored var onShortcutChange: (() -> Void)?

    var listeningKeys: TriggerKeys {
        var keys = settings.triggers
        if !keepsLastCapture { keys.reopen = nil }
        return keys
    }

    var reusesTranslations: Bool {
        didSet {
            guard oldValue != reusesTranslations else { return }
            defaults.set(reusesTranslations, forKey: Self.reuseKey)
            invalidateTranslations()
        }
    }
    /// v2: the first F5/F6 move (`movedKeysToF5F6`) only changed memory and never saved, so it runs again.
    static let movedToFunctionKeysKey = "movedKeysToF5F6.v2"
    static let onboardedKey = "didShowOnboarding"
    static let choseEngineKey = "didChooseEngine"

    var settings: Settings {
        didSet {
            guard settings != oldValue else { return }
            if settings.engines != oldValue.engines { invalidateTranslations() }
            if settings.triggers != oldValue.triggers { defaults.set(true, forKey: Self.movedToFunctionKeysKey) }
            save()
            onChange?(oldValue, settings)
        }
    }

    @ObservationIgnored private(set) var translations = TranslationCache()
    @ObservationIgnored private var lastCheck: (at: ContinuousClock.Instant, ready: [EngineKind])?
    @ObservationIgnored var onChange: ((Settings, Settings) -> Void)?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let installationOnly: Bool

    init(defaults: UserDefaults = .standard, installationOnly: Bool = LaunchContext.needsInstallation) {
        self.defaults = defaults
        self.installationOnly = installationOnly
        colorTheme = defaults.string(forKey: Self.themeKey).flatMap(ColorTheme.init(rawValue:)) ?? .indigo
        interfaceLanguage = defaults.string(forKey: "interfaceLanguage").flatMap(InterfaceLanguage.init(rawValue:)) ?? .system
        #if DEBUG
        if let value = PreviewSnapshots.activeLanguage,
           let preview = InterfaceLanguage(rawValue: value) { interfaceLanguage = preview }
        #endif
        imageViewMode = defaults.string(forKey: "imageViewMode").flatMap(ImageViewMode.init(rawValue:)) ?? .compare
        copiesCaptures = defaults.object(forKey: Self.copyKey) as? Bool ?? true
        copiesCapturedText = defaults.bool(forKey: Self.copyTextKey)
        keepsLastCapture = defaults.object(forKey: Self.keepKey) as? Bool ?? true
        reusesTranslations = defaults.object(forKey: Self.reuseKey) as? Bool ?? true
        // The installer shares the installed app’s preferences. Only the installed copy may migrate them.
        if installationOnly {
            settings = Settings()
            return
        }
        settings = Self.load(from: defaults)
        // Write migrations back at once: a one-time move that only lives in memory is lost on the next launch.
        if defaults.data(forKey: Self.settingsKey) != nil, Self.load(from: defaults, migrate: false) != settings { save() }
    }

    var hasShownOnboarding: Bool {
        get { defaults.bool(forKey: Self.onboardedKey) }
        set { defaults.set(newValue, forKey: Self.onboardedKey) }
    }

    func invalidateTranslations() {
        onResetRecognition?(reusesTranslations && keepsLastCapture)
        translations.retire()
        translations = TranslationCache()
        lastCheck = nil
    }

    /// Limit background readiness checks while the user moves between words.
    var recentlyReady: [EngineKind]? {
        guard let lastCheck, lastCheck.at.duration(to: .now) < .seconds(5) else { return nil }
        return lastCheck.ready
    }

    func chooseEngine(_ kind: EngineKind) {
        // Older builds use this flag to protect a manual choice after a rollback.
        defaults.set(true, forKey: Self.choseEngineKey)
        settings.engines.preferred = kind
    }

    /// Making an engine available does not authorise sending text to it.
    func noteEngineStatuses(_ statuses: [EngineKind: EngineStatus]) {
        lastCheck = (.now, EngineKind.allCases.filter { statuses[$0] == .ready })
    }

    static func load(from defaults: UserDefaults, migrate: Bool = true) -> Settings {
        guard let data = defaults.data(forKey: settingsKey),
              var settings = try? JSONDecoder().decode(Settings.self, from: data)
        else { return Settings() }
        guard migrate else { return settings }
        // Earlier builds recorded auto-promoted providers in readyAIEngines.
        // Only undo a known automatic choice. Preserve explicit and unknown preferences.
        let preferred = settings.engines.preferred
        if preferred.isAI, !defaults.bool(forKey: Self.choseEngineKey),
           defaults.stringArray(forKey: "readyAIEngines")?.contains(preferred.rawValue) == true {
            settings.engines.preferred = .apple
        }
        var keys = settings.triggers
        // An older default may move only when its destination is still free.
        if !defaults.bool(forKey: Self.movedToFunctionKeysKey) {
            defaults.set(true, forKey: Self.movedToFunctionKeysKey)
            if let primary = keys.primary, [.plainT, .f6].contains(primary), !keys.assigned.contains(.f5) {
                keys.primary = .f5
            }
            if keys.image == .optionShiftT, !keys.assigned.contains(.f6) {
                keys.image = .f6
            }
        }
        // One more candidate than the number of potentially occupied keys.
        if let image = keys.image, image == keys.anywhere,
           let free = [KeyChord.f6, .optionShiftT, .f5, .optionT, .shiftF6, .shiftF5].first(where: {
               !keys.assigned.contains($0)
           }) {
            keys.image = free
        }
        if let primary = keys.primary, primary == keys.anywhere || primary == keys.image,
           let free = [KeyChord.f5, .optionT, .optionShiftT, .f6, .shiftF6, .shiftF5].first(where: {
               !keys.assigned.contains($0)
           }) {
            keys.primary = free
        }
        settings.triggers = keys
        return settings
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        defaults.set(data, forKey: Self.settingsKey)
    }
}
