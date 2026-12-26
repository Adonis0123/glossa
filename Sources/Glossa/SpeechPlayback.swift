import AVFAudio
import Foundation
import GlossaCore
import Observation

enum SpeechSide { case original, translation }

struct SpeechRequest: Equatable, Sendable {
    let text: String
    let voiceLanguage: String?
    let isSelection: Bool

    init?(_ text: String, language: String?, isSelection: Bool = false) {
        guard !text.allSatisfy(\.isWhitespace) else { return nil }
        self.text = text
        voiceLanguage = language.map(SpeechVoice.tag)
        self.isSelection = isSelection
    }

    func resolvedLanguage() async -> String {
        if let voiceLanguage { return voiceLanguage }
        return await LanguageCatalog.detect(in: text).map(SpeechVoice.tag) ?? AVSpeechSynthesisVoice.currentLanguageCode()
    }
}

// WHY: A lookup and an image selection can both be open. Only the owner may stop its speech on dismissal.
@MainActor @Observable
final class SpeechPlayback: NSObject, AVSpeechSynthesizerDelegate {
    enum Phase { case idle, preparing, speaking, unavailable, failed }

    private var current: (owner: ObjectIdentifier, side: SpeechSide, phase: Phase)?
    private(set) var activeBackend: SpeechBackendKind?
    private(set) var fallbackNotice: String?
    private(set) var voiceRevision = 0
    private(set) var packRevision = 0

    @ObservationIgnored var engines: (any EngineProviding)?
    @ObservationIgnored private let player: any SpeechAudioPlaying
    @ObservationIgnored private var cache = SpeechAudioCache()
    @ObservationIgnored private var preparation: Task<Void, Never>?
    @ObservationIgnored private var startTimeout: Task<Void, Never>?
    @ObservationIgnored private var utterance: AVSpeechUtterance?
    @ObservationIgnored private var inventory: Task<[SpeechVoice], Never>?
    @ObservationIgnored private var playbackToken: UInt64 = 0
    @ObservationIgnored private lazy var synthesizer = makeSynthesizer()

