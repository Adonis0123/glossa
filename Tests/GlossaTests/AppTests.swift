import AppKit
import CoreGraphics
import Foundation
import GlossaCore
import Synchronization
import Testing
@testable import Glossa

// MARK: - PopoverModel

private let hover = SourceText(text: "The quick brown fox jumps.", origin: .hover)

private func begun() -> PopoverModel {
    var model = PopoverModel()
    _ = model.send(.capturing)
    _ = model.send(.begin(hover, target: nil, engine: .claudeCode, recents: ["zh-Hans", "en"]))
    return model
}

@Test func fallbackClearsTextAndShowsNote() {
    var model = begun()
    let generation = model.generation
    _ = model.send(.event(.started(.claudeCode), generation: generation))
    _ = model.send(.event(.piece("partial"), generation: generation))
    #expect(model.phase == .streaming && model.translation == "partial")
    _ = model.send(.event(.fellBack(from: .claudeCode, to: .apple, reason: .timeout), generation: generation))
    #expect(model.translation.isEmpty)
    #expect(model.answeringEngine == .apple)
    #expect(model.activeEngine == .apple)
    #expect(model.requestedEngine == .claudeCode)
    _ = model.send(.event(.piece("苹果"), generation: generation))
    #expect(model.translation == "苹果")
    #expect(model.fallbackNote != nil)
    _ = model.send(.finished(generation: generation))
    #expect(model.phase == .done)
}

@Test func engineErrorsMapToActionableProblems() {
    let japanese = LanguagePair(source: "ja", target: "zh-Hans")
    #expect(PopoverProblem(EngineError.languagePackMissing(source: "ja", target: "zh")) == .languagePackMissing(japanese))
    #expect(PopoverProblem.languagePackMissing(japanese).remedy == .openLanguagePackOnboarding(japanese))
    #expect(ApplePackStatus(.needsSetup("missing"), checking: true) == .checking)
    #expect(ApplePackStatus(.needsSetup("missing"), checking: false) == .needsDownload)
    #expect(ApplePackStatus(.ready, checking: false) == .installed)
    #expect(PopoverProblem(EngineError.notConfigured("Sign in with ChatGPT")) == .engineNotSetUp("Sign in with ChatGPT"))
    #expect(PopoverProblem(EngineError.unauthorized).remedy == .openEngineSettings)
    #expect(PopoverProblem(EngineError.timeout).remedy == .retry)
    #expect(PopoverProblem(CaptureError.permissionDenied(.screenRecording)) == .permissionMissing(.screenRecording))

    var model = begun()
    let generation = model.generation
    #expect(model.send(.failed(.languagePackMissing(japanese), generation: generation)) == [.cancel])
    #expect(model.phase == .problem(.languagePackMissing(japanese)))
    _ = model.send(.event(.piece("late"), generation: generation))
    #expect(model.phase == .problem(.languagePackMissing(japanese)))
    #expect(model.send(.retry).count == 1)
}

@Test func retranslatingWithAnotherLanguageIgnoresTheOldTranslation() {
    var model = begun()
    let old = model.generation
    _ = model.send(.event(.piece("旧"), generation: old))
    let effects = model.send(.pickTarget("ja"))
    #expect(model.generation != old)
    #expect(model.translation.isEmpty)
    #expect(effects == [
        .saveRecents(["ja", "zh-Hans", "en"]),
        .translate(TranslationRequest(text: hover.text, target: Locale.Language(identifier: "ja")), engine: .claudeCode, generation: model.generation),
    ])
    _ = model.send(.event(.piece("late piece from the old engine"), generation: old))
    _ = model.send(.finished(generation: old))
    #expect(model.translation.isEmpty)
    #expect(model.phase == .loading)
    let current = model.generation
    #expect(model.send(.close) == [.cancel])
    _ = model.send(.event(.piece("late after close"), generation: current))
    #expect(!model.isVisible && model.translation.isEmpty)
}

// MARK: - Trigger flow

private final class Calls: Sendable {
    private let names = Mutex<[String]>([])
    func record(_ name: String) { names.withLock { $0.append(name) } }
    var all: [String] { names.withLock { $0 } }
}

private struct FakeSelection: SelectionReading {
    let text: SourceText?
    let calls: Calls
    func selectedText() async throws -> SourceText? {
        calls.record("selection")
        return text
    }
}

private struct FakePointer: PointerTextReading {
    let calls: Calls
    func sourceText(at point: CGPoint) async throws -> SourceText {
        calls.record("pointer")
        return SourceText(text: "Hovered sentence.", origin: .hover, focusRange: nil)
    }
}

