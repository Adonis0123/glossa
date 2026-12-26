import Foundation

public enum SpeechBackendKind: String, Codable, Sendable, CaseIterable {
    case system
    case localNeural
    case cloud
}

public enum SpeechCloudProvider: String, Codable, Sendable, CaseIterable {
    case gemini
    case googleCloud
    case openAICompatible
}

public enum SpeechRate: Double, Codable, Sendable, CaseIterable {
    case normal = 1.0
    case slow = 0.75

    public var toggled: SpeechRate { self == .normal ? .slow : .normal }
    public var label: String { self == .slow ? "0.75×" : "1.0×" }
}

public enum SpeechPackTier: String, Codable, Sendable {
    case `default`
    case highFidelity
    case language
}

public enum SpeechPackEngineKind: String, Codable, Sendable {
    case matcha
    case kokoro
    case vits
}

public struct SpeechAssetDescriptor: Equatable, Sendable {
    public let fileName: String
    public let url: String
    public let expectedBytes: Int64
    public let expectedSha256: String
    public let extract: Bool

    public init(fileName: String, url: String, expectedBytes: Int64, expectedSha256: String, extract: Bool) {
        self.fileName = fileName
        self.url = url
        self.expectedBytes = expectedBytes
        self.expectedSha256 = expectedSha256
        self.extract = extract
    }
}

public struct SpeechPackDescriptor: Identifiable, Equatable, Sendable {
    public let id: String
    public let kind: SpeechPackEngineKind
    public let tier: SpeechPackTier
    public let languages: [String]
    public let downloadMb: Int
    public let assets: [SpeechAssetDescriptor]

    public init(
        id: String,
        kind: SpeechPackEngineKind,
        tier: SpeechPackTier,
        languages: [String],
        downloadMb: Int,
        assets: [SpeechAssetDescriptor]
    ) {
        self.id = id
        self.kind = kind
        self.tier = tier
        self.languages = languages
        self.downloadMb = downloadMb
        self.assets = assets
    }

    public func supports(language: String) -> Bool {
        let normalized = SpeechTextFrontEnd.normalizedLanguagePrefix(language)
        return languages.contains { lang in
            let candidate = SpeechTextFrontEnd.normalizedLanguagePrefix(lang)
            return candidate == normalized || (candidate.hasPrefix("zh") && normalized.hasPrefix("zh"))
        }
    }
}

public struct NeuralVoiceOption: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let language: String
    public let speakerId: Int
    public let packId: String

    public init(id: String, name: String, language: String, speakerId: Int, packId: String) {
        self.id = id
        self.name = name
        self.language = language
        self.speakerId = speakerId
        self.packId = packId
    }
}

public enum SpeechCatalog {
    public static let defaultSpeed: Double = 1.0
    public static let slowSpeed: Double = 0.75
    public static let fadeOutMs = 20
    public static let cloudFirstAudioTimeoutSeconds = 5
    public static let cacheCapacity = 48
    public static let cacheMaxTotalBytes = 33_554_432
    public static let cacheLifetimeSeconds = 120
    public static let cacheMaxInputBytes = 2048
    public static let geminiTtsModel = "gemini-3.8-flash-lite-tts"
    public static let geminiTtsVoice = "Kore"
    public static let googleCloudTtsEndpoint = "https://texttospeech.googleapis.com/v1/text:synthesize"
    public static let sherpaRuntimeVersion = "1.12.40"
    public static let defaultPackId = "matcha-zh-en"
    public static let highFidelityPackId = "kokoro-v1_0"

    public static let macosArm64Runtime = SpeechAssetDescriptor(
        fileName: "sherpa-onnx-v1.12.40-osx-arm64-shared-lib.tar.bz2",
        url: "https://github.com/k2-fsa/sherpa-onnx/releases/download/v1.12.40/sherpa-onnx-v1.12.40-osx-arm64-shared-lib.tar.bz2",
        expectedBytes: 14_798_930,
        expectedSha256: "9e2cc320490fc30b4dd9e07045d578bb537989a070bbc5f2c47b4a3b8b03d277",
        extract: true
    )

