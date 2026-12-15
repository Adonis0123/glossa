import AppKit
import CoreGraphics
import Foundation
import GlossaCore
import Synchronization
import Testing
@testable import Glossa

// MARK: - PopoverModel

private let hover = SourceText(text: "The quick brown fox jumps.", origin: .hover)

private func begun(engine: EngineKind = .claudeCode, recents: [String] = ["zh-Hans", "en"]) -> (PopoverModel, [PopoverEffect]) {
    var model = PopoverModel()
    _ = model.send(.capturing)
    let effects = model.send(.begin(hover, target: nil, engine: engine, recents: recents))
    return (model, effects)
}

@Test func beginAppliesTargetLanguageRuleAndStartsTranslation() {
    let (model, effects) = begun()
    #expect(model.target == "zh-Hans")
    #expect(model.phase == .loading)
    #expect(effects == [.translate(TranslationRequest(text: hover.text, target: Locale.Language(identifier: "zh-Hans")), engine: .claudeCode, generation: model.generation)])

    var chinese = PopoverModel()
    _ = chinese.send(.begin(SourceText(text: "今天天气很好。", origin: .selection), target: nil, engine: .apple, recents: []))
    #expect(chinese.target == "en")
}

@Test func piecesAppendInOrder() {
    var (model, _) = begun()
    let generation = model.generation
    _ = model.send(.event(.started(.claudeCode), generation: generation))
    _ = model.send(.event(.piece("敏捷的"), generation: generation))
    _ = model.send(.event(.piece("狐狸"), generation: generation))
    #expect(model.translation == "敏捷的狐狸")
    #expect(model.phase == .streaming)
    #expect(model.answeringEngine == .claudeCode)
    _ = model.send(.finished(generation: generation))
    #expect(model.phase == .done)
}

@Test func fallbackClearsTextAndShowsNote() {
    var (model, _) = begun()
    let generation = model.generation
    _ = model.send(.event(.started(.claudeCode), generation: generation))
    _ = model.send(.event(.piece("partial"), generation: generation))
    _ = model.send(.event(.fellBack(from: .claudeCode, to: .apple, reason: .timeout), generation: generation))
    #expect(model.translation.isEmpty)
    #expect(model.answeringEngine == .apple)
    #expect(model.fallbackNote == "Switched to Apple Translation — Engine timed out.")
    _ = model.send(.event(.piece("苹果"), generation: generation))
    #expect(model.translation == "苹果")
    #expect(model.fallbackNote != nil)
}

@Test func captureErrorsShowNoTextOrPermission() {
    var model = PopoverModel()
    _ = model.send(.capturing)
    _ = model.send(.captureFailed(.noText))
    #expect(model.phase == .noText)

    _ = model.send(.capturing)
    _ = model.send(.captureFailed(.permissionDenied(.accessibility)))
    #expect(model.phase == .problem(.permissionMissing(.accessibility)))
    #expect(PopoverProblem.permissionMissing(.screenRecording).remedy == .openPermissionSettings(.screenRecording))
}

@Test func engineErrorsMapToActionableProblems() {
    let japanese = LanguagePair(source: "en", target: "ja")
    #expect(PopoverProblem(EngineError.languagePackMissing(source: "en", target: "ja")) == .languagePackMissing(japanese))
    #expect(PopoverProblem.languagePackMissing(japanese).remedy == .openLanguagePackOnboarding(japanese))
    #expect(PopoverProblem(EngineError.notConfigured("Sign in with ChatGPT")) == .engineNotSetUp("Sign in with ChatGPT"))
    #expect(PopoverProblem(EngineError.unauthorized).remedy == .openEngineSettings)
    #expect(PopoverProblem(EngineError.timeout).remedy == .retry)
    #expect(PopoverProblem(CaptureError.permissionDenied(.screenRecording)) == .permissionMissing(.screenRecording))

    var (model, _) = begun()
    let generation = model.generation
    #expect(model.send(.failed(.languagePackMissing(japanese), generation: generation)) == [.cancel])
    #expect(model.phase == .problem(.languagePackMissing(japanese)))
    _ = model.send(.event(.piece("late"), generation: generation))
    #expect(model.phase == .problem(.languagePackMissing(japanese)))
    #expect(model.send(.retry).count == 1)
}

@Test func retranslatingWithAnotherLanguageIgnoresTheOldTranslation() {
    var (model, _) = begun()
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
}

