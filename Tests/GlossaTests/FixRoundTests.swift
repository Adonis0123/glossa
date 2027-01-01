import AppKit
import Foundation
import GlossaCore
import Synchronization
import Testing
@testable import Glossa

// MARK: - Popover dismissal

@MainActor @Test func dismissalKeysRespectTheWindowThatReceivedThem() throws {
    func key(_ code: UInt16, command: String? = nil, repeatKey: Bool = false) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: command == nil ? [] : .command, timestamp: 0, windowNumber: 0,
            context: nil, characters: command ?? "", charactersIgnoringModifiers: command ?? "", isARepeat: repeatKey, keyCode: code
        ))
    }
    #expect(PopoverDismissal.decide(try key(53), panelWindow: 1) == .ignore)
    #expect(PopoverDismissal.decide(try key(53), panelWindow: 0) == .escape)
    #expect(PopoverDismissal.decide(try key(53, repeatKey: true), panelWindow: 0) == .swallowRepeat)
    #expect(PopoverDismissal.decide(try key(53), panelWindow: nil) == .outside)
    #expect(PopoverDismissal.decide(try key(0x11), panelWindow: nil) == .ignore)
    let close = try key(13, command: "w")
    #expect(PopoverDismissal.decide(close, panelWindow: 0) == .close)
    #expect(PopoverDismissal.decide(close, panelWindow: 1) == .ignore)
    #expect(PopoverDismissal.decide(close, panelWindow: nil) == .ignore)
    // WHY: Choosing an area on the frozen screen is not a click beside the popover. The lookup must still be there afterwards.
    let press = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                                context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    #expect(PopoverDismissal.decide(press, panelWindow: 1) == .outside && PopoverDismissal.decide(press, panelWindow: 1, isCovered: true) == .ignore)
    #expect(ClipPanelWindow(content: NSViewController()).isContent)
    #expect(FloatingPanel(contentRect: .zero).isContent && !SelectionFloatWindow(contentRect: .zero).isContent)
    let menu = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
    #expect(!menu.isContent)
    menu.level = .popUpMenu
    #expect(menu.isContent)
}

// MARK: - Image window requests

@MainActor
private final class PendingOCR: ImageTextReading {
    var reads: [CheckedContinuation<Void, Never>] = []

    func lines(in image: CGImage) async throws -> [RecognizedLine] {
        try Task.checkCancellation()
        await withCheckedContinuation { reads.append($0) }
        throw CaptureError.noText
    }
}

@MainActor
@Test func staleOCRFailureIsIgnoredAfterARetry() async throws {
    let ocr = PendingOCR()
    let (store, _, cleanUp) = try temporaryStore(.apple)
    let board = NSPasteboard.withUniqueName()
    var environment = AppEnvironment.stubbed()
    environment.imageText = ocr
    let translation = ImageTranslation(image: try StubImages.sample(), environment: environment, store: store, clipboard: .init(board))
    defer {
        translation.close()
        for read in ocr.reads { read.resume() }
        board.releaseGlobally()
        cleanUp()
    }
    translation.translateAll()
    let first = try #require(translation.task)
    await waitUntil { ocr.reads.count == 1 }
    try #require(ocr.reads.count == 1)
    translation.retry()
    let second = try #require(translation.task)
    await waitUntil { ocr.reads.count == 2 }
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
    func engine(_ kind: EngineKind, settings: EngineSettings) -> any TranslationEngine { StubEngine(kind: kind) }
    func status(of kind: EngineKind, settings: EngineSettings) async -> EngineStatus {
        let ready: Bool = switch kind {
        case .apple: true
        case .chatGPT: await world.account.isSignedIn
        case .apiKey: ((try? world.secrets.secret(for: .apiKey)) ?? nil) != nil
        case .claudeCode: world.claudeCodeInstalled.withLock { $0 }
        case .googleCloud, .gemini: false
        }
        return ready ? .ready : .needsSetup("set up")
    }
}

@MainActor
private func engineSetup() throws -> (EngineSetup, SetupWorld, () -> Void) {
    let (_, defaults, cleanUp) = try temporaryStore(.apple), world = SetupWorld()
    var environment = AppEnvironment.stubbed()
    environment.secrets = world.secrets
    environment.chatGPT = world.account
    environment.engines = SetupProvider(world: world)
    return (EngineSetup(environment: environment, store: SettingsStore(defaults: defaults)), world, cleanUp)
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
@Test(arguments: [EngineKind.chatGPT, .claudeCode]) func onlyKnownAutomaticChoicesRevertToAppleOnUpgrade(_ kind: EngineKind) throws {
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
