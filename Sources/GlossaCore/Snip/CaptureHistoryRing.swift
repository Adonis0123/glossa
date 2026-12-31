import CoreGraphics
import Foundation

// WHY: Lives in memory only. AGENTS.md forbids screenshot history on disk.
package struct CaptureHistoryRing: Sendable {
    package struct Entry: Sendable, Identifiable {
        package let id: UUID
        package let frame: CaptureFrame
        package var document: AnnotationDocument
        package init(id: UUID? = nil, frame: CaptureFrame, document: AnnotationDocument) {
            self.id = id ?? frame.id
            self.frame = frame
            self.document = document
        }
    }

    package enum Step: Sendable { case older, newer }

    package private(set) var entries: [Entry] = []
    package private(set) var maxEntries: Int
    package let maxBytes: Int

    package init(maxEntries: Int = 10, maxBytes: Int = 512 * 1024 * 1024) {
        self.maxEntries = maxEntries
        self.maxBytes = maxBytes
    }

    // WHY: Multiple inked drafts from one capture share the same display bitmaps in memory.
    package var byteCount: Int {
        var seen: Set<UUID> = []
        return entries.reduce(0) { seen.insert($1.frame.id).inserted ? $0 + $1.frame.byteCount : $0 }
    }

    package mutating func record(_ entry: Entry) {
        entries.removeAll { $0.id == entry.id }
        entries.append(entry)
        trim()
    }

    package mutating func limit(to count: Int) {
        maxEntries = count
        trim()
    }

    // WHY: One huge desktop must still be reopenable, so the newest entry may exceed the byte budget. A limit of zero keeps nothing.
    private mutating func trim() {
        while entries.count > maxEntries || (entries.count > 1 && byteCount > maxBytes) { entries.removeFirst() }
    }

    // WHY: `nil` is the live capture, which sits after the newest entry.
    package func entry(_ step: Step, from id: UUID?) -> Entry? {
        let index = id.flatMap { id in entries.firstIndex { $0.id == id } } ?? entries.count
        let next = step == .older ? index - 1 : index + 1
        return entries.indices.contains(next) ? entries[next] : nil
    }

    package mutating func removeAll() { entries = [] }
}
