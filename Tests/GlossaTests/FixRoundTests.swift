import AppKit
import CoreGraphics
import Foundation
import GlossaCore
import Synchronization
import Testing
@testable import Glossa

// MARK: - Popover dismissal (review finding 1)

@Test @MainActor func noninteractivePreviewPanelCannotTakeKeyboardFocus() {
    let panel = FloatingPanel(contentRect: CGRect(x: 0, y: 0, width: 780, height: 274))
    #expect(panel.canBecomeKey)
    panel.ignoresMouseEvents = true
    #expect(!panel.canBecomeKey)
}

@Test func mouseEventsAreReadWithoutTouchingKeyCode() throws {
    // AppKit raises NSInternalInconsistencyException when keyCode is read on a mouse event.
    let mouse = try #require(NSEvent.mouseEvent(
        with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: 42, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
    ))
    let input = PopoverInput(mouse)
    #expect(input == PopoverInput(type: .leftMouseDown, keyCode: nil, windowNumber: 42))
    #expect(PopoverDismissal.decide(input, panelWindow: 42, isLocal: true) == .ignore)
    #expect(PopoverDismissal.decide(input, panelWindow: 7, isLocal: true) == .close)
    #expect(PopoverDismissal.decide(input, panelWindow: nil, isLocal: false) == .close)

    let right = try #require(NSEvent.mouseEvent(
        with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
    ))
    #expect(PopoverInput(right).keyCode == nil)
}

@Test func escapeClosesAndOtherKeysDoNot() throws {
    func key(_ code: UInt16) throws -> PopoverInput {
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
            context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code
        ))
        return PopoverInput(event)
    }
    #expect(PopoverDismissal.decide(try key(53), panelWindow: 1, isLocal: true) == .closeAndSwallow)
    #expect(PopoverDismissal.decide(try key(53), panelWindow: nil, isLocal: false) == .close)
    #expect(PopoverDismissal.decide(try key(0x11), panelWindow: nil, isLocal: false) == .ignore)
}

// MARK: - Region picker (review finding 3)

@MainActor
private final class FakeRegionUI {
    var presented = 0
    var dismissed = 0
    var finish: (@MainActor (RegionPicker.Pick?) -> Void)?

    lazy var present: RegionPicker.Present = { [unowned self] _, _, finish in
        presented += 1
        self.finish = finish
        return { [unowned self] in dismissed += 1 }
    }
}

@MainActor
private func waitFor(_ condition: () -> Bool) async {
    for _ in 0..<200 where !condition() {
        try? await Task.sleep(for: .milliseconds(5))
    }
}

@MainActor
@Test func secondPickWhilePickingIsIgnored() async {
    let ui = FakeRegionUI()
    let picker = RegionPicker(present: ui.present)
    let first = Task { await picker.pick(on: []) }
    await waitFor { ui.presented == 1 }

    #expect(await picker.pick(on: []) == nil)
    #expect(ui.presented == 1)
    #expect(picker.isPicking)

    ui.finish?(RegionPicker.Pick(displayID: 1, rect: CGRect(x: 10, y: 10, width: 50, height: 40)))
    let region = await first.value
    #expect(region?.rect.size == CGSize(width: 50, height: 40))
    #expect(ui.dismissed == 1)
    #expect(!picker.isPicking)

    // Finishing twice (e.g. Esc on two screens) resumes and cleans up only once.
    ui.finish?(nil)
    #expect(ui.dismissed == 1)
}

@MainActor
@Test func cancellingThePickRemovesTheOverlay() async {
    let ui = FakeRegionUI()
    let picker = RegionPicker(present: ui.present)
    let task = Task { await picker.pick(on: []) }
    await waitFor { ui.presented == 1 }
    task.cancel()
    #expect(await task.value == nil)
    await waitFor { ui.dismissed == 1 }
    #expect(ui.dismissed == 1)
    #expect(!picker.isPicking)

    // A fresh pick works afterwards.
    let again = Task { await picker.pick(on: []) }
    await waitFor { ui.presented == 2 }
    ui.finish?(nil)
    #expect(await again.value == nil)
    #expect(ui.dismissed == 2)
}

// MARK: - Image window requests (review finding 4)

/// Answers slowly, ignores cancellation and then fails, like a stuck OCR request.
private struct FailingSlowOCR: ImageTextReading {
    func lines(in image: CGImage) async throws -> [RecognizedLine] {
        try? await Task.sleep(for: .milliseconds(60))
        throw CaptureError.noText
    }
}

private struct InstantEngine: TranslationEngine {
    let kind: EngineKind
    var displayName: String { kind.rawValue }
    func translate(_ request: TranslationRequest) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            continuation.yield("T:" + request.text)
            continuation.finish()
        }
    }
}

private struct InstantProvider: EngineProviding {
    func engine(_ kind: EngineKind, settings: EngineSettings) -> any TranslationEngine { InstantEngine(kind: kind) }
    func status(of kind: EngineKind, settings: EngineSettings) async -> EngineStatus { kind == .apple ? .ready : .needsSetup("no") }
}

