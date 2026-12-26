import Foundation
@preconcurrency import Translation
import GlossaCore

public actor AppleTranslationEngine: WordAligningEngine {
    public nonisolated let kind = EngineKind.apple
    public nonisolated let displayName = "Apple Translation"

    private struct Pair: Hashable {
        let from: String
        let to: String
        let shortLookup: Bool
    }

    private var sessions: [Pair: TranslationSession] = [:]
    public init() {}

    public nonisolated func translate(_ request: TranslationRequest) -> AsyncThrowingStream<String, Error> {
        translationStream { continuation in continuation.yield(try await self.run(request, align: false).text) }
    }

    package func translateWithAlignment(_ request: TranslationRequest) async throws -> TranslationAnswer {
        try await run(request, align: true)
    }

    private func run(_ request: TranslationRequest, align: Bool) async throws -> TranslationAnswer {
        try Task.checkCancellation()
        if !request.text.isEmpty, ImageLanguage.isLiteral(request.text) { return TranslationAnswer(request.text, alignment: align ? [:] : nil) }
        let sources = Self.sources(for: request)
        guard let first = sources.first else {
            throw EngineError.invalidResponse("Choose a source language or select more text.")
        }
        let target = request.target
        let to = languageID(target)
        if languageID(first) == to { return TranslationAnswer(request.text, alignment: align ? [:] : nil) }
        var firstStatus: LanguageAvailability.Status?
        for source in sources where languageID(source) != to {
            try Task.checkCancellation()
            let short = Self.isShortLookup(request.text, source: source, target: target, aligned: align)
            let pair = Pair(from: languageID(source), to: to, shortLookup: short)
            let session: TranslationSession
            if let existing = sessions[pair] {
                session = existing
            } else {
                let (status, resolved) = await Self.resolve(source: source, target: target, shortLookup: pair.shortLookup)
                if firstStatus == nil { firstStatus = status }
                guard let resolved else { continue }
                try Task.checkCancellation()
                session = sessions[pair] ?? resolved
                sessions[pair] = session
            }
            do {
                #if compiler(>=6.3)
                if #available(macOS 26.4, *), align,
                   let marked = MarkedSentence(request.text, englishToChinese: source.languageCode == .english && target.languageCode == .chinese) {
                    do {
                        let response = try await session.translate(marked.source)
                        return marked.answer(text: response.targetText, attributed: response.attributedTargetText)
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        // WHY: Some installed pairs support only the plain-text path.
                        try Task.checkCancellation()
                    }
                }
                #endif
                return TranslationAnswer(try await session.translate(request.text).targetText, alignment: align ? [:] : nil)
            } catch {
                // WHY: A language pack may be removed while Glossa is open.
                if sessions[pair] === session { sessions[pair] = nil }
                try Task.checkCancellation()
                throw Self.failure(error, from: pair.from, to: to)
            }
        }
        try Self.validateAvailability(firstStatus ?? .unsupported, source: languageID(first), target: to)
        throw EngineError.invalidResponse("Couldn't start Apple Translation. Try again.")
    }

    static func sources(for request: TranslationRequest) -> [Locale.Language] {
        if let source = request.source { return [source] }
        let analysis = request.analysis ?? TargetLanguageRule.analyze(request.text)
        let candidates = analysis.candidates
        // WHY: An installed but unrelated pack can return convincing fragments of a wrong translation.
        if let first = candidates.first, analysis.isConfident || first == TargetLanguageRule.english || first == TargetLanguageRule.chinese {
            return [first]
        }
        return candidates
    }

    static func isShortLookup(_ text: String, source: Locale.Language, target: Locale.Language? = nil,
                              aligned: Bool = false) -> Bool {
        if text.utf8.count <= 128, !text.contains(where: \.isNewline) {
            if source.languageCode == .english, target == TargetLanguageRule.chinese { return true }
            if aligned, source == TargetLanguageRule.chinese, target == TargetLanguageRule.english { return true }
        }
        return source.languageCode == .english && text.utf8.count <= 64 && !text.contains(where: \.isWhitespace)
    }

    private static func resolve(
        source: Locale.Language, target: Locale.Language, shortLookup: Bool
    ) async -> (LanguageAvailability.Status, TranslationSession?) {
        #if compiler(>=6.3)
        if #available(macOS 26.4, *), shortLookup,
           await LanguageAvailability(preferredStrategy: .lowLatency).status(from: source, to: target) == .installed {
            return (.installed, TranslationSession(installedSource: source, target: target, preferredStrategy: .lowLatency))
        }
        #endif
        let status = await LanguageAvailability().status(from: source, to: target)
        return (status, status == .installed ? TranslationSession(installedSource: source, target: target) : nil)
    }

    static func failure(_ error: any Error, from: String, to: String) -> EngineError {
        switch error {
        case TranslationError.notInstalled: .languagePackMissing(source: from, target: to)
        case TranslationError.unsupportedSourceLanguage, TranslationError.unsupportedTargetLanguage,
             TranslationError.unsupportedLanguagePairing: .unsupportedLanguage("\(from) → \(to)")
        case TranslationError.unableToIdentifyLanguage, TranslationError.nothingToTranslate:
            .invalidResponse("Choose a source language or select more text.")
        default: .invalidResponse("Apple Translation couldn't translate this text. Try again or switch engines.")
        }
    }

    static func validateAvailability(_ status: LanguageAvailability.Status, source: String, target: String) throws {
        switch status {
        case .installed: return
        case .supported: throw EngineError.languagePackMissing(source: source, target: target)
        case .unsupported: throw EngineError.unsupportedLanguage("Apple Translation does not support \(source) to \(target)")
        @unknown default: throw EngineError.unsupportedLanguage("Couldn't check language support for Apple Translation")
        }
    }

    public static func status() async -> EngineStatus {
        let availability = LanguageAvailability()
        let en = TargetLanguageRule.english, zh = TargetLanguageRule.chinese
        guard await availability.status(from: en, to: zh) == .installed,
              await availability.status(from: zh, to: en) == .installed else {
            return .needsSetup("Download English and Chinese language packs")
        }
        return .ready
    }
}

