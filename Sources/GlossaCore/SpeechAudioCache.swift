import Foundation

// WHY: Transient PCM clips live only in RAM so repeat lookups play in <20 ms with zero disk history.
@MainActor
public final class SpeechAudioCache {
    public struct Key: Hashable, Sendable {
        public let text: Data
        public let language: String
        public let backend: SpeechBackendKind
        public let voiceID: String
        public let rateMilli: Int

        public init?(
            text: String,
            language: String,
            backend: SpeechBackendKind,
            voiceID: String,
            speed: Double
        ) {
            guard text.utf8.count <= SpeechCatalog.cacheMaxInputBytes else { return nil }
            self.text = Data(text.utf8)
            self.language = language
            self.backend = backend
            self.voiceID = voiceID
            self.rateMilli = Int((speed * 1000.0).rounded())
        }
    }

    private let capacity: Int
    private let maxTotalBytes: Int
    private let lifetime: Duration
    private var entries: [Key: SpeechAudioClip] = [:]
    private var order: [Key] = []
    private var totalBytes = 0
    private var retired = false
    private var expires: ContinuousClock.Instant?
    private var expiryTask: Task<Void, Never>?

    public nonisolated init(
        capacity: Int = SpeechCatalog.cacheCapacity,
        maxTotalBytes: Int = SpeechCatalog.cacheMaxTotalBytes,
        lifetime: Duration = .seconds(SpeechCatalog.cacheLifetimeSeconds)
    ) {
        self.capacity = capacity
        self.maxTotalBytes = maxTotalBytes
        self.lifetime = lifetime
    }

    deinit { expiryTask?.cancel() }

    public var count: Int { entries.count }
    public var currentBytes: Int { totalBytes }

    public func clip(for key: Key) -> SpeechAudioClip? {
        guard !retired, let expires, expires > .now, let hit = entries[key] else { return nil }
        if let idx = order.firstIndex(of: key) {
            order.remove(at: idx)
            order.append(key)
        }
        return hit
    }

    public func store(_ clip: SpeechAudioClip, for key: Key) {
        guard !retired, capacity > 0, !clip.samples.isEmpty, clip.sampleRate > 0,
              clip.byteCount <= maxTotalBytes else { return }
        if expires.map({ $0 <= .now }) ?? true {
            clear()
            let deadline = ContinuousClock.now.advanced(by: lifetime)
            expires = deadline
            expiryTask = Task { [weak self] in
                do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
                self?.expire(at: deadline)
            }
        }
        if let existing = entries.removeValue(forKey: key) {
            totalBytes -= existing.byteCount
            order.removeAll { $0 == key }
        }
        while !order.isEmpty && (entries.count >= capacity || totalBytes + clip.byteCount > maxTotalBytes) {
            let evicted = order.removeFirst()
            if let old = entries.removeValue(forKey: evicted) {
                totalBytes -= old.byteCount
            }
        }
        entries[key] = clip
        order.append(key)
        totalBytes += clip.byteCount
    }

    private func expire(at deadline: ContinuousClock.Instant) {
        guard expires == deadline else { return }
        clear()
    }

    public func retire() {
        retired = true
        clear()
    }

    public func clear() {
        expiryTask?.cancel()
        expiryTask = nil
        expires = nil
        entries.removeAll()
        order.removeAll()
        totalBytes = 0
    }
}
