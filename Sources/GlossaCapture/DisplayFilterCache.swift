import CoreGraphics
import Foundation

actor DisplayFilterCache<Value: Sendable> {
    typealias Screen = ScreenCapturer.Screen
    typealias Load = @Sendable ([Screen], Set<CGWindowID>) async throws -> (value: Value, reusable: Bool)

    struct Entry: Sendable {
        let id: UUID
        let screens: [Screen]
        let task: Task<Value, Error>
        var ready: Value?
    }

    private var entries: [Set<CGWindowID>: Entry] = [:]

    func lookup(_ screens: [Screen], showing visible: Set<CGWindowID>, load: @escaping Load) -> Entry {
        if let hit = entries[visible], hit.screens == screens { return hit }
        // WHY: Hover always excludes every pin. Cache it separately from the latest visible pin set.
        entries = entries.filter { (visible.isEmpty || $0.key.isEmpty) && $0.value.screens == screens }
        let id = UUID()
        let task = Task {
            do {
                let result = try await load(screens, visible)
                if entries[visible]?.id == id {
                    if result.reusable { entries[visible]?.ready = result.value }
                    else { entries[visible] = nil }
                }
                return result.value
            } catch {
                discard(id, showing: visible)
                throw error
            }
        }
        let entry = Entry(id: id, screens: screens, task: task)
        entries[visible] = entry
        return entry
    }

    func discard(_ id: UUID, showing visible: Set<CGWindowID>) {
        if entries[visible]?.id == id { entries[visible] = nil }
    }
}