extension AppleTranslationEngine: ParagraphBatchEngine {
    package nonisolated func translateBatch(_ requests: [TranslationRequest]) -> AsyncStream<ParagraphAnswer> {
        AsyncStream { output in
            let task = Task {
                await self.runBatch(requests, into: output)
                output.finish()
            }
            output.onTermination = { _ in task.cancel() }
        }
    }

    private func runBatch(_ requests: [TranslationRequest], into output: AsyncStream<ParagraphAnswer>.Continuation) async {
        // WHY: Apple requires one source language per batch. Ambiguous labels need individual pack checks.
        var groups: [Pair: [Int]] = [:]
        for (index, request) in requests.enumerated() {
            guard !Task.isCancelled else { return }
            let sources = Self.sources(for: request)
            guard sources.count == 1, let language = sources.first else { continue }
            let from = languageID(language), to = languageID(request.target)
            guard from != to, !ImageLanguage.isLiteral(request.text) else {
                output.yield(.init(index: index, text: request.text))
                continue
            }
            let pair = Pair(from: from, to: to, shortLookup: Self.isShortLookup(request.text, source: language, target: request.target))
            groups[pair, default: []].append(index)
        }

        for (pair, indices) in groups.sorted(by: { $0.value[0] < $1.value[0] }) where indices.count > 1 {
            guard !Task.isCancelled else { return }
            let first = requests[indices[0]]
            guard let source = Self.sources(for: first).first else { continue }
            // WHY: Dedicated sessions keep cancellation independent of simultaneous F5 requests.
            let (_, resolved) = await Self.resolve(source: source, target: first.target, shortLookup: pair.shortLookup)
            guard let session = resolved else { continue }
            for start in stride(from: 0, to: indices.count, by: 48) {
                guard !Task.isCancelled else { return }
                let ids = indices[start..<min(start + 48, indices.count)]
                let jobs = ids.map { TranslationSession.Request(sourceText: requests[$0].text, clientIdentifier: String($0)) }
                do {
                    for try await result in session.translate(batch: jobs) {
                        if Task.isCancelled { session.cancel(); return }
                        guard let id = result.clientIdentifier.flatMap(Int.init), ids.contains(id),
                              requests[id].text == result.sourceText else { continue }
                        output.yield(.init(index: id, text: result.targetText))
                    }
                } catch {
                    // WHY: Retain delivered paragraphs so only missing answers need another attempt.
                    break
                }
            }
        }
    }
}
