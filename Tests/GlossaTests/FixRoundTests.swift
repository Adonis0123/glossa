import AppKit
import CoreGraphics
import Foundation
import GlossaCore
import Synchronization
import Testing
@testable import Glossa

// MARK: - Popover dismissal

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

@MainActor
private func waitFor(_ condition: () -> Bool) async {
    for _ in 0..<200 where !condition() {
        try? await Task.sleep(for: .milliseconds(5))
    }
}

// MARK: - Image window requests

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
    // WHY: Give the cancelled OCR request time to fail after the selection takes over.
    try await Task.sleep(for: .milliseconds(100))
    await waitFor { translation.controller.model.phase == .done }

    #expect(translation.controller.model.source?.text == "Hello there.")
    #expect(translation.controller.model.phase == .done)
    #expect(translation.controller.model.translation == "T:Hello there.")
}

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

// MARK: - Default engine and provider availability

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
@Test func configuringRemoteEnginesPreservesTheChosenDefault() async throws {
    let (setup, world, cleanUp) = try engineSetup()
    defer { cleanUp() }
    world.claudeCodeInstalled.withLock { $0 = true }
    let statuses = await setup.refresh()
    #expect(AIEngineReadiness.ready(in: statuses) == [.claudeCode])
    #expect(setup.store.recentlyReady?.contains(.claudeCode) == true)
    #expect(setup.store.settings.engines.preferred == .apple)
    try await setup.signInChatGPT()
    #expect(setup.store.recentlyReady?.contains(.chatGPT) == true)
    #expect(setup.store.settings.engines.preferred == .apple)
    setup.store.chooseEngine(.googleCloud)
    try await setup.saveSecret("  test-key\n", for: .apiKey)
    #expect(setup.store.recentlyReady?.contains(.apiKey) == true)
    try await setup.saveSecret("   ", for: .apiKey)
    #expect(setup.store.recentlyReady?.contains(.apiKey) == false)
    #expect(setup.store.settings.engines.preferred == .googleCloud)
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
