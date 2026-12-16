import AVFAudio
import Foundation

struct SpeechVoice: Identifiable, Sendable {
    let id: String
    let name: String
    let language: String
    let quality: AVSpeechSynthesisVoiceQuality

    // WHY: A script-only tag such as zh-Hant can resolve to the mainland voice on macOS.
    static func tag(for language: String) -> String {
        switch language {
        case "zh-Hans": "zh-CN"
        case "zh-Hant": "zh-TW"
        default: language
        }
    }
}

struct SpeechVoices: Sendable {
    let choices: [SpeechVoice]
    let automatic: SpeechVoice?

    init(language: String, voices: [SpeechVoice], systemID: String?) {
        let requested = Locale.Language(identifier: language)
        let matches = voices.filter { voice in
            let spoken = Locale.Language(identifier: voice.language)
            return requested.languageCode != nil && requested.languageCode == spoken.languageCode &&
                (requested.region == nil || requested.region == spoken.region)
        }
        choices = matches
        // WHY: A higher quality tier in a different region should not silently change the accent.
        let system = matches.first { $0.id == systemID }
        let local = matches.filter { system == nil || $0.language == system?.language }
        automatic = local.max { lhs, rhs in
            if lhs.quality != rhs.quality { return lhs.quality.rawValue < rhs.quality.rawValue }
            return lhs.id != systemID && rhs.id == systemID
        }
    }

    func selected(_ preferred: String?) -> SpeechVoice? {
        choices.first { $0.id == preferred } ?? automatic
    }

    @concurrent static func installed() async -> [SpeechVoice] {
        AVSpeechSynthesisVoice.speechVoices().compactMap { voice -> SpeechVoice? in
            guard voice.identifier.hasPrefix("com.apple."),
                  voice.voiceTraits.isDisjoint(with: [.isNoveltyVoice, .isPersonalVoice]) else { return nil }
            return SpeechVoice(id: voice.identifier, name: voice.name, language: voice.language, quality: voice.quality)
        }
    }

    @concurrent static func load(language: String, inventory: Task<[SpeechVoice], Never>) async -> SpeechVoices {
        let systemID = AVSpeechSynthesisVoice(language: language)?.identifier
        return await SpeechVoices(language: language, voices: inventory.value, systemID: systemID)
    }
}