    public static let macosX64Runtime = SpeechAssetDescriptor(
        fileName: "sherpa-onnx-v1.12.40-osx-x64-shared-lib.tar.bz2",
        url: "https://github.com/k2-fsa/sherpa-onnx/releases/download/v1.12.40/sherpa-onnx-v1.12.40-osx-x64-shared-lib.tar.bz2",
        expectedBytes: 16_759_625,
        expectedSha256: "7379faf3afe949ab4361821883e4d366c363dc6d74148ed64cd223887feb5276",
        extract: true
    )

    public static var currentMacOSRuntime: SpeechAssetDescriptor {
        #if arch(arm64)
        return macosArm64Runtime
        #else
        return macosX64Runtime
        #endif
    }

    public static let offlinePacks: [SpeechPackDescriptor] = [
        SpeechPackDescriptor(
            id: "matcha-zh-en",
            kind: .matcha,
            tier: .default,
            languages: ["en", "zh-Hans", "zh-Hant"],
            downloadMb: 133,
            assets: [
                SpeechAssetDescriptor(
                    fileName: "matcha-icefall-zh-en.tar.bz2",
                    url: "https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/matcha-icefall-zh-en.tar.bz2",
                    expectedBytes: 79_033_838,
                    expectedSha256: "271b804af570400d3bcdcb53bf6e53cc9f75180ee763b9f13eb5eaf2b0d086ef",
                    extract: true
                ),
                SpeechAssetDescriptor(
                    fileName: "vocos-16khz-univ.onnx",
                    url: "https://github.com/k2-fsa/sherpa-onnx/releases/download/vocoder-models/vocos-16khz-univ.onnx",
                    expectedBytes: 53_882_848,
                    expectedSha256: "b599142a1fb8ff03de3e84ac35ff537c619e56f4267a6fe894851a42844acf9e",
                    extract: false
                ),
            ]
        ),
        SpeechPackDescriptor(
            id: "kokoro-v1_0",
            kind: .kokoro,
            tier: .highFidelity,
            languages: ["en", "zh-Hans", "zh-Hant"],
            downloadMb: 350,
            assets: [
                SpeechAssetDescriptor(
                    fileName: "kokoro-multi-lang-v1_0.tar.bz2",
                    url: "https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/kokoro-multi-lang-v1_0.tar.bz2",
                    expectedBytes: 349_886_476,
                    expectedSha256: "60703707bc05ccd48d60e1eb723f38b07d6e474795a0b6a588d7220400e0f7a4",
                    extract: true
                ),
            ]
        ),
        SpeechPackDescriptor(
            id: "piper-en-us",
            kind: .vits,
            tier: .language,
            languages: ["en"],
            downloadMb: 67,
            assets: [
                SpeechAssetDescriptor(
                    fileName: "vits-piper-en_US-lessac-medium.tar.bz2",
                    url: "https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/vits-piper-en_US-lessac-medium.tar.bz2",
                    expectedBytes: 67_230_653,
                    expectedSha256: "9e3febfacf0abf4270172d2958bcec246032b7e88efc2720840cc80c93de334e",
                    extract: true
                ),
            ]
        ),
        SpeechPackDescriptor(
            id: "piper-zh-cn",
            kind: .vits,
            tier: .language,
            languages: ["zh-Hans", "zh-Hant"],
            downloadMb: 67,
            assets: [
                SpeechAssetDescriptor(
                    fileName: "vits-piper-zh_CN-huayan-medium.tar.bz2",
                    url: "https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/vits-piper-zh_CN-huayan-medium.tar.bz2",
                    expectedBytes: 67_255_926,
                    expectedSha256: "dbdfec42b91d9cee31cce9ff4b3e9c305eb6fbf60546d071f7e46273554cce6b",
                    extract: true
                ),
            ]
        ),
        SpeechPackDescriptor(
            id: "piper-fr-fr",
            kind: .vits,
            tier: .language,
            languages: ["fr"],
            downloadMb: 21,
            assets: [
                SpeechAssetDescriptor(
                    fileName: "vits-piper-fr_FR-siwis-medium-int8.tar.bz2",
                    url: "https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/vits-piper-fr_FR-siwis-medium-int8.tar.bz2",
                    expectedBytes: 20_914_888,
                    expectedSha256: "3909cff9b3cfd4820c66aa13bf554315c82e34899c161f0b46ece372bc4b5ec",
                    extract: true
                ),
            ]
        ),
    ]

