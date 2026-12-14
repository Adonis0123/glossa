import Foundation

package struct ParagraphAnswer: Sendable, Equatable {
    package let index: Int
    package let text: String

    package init(index: Int, text: String) {
        self.index = index
        self.text = text
    }
}

/// An optional on-device fast path. Missing indices use the regular per-request path,
/// including its error handling. Never replay a batch against a metered provider.
package protocol ParagraphBatchEngine: TranslationEngine {
    func translateBatch(_ requests: [TranslationRequest]) -> AsyncStream<ParagraphAnswer>
}

extension Translator {
    package func batchedAnswers(for requests: [TranslationRequest]) -> AsyncStream<ParagraphAnswer> {
        guard requests.count > 1, primary.kind == .apple, let engine = primary as? any ParagraphBatchEngine
        else { return AsyncStream { $0.finish() } }

        return AsyncStream { output in
            let worker = Task {
                defer { output.finish() }
                var missing: [Int] = []
                for index in requests.indices {
                    guard !Task.isCancelled else { return }
                    if let hit = await cache?.result(for: requests[index], engine: .apple) {
                        output.yield(.init(index: index, text: hit))
                    } else {
                        missing.append(index)
                    }
                }
                guard missing.count > 1, !Task.isCancelled else { return }
                var answered = Set<Int>()
                for await part in engine.translateBatch(missing.map { requests[$0] }) {
                    guard !Task.isCancelled else { return }
                    let text = part.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard missing.indices.contains(part.index), !text.isEmpty, answered.insert(part.index).inserted else { continue }
                    let index = missing[part.index]
                    if let cache, let key = TranslationCache.Key(requests[index], engine: .apple) {
                        await cache.store(text, for: key, analysis: requests[index].analysis)
                    }
                    output.yield(.init(index: index, text: text))
                }
            }
            let timeout = Task {
                do { try await Task.sleep(for: noFallbackTimeout) } catch { return }
                output.finish()
            }
            output.onTermination = { _ in worker.cancel(); timeout.cancel() }
        }
    }
}
