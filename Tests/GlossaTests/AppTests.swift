import AppKit
import CoreGraphics
import Foundation
import GlossaCore
import Synchronization
import Testing
@testable import Glossa

// MARK: - PopoverModel

private let hover = SourceText(text: LookupSample.sentence, origin: .hover)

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

private final class CaptureReads: SelectionReading, PointerTextReading {
    let world = EchoWorld(delay: .zero)
    let selection: SourceText?
    private let names = Mutex<[String]>([])
    var all: [String] { names.withLock { $0 } }
    init(_ selection: SourceText? = nil) { self.selection = selection }

    func selectedText() async throws -> SourceText? {
        names.withLock { $0.append("selection") }
        return selection
    }

    func sourceText(at point: CGPoint) async throws -> SourceText {
        names.withLock { $0.append("pointer") }
        return SourceText(text: "Hovered sentence.", origin: .hover)
    }
}

@MainActor
private func makeController(_ reads: CaptureReads = CaptureReads()) throws -> (TranslationController, () -> Void) {
    let (store, _, cleanUp) = try temporaryStore(.apple)
    var environment = AppEnvironment.stubbed()
    environment.selection = reads
    environment.pointerText = reads
    environment.engines = EchoProvider(world: reads.world)
    let controller = TranslationController(environment: environment, store: store)
    controller.pointerHeadStart = .seconds(60)
    return (controller, cleanUp)
}

@MainActor
@Test func triggerPrefersSelectionOverHover() async throws {
    let calls = CaptureReads(SourceText(text: "Selected words.", origin: .selection))
    let (controller, cleanUp) = try makeController(calls)
    defer { cleanUp() }
    var presented: CGPoint?
    controller.present = { presented = $0 }

    controller.translate(at: CGPoint(x: 10, y: 20))
    await waitUntil { controller.model.phase == .done }

    #expect(presented == CGPoint(x: 10, y: 20))
    #expect(controller.model.source?.origin == .selection)
    #expect(controller.model.translation == "apple/zh-Hans: Selected words.")
    controller.send(.retry)
    controller.send(.retry)
    await controller.task?.value
    #expect(calls.world.requests.withLock { $0.map(\.text) } == ["Selected words.", "Selected words."])
    #expect(calls.all == ["selection"])
    controller.send(.pickEngine(.claudeCode))
    await waitUntil { controller.model.phase == .done }
    #expect(controller.model.translation == "claudeCode/zh-Hans: Selected words.")
}

@MainActor
@Test func triggerFallsBackToHoverWithoutSelection() async throws {
    let calls = CaptureReads()
    let (controller, cleanUp) = try makeController(calls)
    defer { cleanUp() }

    controller.translate(at: .zero)
    await waitUntil { controller.model.phase == .done }

    #expect(calls.all.prefix(2) == ["selection", "pointer"])
    #expect(controller.model.source?.origin == .hover)
    #expect(controller.model.translation == "apple/zh-Hans: Hovered sentence.")
    let generation = controller.model.generation
    controller.send(.failed(.languagePackMissing(.englishChinese), generation: generation))
    controller.keepSourceForSetup()
    #expect(controller.draft?.text == "Hovered sentence.")
    controller.resumeAfterInstalling(LanguagePair(source: "ja", target: "en"))
    #expect(controller.model.generation == generation)
    controller.resumeAfterInstalling(.englishChinese)
    await controller.task?.value
    #expect(controller.model.generation > generation && controller.model.phase == .done)
    controller.translateDraft()
    await controller.task?.value
    #expect(calls.world.requests.withLock { $0.count } == 3 && controller.draft?.text == "Hovered sentence.")
}

@MainActor @Test func aSlowSelectionReadsThePointerMeanwhileAndStillWins() async throws {
    struct Slow: SelectionReading {
        let text: SourceText?, pointer: CaptureReads
        func selectedText() async throws -> SourceText? {
            for _ in 0..<500 where pointer.all.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
            #expect(pointer.all == ["pointer"])
            return text
        }
    }
    for text in [SourceText(text: "Selected words.", origin: .selection), nil] {
        let pointer = CaptureReads()
        let read = try await TranslationController.capture(Slow(text: text, pointer: pointer), pointer: pointer, at: .zero, headStart: .zero)
        #expect(read.origin == (text == nil ? .hover : .selection))
        #expect(pointer.all == ["pointer"])
    }
}

@MainActor
@Test func onlyGoogleCloudUsesAppleAsAnAutomaticFallback() throws {
    let (controller, cleanUp) = try makeController()
    defer { cleanUp() }
    for kind in EngineKind.allCases {
        let translator = controller.makeTranslator(kind)
        #expect(translator.primary.kind == kind)
        #expect(translator.fallback?.kind == (kind == .googleCloud ? .apple : nil))
    }
}

