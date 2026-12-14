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
            throw EngineError.invalidResponse("Choose the source language or select a longer passage.")
        }
        let target = request.target
        let to = languageID(target)
        if languageID(first) == to { return TranslationAnswer(request.text, alignment: align ? [:] : nil) }
        var firstStatus: LanguageAvailability.Status?
        for source in sources where languageID(source) != to {
            try Task.checkCancellation()
            let short = Self.isShortLookup(request.text, source: source, hoverTarget: align ? target : nil)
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
                        // Some installed pairs support only the plain-text path.
                        try Task.checkCancellation()
                    }
                }
                #endif
                return TranslationAnswer(try await session.translate(request.text).targetText, alignment: align ? [:] : nil)
            } catch {
                // A language pack may be removed while Glossa is open.
                if sessions[pair] === session { sessions[pair] = nil }
                try Task.checkCancellation()
                throw Self.failure(error, from: pair.from, to: to)
            }
        }
        try Self.validateAvailability(firstStatus ?? .unsupported, source: languageID(first), target: to)
        throw EngineError.invalidResponse("Apple Translation could not start. Try again.")
    }

    static func sources(for request: TranslationRequest) -> [Locale.Language] {
        if let source = request.source { return [source] }
        let analysis = request.analysis ?? TargetLanguageRule.analyze(request.text)
        let candidates = analysis.candidates
        // An installed but unrelated pack can return convincing fragments of a wrong translation.
        if let first = candidates.first, analysis.isConfident || first == TargetLanguageRule.english || first == TargetLanguageRule.chinese {
            return [first]
        }
        return candidates
    }

    static func isShortLookup(_ text: String, source: Locale.Language, hoverTarget: Locale.Language? = nil) -> Bool {
        guard source.languageCode == .english else { return false }
        if hoverTarget == TargetLanguageRule.chinese, text.utf8.count <= 128, !text.contains(where: \.isNewline) {
            return true
        }
        return text.utf8.count <= 64 && !text.contains(where: \.isWhitespace)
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
            .invalidResponse("Choose the source language or select a longer passage.")
        default: .invalidResponse("Apple Translation could not translate this text. Try again or switch engines.")
        }
    }

    static func validateAvailability(_ status: LanguageAvailability.Status, source: String, target: String) throws {
        switch status {
        case .installed: return
        case .supported: throw EngineError.languagePackMissing(source: source, target: target)
        case .unsupported: throw EngineError.unsupportedLanguage("Apple Translation does not support \(source) to \(target)")
        @unknown default: throw EngineError.unsupportedLanguage("Unknown Apple Translation language support")
        }
    }

    public static func status() async -> EngineStatus {
        let availability = LanguageAvailability()
        let en = TargetLanguageRule.english, zh = TargetLanguageRule.chinese
        guard await availability.status(from: en, to: zh) == .installed,
              await availability.status(from: zh, to: en) == .installed else {
            return .needsSetup("Download the English and Chinese language packs")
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
        // Apple requires a common source language. Ambiguous candidates must still get
        // the individual lookup's installed-language checks, not the document language.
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
            let pair = Pair(from: from, to: to, shortLookup: Self.isShortLookup(request.text, source: language))
            groups[pair, default: []].append(index)
        }

        for (pair, indices) in groups.sorted(by: { $0.value[0] < $1.value[0] }) where indices.count > 1 {
            guard !Task.isCancelled else { return }
            let first = requests[indices[0]]
            guard let source = Self.sources(for: first).first else { continue }
            // Dedicated sessions keep cancellation independent of simultaneous F5 requests.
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
                    // Already delivered paragraphs survive. The caller retries only the gaps.
                    break
                }
            }
        }
    }
}