@MainActor
private func imageTranslation(ocr: any ImageTextReading = FailingSlowOCR()) throws -> (ImageTranslation, () -> Void) {
    let suite = "glossa-tests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    var environment = AppEnvironment.stubbed()
    environment.imageText = ocr
    environment.engines = InstantProvider()
    let image = try StubImages.sample()
    let board = NSPasteboard(name: .init(suite))
    let translation = ImageTranslation(image: image, environment: environment, store: SettingsStore(defaults: defaults),
                                       clipboard: .init(board))
    return (translation, { board.releaseGlobally(); defaults.removePersistentDomain(forName: suite) })
}

@MainActor
@Test func staleOCRFailureDoesNotReplaceTheSelectionTranslation() async throws {
    let (translation, cleanUp) = try imageTranslation()
    defer { cleanUp() }
    translation.selectedText = { "Hello there." }

    translation.translateAll()
    #expect(translation.translateSelection())
    // Past the slow OCR's failure (60 ms), then until the selection's translation has finished.
    try await Task.sleep(for: .milliseconds(100))
    await waitFor { translation.controller.model.phase == .done }

    #expect(translation.controller.model.source?.text == "Hello there.")
    #expect(translation.controller.model.phase == .done)
    #expect(translation.controller.model.translation == "T:Hello there.")
}

/// Hold each read until the test releases it, including a read cancelled after it started.
@MainActor
private final class PendingOCR: ImageTextReading {
    var reads: [CheckedContinuation<Void, Never>] = []
    private(set) var count = 0

    func lines(in image: CGImage) async throws -> [RecognizedLine] {
        count += 1
        try Task.checkCancellation()
        await withCheckedContinuation { reads.append($0) }
        throw CaptureError.noText
    }
}

@MainActor
@Test func staleOCRFailureIsIgnoredAfterARetry() async throws {
    let ocr = PendingOCR()
    let (translation, cleanUp) = try imageTranslation(ocr: ocr)
    defer {
        translation.close()
        for read in ocr.reads { read.resume() }
        cleanUp()
    }
    translation.translateAll()
    let first = try #require(translation.task)
    await waitFor { ocr.reads.count == 1 }
    try #require(ocr.reads.count == 1)
    translation.retry()
    let second = try #require(translation.task)
    await waitFor { ocr.reads.count == 2 }
    try #require(ocr.reads.count == 2)
    ocr.reads.removeFirst().resume()
    await first.value
    #expect(translation.phase == .reading)
    ocr.reads.removeFirst().resume()
    await second.value
    #expect(translation.phase == .noText)
}

@MainActor
@Test func closingAnImageBeforeTheFirstReadSkipsOCR() async throws {
    let ocr = PendingOCR()
    let (translation, cleanUp) = try imageTranslation(ocr: ocr)
    defer { cleanUp() }
    translation.translateAll()
    let pending = try #require(translation.task)
    translation.close()
    await pending.value
    #expect(ocr.count == 0)
}

@MainActor
@Test func lateOCRFailureAfterCloseIsIgnored() async throws {
    let ocr = PendingOCR()
    let (translation, cleanUp) = try imageTranslation(ocr: ocr)
    defer {
        for read in ocr.reads { read.resume() }
        cleanUp()
    }
    translation.translateAll()
    let first = try #require(translation.task)
    await waitFor { ocr.reads.count == 1 }
    try #require(ocr.reads.count == 1)
    translation.close()
    ocr.reads.removeFirst().resume()
    await first.value
    #expect(translation.phase == .reading)
    #expect(translation.controller.model.phase == .hidden)
    #expect(!translation.translateSelection())
    translation.reopen()
    translation.startIfNeeded()
    #expect(translation.phase == .paused)
    #expect(translation.task == nil && ocr.reads.isEmpty)
}

// MARK: - Default engine and provider availability

/// Engines are ready when their setup exists: ChatGPT signed in, an API key stored, Claude Code installed.
private final class SetupWorld: Sendable {
    let secrets = StubSecretStore()
    let account = StubChatGPTAccount()
    let claudeCodeInstalled = Mutex(false)
}

private struct SetupProvider: EngineProviding {
    let world: SetupWorld
    func engine(_ kind: EngineKind, settings: EngineSettings) -> any TranslationEngine { InstantEngine(kind: kind) }
    func status(of kind: EngineKind, settings: EngineSettings) async -> EngineStatus {
        let ready: Bool = switch kind {
        case .apple: true
        case .chatGPT: await world.account.isSignedIn
        case .apiKey: ((try? world.secrets.secret(for: .apiKey)) ?? nil) != nil
        case .claudeCode: world.claudeCodeInstalled.withLock { $0 }
        case .googleCloud: ((try? world.secrets.secret(for: .googleCloudKey)) ?? nil) != nil
        case .gemini: ((try? world.secrets.secret(for: .geminiKey)) ?? nil) != nil
        }
        return ready ? .ready : .needsSetup("set up")
    }
}

