import Foundation

public enum TranslationEvent: Sendable, Equatable {
    /// An engine began answering. Sent once for the primary engine and again after a fallback.
    case started(EngineKind)
    case piece(String)
    /// UTF-16 offsets in the exact source sentence and the completed answer.
    case wordAlignment([NSRange: NSRange])
    /// The primary engine failed or was too slow; any pieces shown so far should be discarded.
    case fellBack(from: EngineKind, to: EngineKind, reason: EngineError)
}

/// Runs a translation on the user's chosen engine and falls back to another one
/// (Apple Translation by default) when the chosen engine errors or sends nothing in time.
public struct Translator: Sendable {
    package var cache: TranslationCache?
    package var alignsWords = false
    public let primary: any TranslationEngine
    public let fallback: (any TranslationEngine)?
    /// How long the primary engine may take to send its first piece before the Translator switches
    /// to a different fallback engine.
    public let firstPieceTimeout: Duration
    /// With nothing (left) to switch to, how long an engine may take to send its *first* piece
    /// (e.g. Apple returning a long text in one piece) before it is reported as timed out, so an engine
    /// that never answers cannot spin forever. Also applies to the fallback engine. Once a piece has
    /// arrived the Translator sets no limit; the engines' own transport timeouts (60 s) apply.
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
        return AsyncThrowingStream { continuation in
            let task = Task {
                continuation.yield(.started(primary.kind))
                do {
                    let key = cache == nil ? nil : TranslationCache.Key(request, engine: primary.kind)
                    if let key, let answer = await cache?.answer(for: key, aligned: align) {
                        try Task.checkCancellation()
                        continuation.yield(.piece(answer.text))
                        if align, let ranges = answer.alignment { continuation.yield(.wordAlignment(ranges)) }
                    } else {
                        try Task.checkCancellation()
                        let answer = try await Self.run(primary, request, firstPieceTimeout: timeout, into: continuation,
                                                        collect: key != nil, align: align)
                        try Task.checkCancellation()
                        if let key, let answer { await cache?.store(answer, for: key, analysis: request.analysis) }
                    }
                    continuation.finish()
                } catch {
                    // Only the consumer leaving cancels this task; then nobody is listening and we stop.
                    // Any other error, including an engine's own CancellationError, falls back.
                    guard let fallback, !Task.isCancelled else {
                        continuation.finish(throwing: error)
                        return
                    }
                    continuation.yield(.fellBack(from: primary.kind, to: fallback.kind, reason: Self.reason(for: error)))
                    continuation.yield(.started(fallback.kind))
                    do {
                        try Task.checkCancellation()
                        if let key = TranslationCache.Key(request, engine: fallback.kind),
                           let answer = await cache?.result(for: key) {
                            try Task.checkCancellation()
                            continuation.yield(.piece(answer))
                        } else {
                            _ = try await Self.run(fallback, request, firstPieceTimeout: fallbackTimeout, into: continuation)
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

    /// Engines already report `EngineError`; anything else gets a fixed message so no debug text reaches the user.
    static func reason(for error: Error) -> EngineError {
        error as? EngineError ?? .invalidResponse("The request could not be completed.")
    }

    private enum Finished: Sendable { case stream(TranslationAnswer?), timer }

    private static func run(
        _ engine: any TranslationEngine,
        _ request: TranslationRequest,
        firstPieceTimeout: Duration?,
        into continuation: AsyncThrowingStream<TranslationEvent, Error>.Continuation,
        collect: Bool = false,
        align: Bool = false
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
                    try await Task.sleep(for: firstPieceTimeout)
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
