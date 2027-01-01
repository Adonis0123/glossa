import Foundation
import GlossaCore
import Observation

// WHY: Never serialize secrets into preferences.
@MainActor
@Observable
final class SettingsStore {
    static let settingsKey = "settings"
    private static let reuseKey = "reuseTranslations"

    private static let copyKey = "copyCapturedImage"
    private static let copyTextKey = "copyCapturedText"
    private static let keepKey = "keepLastCapture"
    private static let recentKey = "recentCaptures"
    @ObservationIgnored var onRetentionChange: (() -> Void)?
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

    var speechVoices: [String: String] {
        didSet {
            guard oldValue != speechVoices else { return }
            defaults.set(speechVoices, forKey: "speechVoices")
            onSpeechChange?()
        }
    }
    @ObservationIgnored var onSpeechChange: (() -> Void)?

    var imageViewMode: ImageViewMode {
        didSet { defaults.set(imageViewMode.rawValue, forKey: "imageViewMode") }
    }

    var popoverTextSize: ReadingSize {
        didSet {
            if !installationOnly { defaults.set(popoverTextSize.percent, forKey: "popoverTextSize") }
        }
    }

    var imageTextSize: ReadingSize {
        didSet { defaults.set(imageTextSize.percent, forKey: "imageTextSize") }
    }

    var copiesCaptures: Bool {
        didSet { defaults.set(copiesCaptures, forKey: Self.copyKey) }
    }

    var copiesCapturedText: Bool {
        didSet { defaults.set(copiesCapturedText, forKey: Self.copyTextKey) }
    }

    var keepsLastCapture: Bool { recentCaptures != .off }
    var recentCaptures: RecentCaptures {
        didSet {
            guard recentCaptures != oldValue else { return }
            defaults.set(recentCaptures.rawValue, forKey: Self.recentKey)
            // WHY: An older build reads only this switch. Turning captures off must survive a rollback.
            defaults.set(keepsLastCapture, forKey: Self.keepKey)
            onRetentionChange?()
            onResetRecognition?(reusesTranslations && keepsLastCapture)
            onShortcutChange?()
        }
    }
    @ObservationIgnored var onShortcutChange: (() -> Void)?

    var saveFolder: URL {
        let path = settings.capture.saveFolder
        return path.isEmpty ? .picturesDirectory : URL(filePath: path, directoryHint: .isDirectory)
    }

    var listeningKeys: HotkeyMap {
        var keys = settings.triggers
        if !keepsLastCapture { keys[.reopen] = nil }
        if !settings.clipboard.isOn { keys[.clipboard] = nil }
        return keys
    }

    var reusesTranslations: Bool {
        didSet {
            guard oldValue != reusesTranslations else { return }
            defaults.set(reusesTranslations, forKey: Self.reuseKey)
            invalidateTranslations()
        }
    }
    // WHY: The original F5/F6 migration flag does not guarantee the shortcuts were saved.
    static let movedToFunctionKeysKey = "movedKeysToF5F6.v2"
    static let movedReplaceKeyKey = "movedReplaceKeyToF8"
    static let onboardedKey = "didShowOnboarding"
    static let choseEngineKey = "didChooseEngine"

