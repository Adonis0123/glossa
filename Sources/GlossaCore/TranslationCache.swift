import Foundation

/// One configuration's short-lived, in-memory results. Replacing the cache on a settings or
/// account change isolates any old requests that finish after the change.
@MainActor
package final class TranslationCache {
    struct Key: Hashable, Sendable {
        // Swift Strings compare canonically. A same-language answer can be copied verbatim,
        // so two different encodings of an accent must not share the returned bytes.
        let text: Data
        let source: Locale.Language?
        let target: Locale.Language
        let engine: EngineKind
        let isTermLookup: Bool

        init?(_ request: TranslationRequest, engine: EngineKind) {
            guard request.text.utf8.count <= 2048 else { return nil }
            text = Data(request.text.utf8)
            source = request.source
            target = request.target
            self.engine = engine
            isTermLookup = request.isTermLookup
        }
    }

    nonisolated static let maxResultBytes = 4096
    private let capacity: Int
    private let lifetime: Duration
    private var entries: [Key: TranslationAnswer] = [:]
    private var oldestFirst: [Key] = []
    private var retired = false
    private var analyses: [Data: TargetLanguageRule.Analysis] = [:]
    private var expires: ContinuousClock.Instant?
    private var expiryTask: Task<Void, Never>?

    nonisolated package init(capacity: Int = 128, lifetime: Duration = .seconds(120)) {
        self.capacity = capacity
        self.lifetime = lifetime
    }

    deinit { expiryTask?.cancel() }

    package func result(for request: TranslationRequest, engine: EngineKind) -> String? {
        guard let key = Key(request, engine: engine) else { return nil }
        return result(for: key)
    }

    func result(for key: Key) -> String? { answer(for: key)?.text }

    package func answer(for request: TranslationRequest, engine: EngineKind, aligned: Bool) -> TranslationAnswer? {
        guard let key = Key(request, engine: engine) else { return nil }
        return answer(for: key, aligned: aligned)
    }

    func answer(for key: Key, aligned: Bool = false) -> TranslationAnswer? {
        guard let expires, expires > .now, let hit = entries[key],
              !aligned || hit.alignment != nil else { return nil }
        return hit
    }

    /// Automatic source analysis is a property of the original text alone.
    package func analysis(for text: String) -> TargetLanguageRule.Analysis? {
        guard text.utf8.count <= 2048, let expires, expires > .now else { return nil }
        return analyses[Data(text.utf8)]
    }

    func store(_ answer: String, for key: Key, analysis: TargetLanguageRule.Analysis?) {
        store(TranslationAnswer(answer), for: key, analysis: analysis)
    }

    func store(_ answer: TranslationAnswer, for key: Key, analysis: TargetLanguageRule.Analysis?) {
        guard !retired, capacity > 0, !Task.isCancelled, answer.text.utf8.count <= Self.maxResultBytes,
              !answer.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let expired = expires.map { $0 <= .now } ?? true
        if expired {
            clear()
            let deadline = ContinuousClock.now.advanced(by: lifetime)
            expires = deadline
            // One wake per batch, even if the user stops translating and the app stays open.
            expiryTask = Task { [weak self] in
                do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
                self?.expire(at: deadline)
            }
        }
        if entries[key] == nil {
            if entries.count >= capacity {
                let oldest = oldestFirst.removeFirst()
                entries[oldest] = nil
                if oldest.source == nil && !oldestFirst.contains(where: { $0.text == oldest.text && $0.source == nil }) {
                    analyses[oldest.text] = nil
                }
            }
            oldestFirst.append(key)
        }
        entries[key] = answer
        if let analysis, key.source == nil { analyses[key.text] = analysis }
    }

    private func expire(at deadline: ContinuousClock.Instant) {
        guard expires == deadline else { return }
        clear()
    }

    /// A request may still hold this instance when the user opts out or changes account.
    package func retire() {
        retired = true
        clear()
    }

    private func clear() {
        expiryTask?.cancel()
        oldestFirst.removeAll()
        entries.removeAll()
        analyses.removeAll()
        expires = nil
        expiryTask = nil
    }
}