    init(engines: (any EngineProviding)? = nil, player: (any SpeechAudioPlaying)? = nil) {
        self.engines = engines
        self.player = player ?? AVSpeechAudioPlayer()
        super.init()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(voicesChanged),
            name: AVSpeechSynthesizer.availableVoicesDidChangeNotification,
            object: nil
        )
    }

    @objc nonisolated private func voicesChanged() {
        Task { @MainActor [weak self] in self?.refreshVoices() }
    }

    func refreshVoices() {
        inventory = nil
        voiceRevision += 1
    }

    func notifyPacksChanged() {
        retireCache()
        packRevision += 1
    }

    func retireCache() {
        cache.retire()
        cache = SpeechAudioCache()
    }

    func availableVoices(language: String) async -> SpeechVoices {
        let pending = inventory ?? Task { await SpeechVoices.installed() }
        inventory = pending
        return await SpeechVoices.load(language: language, inventory: pending)
    }

    private func makeSynthesizer() -> AVSpeechSynthesizer {
        let synthesizer = AVSpeechSynthesizer()
        synthesizer.delegate = self
        return synthesizer
    }

    func phase(for owner: AnyObject, side: SpeechSide) -> Phase {
        guard let current, current.owner == ObjectIdentifier(owner), current.side == side else { return .idle }
        return current.phase
    }

    func notice(for owner: AnyObject) -> String? {
        guard let current, current.owner == ObjectIdentifier(owner) else { return nil }
        return fallbackNotice
    }

    func stop(for owner: AnyObject, keepingOriginal: Bool = false) {
        guard let current, current.owner == ObjectIdentifier(owner),
              !keepingOriginal || current.side != .original else { return }
        reset()
    }

    func toggle(
        _ request: SpeechRequest,
        for owner: AnyObject,
        side: SpeechSide,
        preferences: [String: String],
        speechPreferences: SpeechPreferences = SpeechPreferences(),
        engineSettings: EngineSettings = EngineSettings()
    ) {
        let previous = phase(for: owner, side: side)
        reset()
        guard previous != .preparing && previous != .speaking else { return }
        playbackToken &+= 1
        let token = playbackToken
        current = (ObjectIdentifier(owner), side, .preparing)
        fallbackNotice = nil

        startTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
            guard !Task.isCancelled, let self, self.playbackToken == token, current?.phase == .preparing else { return }
            reset(failure: .failed)
        }

        preparation = Task { [weak self] in
            let language = await request.resolvedLanguage()
            guard !Task.isCancelled, let self, self.playbackToken == token else { return }

            let normalized = SpeechTextFrontEnd.normalize(request.text, language: language)
            guard !normalized.isEmpty else {
                self.reset()
                return
            }

            let installedPacks = self.engines?.speechPackManager?.installedPackIDs() ?? []
            let cloudReady = speechPreferences.cloudEnabled
                && (self.engines?.isCloudSpeechReady(provider: speechPreferences.cloudProvider, settings: engineSettings) ?? false)
            let plan = SpeechRoutingPolicy.plan(
                cloudSpeechEnabled: speechPreferences.cloudEnabled,
                cloudProviderReady: cloudReady,
                installedPackIDs: installedPacks,
                preferredPackID: speechPreferences.preferredPackId,
                language: language
            )

            await self.execute(
                plan: plan,
                normalizedText: normalized,
                language: language,
                systemPreferences: preferences,
                speechPreferences: speechPreferences,
                engineSettings: engineSettings,
                token: token
            )
        }
    }

    private func execute(
        plan: SpeechRoutePlan,
        normalizedText: String,
        language: String,
        systemPreferences: [String: String],
        speechPreferences: SpeechPreferences,
        engineSettings: EngineSettings,
        token: UInt64
    ) async {
        switch plan.primary {
        case .cloud:
            if let cloud = engines?.cloudSpeechEngine(provider: speechPreferences.cloudProvider, settings: engineSettings) {
                let voiceID = speechPreferences.cloudVoice.isEmpty ? nil : speechPreferences.cloudVoice
                let cacheKey = SpeechAudioCache.Key(
                    text: normalizedText,
                    language: language,
                    backend: .cloud,
                    voiceID: "\(speechPreferences.cloudProvider.rawValue):\(voiceID ?? "")",
                    speed: speechPreferences.rate.rawValue
                )
                let ok = await streamSynthesized(
                    engine: cloud,
                    request: SpeechSynthesisRequest(
                        text: normalizedText,
                        language: language,
                        voiceID: voiceID,
                        speed: speechPreferences.rate.rawValue
                    ),
                    cacheKey: cacheKey,
                    token: token
                )
                if ok || Task.isCancelled || playbackToken != token { return }
                fallbackNotice = UIStrings.Popover.speechFellBack
            }
            if plan.fallback == .localNeural, let packID = plan.neuralPackID {
                let neuralOk = await playLocalNeural(
                    packID: packID,
                    normalizedText: normalizedText,
                    language: language,
                    systemPreferences: systemPreferences,
                    speechPreferences: speechPreferences,
                    token: token
                )
                if neuralOk || Task.isCancelled || playbackToken != token { return }
            }
            await speakWithSystem(
                text: normalizedText,
                language: language,
                preferences: systemPreferences,
                rate: speechPreferences.rate,
                token: token
            )

        case .localNeural:
            if let packID = plan.neuralPackID {
                let neuralOk = await playLocalNeural(
                    packID: packID,
                    normalizedText: normalizedText,
                    language: language,
                    systemPreferences: systemPreferences,
                    speechPreferences: speechPreferences,
                    token: token
                )
                if neuralOk || Task.isCancelled || playbackToken != token { return }
            }
            await speakWithSystem(
                text: normalizedText,
                language: language,
                preferences: systemPreferences,
                rate: speechPreferences.rate,
                token: token
            )

        case .system:
            await speakWithSystem(
                text: normalizedText,
                language: language,
                preferences: systemPreferences,
                rate: speechPreferences.rate,
                token: token
            )
        }
    }

    private func playLocalNeural(
        packID: String,
        normalizedText: String,
        language: String,
        systemPreferences: [String: String],
        speechPreferences: SpeechPreferences,
        token: UInt64
    ) async -> Bool {
        guard let engine = engines?.localSpeechEngine() else { return false }
        let savedVoice = systemPreferences["neural:\(packID):\(SpeechTextFrontEnd.normalizedLanguagePrefix(language))"]
            ?? systemPreferences["neural:\(packID)"]
        let cacheKey = SpeechAudioCache.Key(
            text: normalizedText,
            language: language,
            backend: .localNeural,
            voiceID: "\(packID):\(savedVoice ?? "")",
            speed: speechPreferences.rate.rawValue
        )
        return await streamSynthesized(
            engine: engine,
            request: SpeechSynthesisRequest(
                text: normalizedText,
                language: language,
                voiceID: savedVoice,
                speed: speechPreferences.rate.rawValue,
                packID: packID
            ),
            cacheKey: cacheKey,
            token: token
        )
    }

    private func streamSynthesized(
        engine: any SpeechSynthesizing,
        request: SpeechSynthesisRequest,
        cacheKey: SpeechAudioCache.Key?,
        token: UInt64
    ) async -> Bool {
        if let cacheKey, let cached = cache.clip(for: cacheKey) {
            return playCachedClip(cached, backend: engine.backend, token: token)
        }

        var started = false
        var sampleRate = 24000
        let shouldCache = cacheKey != nil
        var recorded: [Float] = []
        let maxRecordedSamples = 1_048_576

        do {
            for try await chunk in engine.synthesize(request) {
                guard !Task.isCancelled, playbackToken == token else { return false }
                guard !chunk.samples.isEmpty else { continue }
                if !started {
                    sampleRate = chunk.sampleRate
                    try player.start(sampleRate: sampleRate) { [weak self] in
                        guard let self, self.playbackToken == token else { return }
                        self.reset()
                    }
                    started = true
                    startTimeout?.cancel()
                    startTimeout = nil
                    activeBackend = engine.backend
                    current?.phase = .speaking
                }
                player.enqueue(chunk.samples)
                if shouldCache && recorded.count + chunk.samples.count <= maxRecordedSamples {
                    recorded.append(contentsOf: chunk.samples)
                }
            }
            guard !Task.isCancelled, playbackToken == token else { return false }
            guard started else { return false }
            if let cacheKey, !recorded.isEmpty {
                AVSpeechAudioPlayer.applyFadeOut(&recorded, sampleRate: sampleRate)
                cache.store(SpeechAudioClip(samples: recorded, sampleRate: sampleRate), for: cacheKey)
            }
            player.finishScheduling()
            return true
        } catch {
            if playbackToken == token { player.stop() }
            return false
        }
    }

    private func playCachedClip(_ clip: SpeechAudioClip, backend: SpeechBackendKind, token: UInt64) -> Bool {
        do {
            try player.start(sampleRate: clip.sampleRate) { [weak self] in
                guard let self, self.playbackToken == token else { return }
                self.reset()
            }
            startTimeout?.cancel()
            startTimeout = nil
            activeBackend = backend
            current?.phase = .speaking
            player.enqueue(clip.samples)
            player.finishScheduling()
            return true
        } catch {
            player.stop()
            return false
        }
    }

    private func speakWithSystem(
        text: String,
        language: String,
        preferences: [String: String],
        rate: SpeechRate,
        token: UInt64
    ) async {
        let choice = await availableVoices(language: language).selected(preferences[language])
        guard !Task.isCancelled, playbackToken == token else { return }
        guard let choice, let voice = AVSpeechSynthesisVoice(identifier: choice.id) else {
            refreshVoices()
            reset(failure: .unavailable)
            return
        }
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        if rate == .slow {
            utterance.rate = max(AVSpeechUtteranceMinimumSpeechRate, AVSpeechUtteranceDefaultSpeechRate * 0.78)
        }
        activeBackend = .system
        self.utterance = utterance
        synthesizer.speak(utterance)
    }

    private func reset(failure: Phase? = nil) {
        playbackToken &+= 1
        preparation?.cancel()
        preparation = nil
        startTimeout?.cancel()
        startTimeout = nil
        player.stop()
        if let failure {
            current?.phase = failure
        } else {
            current = nil
            activeBackend = nil
            fallbackNotice = nil
        }
        // WHY: Unspoken items receive no cancellation callback. Retire the old utterance before stopping it.
        if utterance != nil {
            utterance = nil
            synthesizer.stopSpeaking(at: .immediate)
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        report(.speaking, for: utterance)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        report(.idle, for: utterance)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        report(.idle, for: utterance)
    }

    nonisolated private func report(_ phase: Phase, for utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard let currentUtterance = self.utterance, ObjectIdentifier(currentUtterance) == id else { return }
            startTimeout?.cancel()
            startTimeout = nil
            if phase == .idle {
                self.utterance = nil
                reset()
            } else {
                current?.phase = phase
            }
        }
    }
}
