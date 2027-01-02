import AppKit
import GlossaCore
import SwiftUI
import Testing
@testable import Glossa

@MainActor @Suite struct SettingsCraftTests {
    private static func luminance(_ rgb: NSColor) -> Double {
        let linear: [Double] = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent].map { part in
            let value = Double(part)
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
    }

    private static func contrast(_ first: Color, _ second: Color, highContrast: Bool, dark: Bool) throws -> Double {
        let access = Theme.Accessibility(increasesContrast: highContrast)
        let a = Self.luminance(try #require(Theme.resolved(first, for: access, dark: dark)))
        let b = Self.luminance(try #require(Theme.resolved(second, for: access, dark: dark)))
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    @Test func selectionPillGlyphsReachTextContrast() throws {
        let saved = Theme.current; defer { Theme.current = saved }
        for theme in ColorTheme.allCases {
            Theme.current = theme
            // WHY: Deterministically verifies real high-contrast tokens (#000000 / #FFFFFF) even when the host Mac has Increase Contrast off.
            #expect(Self.luminance(try #require(Theme.resolved(Theme.foreground, for: .init(increasesContrast: true), dark: false))) == 0)
            #expect(Self.luminance(try #require(Theme.resolved(Theme.foreground, for: .init(increasesContrast: false), dark: false))) > 0.005)
            for dark in [false, true] {
                for (highContrast, hovering) in [(false, false), (false, true), (true, false), (true, true)] {
                    for glyph in [SelectionFloatStyle.icon, SelectionFloatStyle.label] {
                        let ratio = try Self.contrast(glyph, SelectionFloatStyle.surface(hovering: hovering), highContrast: highContrast, dark: dark)
                        #expect(ratio >= (highContrast ? 7.0 : 4.5), "\(theme) dark=\(dark) hc=\(highContrast) hover=\(hovering): \(ratio)")
                    }
                }
            }
        }
    }

    @Test(arguments: ColorTheme.allCases) func assignedShortcutKeycapsStayReadableAndDistinct(theme: ColorTheme) throws {
        let saved = Theme.current; defer { Theme.current = saved }; Theme.current = theme
        for (dark, highContrast) in [(false, false), (false, true), (true, false), (true, true)] {
            let access = Theme.Accessibility(increasesContrast: highContrast), label = ShortcutCapStyle.foreground()
            var fills: [NSColor] = []
            for state in ShortcutCapStyle.Interaction.allCases {
                let fill = ShortcutCapStyle.fill(interaction: state)
                let ratio = try Self.contrast(label, fill, highContrast: highContrast, dark: dark)
                #expect(ratio >= 7.0, "\(theme) dark=\(dark) hc=\(highContrast) \(state): \(ratio)")
                fills.append(try #require(Theme.resolved(fill, for: access, dark: dark)))
                let unsetRatio = try Self.contrast(ShortcutCapStyle.foreground(unassigned: true), ShortcutCapStyle.fill(unassigned: true, interaction: state), highContrast: highContrast, dark: dark)
                #expect(unsetRatio >= (highContrast ? 7.0 : 4.5), "\(theme) dark=\(dark) hc=\(highContrast) unset \(state): \(unsetRatio)")
            }
            #expect(fills[0] != fills[1] && fills[1] != fills[2] && fills[0] != fills[2], "\(theme) dark=\(dark) hc=\(highContrast) distinct states")
            let restingStroke = try #require(Theme.resolved(ShortcutCapStyle.stroke(highContrast: highContrast), for: access, dark: dark))
            if highContrast {
                let edgeRatio = try Self.contrast(ShortcutCapStyle.stroke(highContrast: true), Theme.card, highContrast: true, dark: dark)
                #expect(restingStroke.alphaComponent == 1 && edgeRatio >= 7.0, "\(theme) dark=\(dark) hc outline: \(edgeRatio)")
            } else { #expect(restingStroke.alphaComponent == 0) }
            for special in [ShortcutCapStyle.stroke(recording: true, highContrast: highContrast), ShortcutCapStyle.stroke(unassigned: true, highContrast: highContrast), ShortcutCapStyle.stroke(issue: true, highContrast: highContrast)] {
                #expect(try #require(Theme.resolved(special, for: access, dark: dark)).alphaComponent == 1)
            }
        }
    }

    @Test func aFreshInstallStartsOnKeylingYellow() throws {
        let suite = "SettingsCraft-\(UUID().uuidString)", defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(ColorTheme.allCases == [.amber, .blue, .green, .neutral] && ColorTheme.default == .amber && SettingsStore(defaults: defaults).colorTheme == .amber && defaults.string(forKey: "colorTheme") == nil)
        for (legacy, migrated) in [("blue", ColorTheme.blue), ("indigo", .blue), ("teal", .blue), ("sky", .blue), ("green", .green), ("charcoal", .neutral), ("plaid", .amber)] {
            defaults.set(legacy, forKey: "colorTheme")
            #expect(SettingsStore(defaults: defaults).colorTheme == migrated && defaults.string(forKey: "colorTheme") == migrated.rawValue)
        }
        #expect(Theme.Ink.colors.count == 8 && Theme.Ink.colors[4] == InkColor(hex: 0x1D70EC) && Theme.Ink.colors[5] == InkColor(hex: 0x06B6D4) && !Theme.Ink.colors.contains(InkColor(hex: 0x8E4EC6)))
        for dark in [false, true] {
            let swatches = try ColorTheme.allCases.map { try #require(Theme.resolved(Theme.swatchDot(for: $0), dark: dark)) }, hues = swatches.map { $0.hueComponent * 360 }
            #expect(swatches.allSatisfy { $0.saturationComponent < 0.01 || $0.hueComponent * 360 < 225 || $0.hueComponent * 360 > 345 }, "Zero purple hues: \(hues)")
            #expect(hues[0] > 43 && hues[0] < 50 && hues[1] > 205 && hues[1] < 225 && hues[2] > 145 && hues[2] < 170 && swatches[3].saturationComponent < 0.01)
            for theme in ColorTheme.allCases {
                for token in [theme.colors.primary, theme.colors.ring, theme.colors.selected, theme.colors.mutedForeground] {
                    let resolved = try #require(Theme.resolved(token, dark: dark))
                    #expect(resolved.saturationComponent < 0.01 || resolved.hueComponent * 360 < 225 || resolved.hueComponent * 360 > 345)
                }
                let lum = Self.luminance(try #require(Theme.resolved(theme.colors.primaryForeground, dark: dark)))
                let expectsLight = theme == .blue || (!dark && (theme == .green || theme == .neutral))
                #expect(expectsLight ? lum > 0.95 : lum < 0.03, "\(theme) dark=\(dark) CTA text polarity")
            }
        }
    }

    @Test func paletteTextMeetsAAOnEverySurface() throws {
        let saved = Theme.current; defer { Theme.current = saved }
        for theme in ColorTheme.allCases {
            Theme.current = theme
            for (dark, highContrast) in [(false, false), (true, false), (false, true), (true, true)] {
                let surfaces: [(String, Color)] = [("window", Theme.background), ("card", Theme.card), ("selected", Theme.selected), ("neutral choice", Theme.neutralSelection), ("button", Theme.PopoverChrome.secondaryFill), ("hovered button", Theme.PopoverChrome.secondaryHoverFill)]
                let texts: [(String, Color, Color)] = [("picked segment", Theme.segmentForeground, Theme.segmentSelected), ("segment", Theme.mutedForeground, Theme.segmentTrack), ("toolbar segment", Theme.mutedForeground, Theme.segmentTrackOnPage), ("keycap", Theme.mutedForeground, Theme.neutralKeycap), ("raised choice", Theme.foreground, Theme.neutralRaised), ("text on a library choice", Theme.foreground, Theme.neutralSelectionOnPage), ("muted on a library choice", Theme.mutedForeground, Theme.neutralSelectionOnPage)] + surfaces.map { ("text on \($0.0)", Theme.foreground, $0.1) } + surfaces.prefix(4).flatMap { [("muted on \($0.0)", Theme.mutedForeground, $0.1), ("accent on \($0.0)", Theme.accentForeground, $0.1)] }
                for (name, ink, surface) in texts {
                    #expect(try Self.contrast(ink, surface, highContrast: highContrast, dark: dark) >= (highContrast ? 7.0 : 4.5), "\(theme) dark=\(dark) hc=\(highContrast) \(name)")
                }
                for (ink, fill, least) in [Theme.primary, Theme.primaryHover, Theme.primaryActive].map({ (Theme.primaryForeground, $0, 4.5) }) + [Theme.card, .white].map { ($0, Theme.control, 3) } {
                    // WHY: White on the yellow switch is 1.9:1. Yellow that reaches 3:1 is brown, which the owner rejected, and the knob's side also shows the state. Increase Contrast keeps the ratio.
                    if theme == .amber, !highContrast, least == 3 { continue }
                    #expect(try Self.contrast(ink, fill, highContrast: highContrast, dark: dark) >= least, "\(theme) dark=\(dark) \(least):1 fill")
                }
            }
        }
    }

    @Test func aSharedShortcutNamesItsOwnerOnlyWhenKnownAndStaysIgnored() throws {
        let alfred = "com.runningwithcrayons.Alfred", snipaste = "com.Snipaste"
        func find(_ chord: KeyChord, isHeld: Bool = false, running: Set<String> = [alfred, snipaste]) -> ShortcutConflict? {
            ShortcutConflict.find(chord, system: [.f8], isHeld: isHeld, running: running)
        }
        #expect(find(.f8, isHeld: true) == .system && find(.f1, isHeld: true) == .app("Snipaste") && find(.f7, isHeld: true) == .app(nil))
        #expect(find(.optionCommandC) == .possibly("Alfred") && find(.optionCommandC, running: [snipaste]) == nil && find(.f7) == nil)

        let suite = "glossa-conflicts-\(UUID().uuidString)", defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        SettingsStore(defaults: defaults, installationOnly: false).ignoredConflicts.insert(ShortcutConflict.possibly("Alfred").id(on: .optionCommandC))
        let ignored = SettingsStore(defaults: defaults, installationOnly: false).ignoredConflicts
        #expect(ignored.contains(ShortcutConflict.app("Alfred").id(on: .optionCommandC)) && !ignored.contains(ShortcutConflict.app(nil).id(on: .optionCommandC)))
    }

    @Test func segmentArrowsStartFromTheChosenOneAndStopAtTheEnds() {
        func step(_ from: RecentCaptures, _ direction: MoveCommandDirection, rightToLeft: Bool = false) -> RecentCaptures? {
            ThemedSegments<RecentCaptures>.step(from: from, in: RecentCaptures.allCases, direction, rightToLeft: rightToLeft)
        }
        #expect(step(.ten, .right) == nil && step(.ten, .left) == .last)
        #expect(step(.off, .left) == nil && step(.off, .right) == .last)
        #expect(step(.ten, .left, rightToLeft: true) == nil && step(.ten, .right, rightToLeft: true) == .last)
        #expect(step(.last, .up) == nil && step(.last, .down) == nil)
    }

    @Test func everyShortcutHasOneRowInItsSection() {
        let sections = ShortcutSection.all
        #expect(SettingsTab.allCases.count == 8)
        #expect(sections.flatMap(\.actions).sorted { $0.rawValue < $1.rawValue } == HotkeyAction.allCases.sorted { $0.rawValue < $1.rawValue })
        #expect(sections.map(\.rows.first) == [.primary, .snip, .clipboard] && !sections.flatMap(\.rows).contains(.anywhere))
        #expect(sections[1].actions.map { HotkeyMap()[$0].map(KeyChordFormatter.string(for:)) } == ["F1", "F3", "⇧F3", nil])
    }
}
