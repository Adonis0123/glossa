import Foundation
import Testing
@testable import GlossaCore

@Suite struct CaptureShortcutTests {
    @Test func legacyKeysGainRestoreWithoutReplacingCustomShortcuts() throws {
        var settings = Settings()
        settings.engines.preferred = .googleCloud
        settings.recentTargets = ["ja", "en"]
        func legacy(_ original: Settings) throws -> Settings {
            let data = try JSONEncoder().encode(original)
            var dict = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            var triggers = try #require(dict["triggers"] as? [String: Any])
            triggers.removeValue(forKey: "reopen")
            dict["triggers"] = triggers
            return try JSONDecoder().decode(Settings.self, from: JSONSerialization.data(withJSONObject: dict))
        }
        #expect(try legacy(settings) == settings)
        #expect(try legacy(settings).triggers.reopen == .f7)
        settings.triggers.image = .f7
        let migrated = try legacy(settings)
        #expect(migrated.triggers.image == .f7)
        #expect(migrated.triggers.reopen == nil)
        #expect(migrated.engines == settings.engines && migrated.recentTargets == settings.recentTargets)
        var disabled = Settings()
        disabled.triggers.reopen = nil
        #expect(try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(disabled)) == disabled)
    }

    @Test func movingRegionPreservesSizeAcrossDirectionAndDisplayEdges() {
        let display = CGRect(x: -100, y: -50, width: 100, height: 50)
        var drag = RegionDrag(start: CGPoint(x: -20, y: -10), display: display)
        drag.update(to: CGPoint(x: -50, y: -30), moving: false)
        #expect(drag.rect == CGRect(x: -50, y: -30, width: 30, height: 20))
        drag.update(to: CGPoint(x: -98, y: -45), moving: true)
        #expect(drag.rect == CGRect(x: -98, y: -45, width: 30, height: 20))
        drag.update(to: CGPoint(x: -120, y: -70), moving: true)
        #expect(drag.rect == CGRect(x: -100, y: -50, width: 30, height: 20))
        drag.update(to: CGPoint(x: -120, y: -70), moving: false)
        #expect(drag.rect == CGRect(x: -100, y: -50, width: 30, height: 20))
        drag.update(to: CGPoint(x: -108, y: -61), moving: false)
        #expect(drag.rect == CGRect(x: -88, y: -41, width: 18, height: 11))
    }

    @Test func nudgingRetainsSubpointOffsetsOnRelease() {
        let display = CGRect(x: 0, y: 0, width: 640, height: 360)
        var drag = RegionDrag(start: CGPoint(x: 0, y: 0), display: display)
        drag.update(to: CGPoint(x: 40, y: 50), moving: false)
        drag.nudge(dx: 0.5, dy: -0.5, moving: false)
        drag.update(to: CGPoint(x: 40, y: 50), moving: false)
        #expect(drag.rect.size == CGSize(width: 40.5, height: 49.5))
    }
}

@Test func clearingEveryShortcutSurvivesCodingWithoutLosingPreferences() throws {
    var settings = Settings()
    settings.engines.preferred = .googleCloud
    settings.recentTargets = ["ja", "fr"]
    var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(settings)) as? [String: Any])
    json["triggers"] = ["primary": NSNull(), "anywhere": NSNull(), "image": NSNull(), "reopen": NSNull()]
    let data = try JSONSerialization.data(withJSONObject: json)
    let decoded = try JSONDecoder().decode(Settings.self, from: data)
    #expect(decoded.engines == settings.engines)
    #expect(decoded.recentTargets == settings.recentTargets)
    let result = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(decoded.triggers)) as? [String: Any])
    #expect(result.count == 6 && result.values.allSatisfy { $0 is NSNull })
}

@Test func inputShortcutUpgradePreservesUnassignedAndCustomKeys() throws {
    func upgrade(_ keys: TriggerKeys) throws -> TriggerKeys {
        var values = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(keys)) as? [String: Any])
        values.removeValue(forKey: "input")
        return try JSONDecoder().decode(TriggerKeys.self, from: JSONSerialization.data(withJSONObject: values))
    }
    var keys = TriggerKeys()
    #expect(keys.input == .shiftF5 && keys.anywhere == nil)
    #expect(try upgrade(keys) == keys)
    keys.anywhere = .optionT
    #expect(try upgrade(keys) == keys)
    keys.input = nil
    #expect(try JSONDecoder().decode(TriggerKeys.self, from: JSONEncoder().encode(keys)) == keys)
    for path in [\TriggerKeys.anywhere, \.image, \.reopen, \.selectText] {
        var occupied = keys
        occupied[keyPath: path] = .shiftF5
        #expect(try upgrade(occupied) == occupied)
    }
    keys.primary = .plainT
    #expect(try upgrade(keys) == keys)
    keys.primary = nil
    #expect(try upgrade(keys) == keys)
    #expect(try upgrade(.unassigned).isEmpty)

    let disabled = Data(#"{"primary":null,"anywhere":null,"image":null}"#.utf8)
    #expect(try JSONDecoder().decode(TriggerKeys.self, from: disabled).isEmpty)
}

@Test func textCaptureShortcutRespectsDisabledCaptureAndLegacyAssignments() throws {
    func upgrade(_ keys: TriggerKeys) throws -> TriggerKeys {
        var values = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(keys)) as? [String: Any])
        values.removeValue(forKey: "selectText")
        return try JSONDecoder().decode(TriggerKeys.self, from: JSONSerialization.data(withJSONObject: values))
    }
    var keys = TriggerKeys()
    #expect(try upgrade(keys).selectText == .shiftF6)
    keys.selectText = nil
    #expect(try JSONDecoder().decode(TriggerKeys.self, from: JSONEncoder().encode(keys)).selectText == nil)
    keys.anywhere = .shiftF6
    let custom = try upgrade(keys)
    #expect(custom.selectText == nil && custom.anywhere == .shiftF6)
    keys = .unassigned
    #expect(try upgrade(keys).isEmpty)
    keys.primary = .f5
    #expect(try upgrade(keys).selectText == nil)
    keys.image = .optionShiftT
    #expect(try upgrade(keys).selectText == nil)
}