    public static let kokoroVoices: [NeuralVoiceOption] = [
        NeuralVoiceOption(id: "kokoro:af_heart", name: "Heart (US)", language: "en-US", speakerId: 3, packId: "kokoro-v1_0"),
        NeuralVoiceOption(id: "kokoro:af_bella", name: "Bella (US)", language: "en-US", speakerId: 2, packId: "kokoro-v1_0"),
        NeuralVoiceOption(id: "kokoro:am_michael", name: "Michael (US)", language: "en-US", speakerId: 16, packId: "kokoro-v1_0"),
        NeuralVoiceOption(id: "kokoro:bf_emma", name: "Emma (UK)", language: "en-GB", speakerId: 21, packId: "kokoro-v1_0"),
        NeuralVoiceOption(id: "kokoro:bm_daniel", name: "Daniel (UK)", language: "en-GB", speakerId: 24, packId: "kokoro-v1_0"),
        NeuralVoiceOption(id: "kokoro:zf_xiaoxiao", name: "Xiaoxiao (ZH)", language: "zh-CN", speakerId: 47, packId: "kokoro-v1_0"),
        NeuralVoiceOption(id: "kokoro:zf_xiaoyi", name: "Xiaoyi (ZH)", language: "zh-CN", speakerId: 48, packId: "kokoro-v1_0"),
        NeuralVoiceOption(id: "kokoro:zm_yunxi", name: "Yunxi (ZH)", language: "zh-CN", speakerId: 50, packId: "kokoro-v1_0"),
    ]

    public static func pack(id: String) -> SpeechPackDescriptor? {
        offlinePacks.first { $0.id == id }
    }

    public static func defaultKokoroSpeakerId(for language: String, preferredVoiceID: String? = nil) -> Int {
        if let preferredVoiceID, let voice = kokoroVoices.first(where: { $0.id == preferredVoiceID }) {
            return voice.speakerId
        }
        let lower = language.lowercased()
        if lower.hasPrefix("zh") { return 47 }
        if lower == "en-gb" { return 21 }
        return 3
    }
}

public struct SpeechPreferences: Codable, Sendable, Equatable {
    public var preferredPackId: String = SpeechCatalog.defaultPackId
    public var cloudEnabled: Bool = false
    public var cloudProvider: SpeechCloudProvider = .gemini
    public var cloudVoice: String = ""
    public var rate: SpeechRate = .normal

    public init() {}

    public init(from decoder: Decoder) throws {
        let keys = try decoder.container(keyedBy: CodingKeys.self)
        preferredPackId = try keys.decodeIfPresent(String.self, forKey: .preferredPackId) ?? SpeechCatalog.defaultPackId
        cloudEnabled = try keys.decodeIfPresent(Bool.self, forKey: .cloudEnabled) ?? false
        cloudProvider = try keys.decodeIfPresent(SpeechCloudProvider.self, forKey: .cloudProvider) ?? .gemini
        cloudVoice = try keys.decodeIfPresent(String.self, forKey: .cloudVoice) ?? ""
        rate = try keys.decodeIfPresent(SpeechRate.self, forKey: .rate) ?? .normal
    }
}

public struct SpeechSynthesisRequest: Equatable, Sendable {
    public let text: String
    public let language: String
    public let voiceID: String?
    public let speed: Double
    public let packID: String?

    public init(
        text: String,
        language: String,
        voiceID: String? = nil,
        speed: Double = SpeechCatalog.defaultSpeed,
        packID: String? = nil
    ) {
        self.text = text
        self.language = language
        self.voiceID = voiceID
        self.speed = speed
        self.packID = packID
    }
}

public struct SpeechAudioChunk: Sendable, Equatable {
    public let samples: [Float]
    public let sampleRate: Int

    public init(samples: [Float], sampleRate: Int) {
        self.samples = samples
        self.sampleRate = sampleRate
    }
}

