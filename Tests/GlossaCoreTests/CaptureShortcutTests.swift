import Foundation
import Testing
@testable import GlossaCore

@Suite struct CaptureShortcutTests {
    @Test func legacyKeysGainRestoreWithoutReplacingCustomShortcuts() throws {
        var keys = HotkeyMap()
        #expect(try upgrade(keys, without: "reopen") == keys && keys[.reopen] == .f7)
        keys[.image] = .f7
        let migrated = try upgrade(keys, without: "reopen")
        #expect(migrated[.image] == .f7 && migrated[.reopen] == nil)
        keys[.reopen] = nil
        #expect(try JSONDecoder().decode(HotkeyMap.self, from: JSONEncoder().encode(keys)) == keys)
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
}

private func upgrade(_ keys: HotkeyMap, without key: String) throws -> HotkeyMap {
    var values = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(keys)) as? [String: Any])
    values.removeValue(forKey: key)
    return try JSONDecoder().decode(HotkeyMap.self, from: JSONSerialization.data(withJSONObject: values))
}

@Test func inputShortcutUpgradePreservesUnassignedAndCustomKeys() throws {
    var keys = HotkeyMap()
    #expect(keys[.input] == .shiftF5 && keys[.anywhere] == nil)
    keys[.anywhere] = .optionT
    #expect(try upgrade(keys, without: "input") == keys)
    keys[.input] = nil
    #expect(try JSONDecoder().decode(HotkeyMap.self, from: JSONEncoder().encode(keys)) == keys)
    for path in [HotkeyAction.anywhere, .image, .reopen, .selectText] {
        var occupied = keys
        occupied[path] = .shiftF5
        #expect(try upgrade(occupied, without: "input") == occupied)
    }
    keys[.primary] = .plainT
    #expect(try upgrade(keys, without: "input") == keys)
    #expect(try upgrade(.unassigned, without: "input").isEmpty)

    let disabled = Data(#"{"primary":null,"anywhere":null,"image":null}"#.utf8)
    #expect(try JSONDecoder().decode(HotkeyMap.self, from: disabled).isEmpty)
}

@Test func textCaptureShortcutRespectsDisabledCaptureAndLegacyAssignments() throws {
    var keys = HotkeyMap()
    #expect(try upgrade(keys, without: "selectText")[.selectText] == .shiftF6)
    keys[.selectText] = nil
    #expect(try JSONDecoder().decode(HotkeyMap.self, from: JSONEncoder().encode(keys))[.selectText] == nil)
    keys[.anywhere] = .shiftF6
    let custom = try upgrade(keys, without: "selectText")
    #expect(custom[.selectText] == nil && custom[.anywhere] == .shiftF6)
    keys = .unassigned
    #expect(try upgrade(keys, without: "selectText").isEmpty)
    (keys[.primary], keys[.image]) = (.f5, .optionShiftT)
    #expect(try upgrade(keys, without: "selectText")[.selectText] == nil)
}

@Test func shortcutUpgradesNeverTakeAnAssignedOrDisabledKey() throws {
    var keys = HotkeyMap()
    #expect(try upgrade(keys, without: "replace")[.replace] == .f8)
    keys[.replace] = nil
    #expect(try JSONDecoder().decode(HotkeyMap.self, from: JSONEncoder().encode(keys)) == keys)
    keys[.anywhere] = .f8
    #expect(try upgrade(keys, without: "replace") == keys)
    #expect(try upgrade(.unassigned, without: "replace").isEmpty)
    // WHY: Clipboard history came later. Its key fills in, unless another action already has it.
    #expect(try upgrade(HotkeyMap(), without: "clipboard") == HotkeyMap())
    keys[.anywhere] = .optionCommandC
    keys[.clipboard] = nil
    #expect(try upgrade(keys, without: "clipboard") == keys)
}
