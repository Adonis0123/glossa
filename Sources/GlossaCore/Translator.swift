import Foundation

public enum TranslationEvent: Sendable, Equatable {
    /// Sent before any text, including when a fallback starts.
    case started(EngineKind)
    case piece(String)
    /// UTF-16 offsets in the exact source sentence and the completed answer.
    case wordAlignment([NSRange: NSRange])
    /// The translation is complete. Only word matches can still follow.
    case translated
    /// Discard any pieces already displayed for the primary engine.
    case fellBack(from: EngineKind, to: EngineKind, reason: EngineError)
}

public struct Translator: Sendable {
    package var cache: TranslationCache?
    // WHY: A manual retranslation needs a fresh answer but should still update this entry on success.
    package var bypassCacheReads = false
    package var alignsWords = false
    package var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    public let primary: any TranslationEngine
    public let fallback: (any TranslationEngine)?
    public let firstPieceTimeout: Duration
    /// Deadline for the first nonblank piece when no further fallback is available.
    public let noFallbackTimeout: Duration

    public init(primary: any TranslationEngine, fallback: (any TranslationEngine)?,
                firstPieceTimeout: Duration = .seconds(5), noFallbackTimeout: Duration = .seconds(30)) {
        self.primary = primary
        self.fallback = fallback
        self.firstPieceTimeout = firstPieceTimeout
        self.noFallbackTimeout = noFallbackTimeout
    }