public struct SpeechAudioClip: Sendable, Equatable {
    public let samples: [Float]
    public let sampleRate: Int

    public init(samples: [Float], sampleRate: Int) {
        self.samples = samples
        self.sampleRate = sampleRate
    }

    public var byteCount: Int { samples.count * MemoryLayout<Float>.size }
}

public enum SpeechEngineError: Error, Sendable, Equatable {
    case notInstalled
    case unsupportedLanguage(String)
    case cloudDisabled
    case notConfigured(String)
    case unauthorized
    case rateLimited
    case timeout
    case network(String)
    case invalidResponse(String)
    case synthesisFailed(String)
    case cancelled
}

public struct SpeechPackStatus: Equatable, Sendable {
    public let pack: SpeechPackDescriptor
    public let isInstalled: Bool
    public let installedBytes: Int64
    public let directory: URL

    public init(pack: SpeechPackDescriptor, isInstalled: Bool, installedBytes: Int64, directory: URL) {
        self.pack = pack
        self.isInstalled = isInstalled
        self.installedBytes = installedBytes
        self.directory = directory
    }
}

public enum SpeechPackError: Error, Sendable, Equatable {
    case unknownPack(String)
    case invalidURL(String)
    case redirectLimitExceeded
    case insecureRedirect(String)
    case httpStatus(Int)
    case sizeMismatch(expected: Int64, actual: Int64)
    case checksumMismatch(expected: String, actual: String)
    case extractionFailed(String)
    case cancelled
}

public protocol SpeechPackManaging: Sendable {
    func installedPackIDs() -> [String]
    func statuses() -> [SpeechPackStatus]
    func installPack(_ packID: String, progress: (@Sendable (Double) -> Void)?) async throws -> SpeechPackStatus
    func removePack(_ packID: String) async throws
}

public protocol SpeechSynthesizing: Sendable {
    var backend: SpeechBackendKind { get }
    func synthesize(_ request: SpeechSynthesisRequest) -> AsyncThrowingStream<SpeechAudioChunk, Error>
}

public struct SpeechRoutePlan: Equatable, Sendable {
    public let primary: SpeechBackendKind
    public let fallback: SpeechBackendKind?
    public let neuralPackID: String?
    public let allowNetwork: Bool

    public init(primary: SpeechBackendKind, fallback: SpeechBackendKind?, neuralPackID: String?, allowNetwork: Bool) {
        self.primary = primary
        self.fallback = fallback
        self.neuralPackID = neuralPackID
        self.allowNetwork = allowNetwork
    }
}

public enum SpeechRoutingPolicy {
    public static func plan(
        cloudSpeechEnabled: Bool,
        cloudProviderReady: Bool,
        installedPackIDs: [String],
        preferredPackID: String?,
        language: String
    ) -> SpeechRoutePlan {
        let neuralPack = resolveNeuralPack(installedPackIDs: installedPackIDs, preferredPackID: preferredPackID, language: language)
        // WHY: Never transmit text off-device unless cloud speech was explicitly turned on by the user.
        if cloudSpeechEnabled && cloudProviderReady {
            return SpeechRoutePlan(
                primary: .cloud,
                fallback: neuralPack != nil ? .localNeural : .system,
                neuralPackID: neuralPack,
                allowNetwork: true
            )
        }
        if let neuralPack {
            return SpeechRoutePlan(primary: .localNeural, fallback: .system, neuralPackID: neuralPack, allowNetwork: false)
        }
        return SpeechRoutePlan(primary: .system, fallback: nil, neuralPackID: nil, allowNetwork: false)
    }

    public static func resolveNeuralPack(installedPackIDs: [String], preferredPackID: String?, language: String) -> String? {
        let installed = Set(installedPackIDs)
        if let preferredPackID, installed.contains(preferredPackID),
           let descriptor = SpeechCatalog.pack(id: preferredPackID),
           descriptor.supports(language: language) {
            return preferredPackID
        }
        for pack in SpeechCatalog.offlinePacks where installed.contains(pack.id) && pack.supports(language: language) {
            return pack.id
        }
        return nil
    }
}