    var settings: Settings {
        didSet {
            guard settings != oldValue else { return }
            if settings.engines != oldValue.engines { invalidateTranslations() }
            if settings.speech != oldValue.speech { onSpeechChange?() }
            if settings.triggers != oldValue.triggers {
                for key in [Self.movedToFunctionKeysKey, Self.movedReplaceKeyKey] { defaults.set(true, forKey: key) }
            }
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
        if let storedTheme = defaults.string(forKey: Self.themeKey) {
            if let validTheme = ColorTheme(rawValue: storedTheme) {
                colorTheme = validTheme
            } else if let migrated = ColorTheme.migrated(from: storedTheme) {
                colorTheme = migrated
                if !installationOnly { defaults.set(migrated.rawValue, forKey: Self.themeKey) }
            } else {
                colorTheme = .default
                if !installationOnly { defaults.set(ColorTheme.default.rawValue, forKey: Self.themeKey) }
            }
        } else {
            colorTheme = .default
        }
        interfaceLanguage = defaults.string(forKey: "interfaceLanguage").flatMap(InterfaceLanguage.init(rawValue:)) ?? .system
        #if DEBUG
        if let value = PreviewSnapshots.activeLanguage,
           let preview = InterfaceLanguage(rawValue: value) { interfaceLanguage = preview }
        #endif
        speechVoices = defaults.dictionary(forKey: "speechVoices") as? [String: String] ?? [:]
        imageViewMode = defaults.string(forKey: "imageViewMode").flatMap(ImageViewMode.init(rawValue:)) ?? .compare
        popoverTextSize = ReadingSize(percent: defaults.integer(forKey: "popoverTextSize"))
        imageTextSize = ReadingSize(percent: defaults.integer(forKey: "imageTextSize"))
        copiesCaptures = defaults.object(forKey: Self.copyKey) as? Bool ?? true
        copiesCapturedText = defaults.bool(forKey: Self.copyTextKey)
        // WHY: An earlier choice to keep nothing wins, including one made in an older build after a rollback.
        recentCaptures = defaults.object(forKey: Self.keepKey) as? Bool == false ? .off
            : (defaults.object(forKey: Self.recentKey) as? Int).flatMap(RecentCaptures.init(rawValue:)) ?? .ten
        ignoredConflicts = Set(defaults.stringArray(forKey: "ignoredShortcutConflicts") ?? [])
        reusesTranslations = defaults.object(forKey: Self.reuseKey) as? Bool ?? true
        // WHY: The installer shares the installed app’s preferences. Only the installed copy may migrate them.
        if installationOnly {
            settings = Settings()
            return
        }
        settings = Self.load(from: defaults)
        // WHY: A migration held only in memory is lost at the next launch.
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
        onSpeechChange?()
        lastCheck = nil
    }

    // WHY: Holds which shortcut conflicts the owner chose to live with. Kept apart from the settings, because it says nothing about the shortcuts themselves.
    var ignoredConflicts: Set<String> = [] {
        didSet { if !installationOnly { defaults.set(ignoredConflicts.sorted(), forKey: "ignoredShortcutConflicts") } }
    }

    // WHY: What to tell about each key in use, without what the owner already dismissed.
    func shortcutConflicts() -> [KeyChord: ShortcutConflict] {
        ShortcutConflict.all(in: settings.triggers.assigned).filter { !ignoredConflicts.contains($0.value.id(on: $0.key)) }
    }

    // WHY: For actions that name the engine before they send anything. Unlike the list below it does not go stale after a few seconds.
    private(set) var readyAI: EngineKind?

    var recentlyReady: [EngineKind]? {
        guard let lastCheck, lastCheck.at.duration(to: .now) < .seconds(5) else { return nil }
        return lastCheck.ready
    }

    func chooseEngine(_ kind: EngineKind) {
        // WHY: Older builds use this flag to protect a manual choice after a rollback.
        defaults.set(true, forKey: Self.choseEngineKey)
        settings.engines.preferred = kind
    }

    // WHY: Making an engine available does not authorise sending text to it.
    func noteEngineStatuses(_ statuses: [EngineKind: EngineStatus]) {
        lastCheck = (.now, EngineKind.allCases.filter { statuses[$0] == .ready })
        readyAI = lastCheck?.ready.first(where: \.isAI)
    }

    static func load(from defaults: UserDefaults, migrate: Bool = true) -> Settings {
        guard let data = defaults.data(forKey: settingsKey),
              var settings = try? JSONDecoder().decode(Settings.self, from: data)
        else { return Settings() }
        guard migrate else { return settings }
        // WHY: Only readyAIEngines documents an automatic choice. Preserve explicit and unknown preferences.
        let preferred = settings.engines.preferred
        if preferred.isAI, !defaults.bool(forKey: Self.choseEngineKey),
           defaults.stringArray(forKey: "readyAIEngines")?.contains(preferred.rawValue) == true {
            settings.engines.preferred = .apple
        }
        var keys = settings.triggers
        if !defaults.bool(forKey: Self.movedToFunctionKeysKey) {
            defaults.set(true, forKey: Self.movedToFunctionKeysKey)
            if let primary = keys[.primary], [.plainT, .f6].contains(primary), !keys.assigned.contains(.f4) {
                keys[.primary] = .f4
            }
            if keys[.image] == .optionShiftT, !keys.assigned.contains(.f6) {
                keys[.image] = .f6
            }
        }
        // WHY: Version 0.9.0 saved Option-F5 for everyone. Whoever picks it again after this move keeps it.
        if !defaults.bool(forKey: Self.movedReplaceKeyKey) {
            defaults.set(true, forKey: Self.movedReplaceKeyKey)
            if keys[.replace] == .optionF5, !keys.assigned.contains(.f8) { keys[.replace] = .f8 }
        }
        // WHY: One more candidate than the number of potentially occupied keys.
        let spares = [0x65, 0x6D, 0x67, 0x6F].map { KeyChord(keyCode: $0) }
        if let image = keys[.image], image == keys[.anywhere],
           let free = ([.f6, .optionShiftT, .f4, .optionT, .shiftF6, .shiftF4, .f8] + spares).first(where: {
               !keys.assigned.contains($0)
           }) {
            keys[.image] = free
        }
        if let primary = keys[.primary], primary == keys[.anywhere] || primary == keys[.image],
           let free = ([.f4, .optionT, .optionShiftT, .f6, .shiftF6, .shiftF4, .f8] + spares).first(where: {
               !keys.assigned.contains($0)
           }) {
            keys[.primary] = free
        }
        settings.triggers = keys
        return settings
    }

    func updateAnnotateStyles(_ styles: AnnotateStylePreferences) {
        guard !installationOnly, settings.capture.annotateStyles != styles else { return }
        settings.capture.annotateStyles = styles
    }

    private func save() {
        guard !installationOnly, let data = try? JSONEncoder().encode(settings) else { return }
        defaults.set(data, forKey: Self.settingsKey)
    }
}