@Test func retranslatingWithAnotherEngineIgnoresTheOldTranslation() {
    var (model, _) = begun()
    let old = model.generation
    let effects = model.send(.pickEngine(.apple))
    #expect(model.requestedEngine == .apple)
    guard case .translate(_, let engine, let generation) = effects.first else {
        Issue.record("expected a translate effect")
        return
    }
    #expect(engine == .apple)
    #expect(generation == model.generation)
    _ = model.send(.event(.piece("old"), generation: old))
    #expect(model.translation.isEmpty)
}

@Test func pickingSourceLanguageSendsIt() {
    var (model, _) = begun()
    let effects = model.send(.pickSource("en"))
    #expect(effects == [.translate(TranslationRequest(text: hover.text, source: Locale.Language(identifier: "en"), target: Locale.Language(identifier: "zh-Hans")), engine: .claudeCode, generation: model.generation)])
}

@Test func recentTargetsPutNewestFirstWithoutDuplicates() {
    #expect(LanguageCatalog.recents(["zh-Hans", "en"], using: "en") == ["en", "zh-Hans"])
    #expect(LanguageCatalog.recents(["zh-Hans", "en", "ja", "fr"], using: "de") == ["de", "zh-Hans", "en", "ja"])
    #expect(LanguageCatalog.recents(["en", "en"], using: "ja") == ["ja", "en"])

    var (model, _) = begun(recents: ["zh-Hans", "en", "ja"])
    _ = model.send(.pickTarget("ja"))
    #expect(model.recentTargets == ["ja", "zh-Hans", "en"])
}

@Test func closeHidesAndCancels() {
    var (model, _) = begun()
    let old = model.generation
    #expect(model.send(.close) == [.cancel])
    #expect(!model.isVisible)
    _ = model.send(.event(.piece("x"), generation: old))
    #expect(model.translation.isEmpty)
}

@Test func catalogMatchesLanguagesByIdentity() {
    #expect(LanguageCatalog.id(for: TargetLanguageRule.chinese) == "zh-Hans")
    #expect(LanguageCatalog.id(for: TargetLanguageRule.english) == "en")
}

// MARK: - Settings

