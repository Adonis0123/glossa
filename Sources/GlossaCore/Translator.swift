import Foundation

public enum TranslationEvent: Sendable, Equatable {
    /// Sent before any text, including when a fallback starts.
    case started(EngineKind)
    case piece(String)
    /// UTF-16 offsets in the exact source sentence and the completed answer.
    case wordAlignment([NSRange: NSRange])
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
        let cache = cache
        let align = alignsWords && primary is any WordAligningEngine && primary.kind == .apple
        let primary = primary
        let fallback = fallback.flatMap { $0.kind != primary.kind ? $0 : nil }
        let timeout = fallback == nil ? noFallbackTimeout : firstPieceTimeout
        let fallbackTimeout = noFallbackTimeout
        let sleep = sleep
        return AsyncThrowingStream { continuation in
            let task = Task {
                continuation.yield(.started(primary.kind))
                do {
                    let key = cache == nil ? nil : TranslationCache.Key(request, engine: primary.kind)
                    if !bypassCacheReads, let key, let answer = await cache?.answer(for: key, aligned: align) {
                        try Task.checkCancellation()
                        continuation.yield(.piece(answer.text))
                        if align, let ranges = answer.alignment { continuation.yield(.wordAlignment(ranges)) }
                    } else {
                        try Task.checkCancellation()
                        let answer = try await Self.run(primary, request, firstPieceTimeout: timeout, into: continuation,
                                                        collect: key != nil, align: align, sleep: sleep)
                        try Task.checkCancellation()
                        if let key, let answer { await cache?.store(answer, for: key, analysis: request.analysis) }
                    }
                    continuation.finish()
                } catch {
                    // WHY: An engine can throw CancellationError while the consumer still expects a fallback.
                    guard let fallback, !Task.isCancelled else {
                        continuation.finish(throwing: error)
                        return
                    }
                    continuation.yield(.fellBack(from: primary.kind, to: fallback.kind, reason: Self.reason(for: error)))
                    continuation.yield(.started(fallback.kind))
                    do {
                        try Task.checkCancellation()
                        if !bypassCacheReads, let key = TranslationCache.Key(request, engine: fallback.kind),
                           let answer = await cache?.result(for: key) {
                            try Task.checkCancellation()
                            continuation.yield(.piece(answer))
                        } else {
                            _ = try await Self.run(fallback, request, firstPieceTimeout: fallbackTimeout, into: continuation, sleep: sleep)
                        }
                        continuation.finish()
                    } catch {
                        continuation.finish(throwing: error)
                    }
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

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
                if align, let provider = engine as? any WordAligningEngine {
                    let answer = try await provider.translateWithAlignment(request)
                    try Task.checkCancellation()
                    guard !answer.text.allSatisfy(\.isWhitespace) else { throw EngineError.invalidResponse("The engine returned no text.") }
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
                guard started else { throw EngineError.invalidResponse("The engine returned no text.") }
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
}

private actor FirstPieceFlag {
    private(set) var value = false
    func set() { value = true }
}
