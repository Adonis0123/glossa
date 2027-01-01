import Foundation
import GlossaCore
import Testing
@testable import Glossa

@MainActor @Suite struct ClipSettingsTests {
    @Test func aShorterHistoryDeletesNothingBeforeTheUserAgrees() async throws {
        let suite = "ClipSettings-\(UUID().uuidString)", defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SettingsStore(defaults: defaults)
        var removes: Int? = 41
        let choice = ClipRetentionChoice(store: store) { _ in removes }

        await choice.choose(.week)
        #expect(store.settings.clipboard.retention == .month && choice.request == .init(retention: .week, removes: 41))
        choice.cancel()
        #expect(store.settings.clipboard.retention == .month && choice.shown == .month)

        removes = nil
        await choice.choose(.untilQuit)
        #expect(store.settings.clipboard.retention == .month)
        choice.confirm(try #require(choice.request))
        #expect(store.settings.clipboard.retention == .untilQuit && choice.request == nil)

        await choice.choose(.quarter)
        #expect(store.settings.clipboard.retention == .quarter && choice.request == nil)
    }
}
