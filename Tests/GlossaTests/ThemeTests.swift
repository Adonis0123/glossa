import AppKit
import SwiftUI
import Testing
@testable import Glossa

@MainActor @Test
func colorChoicePersistsAndUnknownNamesFallBackWithoutChangingTranslationSettings() throws {
    let name = "glossa-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let store = SettingsStore(defaults: defaults)
    #expect(ColorTheme.allCases == [.indigo, .teal, .sky])
    #expect(store.colorTheme == .indigo)
    let settings = store.settings
    let cache = store.translations
    var updates: [ColorTheme] = []
    store.onThemeChange = { updates.append($0) }
    for theme in [ColorTheme.teal, .sky, .indigo] {
        store.colorTheme = theme
        store.colorTheme = theme
        #expect(SettingsStore(defaults: defaults).colorTheme == theme)
    }
    #expect(updates == [.teal, .sky, .indigo])
    #expect(store.settings == settings)
    #expect(store.translations === cache)
    defaults.set("unknown", forKey: "colorTheme")
    #expect(SettingsStore(defaults: defaults).colorTheme == .indigo)
}

@MainActor @Test
func changingThemeRecolorsExistingTextWithoutLosingTheSelection() throws {
    let view = ResultTextView(frame: .zero)
    let focus = NSRange(location: 2, length: 4)
    let text = "A word in context"
    view.display(text, generation: 1, original: true, highlight: focus, theme: .indigo)
    view.setSelectedRange(focus)
    let storage = try #require(view.textStorage)
    let initial = storage.attribute(.backgroundColor, at: 2, effectiveRange: nil) as? NSColor
    view.display(text, generation: 1, original: true, highlight: focus, theme: .teal)
    let changed = storage.attribute(.backgroundColor, at: 2, effectiveRange: nil) as? NSColor
    #expect(changed != nil && changed != initial)
    #expect(view.selectedTextAttributes[.backgroundColor] as? NSColor == NSColor(ColorTheme.teal.colors.primary))
    #expect(view.selectedTextAttributes[.foregroundColor] as? NSColor == NSColor(Theme.primaryForeground))
    #expect(view.selectedRange() == focus)

    view.display(text, generation: 2, original: false, highlight: nil, theme: .indigo)
    view.setSelectedRange(focus)
    view.display(text + ".", generation: 2, original: false, highlight: nil, theme: .sky)
    let prefix = storage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
    let suffix = storage.attribute(.foregroundColor, at: storage.length - 1, effectiveRange: nil) as? NSColor
    #expect(prefix != nil && prefix == suffix)
    #expect(view.selectedRange() == focus)
}

@MainActor @Test(arguments: ColorTheme.allCases)
func paletteHasReadableLabelsAndActions(_ theme: ColorTheme) throws {
    func brightness(_ color: NSColor) -> CGFloat {
        guard let rgb = color.usingColorSpace(.sRGB) else {
            Issue.record("Expected an sRGB palette color")
            return .nan
        }
        func linear(_ v: CGFloat) -> CGFloat { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent) + 0.0722 * linear(rgb.blueComponent)
    }
    let colors = theme.colors
    for name in [NSAppearance.Name.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua] {
        let appearance = try #require(NSAppearance(named: name))
        appearance.performAsCurrentDrawingAppearance {
            let pairs = [
                (colors.foreground, colors.nsCard),
                (colors.mutedForeground, colors.windowBackground),
                (colors.mutedForeground, NSColor(colors.hover)),
                (colors.accentForeground, NSColor(colors.selected)),
                (Theme.primaryForeground, NSColor(colors.primary)),
                (Theme.primaryForeground, NSColor(colors.primaryHover)),
                (Theme.primaryForeground, NSColor(colors.primaryActive)),
            ]
            for (foreground, background) in pairs {
                let a = brightness(NSColor(foreground)), b = brightness(background)
                let contrast = (max(a, b) + 0.05) / (min(a, b) + 0.05)
                #expect(contrast >= 4.5, "\(theme) \(name) \(foreground) \(background)")
            }
        }
    }
}