@MainActor
@Test func settingsRoundTripThroughUserDefaults() throws {
    let suite = "glossa-tests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let store = SettingsStore(defaults: defaults)
    #expect(store.settings == Settings())
    store.settings.engines.preferred = .claudeCode
    store.settings.engines.apiKey.baseURL = "http://localhost:11434/v1"
    store.settings.triggers.primary = KeyChord(keyCode: 0x00, modifiers: [.control])
    store.settings.recentTargets = ["ja", "en"]

    let reloaded = SettingsStore(defaults: defaults)
    #expect(reloaded.settings == store.settings)

    defaults.set(Data("not json".utf8), forKey: SettingsStore.settingsKey)
    #expect(SettingsStore(defaults: defaults).settings == Settings())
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

@MainActor
@Test func pickingAnEngineRetranslatesWithIt() async {
    let calls = Calls()
    let (controller, cleanUp) = makeController(selection: SourceText(text: "Hi.", origin: .selection), calls: calls)
    defer { cleanUp() }
    controller.translate(at: .zero)
    await waitUntilDone(controller)
    controller.send(.pickEngine(.claudeCode))
    await waitUntilDone(controller)
    #expect(controller.model.translation == "claudeCode:Hi.")
}

// MARK: - Placement and formatting

@Test func popoverStaysOnScreen() {
    let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let size = CGSize(width: 400, height: 200)
    let below = PopoverPlacement.origin(for: size, pointer: CGPoint(x: 500, y: 600), visibleFrame: screen)
    #expect(below.y + size.height < 600)
    let flipped = PopoverPlacement.origin(for: size, pointer: CGPoint(x: 500, y: 100), visibleFrame: screen)
    #expect(flipped.y > 100)
    let rightEdge = PopoverPlacement.origin(for: size, pointer: CGPoint(x: 1430, y: 600), visibleFrame: screen)
    #expect(rightEdge.x + size.width <= screen.maxX)
    #expect(PopoverPlacement.appKitPoint(fromTopLeft: CGPoint(x: 5, y: 100), mainScreenHeight: 900) == CGPoint(x: 5, y: 800))
}

@Test func keyChordsReadLikeMenuShortcuts() {
    #expect(KeyChordFormatter.string(for: .plainT) == "T")
    #expect(KeyChordFormatter.string(for: .optionShiftT) == "⌥⇧T")
    #expect(KeyChordFormatter.string(for: .shiftF5) == "⇧F5")
}

@MainActor
@Test func savedKeysAreTrimmedAndBlankKeysDeleted() async throws {
    let defaults = UserDefaults(suiteName: "glossa-tests-\(UUID().uuidString)")!
    let environment = AppEnvironment.stubbed()
    let setup = EngineSetup(environment: environment, store: SettingsStore(defaults: defaults))
    try await setup.saveSecret("  key\n", for: .apiKey)
    #expect(try environment.secrets.secret(for: .apiKey) == "key")
    try await setup.saveSecret("   ", for: .apiKey)
    #expect(try environment.secrets.secret(for: .apiKey) == nil)
}

@MainActor
@Test func oldDefaultsMoveToF5AndF6Once() throws {
    let defaults = UserDefaults(suiteName: "glossa-tests-\(UUID().uuidString)")!
    var old = Settings()
    old.triggers.primary = .plainT
    defaults.set(try JSONEncoder().encode(old), forKey: SettingsStore.settingsKey)
    let moved = SettingsStore.load(from: defaults).triggers
    #expect(moved.primary == .f5)
    #expect(moved.image == .f6)
    // After the one-time move, a user who picks plain T again keeps it.
    defaults.set(try JSONEncoder().encode(old), forKey: SettingsStore.settingsKey)
    #expect(SettingsStore.load(from: defaults).triggers.primary == .plainT)
    #expect(KeyChordFormatter.string(for: .f6) == "F6")
}

@MainActor
@Test func shortcutRecorderKeepsNavigationAndWhitespaceAvailable() {
    for code: UInt16 in [36, 48, 49, 51, 76, 115, 116, 117, 119, 121, 123, 124, 125, 126] {
        #expect(KeyRecorder.accept(KeyChord(keyCode: code), taken: []) == nil)
        #expect(KeyRecorder.accept(KeyChord(keyCode: code, modifiers: .shift), taken: []) == nil)
        let modified = KeyChord(keyCode: code, modifiers: [.option, .control])
        #expect(KeyRecorder.accept(modified, taken: []) == modified)
    }
    #expect(KeyRecorder.accept(.plainT, taken: []) == .plainT)
    #expect(KeyRecorder.accept(.f7, taken: []) == .f7)
}

@MainActor
@Test func duplicateTriggerKeyIsRestoredToF5AndRecorderRejectsTakenKeys() throws {
    let defaults = UserDefaults(suiteName: "glossa-tests-\(UUID().uuidString)")!
    defaults.set(true, forKey: SettingsStore.movedToFunctionKeysKey)
    var broken = Settings()
    broken.triggers.anywhere = .optionT
    broken.triggers.primary = .optionT // same as `anywhere`
    defaults.set(try JSONEncoder().encode(broken), forKey: SettingsStore.settingsKey)
    #expect(SettingsStore.load(from: defaults).triggers.primary == .f5)

    #expect(KeyRecorder.accept(.optionT, taken: [.optionT, .optionShiftT]) == nil)
    #expect(KeyRecorder.accept(KeyChord(keyCode: 53), taken: []) == nil)
    #expect(KeyRecorder.accept(.f5, taken: [.optionT]) == .f5)
}

@MainActor
@Test func f6TriggerKeyFromTheShortLivedDefaultMovesBackToF5() throws {
    let defaults = UserDefaults(suiteName: "glossa-tests-\(UUID().uuidString)")!
    var old = Settings()
    old.triggers.primary = .f6
    old.triggers.image = .optionShiftT
    defaults.set(try JSONEncoder().encode(old), forKey: SettingsStore.settingsKey)
    let moved = SettingsStore.load(from: defaults).triggers
    #expect(moved.primary == .f5)
    #expect(moved.image == .f6)
}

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
@Test func keyMigrationIsSavedToDisk() throws {
    let defaults = UserDefaults(suiteName: "glossa-tests-\(UUID().uuidString)")!
    var old = Settings()
    old.triggers.primary = .optionT
    old.triggers.anywhere = .optionT
    old.triggers.image = .optionShiftT
    defaults.set(try JSONEncoder().encode(old), forKey: SettingsStore.settingsKey)
    defaults.set(true, forKey: "movedKeysToF5F6") // the earlier, memory-only move already ran
    _ = SettingsStore(defaults: defaults)
    let onDisk = try JSONDecoder().decode(Settings.self, from: defaults.data(forKey: SettingsStore.settingsKey)!)
    #expect(onDisk.triggers.primary == .f5)
    #expect(onDisk.triggers.image == .f6)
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
@Test func makeDefaultFromThePopoverSticks() throws {
    let defaults = UserDefaults(suiteName: "glossa-tests-\(UUID().uuidString)")!
    let store = SettingsStore(defaults: defaults)
    let controller = TranslationController(environment: AppEnvironment.stubbed(), store: store)
    controller.makeDefault(.claudeCode)
    #expect(controller.defaultEngine == .claudeCode)
    #expect(defaults.bool(forKey: SettingsStore.choseEngineKey))
    store.noteEngineStatuses([.chatGPT: .ready, .claudeCode: .ready])
    #expect(SettingsStore(defaults: defaults).settings.engines.preferred == .claudeCode)
    #expect(UIStrings.Engines.chipTitle(.claudeCode, isDefault: true) == "Claude Code · Default")
}

@MainActor
@Test func imageWindowOpensCentredOnTheScreenUnderThePointer() {
    let main = (frame: CGRect(x: 0, y: 0, width: 1512, height: 982), visible: CGRect(x: 0, y: 120, width: 1512, height: 830))
    let above = (frame: CGRect(x: -210, y: 982, width: 1920, height: 1080), visible: CGRect(x: -210, y: 982, width: 1920, height: 1050))
    // The pointer is over the Dock (outside main's visible frame) and must still pick the main screen.
    let onMain = AppDelegate.frame(for: CGSize(width: 1728, height: 766), onScreenWith: CGPoint(x: 700, y: 60), screens: [main, above])
    #expect(main.visible.contains(onMain))
    #expect(abs(onMain.midX - main.visible.midX) <= 1 && abs(onMain.midY - main.visible.midY) <= 1)
    let onAbove = AppDelegate.frame(for: CGSize(width: 800, height: 600), onScreenWith: CGPoint(x: 300, y: 1500), screens: [main, above])
    #expect(above.visible.contains(onAbove))
    #expect(onAbove.size == CGSize(width: 800, height: 600))
}

@MainActor
@Test func mainMenuProvidesStandardKeyEquivalents() {
    final class Target: NSObject { @objc func settings() {} }
    let menu = MainMenu.make(settingsTarget: Target(), settingsAction: #selector(Target.settings))
    let items = menu.items.flatMap { $0.submenu?.items ?? [] }
    func has(_ key: String, _ action: Selector) -> Bool { items.contains { $0.keyEquivalent == key && $0.action == action } }
    #expect(has("w", #selector(NSWindow.performClose(_:))))
    #expect(has("v", #selector(NSText.paste(_:))))
    #expect(has("c", #selector(NSText.copy(_:))))
    #expect(has("q", #selector(NSApplication.terminate(_:))))
}

@MainActor
@Test func popoverSizeClampsAndIsRemembered() {
    let defaults = UserDefaults(suiteName: "glossa-tests-\(UUID().uuidString)")!
    let size = PopoverSize(defaults: defaults)
    #expect(size.width == PopoverView.width)
    #expect(!size.heightIsFixed)
    size.resize(from: CGSize(width: 400, height: 280), by: CGSize(width: 10, height: 0))
    #expect(!size.heightIsFixed) // dragging only the width keeps the height fitting its text
    size.resize(from: CGSize(width: 400, height: 280), by: CGSize(width: 250, height: 2000))
    #expect(size.width == 650)
    #expect(size.translationHeight == PopoverSize.translationHeightRange.upperBound)
    size.resize(from: CGSize(width: 400, height: 280), by: CGSize(width: -500, height: -500))
    #expect(size.width == PopoverSize.widthRange.lowerBound)
    #expect(size.translationHeight == PopoverSize.translationHeightRange.lowerBound)
    #expect(size.heightIsFixed)
    size.resize(from: CGSize(width: 400, height: 280), by: CGSize(width: 100, height: 100))
    let reloaded = PopoverSize(defaults: defaults)
    #expect(reloaded.heightIsFixed)
    #expect(reloaded.width == 500)
    #expect(reloaded.translationHeight == 380)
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