private struct EchoEngine: TranslationEngine {
    let kind: EngineKind
    let calls: Calls
    var displayName: String { kind.rawValue }
    func translate(_ request: TranslationRequest) -> AsyncThrowingStream<String, Error> {
        calls.record("engine:\(kind.rawValue):\(request.target.minimalIdentifier)")
        return AsyncThrowingStream { continuation in
            continuation.yield("\(kind.rawValue):")
            continuation.yield(request.text)
            continuation.finish()
        }
    }
}

private struct FakeProvider: EngineProviding {
    let calls: Calls
    func engine(_ kind: EngineKind, settings: EngineSettings) -> any TranslationEngine { EchoEngine(kind: kind, calls: calls) }
    func status(of kind: EngineKind, settings: EngineSettings) async -> EngineStatus { kind == .apple ? .ready : .needsSetup("no") }
}

@MainActor
private func makeController(selection: SourceText?, calls: Calls) -> (TranslationController, () -> Void) {
    let suite = "glossa-tests-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    var environment = AppEnvironment.stubbed()
    environment.selection = FakeSelection(text: selection, calls: calls)
    environment.pointerText = FakePointer(calls: calls)
    environment.engines = FakeProvider(calls: calls)
    let store = SettingsStore(defaults: defaults)
    store.settings.engines.preferred = .apple
    return (TranslationController(environment: environment, store: store), { defaults.removePersistentDomain(forName: suite) })
}

@MainActor
private func waitUntilDone(_ controller: TranslationController) async {
    for _ in 0..<200 where controller.model.phase != .done {
        try? await Task.sleep(for: .milliseconds(10))
    }
}

@MainActor
@Test func triggerPrefersSelectionOverHover() async {
    let calls = Calls()
    let (controller, cleanUp) = makeController(selection: SourceText(text: "Selected words.", origin: .selection), calls: calls)
    defer { cleanUp() }
    var presented: CGPoint?
    controller.present = { presented = $0 }

    controller.translate(at: CGPoint(x: 10, y: 20))
    await waitUntilDone(controller)

    #expect(presented == CGPoint(x: 10, y: 20))
    #expect(controller.model.source?.origin == .selection)
    #expect(controller.model.translation == "apple:Selected words.")
    #expect(!calls.all.contains("pointer"))
    controller.send(.pickEngine(.claudeCode))
    await waitUntilDone(controller)
    #expect(controller.model.translation == "claudeCode:Selected words.")
}

@MainActor
@Test func triggerFallsBackToHoverWithoutSelection() async {
    let calls = Calls()
    let (controller, cleanUp) = makeController(selection: nil, calls: calls)
    defer { cleanUp() }

    controller.translate(at: .zero)
    await waitUntilDone(controller)

    #expect(calls.all.prefix(2) == ["selection", "pointer"])
    #expect(controller.model.source?.origin == .hover)
    #expect(controller.model.translation == "apple:Hovered sentence.")
}

@MainActor
@Test func onlyGoogleCloudUsesAppleAsAnAutomaticFallback() {
    let calls = Calls()
    let (controller, cleanUp) = makeController(selection: nil, calls: calls)
    defer { cleanUp() }
    for kind in EngineKind.allCases {
        let translator = controller.makeTranslator(kind)
        #expect(translator.primary.kind == kind)
        #expect(translator.fallback?.kind == (kind == .googleCloud ? .apple : nil))
    }
}

// MARK: - Settings

@MainActor
@Test func installerLanguageIsTemporaryAndSettingsMigrationWaitsForInstallation() throws {
    let name = "glossa-tests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    var old = Settings()
    old.triggers.primary = .optionT
    old.triggers.image = .optionShiftT
    let original = try JSONEncoder().encode(old)
    defaults.set(original, forKey: SettingsStore.settingsKey)
    defaults.set("en", forKey: "interfaceLanguage")
    let before = defaults.persistentDomain(forName: name) as NSDictionary?
    let installer = SettingsStore(defaults: defaults, installationOnly: true)
    var displayed: InterfaceLanguage?
    installer.onLanguageChange = { displayed = $0 }
    installer.interfaceLanguage = .simplifiedChinese
    #expect(displayed == .simplifiedChinese)
    #expect(defaults.persistentDomain(forName: name) as NSDictionary? == before)

    let installed = SettingsStore(defaults: defaults, installationOnly: false)
    #expect(installed.interfaceLanguage == .english)
    #expect(installed.settings.triggers.primary == .optionT)
    #expect(installed.settings.triggers.image == .f6)
    #expect(defaults.data(forKey: SettingsStore.settingsKey) != original)
}

