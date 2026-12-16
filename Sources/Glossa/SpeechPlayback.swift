import AVFAudio
import Foundation
import Observation

enum SpeechSide { case original, translation }

struct SpeechRequest: Equatable, Sendable {
    let text: String
    let voiceLanguage: String?

    init?(_ text: String, language: String?) {
        guard !text.allSatisfy(\.isWhitespace) else { return nil }
        self.text = text
        voiceLanguage = language.map(SpeechVoice.tag)
    }

    func resolvedLanguage() async -> String {
        if let voiceLanguage { return voiceLanguage }
        return await LanguageCatalog.detect(in: text).map(SpeechVoice.tag) ?? AVSpeechSynthesisVoice.currentLanguageCode()
    }

    // WHY: Only unambiguous past-tense clauses get a hint. "Did you read yesterday?" uses the base form.
    private static let pastRead: [NSRegularExpression] = {
        let start = #"(?:^|[.!?;:\n\r“\x22])[ \t]*"#
        let time = #"(?:yesterday|last[ \t]+(?:night|week|month|year))"#
        let subject = #"(?:I|we|they|you|he|she)[ \t]+(read)(?![-\w])"#
        let object = #"(?:[ \t]+(?:it|them|this|that|(?:a|an|the|this|that|my|your|our|his|her|their)[ \t]+(?:book|article|paper|letter|novel|story|report|email|message)))?"#
        return [start + time + #",?[ \t]+"# + subject,
                start + subject + object + #"[ \t]+"# + time + #"(?=[ \t]*(?:[.!?;\r\n”\x22]|$))"#]
            .compactMap { try? NSRegularExpression(pattern: $0, options: .caseInsensitive) }
    }()

    func pronunciationHints(voiceID: String) -> NSAttributedString? {
        // WHY: Some voices, including US Eloquence, read IPA control characters aloud.
        guard voiceID.hasPrefix("com.apple.voice.compact.en-") || voiceID.hasPrefix("com.apple.voice.super-compact.en-"),
              text.range(of: "read", options: .caseInsensitive) != nil else {
            return nil
        }
        var spoken: NSMutableAttributedString?
        let range = NSRange(text.startIndex..., in: text)
        for pattern in Self.pastRead {
            pattern.enumerateMatches(in: text, range: range) { match, _, _ in
                guard let match else { return }
                if spoken == nil { spoken = NSMutableAttributedString(string: text) }
                spoken?.addAttribute(NSAttributedString.Key(AVSpeechSynthesisIPANotationAttribute),
                                     value: "ɹɛd", range: match.range(at: 1))
            }
        }
        return spoken
    }

    func utterance(voiceID: String) -> AVSpeechUtterance {
        guard let spoken = pronunciationHints(voiceID: voiceID) else { return AVSpeechUtterance(string: text) }
        return AVSpeechUtterance(attributedString: spoken)
    }
}

// WHY: A lookup and an image selection can both be open. Only the owner may stop its speech on dismissal.
@MainActor @Observable
final class SpeechPlayback: NSObject, AVSpeechSynthesizerDelegate {
    enum Phase { case idle, preparing, speaking, unavailable, failed }

    private var current: (owner: ObjectIdentifier, side: SpeechSide, phase: Phase)?
    @ObservationIgnored private var preparation: Task<Void, Never>?
    @ObservationIgnored private var startTimeout: Task<Void, Never>?
    @ObservationIgnored private var utterance: AVSpeechUtterance?
    @ObservationIgnored private var warming: AVSpeechUtterance?
    @ObservationIgnored private var warmTimeout: Task<Void, Never>?
    @ObservationIgnored private var inventory: Task<[SpeechVoice], Never>?
    private(set) var voiceRevision = 0
    @ObservationIgnored private var hasStarted = false
    @ObservationIgnored private lazy var synthesizer = makeSynthesizer()

    override init() {
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(voicesChanged),
                                               name: AVSpeechSynthesizer.availableVoicesDidChangeNotification, object: nil)
    }

    @objc nonisolated private func voicesChanged() {
        Task { @MainActor [weak self] in self?.refreshVoices() }
    }

    func refreshVoices() {
        inventory = nil
        voiceRevision += 1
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

    // WHY: Prime once per launch with a fixed phrase, never with the text under the pointer.
    func warmUp(language: String, preferred: String?) async {
        guard !hasStarted, !Task.isCancelled else { return }
        let choice = await availableVoices(language: language).selected(preferred)
        guard !hasStarted, !Task.isCancelled, let choice,
              let voice = AVSpeechSynthesisVoice(identifier: choice.id) else { return }
        hasStarted = true
        let sample = AVSpeechUtterance(string: language.hasPrefix("zh-") ? "你好。" : "Hi.")
        sample.voice = voice
        warming = sample
        warmTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(750)) } catch { return }
            guard !Task.isCancelled, let self, warming != nil else { return }
            warming = nil
            warmTimeout = nil
            synthesizer.delegate = nil
            synthesizer.stopSpeaking(at: .immediate)
            synthesizer = makeSynthesizer()
        }
        synthesizer.write(sample) { @Sendable _ in }
    }

    func phase(for owner: AnyObject, side: SpeechSide) -> Phase {
        guard let current, current.owner == ObjectIdentifier(owner), current.side == side else { return .idle }
        return current.phase
    }

    func stop(for owner: AnyObject, keepingOriginal: Bool = false) {
        guard let current, current.owner == ObjectIdentifier(owner),
              !keepingOriginal || current.side != .original else { return }
        reset()
    }

    func toggle(_ request: SpeechRequest, for owner: AnyObject, side: SpeechSide,
                preferences: [String: String]) {
        hasStarted = true
        let previous = phase(for: owner, side: side)
        reset()
        guard previous != .preparing && previous != .speaking else { return }
        current = (ObjectIdentifier(owner), side, .preparing)
        startTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
            // WHY: The timer may expire while the main actor is busy switching to another reading.
            guard !Task.isCancelled, let self, current?.phase == .preparing else { return }
            reset(failure: .failed)
        }
        preparation = Task { [weak self] in
            let language = await request.resolvedLanguage()
            guard !Task.isCancelled, let self else { return }
            let choice = await availableVoices(language: language).selected(preferences[language])
            // WHY: Overlapping write and speak can send the real sentence to the discarded buffer on macOS.
            await warmTimeout?.value
            guard !Task.isCancelled else { return }
            guard let choice, let voice = AVSpeechSynthesisVoice(identifier: choice.id) else {
                refreshVoices()
                reset(failure: .unavailable)
                return
            }
            let utterance = request.utterance(voiceID: choice.id)
            utterance.voice = voice
            self.utterance = utterance
            synthesizer.speak(utterance)
        }
    }

    private func reset(failure: Phase? = nil) {
        preparation?.cancel()
        preparation = nil
        startTimeout?.cancel()
        startTimeout = nil
        if let failure { current?.phase = failure } else { current = nil }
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
            if let warming, ObjectIdentifier(warming) == id {
                if phase == .idle {
                    self.warming = nil
                    warmTimeout?.cancel()
                    warmTimeout = nil
                }
                return
            }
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