    public func translate(_ request: TranslationRequest) -> AsyncThrowingStream<TranslationEvent, Error> {
        let align = alignsWords && (primary.kind.isAI && WordPairs(request.text) != nil || primary is any WordAligningEngine && primary.kind == .apple)
        let fallback = fallback.flatMap { $0.kind != primary.kind ? $0 : nil }
        let timeout = fallback == nil ? noFallbackTimeout : firstPieceTimeout
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await deliver(request, using: primary, timeout: timeout, align: align, into: continuation)
                    continuation.finish()
                } catch {
                    // WHY: An engine can throw CancellationError while the consumer still expects a fallback.
                    guard let fallback, !Task.isCancelled else {
                        continuation.finish(throwing: error)
                        return
                    }
                    continuation.yield(.fellBack(from: primary.kind, to: fallback.kind, reason: Self.reason(for: error)))
                    do {
                        try await deliver(request, using: fallback, timeout: noFallbackTimeout, align: false, into: continuation)
                        continuation.finish()
                    } catch {
                        continuation.finish(throwing: error)
                    }
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func deliver(_ request: TranslationRequest, using engine: any TranslationEngine, timeout: Duration,
                         align: Bool, into output: AsyncThrowingStream<TranslationEvent, Error>.Continuation) async throws {
        try Task.checkCancellation()
        output.yield(.started(engine.kind))
        // WHY: The cache key knows nothing of instructions, so an edited text would pass for a translation.
        let key = cache == nil || request.instruction != nil ? nil : TranslationCache.Key(request, engine: engine.kind)
        if !bypassCacheReads, let key, let answer = await cache?.answer(for: key, aligned: align) {
            try Task.checkCancellation()
            output.yield(.piece(answer.text))
            if align, let ranges = answer.alignment { output.yield(.wordAlignment(ranges)) }
            return
        }
        try Task.checkCancellation()
        let answer = try await Self.run(engine, request, firstPieceTimeout: timeout, into: output,
                                        collect: key != nil, align: align, sleep: sleep)
        try Task.checkCancellation()
        if let key, let answer { await cache?.store(answer, for: key, analysis: request.analysis) }
    }

    static let noText = EngineError.invalidResponse("The engine returned no text.")

    // WHY: Unexpected errors can contain private debug text.
    static func reason(for error: Error) -> EngineError {
        error as? EngineError ?? .invalidResponse("Couldn't complete the request.")
    }

    private enum Finished: Sendable { case stream(TranslationAnswer?), timer }

    private static func run(
        _ engine: any TranslationEngine,
        _ request: TranslationRequest,
        firstPieceTimeout: Duration?,
        into continuation: AsyncThrowingStream<TranslationEvent, Error>.Continuation,
        collect: Bool = false,
        align: Bool = false,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) async throws -> TranslationAnswer? {
        let firstPiece = FirstPieceFlag()
        return try await withThrowingTaskGroup(of: Finished.self, returning: TranslationAnswer?.self) { group in
            group.addTask {
                if align, engine.kind.isAI, let words = WordPairs(request.text) {
                    return .stream(try await pairing(words, engine, request, firstPiece: firstPiece, into: continuation))
                }
                if align, let provider = engine as? any WordAligningEngine {
                    let answer = try await provider.translateWithAlignment(request)
                    try Task.checkCancellation()
                    guard !answer.text.allSatisfy(\.isWhitespace) else { throw Self.noText }
                    await firstPiece.set()
                    continuation.yield(.piece(answer.text))
                    if let ranges = answer.alignment { continuation.yield(.wordAlignment(ranges)) }
                    return .stream(collect ? answer : nil)
                }
                var answer: String? = collect ? "" : nil
                var started = false
                for try await piece in engine.translate(request) {
                    try Task.checkCancellation()
                    guard !piece.isEmpty else { continue }
                    if !started {
                        guard !piece.allSatisfy(\.isWhitespace) else { continue }
                        started = true
                        await firstPiece.set()
                    }
                    continuation.yield(.piece(piece))
                    if let size = answer?.utf8.count, size + piece.utf8.count <= TranslationCache.maxResultBytes {
                        answer?.append(piece)
                    } else {
                        answer = nil
                    }
                }
                try Task.checkCancellation()
                guard started else { throw Self.noText }
                return .stream(answer.map { TranslationAnswer($0) })
            }
            if let firstPieceTimeout {
                group.addTask {
                    try await sleep(firstPieceTimeout)
                    if await !firstPiece.value { throw EngineError.timeout }
                    return .timer
                }
            }
            for try await finished in group {
                if case .stream(let answer) = finished {
                    group.cancelAll()
                    return answer
                }
            }
            throw CancellationError()
        }
    }

    private static func pairing(_ words: WordPairs, _ engine: any TranslationEngine, _ request: TranslationRequest, firstPiece: FirstPieceFlag,
                                into output: AsyncThrowingStream<TranslationEvent, Error>.Continuation) async throws -> TranslationAnswer {
        var words = words, request = request, isWhole = true, reader = WordPairReader(), text = "", positions: [NSRange: NSRange] = [:], known = 0
        request.wantsWordPairs = true
        func show(_ piece: String) async {
            guard !piece.isEmpty, !text.isEmpty || !piece.allSatisfy(\.isWhitespace) else { return }
            if text.isEmpty { await firstPiece.set() }
            text += piece
            output.yield(.piece(piece))
        }
        func match() {
            guard reader.pairs.count > known else { return }
            positions = words.positions(of: reader.pairs.prefix(TranslationAnswer.pairLimit).dropFirst(known), in: text)
            known = reader.pairs.count
            output.yield(.wordAlignment(positions))
        }
        do {
            for try await piece in engine.translate(request) {
                try Task.checkCancellation()
                let wasOpen = !reader.hasTranslation
                await show(reader.add(piece))
                guard reader.hasTranslation else { continue }
                guard !text.isEmpty else { throw noText }
                if wasOpen { output.yield(.translated) }
                match()
                // WHY: A model that repeats itself would never end.
                if known >= TranslationAnswer.pairLimit { break }
            }
        } catch {
            // WHY: The user already reads the whole translation. Losing the pairs must not replace it with an error.
            guard reader.hasTranslation, !text.isEmpty, !Task.isCancelled else { throw error }
            isWhole = false
        }
        try Task.checkCancellation()
        await show(reader.finish(isWhole: isWhole))
        guard !text.isEmpty else { throw noText }
        match()
        return TranslationAnswer(text, alignment: positions)
    }
}

private actor FirstPieceFlag {
    private(set) var value = false
    func set() { value = true }
}