@MainActor
@Test func inputShortcutIsReservedDuringFunctionKeyMigration() throws {
    let name = "glossa-tests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    var old = Settings()
    old.triggers.primary = .plainT
    old.triggers.image = .optionShiftT
    old.triggers.input = .f5
    defaults.set(try JSONEncoder().encode(old), forKey: SettingsStore.settingsKey)
    let migrated = SettingsStore(defaults: defaults).settings.triggers
    #expect(migrated.primary == .plainT && migrated.input == .f5)
    #expect(migrated.image == .f6)
    #expect(KeyRecorder.accept(.f5, taken: migrated.assigned) == nil)

    old.triggers.anywhere = .optionT
    old.triggers.primary = .optionT
    old.triggers.image = .f6
    old.triggers.reopen = .optionShiftT
    defaults.set(try JSONEncoder().encode(old), forKey: SettingsStore.settingsKey)
    let repaired = SettingsStore(defaults: defaults).settings.triggers
    #expect(repaired.input == .f5 && repaired.primary == .shiftF5)
    #expect(Set(repaired.assigned).count == 6)
    #expect(KeyRecorder.accept(KeyChord(keyCode: 36), taken: []) == nil)
}

@MainActor
@Test func upgradingShortcutsProtectsExistingAssignments() throws {
    let name = "glossa-tests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    var old = Settings()
    old.triggers.primary = .plainT
    old.triggers.anywhere = .f5
    old.triggers.image = .optionShiftT
    old.triggers.reopen = .f6
    defaults.set(try JSONEncoder().encode(old), forKey: SettingsStore.settingsKey)
    let migrated = SettingsStore(defaults: defaults).settings.triggers
    #expect(migrated == old.triggers)

    old.triggers.primary = .f5
    old.triggers.image = .f5
    old.triggers.reopen = .f7
    defaults.set(try JSONEncoder().encode(old), forKey: SettingsStore.settingsKey)
    let fixed = SettingsStore(defaults: defaults).settings.triggers
    let keys = [fixed.primary, fixed.anywhere, fixed.image, fixed.reopen, fixed.selectText, fixed.input].compactMap { $0 }
    #expect(Set(keys).count == 6)
    #expect(fixed.reopen == .f7)
    #expect(SettingsStore.load(from: defaults, migrate: false).triggers == fixed)
}

@MainActor
@Test func changingThemePreservesTheDefaultEngineAcrossRelaunches() throws {
    let name = "glossa-tests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let store = SettingsStore(defaults: defaults)
    let controller = TranslationController(environment: AppEnvironment.stubbed(), store: store)
    controller.makeDefault(.claudeCode)
    #expect(controller.defaultEngine == .claudeCode)
    #expect(defaults.bool(forKey: SettingsStore.choseEngineKey))
    store.noteEngineStatuses([.chatGPT: .ready, .claudeCode: .ready])
    store.colorTheme = .teal
    let relaunched = SettingsStore(defaults: defaults)
    #expect(relaunched.colorTheme == .teal)
    #expect(relaunched.settings.engines.preferred == .claudeCode)
}

@MainActor @Test func aMenuSelectionNeverTranslatesTheStatusBarOnAnEmptySelection() async {
    let calls = Calls()
    let (controller, cleanUp) = makeController(selection: nil, calls: calls)
    defer { cleanUp() }
    controller.translate(at: .zero, selectionOnly: true)
    await controller.task?.value
    #expect(!calls.all.contains("pointer"))
    #expect(controller.model.phase == .noText)
}

@MainActor @Test func disabledKeysAreNotRepopulatedOnRelaunchOrMigration() throws {
    let name = "test.keys.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let store = SettingsStore(defaults: defaults)
    store.settings.triggers = .unassigned
    let reloaded = SettingsStore(defaults: defaults)
    #expect(reloaded.listeningKeys.isEmpty)
    reloaded.settings.triggers.image = .optionShiftT
    let restored = SettingsStore(defaults: defaults)
    #expect(restored.settings.triggers.primary == nil)
    #expect(restored.settings.triggers.image == .optionShiftT)
    #expect(restored.settings.triggers.anywhere == nil)
    restored.settings.triggers = .unassigned
    restored.settings.triggers.reopen = .f6
    restored.keepsLastCapture = false
    #expect(restored.listeningKeys.isEmpty)
    #expect(restored.settings.triggers.reopen == .f6)
    #expect(KeyRecorder.clears(KeyChord(keyCode: 51)))
    #expect(!KeyRecorder.clears(KeyChord(keyCode: 51, modifiers: .command)))
}