@MainActor
private func engineSetup() throws -> (EngineSetup, SetupWorld, () -> Void) {
    let suite = "glossa-tests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    let world = SetupWorld()
    var environment = AppEnvironment.stubbed()
    environment.secrets = world.secrets
    environment.chatGPT = world.account
    environment.engines = SetupProvider(world: world)
    let setup = EngineSetup(environment: environment, store: SettingsStore(defaults: defaults))
    return (setup, world, { defaults.removePersistentDomain(forName: suite) })
}

@MainActor
@Test func signingInWithChatGPTKeepsAppleAsTheDefault() async throws {
    let (setup, _, cleanUp) = try engineSetup()
    defer { cleanUp() }
    await setup.refresh()
    #expect(setup.store.settings.engines.preferred == .apple)
    try await setup.signInChatGPT()
    #expect(setup.store.recentlyReady?.contains(.chatGPT) == true)
    #expect(setup.store.settings.engines.preferred == .apple)
}

@MainActor
@Test func savingAnAPIKeyDoesNotChangeTheDefault() async throws {
    let (setup, _, cleanUp) = try engineSetup()
    defer { cleanUp() }
    try await setup.saveSecret("sk-test", for: .apiKey)
    #expect(setup.store.recentlyReady?.contains(.apiKey) == true)
    #expect(setup.store.settings.engines.preferred == .apple)
    let (other, _, cleanUpOther) = try engineSetup()
    defer { cleanUpOther() }
    try await other.saveSecret("key", for: .googleCloudKey)
    #expect(other.store.settings.engines.preferred == .apple)
}

@MainActor
@Test func findingClaudeCodeKeepsAppleAsTheDefault() async throws {
    let (setup, world, cleanUp) = try engineSetup()
    defer { cleanUp() }
    world.claudeCodeInstalled.withLock { $0 = true }
    await setup.refresh()
    #expect(setup.store.recentlyReady?.contains(.claudeCode) == true)
    #expect(setup.store.settings.engines.preferred == .apple)
    await setup.refresh()
    try await setup.signInChatGPT()
    #expect(setup.store.settings.engines.preferred == .apple)
}

@MainActor
@Test func anExplicitChoiceIsNeverOverridden() async throws {
    let (setup, world, cleanUp) = try engineSetup()
    defer { cleanUp() }
    setup.store.chooseEngine(.googleCloud)
    world.claudeCodeInstalled.withLock { $0 = true }
    try await setup.saveSecret("sk-test", for: .apiKey)
    #expect(setup.store.settings.engines.preferred == .googleCloud)
}

@MainActor
@Test func anExplicitDefaultSurvivesRelaunchAndNewProviders() async throws {
    let suite = "glossa-tests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let first = SettingsStore(defaults: defaults)
    first.noteEngineStatuses([.claudeCode: .ready])
    #expect(first.settings.engines.preferred == .apple)
    first.chooseEngine(.claudeCode)

    let relaunched = SettingsStore(defaults: defaults)
    relaunched.noteEngineStatuses([.claudeCode: .ready, .chatGPT: .ready])
    #expect(relaunched.settings.engines.preferred == .claudeCode)
}

@MainActor
@Test(arguments: [EngineKind.chatGPT, .claudeCode, .apiKey])
func onlyKnownAutomaticChoicesRevertToAppleOnUpgrade(_ kind: EngineKind) throws {
    let suite = "glossa-tests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    var saved = Settings()
    saved.engines.preferred = kind
    saved.triggers = .unassigned
    defaults.set(try JSONEncoder().encode(saved), forKey: SettingsStore.settingsKey)
    defaults.set(true, forKey: SettingsStore.movedToFunctionKeysKey)
    // No evidence of an automatic choice. Preserve the existing configuration.
    #expect(SettingsStore(defaults: defaults).settings == saved)
    defaults.set([kind.rawValue], forKey: "readyAIEngines")
    #expect(SettingsStore.load(from: defaults, migrate: false) == saved)
    let upgraded = SettingsStore(defaults: defaults)
    var expected = saved
    expected.engines.preferred = .apple
    #expect(upgraded.settings == expected)
    #expect(SettingsStore.load(from: defaults, migrate: false) == expected)

    upgraded.chooseEngine(kind)
    #expect(SettingsStore(defaults: defaults).settings == saved)
}

// MARK: - Language packs (review finding 7)

@Test func missingLanguagePairIsKeptForTheDownloadStep() {
    // Engines report minimal identifiers such as "zh"; onboarding needs catalog ones.
    let problem = PopoverProblem(EngineError.languagePackMissing(source: "ja", target: "zh"))
    #expect(problem == .languagePackMissing(LanguagePair(source: "ja", target: "zh-Hans")))
    guard case .openLanguagePackOnboarding(let pair) = problem.remedy else {
        Issue.record("expected the language pack remedy")
        return
    }
    #expect(pair.source == "ja")
    #expect(pair.target == "zh-Hans")
    #expect(pair.title == "Japanese ↔ Chinese (Simplified)")
}

@MainActor
@Test func onboardingDefaultsToEnglishChinese() {
    #expect(OnboardingRequest().pair == LanguagePair(source: "en", target: "zh-Hans"))
}