@MainActor @Test func aMenuSelectionNeverTranslatesTheStatusBarOnAnEmptySelection() async throws {
    let calls = CaptureReads()
    let (controller, cleanUp) = try makeController(calls)
    defer { cleanUp() }
    controller.translate(at: .zero, selectionOnly: true)
    await controller.task?.value
    #expect(!calls.all.contains("pointer"))
    #expect(controller.model.phase == .noText)
    controller.startTyping()
    controller.submitText("Keep my draft")
    await controller.task?.value
    controller.translate(at: .zero, selectionOnly: true)
    await controller.draftLookup?.value
    #expect(controller.captureNotice == .noText)
    #expect(controller.draft?.text == "Keep my draft")
    #expect(controller.model.translation == "apple/zh-Hans: Keep my draft")
    controller.translate(at: .zero)
    let pending = try #require(controller.draftLookup)
    controller.updateDraft(.init(text: "New draft", engine: .chatGPT))
    await pending.value
    #expect(pending.isCancelled && controller.draft?.text == "New draft")
}

// MARK: - Settings

@MainActor @Suite final class SettingsPersistenceTests {
    private let name = "glossa-tests-\(UUID())"
    private let defaults: UserDefaults

    init() throws { defaults = try #require(UserDefaults(suiteName: name)) }
    isolated deinit { defaults.removePersistentDomain(forName: name) }

    private func migrate(_ settings: Settings) throws -> TriggerKeys {
        defaults.set(try JSONEncoder().encode(settings), forKey: SettingsStore.settingsKey)
        return SettingsStore(defaults: defaults).settings.triggers
    }

    @Test func installerLanguageIsTemporaryAndSettingsMigrationWaitsForInstallation() throws {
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

    @Test func inputShortcutIsReservedDuringFunctionKeyMigration() throws {
        var old = Settings()
        old.triggers.primary = .plainT
        old.triggers.image = .optionShiftT
        old.triggers.input = .f5
        let migrated = try migrate(old)
        #expect(migrated.primary == .plainT && migrated.input == .f5)
        #expect(migrated.image == .f6)
        #expect(KeyRecorder.accept(.f5, taken: migrated.assigned) == nil)

        old.triggers.anywhere = .optionT
        old.triggers.primary = .optionT
        old.triggers.image = .f6
        old.triggers.reopen = .optionShiftT
        let repaired = try migrate(old)
        #expect(repaired.input == .f5 && repaired.primary == .shiftF5)
        #expect(Set(repaired.assigned).count == 7)
        #expect(KeyRecorder.accept(KeyChord(keyCode: 36), taken: []) == nil)
    }

    @Test func upgradingShortcutsProtectsExistingAssignments() throws {
        var old = Settings()
        old.triggers.primary = .plainT
        old.triggers.anywhere = .f5
        old.triggers.image = .optionShiftT
        old.triggers.reopen = .f6
        let migrated = try migrate(old)
        #expect(migrated == old.triggers)

        old.triggers.primary = .f5
        old.triggers.image = .f5
        old.triggers.reopen = .f7
        let fixed = try migrate(old)
        #expect(Set(fixed.assigned).count == 7)
        #expect(fixed.reopen == .f7)
        #expect(SettingsStore.load(from: defaults, migrate: false).triggers == fixed)

        old.triggers.replace = .optionF5
        #expect(try migrate(old).replace == .optionF5)
        defaults.removeObject(forKey: SettingsStore.movedReplaceKeyKey)
        #expect(try migrate(old).replace == .f8)
    }

    @Test func interfacePreferencesPreserveTheDefaultEngineAcrossRelaunches() throws {
        let store = SettingsStore(defaults: defaults)
        let controller = TranslationController(environment: AppEnvironment.stubbed(), store: store)
        controller.makeDefault(.claudeCode)
        #expect(controller.defaultEngine == .claudeCode)
        #expect(defaults.bool(forKey: SettingsStore.choseEngineKey))
        store.noteEngineStatuses([.chatGPT: .ready, .claudeCode: .ready])
        store.colorTheme = .teal
        store.speechVoices["en"] = "voice"
        let relaunched = SettingsStore(defaults: defaults)
        #expect(relaunched.colorTheme == .teal)
        #expect(relaunched.speechVoices == ["en": "voice"])
        #expect(relaunched.settings.engines.preferred == .claudeCode)
    }

    @Test func disabledKeysAreNotRepopulatedOnRelaunchOrMigration() throws {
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
}
