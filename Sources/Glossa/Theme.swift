import AppKit
#if canImport(GlossaCore)
import GlossaCore
#endif
import Observation
import SwiftUI

enum ColorTheme: String, CaseIterable, Sendable {
    case indigo, teal, sky

    static let `default`: Self = .teal

    @MainActor var colors: Theme.Palette {
        switch self {
        case .indigo: Theme.indigo
        case .teal: Theme.teal
        case .sky: Theme.sky
        }
    }
}

// WHY: Swift 6.3 leaves @TaskLocal's synthesized $ projection @MainActor-isolated when declared inside a @MainActor type.
private enum ThemeAccessibilityOverride {
    @TaskLocal static var current: Theme.Accessibility?
}

@MainActor
enum Theme {
    @Observable fileprivate final class Selection {
        var value = ColorTheme.default
    }

    // WHY: AppKit can reuse cached dynamic colours across themes. Bind each NSColor to one palette.
    private static let selection = Selection()
    static var current: ColorTheme {
        get { selection.value }
        set { if selection.value != newValue { selection.value = newValue } }
    }
    private static var colors: Palette { current.colors }

    struct Palette {
        let windowBackground, nsCard, nsBorder: NSColor
        let foreground, muted, mutedForeground, hover, input: Color
        let primary, primaryHover, primaryActive: Color
        let selected, accentForeground, ring, ringHalo, tintBorder: Color
    }

    fileprivate static let indigo = Palette(
        windowBackground: nsDynamic(light: 0xF2F3F7, dark: 0x111217, increased: (0xFFFFFF, 0x000000)),
        nsCard: nsDynamic(light: 0xFFFFFF, dark: 0x1F2025, increased: (0xFFFFFF, 0x121212)),
        nsBorder: nsDynamic(light: 0xDFE1E8, dark: 0x343A44, increased: (0x454545, 0xDADADA)),
        foreground: dynamic(light: 0x1C222B, dark: 0xEAECF2, increased: (0x000000, 0xFFFFFF)),
        muted: dynamic(light: 0xEFF0F5, dark: 0x242933),
        mutedForeground: dynamic(light: 0x60646C, dark: 0xB0B4BA, increased: (0x181818, 0xF7F7F7)),
        hover: dynamic(light: 0xE7E8EF, dark: 0x2B313C),
        input: dynamic(light: 0xD9D9E0, dark: 0x43484E, increased: (0x454545, 0xDADADA)),
        primary: dynamic(light: 0x4A56C8, dark: 0x525EC9),
        primaryHover: dynamic(light: 0x3E49B0, dark: 0x5A66D1),
        primaryActive: dynamic(light: 0x3540A3, dark: 0x4652BE),
        selected: dynamic(light: 0xEAEFFC, dark: 0x272D47),
        accentForeground: dynamic(light: 0x424EB8, dark: 0xA3AEFF, increased: (0x1F2863, 0xFFFFFF)),
        ring: dynamic(light: 0x4A56C8, dark: 0xA3AEFF, increased: (0x1F2863, 0xFFFFFF)),
        ringHalo: dynamic(light: 0xD2D8F5, dark: 0x3D435C),
        tintBorder: dynamic(light: 0xC5CDF0, dark: 0x535B80, increased: (0x1F2863, 0xFFFFFF))
    )

    fileprivate static let teal = Palette(
        windowBackground: nsDynamic(light: 0xEFF6F5, dark: 0x091413, increased: (0xFFFFFF, 0x000000)),
        nsCard: nsDynamic(light: 0xFDFFFF, dark: 0x1A2221, increased: (0xFFFFFF, 0x121212)),
        nsBorder: nsDynamic(light: 0xDBE4E1, dark: 0x303D3B, increased: (0x454545, 0xDADADA)),
        foreground: dynamic(light: 0x192724, dark: 0xE5ECEA, increased: (0x000000, 0xFFFFFF)),
        muted: dynamic(light: 0xEBF3F2, dark: 0x1E2B2A),
        mutedForeground: dynamic(light: 0x5F6563, dark: 0xADB5B2, increased: (0x181818, 0xF7F7F7)),
        hover: dynamic(light: 0xE3EBEA, dark: 0x263332),
        input: dynamic(light: 0xD7DAD9, dark: 0x444947, increased: (0x454545, 0xDADADA)),
        primary: dynamic(light: 0x177874, dark: 0x1B7D79),
        primaryHover: dynamic(light: 0x126360, dark: 0x1D827E),
        primaryActive: dynamic(light: 0x0F5855, dark: 0x18706C),
        selected: dynamic(light: 0xE6F3F2, dark: 0x213D3B),
        accentForeground: dynamic(light: 0x146B68, dark: 0x86C7C3, increased: (0x084745, 0xFFFFFF)),
        ring: dynamic(light: 0x177874, dark: 0x86C7C3, increased: (0x084745, 0xFFFFFF)),
        ringHalo: dynamic(light: 0xC1DEDC, dark: 0x354B49),
        tintBorder: dynamic(light: 0xB3D4D2, dark: 0x496966, increased: (0x084745, 0xFFFFFF))
    )

    fileprivate static let sky = Palette(
        windowBackground: nsDynamic(light: 0xF3F5F9, dark: 0x0E1419, increased: (0xFFFFFF, 0x000000)),
        nsCard: nsDynamic(light: 0xFEFEFF, dark: 0x1C2025, increased: (0xFFFFFF, 0x121212)),
        nsBorder: nsDynamic(light: 0xDCE1EA, dark: 0x2E3B46, increased: (0x454545, 0xDADADA)),
        foreground: dynamic(light: 0x18232B, dark: 0xE8EDF2, increased: (0x000000, 0xFFFFFF)),
        muted: dynamic(light: 0xEDF1F7, dark: 0x1B2A36),
        mutedForeground: dynamic(light: 0x60646C, dark: 0xB0B4BA, increased: (0x181818, 0xF7F7F7)),
        hover: dynamic(light: 0xE5E9F0, dark: 0x23323E),
        input: dynamic(light: 0xD9D9E0, dark: 0x43484E, increased: (0x454545, 0xDADADA)),
        primary: dynamic(light: 0x226EB5, dark: 0x2671B8),
        primaryHover: dynamic(light: 0x1B5B97, dark: 0x2B78C2),
        primaryActive: dynamic(light: 0x174F85, dark: 0x2365A3),
        selected: dynamic(light: 0xE9F2FA, dark: 0x1E384F),
        accentForeground: dynamic(light: 0x1D62A3, dark: 0x7DBCF5, increased: (0x0A3E6B, 0xFFFFFF)),
        ring: dynamic(light: 0x226EB5, dark: 0x7DBCF5, increased: (0x0A3E6B, 0xFFFFFF)),
        ringHalo: dynamic(light: 0xC2D9ED, dark: 0x31475B),
        tintBorder: dynamic(light: 0xB3CEE6, dark: 0x42627F, increased: (0x0A3E6B, 0xFFFFFF))
    )

    static var background: Color { Color(nsColor: windowBackground) }
    static var windowBackground: NSColor { colors.windowBackground }
    static var card: Color { Color(nsColor: nsCard) }
    static var popover: Color { card }
    static var nsCard: NSColor { colors.nsCard }
    static var nsBorder: NSColor { colors.nsBorder }
    static let nsShadowTint = NSColor.black
    static var foreground: Color { colors.foreground }
    static var muted: Color { colors.muted }
    static var mutedForeground: Color { colors.mutedForeground }
    static var subtleForeground: Color { mutedForeground }
    static var hover: Color { colors.hover }
    static var border: Color { Color(nsColor: nsBorder) }
    static var input: Color { colors.input }
    static var primary: Color { colors.primary }
    static var primaryHover: Color { colors.primaryHover }
    static var primaryActive: Color { colors.primaryActive }
    static let primaryForeground = Color.white
    static var selected: Color { colors.selected }
    static var accent: Color { selected }
    static var accentForeground: Color { colors.accentForeground }
    static var ring: Color { colors.ring }
    static var ringHalo: Color { colors.ringHalo }
    static var link: Color { accentForeground }
    static var tintBorder: Color { colors.tintBorder }

    static let success = dynamic(light: 0x27A644, dark: 0x27A644)
    static let successText = dynamic(light: 0x193B2D, dark: 0x3DD68C, increased: (0x193B2D, 0xFAF9F5))
    static let successSoft = dynamic(light: 0xD8ECD9, dark: 0x263A29)
    static let warningText = dynamic(light: 0xA44D00, dark: 0xFFCA16, increased: (0x641723, 0xFAF9F5))
    static let warningSoft = dynamic(light: 0xF8EDC4, dark: 0x4E451D)
    static let dangerText = dynamic(light: 0x641723, dark: 0xFF9592, increased: (0x641723, 0xFAF9F5))
    static let dangerSoft = dynamic(light: 0xF8DFDC, dark: 0x462E2C)
    static let dangerBorder = dynamic(light: 0xE4A09A, dark: 0x924F4D)
    // WHY: An ink swatch can have the colour of the bar it sits on. The ring takes the opposite tone, so black and white stay visible.
    static let swatchRing = Color(nsColor: NSColor(name: nil) { appearance in
        let isDark = Theme.isDark(appearance)
        let high = Accessibility.current(for: appearance).increasesContrast
        return isDark ? .white.withAlphaComponent(high ? 0.8 : 0.42) : .black.withAlphaComponent(high ? 0.7 : 0.28)
    })
    static let selectionFloatRim = Color(nsColor: NSColor(name: nil) { appearance in
        let isDark = Theme.isDark(appearance)
        let high = Accessibility.current(for: appearance).increasesContrast
        return isDark ? .white.withAlphaComponent(high ? 0.80 : 0.14) : .black.withAlphaComponent(high ? 0.70 : 0.12)
    })
    static let shadowTint = dynamic(light: 0x000000, dark: 0x000000)

    enum Radius {
        static let sm: CGFloat = 4
        static let md: CGFloat = 6
        static let lg: CGFloat = 8
        static let xl: CGFloat = 10
    }

    enum FontSize {
        static let xs: CGFloat = 11
        static let sm: CGFloat = 12
        static let base: CGFloat = 13
        static let md: CGFloat = 14
        static let lg: CGFloat = 16
        static let xl: CGFloat = 20
    }

    nonisolated static func isDark(_ appearance: NSAppearance? = nil) -> Bool {
        let resolved = appearance ?? NSAppearance.currentDrawing()
        if resolved.name == .darkAqua || resolved.name == .accessibilityHighContrastDarkAqua {
            return true
        }
        let match = resolved.bestMatch(from: [.accessibilityHighContrastDarkAqua, .accessibilityHighContrastAqua, .darkAqua, .aqua])
        return match == .darkAqua || match == .accessibilityHighContrastDarkAqua
    }

    nonisolated static func isHighContrast(_ appearance: NSAppearance? = nil) -> Bool {
        if let override = ThemeAccessibilityOverride.current { return override.increasesContrast }
        let resolved = appearance ?? NSAppearance.currentDrawing()
        if resolved.name == .accessibilityHighContrastAqua || resolved.name == .accessibilityHighContrastDarkAqua {
            return true
        }
        switch resolved.bestMatch(from: [.accessibilityHighContrastDarkAqua, .accessibilityHighContrastAqua, .darkAqua, .aqua]) {
        case .accessibilityHighContrastDarkAqua, .accessibilityHighContrastAqua: return true
        default: return NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        }
    }

    struct Accessibility: Equatable, Sendable {
        var increasesContrast = false
        var reducesTransparency = false

        nonisolated static func current(for appearance: NSAppearance? = nil) -> Accessibility {
            if let override = ThemeAccessibilityOverride.current { return override }
            return Accessibility(increasesContrast: isHighContrast(appearance),
                                 reducesTransparency: NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency)
        }
    }

    // WHY: AppKit collapses high-contrast NSAppearance names to plain Aqua while the system toggle is off.
    static func resolved(_ color: Color, for accessibility: Accessibility = .init(), dark: Bool = false) -> NSColor? {
        guard let appearance = NSAppearance(named: dark ? .darkAqua : .aqua) else { return nil }
        return ThemeAccessibilityOverride.$current.withValue(accessibility) {
            var resolved: NSColor?
            appearance.performAsCurrentDrawingAppearance {
                resolved = NSColor(color).usingColorSpace(.sRGB)
            }
            return resolved
        }
    }

    nonisolated static func resolved(_ nsColor: NSColor, for accessibility: Accessibility = .init(), dark: Bool = false) -> NSColor? {
        guard let appearance = NSAppearance(named: dark ? .darkAqua : .aqua) else { return nil }
        return ThemeAccessibilityOverride.$current.withValue(accessibility) {
            var resolved: NSColor?
            appearance.performAsCurrentDrawingAppearance {
                resolved = nsColor.usingColorSpace(.sRGB)
            }
            return resolved
        }
    }

    // WHY: The system flags are global and read-only. Taking them as a value lets a test check every combination on any Mac.
    struct Adaptive: Sendable, Equatable {
        struct Tone: Sendable, Equatable {
            let hex: UInt32
            var alpha: CGFloat = 1
        }

        let light: Tone
        let dark: Tone
        let highContrastLight: Tone
        let highContrastDark: Tone
        var isSurface = false

        nonisolated var standard: Tone { light }
        nonisolated var highContrast: Tone { highContrastLight }

        nonisolated init(light: Tone, dark: Tone, highContrastLight: Tone? = nil, highContrastDark: Tone? = nil,
                         isSurface: Bool = false) {
            self.light = light
            self.dark = dark
            self.highContrastLight = highContrastLight ?? light
            self.highContrastDark = highContrastDark ?? dark
            self.isSurface = isSurface
        }

        nonisolated init(standard: Tone, dark: Tone? = nil, highContrast: Tone, highContrastDark: Tone? = nil,
                         isSurface: Bool = false) {
            self.light = standard
            self.dark = dark ?? standard
            self.highContrastLight = highContrast
            self.highContrastDark = highContrastDark ?? highContrast
            self.isSurface = isSurface
        }

        nonisolated func resolved(for accessibility: Accessibility = .init(), dark isDark: Bool = false) -> NSColor {
            let tone = accessibility.increasesContrast
                ? (isDark ? highContrastDark : highContrastLight)
                : (isDark ? dark : light)
            return rgb(tone.hex).withAlphaComponent(isSurface && accessibility.reducesTransparency ? 1 : tone.alpha)
        }

        nonisolated var nsColor: NSColor {
            NSColor(name: nil) { appearance in
                resolved(for: .current(for: appearance), dark: Theme.isDark(appearance))
            }
        }

        nonisolated var color: Color { Color(nsColor: nsColor) }
    }

    nonisolated fileprivate static func nsInvariant(_ standard: UInt32, alpha: CGFloat = 1, highContrast: UInt32? = nil,
                                                    highContrastAlpha: CGFloat? = nil) -> NSColor {
        Adaptive(standard: .init(hex: standard, alpha: alpha),
                 highContrast: .init(hex: highContrast ?? standard, alpha: highContrastAlpha ?? alpha)).nsColor
    }

    // WHY: Cool-mist Light scrim and deeper Dark scrim preserve screen legibility without dumping muddy neutral cement onto white desktops.
    enum Overlay {
        nonisolated static let dimToken = Adaptive(
            light: .init(hex: 0x0B0F19, alpha: 0.20),
            dark: .init(hex: 0x06080E, alpha: 0.34),
            highContrastLight: .init(hex: 0x0B0F19, alpha: 0.32),
            highContrastDark: .init(hex: 0x000000, alpha: 0.48)
        )
        nonisolated static let dim = dimToken.nsColor
        nonisolated static let pillFillToken = Adaptive(standard: .init(hex: 0x000000, alpha: 0.72), highContrast: .init(hex: 0x000000), isSurface: true)
        nonisolated static let pillFill = pillFillToken.nsColor
        nonisolated static let pillText = rgb(0xFCFCFD)
        nonisolated static let lightFillToken = Adaptive(standard: .init(hex: 0xFCFCFD, alpha: 0.94), highContrast: .init(hex: 0xFFFFFF), isSurface: true)
        nonisolated static let lightFill = lightFillToken.nsColor

        nonisolated static let reticleInnerToken = Adaptive(
            light: .init(hex: 0xFFFFFF, alpha: 0.96),
            dark: .init(hex: 0xFFFFFF, alpha: 0.94),
            highContrastLight: .init(hex: 0xFFFFFF, alpha: 1.00),
            highContrastDark: .init(hex: 0xFFFFFF, alpha: 1.00)
        )
        nonisolated static let reticleInner = reticleInnerToken.nsColor
        nonisolated static let reticleOuterToken = Adaptive(
            light: .init(hex: 0x0B0F19, alpha: 0.40),
            dark: .init(hex: 0x000000, alpha: 0.60),
            highContrastLight: .init(hex: 0x000000, alpha: 1.00),
            highContrastDark: .init(hex: 0x000000, alpha: 1.00)
        )
        nonisolated static let reticleOuter = reticleOuterToken.nsColor
        nonisolated static let reticleInnerHighContrastWidth: CGFloat = 1.5
        nonisolated static let reticleOuterHighContrastWidth: CGFloat = 1.0

        nonisolated static let detectStrokeWidth: CGFloat = 1.5
        @MainActor static var detectStroke: NSColor { Theme.HUD.nsPrimaryFill }
        nonisolated static let detectInner = rgb(0xFFFFFF).withAlphaComponent(0.90)
        @MainActor static var detectWashToken: Adaptive {
            let primary = Theme.HUD.currentPrimaryPair
            return Adaptive(
                light: .init(hex: primary.light, alpha: 0.07),
                dark: .init(hex: primary.dark, alpha: 0.10),
                highContrastLight: .init(hex: primary.light, alpha: 0.12),
                highContrastDark: .init(hex: primary.dark, alpha: 0.16)
            )
        }
        @MainActor static var detectWash: NSColor { detectWashToken.nsColor }

        nonisolated static let handleSize: CGFloat = 8.5
        nonisolated static let handleCoreSize: CGFloat = 7.75
        nonisolated static let handleActiveSize: CGFloat = 10.0
        nonisolated static let handleCasingWidth: CGFloat = 0.75
        nonisolated static let handleActiveRingWidth: CGFloat = 1.75
        nonisolated static let handleFill = rgb(0xFFFFFF)
        nonisolated static let handleCasingToken = Adaptive(
            light: .init(hex: 0x0B0F19, alpha: 0.38),
            dark: .init(hex: 0x000000, alpha: 0.54),
            highContrastLight: .init(hex: 0x000000, alpha: 1.00),
            highContrastDark: .init(hex: 0x000000, alpha: 1.00)
        )
        nonisolated static let handleCasing = handleCasingToken.nsColor
        nonisolated static let handleShadowToken = Adaptive(
            light: .init(hex: 0x0B0F19, alpha: 0.20),
            dark: .init(hex: 0x000000, alpha: 0.32),
            highContrastLight: .init(hex: 0x0B0F19, alpha: 0.28),
            highContrastDark: .init(hex: 0x000000, alpha: 0.42)
        )
        nonisolated static let handleShadowColor = handleShadowToken.nsColor
        nonisolated static var handleShadow: NSColor { handleShadowColor }
        nonisolated static let handleShadowRadius: CGFloat = 2.5
        nonisolated static let handleShadowY: CGFloat = 1.0
        @MainActor static var handleActiveRingToken: Adaptive {
            switch Theme.current {
            case .teal:
                Adaptive(light: .init(hex: 0x177874), dark: .init(hex: 0x4DBDB8),
                         highContrastLight: .init(hex: 0x084745), highContrastDark: .init(hex: 0xFFFFFF))
            case .sky:
                Adaptive(light: .init(hex: 0x226EB5), dark: .init(hex: 0x5AA6ED),
                         highContrastLight: .init(hex: 0x0A3E6B), highContrastDark: .init(hex: 0xFFFFFF))
            case .indigo:
                Adaptive(light: .init(hex: 0x4A56C8), dark: .init(hex: 0x828DF2),
                         highContrastLight: .init(hex: 0x1F2863), highContrastDark: .init(hex: 0xFFFFFF))
            }
        }
        @MainActor static var handleActiveRing: NSColor { handleActiveRingToken.nsColor }
    }

    // WHY: Floating pins frame arbitrary screenshot hues; neutral micro-rims preserve colour accuracy in both appearances.
    enum Pin {
        nonisolated static let rimWidth: CGFloat = 0.5
        nonisolated static let outerRimToken = Adaptive(standard: .init(hex: 0x000000, alpha: 0.24), highContrast: .init(hex: 0x000000, alpha: 0.90),
                                                      highContrastDark: .init(hex: 0xFFFFFF, alpha: 0.90))
        nonisolated static let outerRim = outerRimToken.nsColor
        nonisolated static let cardSpecular = nsInvariant(0xFFFFFF, alpha: 0.12, highContrastAlpha: 0.45)
        nonisolated static let cardSpecularBottom = nsInvariant(0xFFFFFF, alpha: 0.02, highContrastAlpha: 0.16)
        nonisolated static let flushRimToken = Adaptive(standard: .init(hex: 0x000000, alpha: 0.18), highContrast: .init(hex: 0x000000, alpha: 0.85),
                                                      highContrastDark: .init(hex: 0xFFFFFF, alpha: 0.85))
        nonisolated static let flushRim = flushRimToken.nsColor
        nonisolated static let editingInner = nsInvariant(0xFFFFFF, alpha: 0.92, highContrast: 0xFFFFFF, highContrastAlpha: 1)
        nonisolated static let editingOuter = nsInvariant(0x000000, alpha: 0.52, highContrast: 0x000000, highContrastAlpha: 1)
    }

    // WHY: Floating HUD bars resolve 4-way between alabaster frosted glass in Light Mode and obsidian glass in Dark Mode while honouring Increase Contrast and Reduce Transparency.
    @MainActor
    enum HUD {
        fileprivate struct AccentPalette: Sendable {
            let primaryLight: UInt32
            let primaryDark: UInt32
            let accentToken, primaryFillToken, primaryHoverToken, primaryActiveToken: Adaptive
            let nsAccent, nsPrimaryFill, nsPrimaryHover, nsPrimaryActive: NSColor
            let accent, primaryFill, primaryHover, primaryActive: Color
        }

        nonisolated private static func makeAccentPalette(
            accentLight: UInt32, accentDark: UInt32, accentHCLight: UInt32,
            primaryLight: UInt32, primaryDark: UInt32,
            hoverLight: UInt32, hoverDark: UInt32,
            activeLight: UInt32, activeDark: UInt32
        ) -> AccentPalette {
            let accentToken = Adaptive(
                light: .init(hex: accentLight),
                dark: .init(hex: accentDark),
                highContrastLight: .init(hex: accentHCLight),
                highContrastDark: .init(hex: 0xFFFFFF)
            )
            let primaryFillToken = Adaptive(light: .init(hex: primaryLight), dark: .init(hex: primaryDark))
            let primaryHoverToken = Adaptive(light: .init(hex: hoverLight), dark: .init(hex: hoverDark))
            let primaryActiveToken = Adaptive(light: .init(hex: activeLight), dark: .init(hex: activeDark))
            return AccentPalette(
                primaryLight: primaryLight,
                primaryDark: primaryDark,
                accentToken: accentToken,
                primaryFillToken: primaryFillToken,
                primaryHoverToken: primaryHoverToken,
                primaryActiveToken: primaryActiveToken,
                nsAccent: accentToken.nsColor,
                nsPrimaryFill: primaryFillToken.nsColor,
                nsPrimaryHover: primaryHoverToken.nsColor,
                nsPrimaryActive: primaryActiveToken.nsColor,
                accent: accentToken.color,
                primaryFill: primaryFillToken.color,
                primaryHover: primaryHoverToken.color,
                primaryActive: primaryActiveToken.color
            )
        }

        // WHY: Light frosted HUD surfaces over a dark backdrop can drop down to #D5DCE4; deeper Light accents guarantee >= 4.8:1 glyph contrast.
        nonisolated private static let indigoPalette = makeAccentPalette(
            accentLight: 0x424EB8, accentDark: 0xA3AEFF, accentHCLight: 0x1F2863,
            primaryLight: 0x4A56C8, primaryDark: 0x525EC9,
            hoverLight: 0x3E49B0, hoverDark: 0x5A66D1,
            activeLight: 0x3540A3, activeDark: 0x4652BE
        )
        nonisolated private static let tealPalette = makeAccentPalette(
            accentLight: 0x035A57, accentDark: 0x86C7C3, accentHCLight: 0x084745,
            primaryLight: 0x177874, primaryDark: 0x1B7D79,
            hoverLight: 0x126360, hoverDark: 0x1D827E,
            activeLight: 0x0F5855, activeDark: 0x18706C
        )
        nonisolated private static let skyPalette = makeAccentPalette(
            accentLight: 0x00528A, accentDark: 0x7DBCF5, accentHCLight: 0x0A3E6B,
            primaryLight: 0x226EB5, primaryDark: 0x2671B8,
            hoverLight: 0x1B5B97, hoverDark: 0x2B78C2,
            activeLight: 0x174F85, activeDark: 0x2365A3
        )

        private static var palette: AccentPalette {
            switch Theme.current {
            case .indigo: indigoPalette
            case .teal: tealPalette
            case .sky: skyPalette
            }
        }

        fileprivate static var currentPrimaryPair: (light: UInt32, dark: UInt32) {
            (palette.primaryLight, palette.primaryDark)
        }

        nonisolated static let surfaceToken = Adaptive(
            light: .init(hex: 0xF2F4F8, alpha: 0.88),
            dark: .init(hex: 0x181B22, alpha: 0.88),
            highContrastLight: .init(hex: 0xFFFFFF, alpha: 1.00),
            highContrastDark: .init(hex: 0x0B0C0F, alpha: 1.00),
            isSurface: true
        )
        nonisolated static let nsSurface = surfaceToken.nsColor
        nonisolated static let surface = surfaceToken.color

        nonisolated static let surfaceOpaqueToken = Adaptive(
            light: .init(hex: 0xF2F4F8, alpha: 1.00),
            dark: .init(hex: 0x181B22, alpha: 1.00),
            highContrastLight: .init(hex: 0xFFFFFF, alpha: 1.00),
            highContrastDark: .init(hex: 0x0B0C0F, alpha: 1.00),
            isSurface: true
        )
        nonisolated static let nsSurfaceOpaque = surfaceOpaqueToken.nsColor
        nonisolated static let surfaceOpaque = surfaceOpaqueToken.color

        nonisolated static let subBarSurfaceToken = Adaptive(
            light: .init(hex: 0xECEFF4, alpha: 0.90),
            dark: .init(hex: 0x15181F, alpha: 0.88),
            highContrastLight: .init(hex: 0xFFFFFF, alpha: 1.00),
            highContrastDark: .init(hex: 0x0B0C0F, alpha: 1.00),
            isSurface: true
        )
        nonisolated static let nsSubBarSurface = subBarSurfaceToken.nsColor
        nonisolated static let subBarSurface = subBarSurfaceToken.color

        nonisolated static let subBarSurfaceOpaqueToken = Adaptive(
            light: .init(hex: 0xECEFF4, alpha: 1.00),
            dark: .init(hex: 0x15181F, alpha: 1.00),
            highContrastLight: .init(hex: 0xFFFFFF, alpha: 1.00),
            highContrastDark: .init(hex: 0x0B0C0F, alpha: 1.00),
            isSurface: true
        )
        nonisolated static let nsSubBarSurfaceOpaque = subBarSurfaceOpaqueToken.nsColor
        nonisolated static let subBarSurfaceOpaque = subBarSurfaceOpaqueToken.color

        nonisolated static let badgeFillToken = Adaptive(
            light: .init(hex: 0xF2F4F8, alpha: 0.92),
            dark: .init(hex: 0x181B22, alpha: 0.90),
            highContrastLight: .init(hex: 0xFFFFFF, alpha: 1.00),
            highContrastDark: .init(hex: 0x0B0C0F, alpha: 1.00),
            isSurface: true
        )
        nonisolated static let nsBadgeFill = badgeFillToken.nsColor
        nonisolated static let badgeFill = badgeFillToken.color

        nonisolated static func selectedSurfaceToken(for theme: ColorTheme) -> Adaptive {
            let hcLight: UInt32 = switch theme {
            case .teal: 0xD5ECEA
            case .sky: 0xD6E8FA
            case .indigo: 0xDFE2FA
            }
            return Adaptive(
                light: .init(hex: 0xFFFFFF, alpha: 1.00),
                dark: .init(hex: 0x282D38, alpha: 1.00),
                highContrastLight: .init(hex: hcLight, alpha: 1.00),
                highContrastDark: .init(hex: 0x1E3D3B, alpha: 1.00)
            )
        }
        static var selectedSurfaceToken: Adaptive { selectedSurfaceToken(for: Theme.current) }
        static var nsSelectedSurface: NSColor { selectedSurfaceToken.nsColor }
        static var selectedSurface: Color { selectedSurfaceToken.color }

        nonisolated static func selectedForegroundToken(for theme: ColorTheme) -> Adaptive {
            switch theme {
            case .teal:
                Adaptive(light: .init(hex: 0x115E5A), dark: .init(hex: 0x86DFDA),
                         highContrastLight: .init(hex: 0x084745), highContrastDark: .init(hex: 0xFFFFFF))
            case .sky:
                Adaptive(light: .init(hex: 0x0D528A), dark: .init(hex: 0x8AC4FA),
                         highContrastLight: .init(hex: 0x0A3E6B), highContrastDark: .init(hex: 0xFFFFFF))
            case .indigo:
                Adaptive(light: .init(hex: 0x3B46AA), dark: .init(hex: 0xA8B2FF),
                         highContrastLight: .init(hex: 0x1F2863), highContrastDark: .init(hex: 0xFFFFFF))
            }
        }
        static var selectedForegroundToken: Adaptive { selectedForegroundToken(for: Theme.current) }
        static var nsSelectedForeground: NSColor { selectedForegroundToken.nsColor }
        static var selectedForeground: Color { selectedForegroundToken.color }

        static var selectedRimGradient: LinearGradient {
            let primaryHex = currentPrimaryPair.light
            let top = Adaptive(
                light: .init(hex: primaryHex, alpha: 0.22),
                dark: .init(hex: 0xFFFFFF, alpha: 0.15),
                highContrastLight: selectedForegroundToken.highContrastLight,
                highContrastDark: .init(hex: 0xFFFFFF, alpha: 1.00)
            ).color
            let bottom = Adaptive(
                light: .init(hex: primaryHex, alpha: 0.22),
                dark: .init(hex: 0xFFFFFF, alpha: 0.05),
                highContrastLight: selectedForegroundToken.highContrastLight,
                highContrastDark: .init(hex: 0xFFFFFF, alpha: 1.00)
            ).color
            return LinearGradient(stops: [.init(color: top, location: 0), .init(color: bottom, location: 1)],
                                  startPoint: .top, endPoint: .bottom)
        }

        nonisolated static let selectedShadowToken = Adaptive(
            light: .init(hex: 0x0F172A, alpha: 0.09),
            dark: .init(hex: 0x000000, alpha: 0.36),
            highContrastLight: .init(hex: 0x000000, alpha: 0.00),
            highContrastDark: .init(hex: 0x000000, alpha: 0.00)
        )
        nonisolated static let selectedShadowColor = selectedShadowToken.color
        nonisolated static let selectedShadowRadius: CGFloat = 1.5
        nonisolated static let selectedShadowY: CGFloat = 0.75

        nonisolated static let hoverToken = Adaptive(
            light: .init(hex: 0x0F172A, alpha: 0.05),
            dark: .init(hex: 0xFFFFFF, alpha: 0.075),
            highContrastLight: .init(hex: 0xDFE3EC, alpha: 1.00),
            highContrastDark: .init(hex: 0x343844, alpha: 1.00)
        )
        nonisolated static let nsHover = hoverToken.nsColor
        nonisolated static let hover = hoverToken.color

        nonisolated static let pressedToken = Adaptive(
            light: .init(hex: 0x0F172A, alpha: 0.09),
            dark: .init(hex: 0xFFFFFF, alpha: 0.13),
            highContrastLight: .init(hex: 0xC2C9DA, alpha: 1.00),
            highContrastDark: .init(hex: 0x646B80, alpha: 1.00)
        )
        nonisolated static let nsPressed = pressedToken.nsColor
        nonisolated static let pressed = pressedToken.color

        nonisolated static let elevatedToken = Adaptive(
            light: .init(hex: 0xEDEFF5, alpha: 1.00),
            dark: .init(hex: 0x22252D, alpha: 1.00),
            highContrastLight: .init(hex: 0xDFE3EC, alpha: 1.00),
            highContrastDark: .init(hex: 0x343844, alpha: 1.00)
        )
        nonisolated static let nsElevated = elevatedToken.nsColor
        nonisolated static let elevated = elevatedToken.color

        nonisolated static let outerKeylineWidth: CGFloat = 0.5
        nonisolated static let innerRimWidth: CGFloat = 0.5
        nonisolated static let innerRimHighContrastWidth: CGFloat = 1.0
        nonisolated static let outerKeylineToken = Adaptive(
            light: .init(hex: 0x0F172A, alpha: 0.15),
            dark: .init(hex: 0x000000, alpha: 0.68),
            highContrastLight: .init(hex: 0x181C24, alpha: 0.85),
            highContrastDark: .init(hex: 0x000000, alpha: 1.00)
        )
        nonisolated static let nsOuterKeyline = outerKeylineToken.nsColor
        nonisolated static let outerKeyline = outerKeylineToken.color

        nonisolated static let specularTopToken = Adaptive(
            light: .init(hex: 0xFFFFFF, alpha: 0.95),
            dark: .init(hex: 0xFFFFFF, alpha: 0.15),
            highContrastLight: .init(hex: 0x181C24, alpha: 0.70),
            highContrastDark: .init(hex: 0xFFFFFF, alpha: 0.72)
        )
        nonisolated static let nsSpecularTop = specularTopToken.nsColor
        nonisolated static let specularTop = specularTopToken.color

        nonisolated static let specularMidToken = Adaptive(
            light: .init(hex: 0xFFFFFF, alpha: 0.45),
            dark: .init(hex: 0xFFFFFF, alpha: 0.06),
            highContrastLight: .init(hex: 0x181C24, alpha: 0.70),
            highContrastDark: .init(hex: 0xFFFFFF, alpha: 0.72)
        )
        nonisolated static let nsSpecularMid = specularMidToken.nsColor
        nonisolated static let specularMid = specularMidToken.color

        nonisolated static let specularBottomToken = Adaptive(
            light: .init(hex: 0xFFFFFF, alpha: 0.15),
            dark: .init(hex: 0xFFFFFF, alpha: 0.02),
            highContrastLight: .init(hex: 0x181C24, alpha: 0.70),
            highContrastDark: .init(hex: 0xFFFFFF, alpha: 0.72)
        )
        nonisolated static let nsSpecularBottom = specularBottomToken.nsColor
        nonisolated static let specularBottom = specularBottomToken.color

        nonisolated static let highContrastRimToken = Adaptive(
            light: .init(hex: 0x181C24, alpha: 0.70),
            dark: .init(hex: 0xFFFFFF, alpha: 0.72),
            highContrastLight: .init(hex: 0x181C24, alpha: 0.70),
            highContrastDark: .init(hex: 0xFFFFFF, alpha: 0.72)
        )
        nonisolated static let nsHighContrastRim = highContrastRimToken.nsColor
        nonisolated static let highContrastRim = highContrastRimToken.color

        nonisolated static let specularGradient = LinearGradient(
            stops: [
                .init(color: specularTop, location: 0),
                .init(color: specularMid, location: 0.5),
                .init(color: specularBottom, location: 1),
            ],
            startPoint: .top,
            endPoint: .bottom
        )

        nonisolated static func makeSpecularGradient(for appearance: NSAppearance? = nil) -> CGGradient? {
            guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
            let dark = Theme.isDark(appearance)
            let alphas: (CGFloat, CGFloat, CGFloat) = dark ? (0.15, 0.06, 0.02) : (0.95, 0.45, 0.15)
            let colors = [
                CGColor(srgbRed: 1, green: 1, blue: 1, alpha: alphas.0),
                CGColor(srgbRed: 1, green: 1, blue: 1, alpha: alphas.1),
                CGColor(srgbRed: 1, green: 1, blue: 1, alpha: alphas.2),
            ] as CFArray
            let locations: [CGFloat] = [0, 0.5, 1]
            return CGGradient(colorsSpace: space, colors: colors, locations: locations)
        }

        nonisolated static let innerRimToken = Adaptive(
            light: .init(hex: 0x0F172A, alpha: 0.18),
            dark: .init(hex: 0xFFFFFF, alpha: 0.18),
            highContrastLight: .init(hex: 0x181C24, alpha: 0.70),
            highContrastDark: .init(hex: 0xFFFFFF, alpha: 0.72)
        )
        nonisolated static let nsInnerRim = innerRimToken.nsColor
        nonisolated static let innerRim = innerRimToken.color

        nonisolated static let dividerToken = Adaptive(
            light: .init(hex: 0x0F172A, alpha: 0.10),
            dark: .init(hex: 0xFFFFFF, alpha: 0.11),
            highContrastLight: .init(hex: 0x181C24, alpha: 0.35),
            highContrastDark: .init(hex: 0xFFFFFF, alpha: 0.35)
        )
        nonisolated static let nsDivider = dividerToken.nsColor
        nonisolated static let divider = dividerToken.color

        nonisolated static let foregroundToken = Adaptive(
            light: .init(hex: 0x181C24),
            dark: .init(hex: 0xF2F4F8),
            highContrastLight: .init(hex: 0x000000),
            highContrastDark: .init(hex: 0xFFFFFF)
        )
        nonisolated static let nsForeground = foregroundToken.nsColor
        nonisolated static let foreground = foregroundToken.color

        nonisolated static let secondaryToken = Adaptive(
            light: .init(hex: 0x454C59),
            dark: .init(hex: 0xB8BDC7),
            highContrastLight: .init(hex: 0x181C24),
            highContrastDark: .init(hex: 0xF2F4F8)
        )
        nonisolated static let nsSecondary = secondaryToken.nsColor
        nonisolated static let secondary = secondaryToken.color

        // WHY: Slate-locked muted ink stays >= 4.5:1 even when 0.88/0.86 frosted glass sits over worst-case black or white backdrops.
        nonisolated static let mutedToken = Adaptive(
            light: .init(hex: 0x565D6B),
            dark: .init(hex: 0xA0A6B3),
            highContrastLight: .init(hex: 0x2C323D),
            highContrastDark: .init(hex: 0xD5D9E2)
        )
        nonisolated static let nsMuted = mutedToken.nsColor
        nonisolated static let muted = mutedToken.color

        nonisolated static let disabledToken = Adaptive(
            light: .init(hex: 0xA6AEBD),
            dark: .init(hex: 0x525763),
            highContrastLight: .init(hex: 0x7A8291),
            highContrastDark: .init(hex: 0x6E7482)
        )
        nonisolated static let nsDisabled = disabledToken.nsColor
        nonisolated static let disabled = disabledToken.color

        static var accentToken: Adaptive { palette.accentToken }
        static var nsAccent: NSColor { palette.nsAccent }
        static var accent: Color { palette.accent }
        static var nsPrimaryFill: NSColor { palette.nsPrimaryFill }
        static var primaryFill: Color { palette.primaryFill }
        static var nsPrimaryHover: NSColor { palette.nsPrimaryHover }
        static var primaryHover: Color { palette.primaryHover }
        static var nsPrimaryActive: NSColor { palette.nsPrimaryActive }
        static var primaryActive: Color { palette.primaryActive }
        nonisolated static let nsPrimaryForeground = rgb(0xFFFFFF)
        nonisolated static let primaryForeground = Color(nsColor: nsPrimaryForeground)

        // WHY: Anodized low-chroma theme-accent confirm keycap anchors the trailing exit slot with hardware bevels and >=4.5:1 white glyph contrast.
        @MainActor
        enum Keycap {
            enum Interaction: CaseIterable, Sendable {
                case rest, hover, pressed
            }

            struct Stops: Sendable, Equatable {
                let top: Adaptive
                let bottom: Adaptive
            }

            nonisolated static let size: CGFloat = 26
            nonisolated static let radius: CGFloat = 6.5
            nonisolated static let glyphSize: CGFloat = 16
            nonisolated static let bevelWidth: CGFloat = 0.5
            nonisolated static let outerRimWidth: CGFloat = 0.5
            nonisolated static let shadowRadius: CGFloat = 2.5
            nonisolated static let shadowY: CGFloat = 1.0

            nonisolated static func stops(for interaction: Interaction, theme: ColorTheme) -> Stops {
                switch (theme, interaction) {
                case (.teal, .rest):
                    Stops(
                        top: Adaptive(light: .init(hex: 0x1A837E), dark: .init(hex: 0x218D88),
                                      highContrastLight: .init(hex: 0x126360), highContrastDark: .init(hex: 0x176E6B)),
                        bottom: Adaptive(light: .init(hex: 0x146B68), dark: .init(hex: 0x176E6B),
                                         highContrastLight: .init(hex: 0x0E524F), highContrastDark: .init(hex: 0x115956))
                    )
                case (.teal, .hover):
                    Stops(
                        top: Adaptive(light: .init(hex: 0x167571), dark: .init(hex: 0x269691),
                                      highContrastLight: .init(hex: 0x0F5552), highContrastDark: .init(hex: 0x1B7A76)),
                        bottom: Adaptive(light: .init(hex: 0x105E5B), dark: .init(hex: 0x1B7A76),
                                         highContrastLight: .init(hex: 0x0B4240), highContrastDark: .init(hex: 0x146360))
                    )
                case (.teal, .pressed):
                    Stops(
                        top: Adaptive(light: .init(hex: 0x0F5552), dark: .init(hex: 0x156663),
                                      highContrastLight: .init(hex: 0x083836), highContrastDark: .init(hex: 0x0E4D4A)),
                        bottom: Adaptive(light: .init(hex: 0x0F5552), dark: .init(hex: 0x156663),
                                         highContrastLight: .init(hex: 0x083836), highContrastDark: .init(hex: 0x0E4D4A))
                    )
                case (.sky, .rest):
                    Stops(
                        top: Adaptive(light: .init(hex: 0x2676BF), dark: .init(hex: 0x2D7CC7),
                                      highContrastLight: .init(hex: 0x1B5B97), highContrastDark: .init(hex: 0x2166A8)),
                        bottom: Adaptive(light: .init(hex: 0x1D63A6), dark: .init(hex: 0x2166A8),
                                         highContrastLight: .init(hex: 0x14487A), highContrastDark: .init(hex: 0x185087))
                    )
                case (.sky, .hover):
                    Stops(
                        top: Adaptive(light: .init(hex: 0x2068AC), dark: .init(hex: 0x3385D1),
                                      highContrastLight: .init(hex: 0x154C80), highContrastDark: .init(hex: 0x2670B5)),
                        bottom: Adaptive(light: .init(hex: 0x18558F), dark: .init(hex: 0x2670B5),
                                         highContrastLight: .init(hex: 0x103B66), highContrastDark: .init(hex: 0x1C5A96))
                    )
                case (.sky, .pressed):
                    Stops(
                        top: Adaptive(light: .init(hex: 0x154C80), dark: .init(hex: 0x1D5B96),
                                      highContrastLight: .init(hex: 0x0C3054), highContrastDark: .init(hex: 0x144575)),
                        bottom: Adaptive(light: .init(hex: 0x154C80), dark: .init(hex: 0x1D5B96),
                                         highContrastLight: .init(hex: 0x0C3054), highContrastDark: .init(hex: 0x144575))
                    )
                case (.indigo, .rest):
                    Stops(
                        top: Adaptive(light: .init(hex: 0x505CD1), dark: .init(hex: 0x5A66D4),
                                      highContrastLight: .init(hex: 0x3E49B0), highContrastDark: .init(hex: 0x4B57C0)),
                        bottom: Adaptive(light: .init(hex: 0x434FBE), dark: .init(hex: 0x4B57C0),
                                         highContrastLight: .init(hex: 0x323C96), highContrastDark: .init(hex: 0x3C47A3))
                    )
                case (.indigo, .hover):
                    Stops(
                        top: Adaptive(light: .init(hex: 0x4652C2), dark: .init(hex: 0x636FDE),
                                      highContrastLight: .init(hex: 0x343E99), highContrastDark: .init(hex: 0x5360CA)),
                        bottom: Adaptive(light: .init(hex: 0x3A45AA), dark: .init(hex: 0x5360CA),
                                         highContrastLight: .init(hex: 0x293280), highContrastDark: .init(hex: 0x434FAD))
                    )
                case (.indigo, .pressed):
                    Stops(
                        top: Adaptive(light: .init(hex: 0x343E99), dark: .init(hex: 0x434FB3),
                                      highContrastLight: .init(hex: 0x21296B), highContrastDark: .init(hex: 0x333E8F)),
                        bottom: Adaptive(light: .init(hex: 0x343E99), dark: .init(hex: 0x434FB3),
                                         highContrastLight: .init(hex: 0x21296B), highContrastDark: .init(hex: 0x333E8F))
                    )
                }
            }

            static var fillToken: Adaptive { stops(for: .rest, theme: Theme.current).bottom }
            static var nsFill: NSColor { fillToken.nsColor }
            static var fill: Color { fillToken.color }

            static var hoverFillToken: Adaptive { stops(for: .hover, theme: Theme.current).bottom }
            static var nsHoverFill: NSColor { hoverFillToken.nsColor }
            static var hoverFill: Color { hoverFillToken.color }

            static var pressedFillToken: Adaptive { stops(for: .pressed, theme: Theme.current).bottom }
            static var nsPressedFill: NSColor { pressedFillToken.nsColor }
            static var pressedFill: Color { pressedFillToken.color }

            nonisolated static let foregroundToken = Adaptive(
                light: .init(hex: 0xFFFFFF),
                dark: .init(hex: 0xFFFFFF),
                highContrastLight: .init(hex: 0xFFFFFF),
                highContrastDark: .init(hex: 0xFFFFFF)
            )
            nonisolated static let nsForeground = foregroundToken.nsColor
            nonisolated static let foreground = foregroundToken.color

            nonisolated static let disabledFillToken = Adaptive(
                light: .init(hex: 0x0F172A, alpha: 0.08),
                dark: .init(hex: 0xFFFFFF, alpha: 0.10),
                highContrastLight: .init(hex: 0x0F172A, alpha: 0.12),
                highContrastDark: .init(hex: 0xFFFFFF, alpha: 0.14)
            )
            nonisolated static let nsDisabledFill = disabledFillToken.nsColor
            nonisolated static let disabledFill = disabledFillToken.color

            nonisolated static let disabledForegroundToken = Adaptive(
                light: .init(hex: 0x0F172A, alpha: 0.30),
                dark: .init(hex: 0xFFFFFF, alpha: 0.30),
                highContrastLight: .init(hex: 0x0F172A, alpha: 0.45),
                highContrastDark: .init(hex: 0xFFFFFF, alpha: 0.45)
            )
            nonisolated static let nsDisabledForeground = disabledForegroundToken.nsColor
            nonisolated static let disabledForeground = disabledForegroundToken.color

            nonisolated static let bevelTopToken = Adaptive(
                light: .init(hex: 0xFFFFFF, alpha: 0.26),
                dark: .init(hex: 0xFFFFFF, alpha: 0.22),
                highContrastLight: .init(hex: 0xFFFFFF, alpha: 0.32),
                highContrastDark: .init(hex: 0xFFFFFF, alpha: 0.28)
            )
            nonisolated static let bevelTop = bevelTopToken.color

            nonisolated static let bevelBottomToken = Adaptive(
                light: .init(hex: 0xFFFFFF, alpha: 0.03),
                dark: .init(hex: 0xFFFFFF, alpha: 0.03),
                highContrastLight: .init(hex: 0xFFFFFF, alpha: 0.08),
                highContrastDark: .init(hex: 0xFFFFFF, alpha: 0.06)
            )
            nonisolated static let bevelBottom = bevelBottomToken.color

            nonisolated static let bevelGradient = LinearGradient(
                stops: [
                    .init(color: bevelTop, location: 0),
                    .init(color: bevelBottom, location: 1),
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            nonisolated static func outerRimToken(for theme: ColorTheme) -> Adaptive {
                let lightHex: UInt32 = switch theme {
                case .teal: 0x0A3D3A
                case .sky: 0x0D3B66
                case .indigo: 0x22297A
                }
                return Adaptive(
                    light: .init(hex: lightHex, alpha: 0.32),
                    dark: .init(hex: 0x000000, alpha: 0.45),
                    highContrastLight: .init(hex: 0x000000, alpha: 0.85),
                    highContrastDark: .init(hex: 0xFFFFFF, alpha: 0.85)
                )
            }
            static var outerRimToken: Adaptive { outerRimToken(for: Theme.current) }
            static var nsOuterRim: NSColor { outerRimToken.nsColor }
            static var outerRim: Color { outerRimToken.color }

            nonisolated static func shadowToken(for theme: ColorTheme) -> Adaptive {
                let lightHex: UInt32 = switch theme {
                case .teal: 0x0A3D3A
                case .sky: 0x0D3B66
                case .indigo: 0x22297A
                }
                return Adaptive(
                    light: .init(hex: lightHex, alpha: 0.22),
                    dark: .init(hex: 0x000000, alpha: 0.36),
                    highContrastLight: .init(hex: 0x000000, alpha: 0.00),
                    highContrastDark: .init(hex: 0x000000, alpha: 0.00)
                )
            }
            static var shadowColor: Color { shadowToken(for: Theme.current).color }

            static func token(for interaction: Interaction) -> Adaptive {
                stops(for: interaction, theme: Theme.current).bottom
            }

            nonisolated static func midColor(for interaction: Interaction, theme: ColorTheme,
                                             accessibility: Accessibility = .init(), dark: Bool = false) -> NSColor {
                let pair = stops(for: interaction, theme: theme)
                let top = pair.top.resolved(for: accessibility, dark: dark)
                let bottom = pair.bottom.resolved(for: accessibility, dark: dark)
                return NSColor(
                    srgbRed: (top.redComponent + bottom.redComponent) / 2,
                    green: (top.greenComponent + bottom.greenComponent) / 2,
                    blue: (top.blueComponent + bottom.blueComponent) / 2,
                    alpha: 1
                )
            }

            static func gradient(for interaction: Interaction, enabled: Bool = true) -> LinearGradient {
                guard enabled else {
                    return LinearGradient(colors: [disabledFill, disabledFill], startPoint: .top, endPoint: .bottom)
                }
                let pair = stops(for: interaction, theme: Theme.current)
                return LinearGradient(
                    stops: [
                        .init(color: pair.top.color, location: 0),
                        .init(color: pair.bottom.color, location: 1),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }

            static func fill(for interaction: Interaction, enabled: Bool = true) -> Color {
                guard enabled else { return disabledFill }
                return token(for: interaction).color
            }

            nonisolated static func foreground(enabled: Bool = true) -> Color {
                enabled ? foreground : disabledForeground
            }
        }

        enum Loupe {
            nonisolated static let outOfBoundsFillToken = Adaptive(
                light: .init(hex: 0xEAECEF),
                dark: .init(hex: 0x141518),
                highContrastLight: .init(hex: 0xE2E5EA),
                highContrastDark: .init(hex: 0x0B0C0F)
            )
            nonisolated static let outOfBoundsFill = outOfBoundsFillToken.nsColor
            nonisolated static let gridBorderToken = Adaptive(
                light: .init(hex: 0x0F172A, alpha: 0.12),
                dark: .init(hex: 0x000000, alpha: 0.24),
                highContrastLight: .init(hex: 0x181C24, alpha: 0.45),
                highContrastDark: .init(hex: 0x000000, alpha: 0.60)
            )
            nonisolated static let gridBorder = gridBorderToken.nsColor
            nonisolated static let pixelGridToken = Adaptive(
                light: .init(hex: 0x000000, alpha: 0.09),
                dark: .init(hex: 0x808080, alpha: 0.12),
                highContrastLight: .init(hex: 0x000000, alpha: 0.16),
                highContrastDark: .init(hex: 0xA0A0A0, alpha: 0.20)
            )
            nonisolated static let pixelGrid = pixelGridToken.nsColor
            nonisolated static let guideDark = rgb(0x000000).withAlphaComponent(0.20)
            nonisolated static let guideLight = rgb(0xFFFFFF).withAlphaComponent(0.24)
            nonisolated static let reticleLight = rgb(0xFFFFFF).withAlphaComponent(0.96)
            nonisolated static let reticleDark = rgb(0x000000).withAlphaComponent(0.85)
        }

        nonisolated static let statusSuccessToken = Adaptive(
            light: .init(hex: 0x1B8A3B),
            dark: .init(hex: 0x3DD68C),
            highContrastLight: .init(hex: 0x14662B),
            highContrastDark: .init(hex: 0x5EE8A3)
        )
        nonisolated static let nsStatusSuccess = statusSuccessToken.nsColor
        nonisolated static let statusSuccess = statusSuccessToken.color

        nonisolated static let statusWarningToken = Adaptive(
            light: .init(hex: 0xB45309),
            dark: .init(hex: 0xFFCA16),
            highContrastLight: .init(hex: 0x7C2D12),
            highContrastDark: .init(hex: 0xFFE066)
        )
        nonisolated static let nsStatusWarning = statusWarningToken.nsColor
        nonisolated static let statusWarning = statusWarningToken.color

        nonisolated static let statusDangerToken = Adaptive(
            light: .init(hex: 0xC82829),
            dark: .init(hex: 0xFF8589),
            highContrastLight: .init(hex: 0x8B0000),
            highContrastDark: .init(hex: 0xFFB2B5)
        )
        nonisolated static let nsStatusDanger = statusDangerToken.nsColor
        nonisolated static let statusDanger = statusDangerToken.color

        nonisolated static let midSwatchBorderToken = Adaptive(
            light: .init(hex: 0x0F172A, alpha: 0.10),
            dark: .init(hex: 0xFFFFFF, alpha: 0.18),
            highContrastLight: .init(hex: 0x0F172A, alpha: 0.40),
            highContrastDark: .init(hex: 0xFFFFFF, alpha: 0.55)
        )
        nonisolated static let nsSwatchBorder = midSwatchBorderToken.nsColor
        nonisolated static let swatchBorder = midSwatchBorderToken.color

        nonisolated static let darkSwatchBorderToken = Adaptive(
            light: .init(hex: 0x0F172A, alpha: 0.12),
            dark: .init(hex: 0xFFFFFF, alpha: 0.40),
            highContrastLight: .init(hex: 0x0F172A, alpha: 0.45),
            highContrastDark: .init(hex: 0xFFFFFF, alpha: 0.80)
        )
        nonisolated static let nsDarkSwatchBorder = darkSwatchBorderToken.nsColor
        nonisolated static let darkSwatchBorder = darkSwatchBorderToken.color

        nonisolated static let lightSwatchBorderToken = Adaptive(
            light: .init(hex: 0x0F172A, alpha: 0.26),
            dark: .init(hex: 0xFFFFFF, alpha: 0.22),
            highContrastLight: .init(hex: 0x0F172A, alpha: 0.65),
            highContrastDark: .init(hex: 0xFFFFFF, alpha: 0.65)
        )
        nonisolated static let nsLightSwatchBorder = lightSwatchBorderToken.nsColor
        nonisolated static let lightSwatchBorder = lightSwatchBorderToken.color

        nonisolated static let swatchActiveRingToken = Adaptive(
            light: .init(hex: 0x181C24, alpha: 0.70),
            dark: .init(hex: 0xF2F4F8, alpha: 0.88),
            highContrastLight: .init(hex: 0x000000, alpha: 1.00),
            highContrastDark: .init(hex: 0xFFFFFF, alpha: 1.00)
        )
        nonisolated static let swatchActiveRing = swatchActiveRingToken.color

        nonisolated static let swatchHoverRingToken = Adaptive(
            light: .init(hex: 0x0F172A, alpha: 0.24),
            dark: .init(hex: 0xFFFFFF, alpha: 0.30),
            highContrastLight: .init(hex: 0x181C24, alpha: 0.55),
            highContrastDark: .init(hex: 0xFFFFFF, alpha: 0.60)
        )
        nonisolated static let swatchHoverRing = swatchHoverRingToken.color

        #if canImport(GlossaCore)
        // WHY: Pale swatches above 0.82 luminance blend into frosted glass unless framed in slate/white, while dark swatches need a crisp rim on obsidian.
        nonisolated private static func swatchLuminance(_ color: InkColor) -> Double {
            0.2126 * color.red + 0.7152 * color.green + 0.0722 * color.blue
        }

        nonisolated static func isLightSwatch(_ color: InkColor) -> Bool { swatchLuminance(color) > 0.82 }
        nonisolated static func isDarkSwatch(_ color: InkColor) -> Bool { swatchLuminance(color) < 0.16 }

        nonisolated static func swatchBorderToken(for color: InkColor) -> Adaptive {
            isLightSwatch(color) ? lightSwatchBorderToken : (isDarkSwatch(color) ? darkSwatchBorderToken : midSwatchBorderToken)
        }

        nonisolated static func nsSwatchBorder(for color: InkColor) -> NSColor {
            swatchBorderToken(for: color).nsColor
        }

        nonisolated static func nsSwatchBorder(for color: InkColor, dark: Bool,
                                               accessibility: Accessibility = .current()) -> NSColor {
            swatchBorderToken(for: color).resolved(for: accessibility, dark: dark)
        }

        nonisolated static func swatchBorder(for color: InkColor) -> Color {
            swatchBorderToken(for: color).color
        }

        nonisolated static func swatchBorder(for color: InkColor, dark: Bool) -> Color {
            Color(nsColor: swatchBorderToken(for: color).resolved(for: .current(), dark: dark))
        }

        nonisolated static func swatchBorder(for color: InkColor, colorScheme: ColorScheme) -> Color {
            swatchBorder(for: color, dark: colorScheme == .dark)
        }
        #endif

        enum Elevation {
            nonisolated static let contactToken = Adaptive(
                light: .init(hex: 0x0F172A, alpha: 0.08),
                dark: .init(hex: 0x000000, alpha: 0.36)
            )
            nonisolated static let nsContactColor = contactToken.nsColor
            nonisolated static let contactColor = contactToken.color
            nonisolated static let contactRadius: CGFloat = 2
            nonisolated static let contactY: CGFloat = 1

            nonisolated static let ambientToken = Adaptive(
                light: .init(hex: 0x0F172A, alpha: 0.14),
                dark: .init(hex: 0x000000, alpha: 0.42)
            )
            nonisolated static let nsAmbientColor = ambientToken.nsColor
            nonisolated static let ambientColor = ambientToken.color
            nonisolated static let ambientLightRadius: CGFloat = 14
            nonisolated static let ambientDarkRadius: CGFloat = 16
            nonisolated static let ambientY: CGFloat = 6

            nonisolated static func ambientRadius(dark: Bool) -> CGFloat {
                dark ? ambientDarkRadius : ambientLightRadius
            }

            nonisolated static let badgeToken = Adaptive(
                light: .init(hex: 0x0F172A, alpha: 0.12),
                dark: .init(hex: 0x000000, alpha: 0.34)
            )
            nonisolated static let nsBadgeColor = badgeToken.nsColor
            nonisolated static let badgeColor = badgeToken.color
            nonisolated static let badgeLightRadius: CGFloat = 6
            nonisolated static let badgeDarkRadius: CGFloat = 8
            nonisolated static let badgeLightY: CGFloat = 2
            nonisolated static let badgeDarkY: CGFloat = 3

            nonisolated static func badgeRadius(dark: Bool) -> CGFloat {
                dark ? badgeDarkRadius : badgeLightRadius
            }

            nonisolated static func badgeY(dark: Bool) -> CGFloat {
                dark ? badgeDarkY : badgeLightY
            }

            nonisolated static var nsKeyColor: NSColor { nsAmbientColor }
            nonisolated static var keyColor: Color { ambientColor }
            nonisolated static let keyRadius: CGFloat = 14
            nonisolated static let keyY: CGFloat = 6

            nonisolated static let subBarAmbientToken = Adaptive(
                light: .init(hex: 0x0F172A, alpha: 0.10),
                dark: .init(hex: 0x000000, alpha: 0.32)
            )
            nonisolated static let subBarAmbientColor = subBarAmbientToken.color
            nonisolated static let subBarY: CGFloat = 4
            nonisolated static func subBarRadius(dark: Bool) -> CGFloat { dark ? 12 : 10 }
        }

        enum Tooltip {
            nonisolated static let pillHeight: CGFloat = 25
            nonisolated static let pillRadius: CGFloat = 7
            nonisolated static let leadingPadding: CGFloat = 8
            nonisolated static let trailingWithKeycapPadding: CGFloat = 6
            nonisolated static let trailingTextOnlyPadding: CGFloat = 8
            nonisolated static let itemGap: CGFloat = 6
            nonisolated static let labelFontSize: CGFloat = 11.5
            nonisolated static let keycapHeight: CGFloat = 17
            nonisolated static let keycapMinWidth: CGFloat = 17
            nonisolated static let keycapHorizontalPadding: CGFloat = 4.5
            nonisolated static let keycapRadius: CGFloat = 4.5
            nonisolated static let keycapFontSize: CGFloat = 10.5
            nonisolated static let barClearance: CGFloat = 7
            nonisolated static let edgeMargin: CGFloat = 8
            nonisolated static let flipThreshold: CGFloat = 36
            nonisolated static let shadowInset: CGFloat = 24

            nonisolated static let surfaceToken = Adaptive(
                light: .init(hex: 0xFFFFFF, alpha: 0.96),
                dark: .init(hex: 0x1C1F26, alpha: 0.96),
                highContrastLight: .init(hex: 0xFFFFFF, alpha: 1.00),
                highContrastDark: .init(hex: 0x12141A, alpha: 1.00),
                isSurface: true
            )
            nonisolated static let nsSurface = surfaceToken.nsColor
            nonisolated static let surface = surfaceToken.color

            nonisolated static let surfaceOpaqueToken = Adaptive(
                light: .init(hex: 0xFFFFFF, alpha: 1.00),
                dark: .init(hex: 0x1C1F26, alpha: 1.00),
                highContrastLight: .init(hex: 0xFFFFFF, alpha: 1.00),
                highContrastDark: .init(hex: 0x12141A, alpha: 1.00),
                isSurface: true
            )
            nonisolated static let surfaceOpaque = surfaceOpaqueToken.color

            nonisolated static let outerKeylineToken = Adaptive(
                light: .init(hex: 0x0F172A, alpha: 0.14),
                dark: .init(hex: 0x000000, alpha: 0.72),
                highContrastLight: .init(hex: 0x181C24, alpha: 0.85),
                highContrastDark: .init(hex: 0xFFFFFF, alpha: 0.75)
            )
            nonisolated static let nsOuterKeyline = outerKeylineToken.nsColor
            nonisolated static let outerKeyline = outerKeylineToken.color

            nonisolated static let innerRimTopToken = Adaptive(
                light: .init(hex: 0xFFFFFF, alpha: 0.90),
                dark: .init(hex: 0xFFFFFF, alpha: 0.14),
                highContrastLight: .init(hex: 0xFFFFFF, alpha: 0.00),
                highContrastDark: .init(hex: 0xFFFFFF, alpha: 0.00)
            )
            nonisolated static let innerRimBottomToken = Adaptive(
                light: .init(hex: 0xFFFFFF, alpha: 0.15),
                dark: .init(hex: 0xFFFFFF, alpha: 0.02),
                highContrastLight: .init(hex: 0xFFFFFF, alpha: 0.00),
                highContrastDark: .init(hex: 0xFFFFFF, alpha: 0.00)
            )
            nonisolated static let innerRimGradient = LinearGradient(
                stops: [
                    .init(color: innerRimTopToken.color, location: 0),
                    .init(color: innerRimBottomToken.color, location: 1),
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            nonisolated static let contactShadowToken = Adaptive(
                light: .init(hex: 0x0F172A, alpha: 0.08),
                dark: .init(hex: 0x000000, alpha: 0.34)
            )
            nonisolated static let contactShadowColor = contactShadowToken.color
            nonisolated static let contactShadowRadius: CGFloat = 2
            nonisolated static let contactShadowY: CGFloat = 1

            nonisolated static let ambientShadowToken = Adaptive(
                light: .init(hex: 0x0F172A, alpha: 0.12),
                dark: .init(hex: 0x000000, alpha: 0.42)
            )
            nonisolated static let ambientShadowColor = ambientShadowToken.color
            nonisolated static func ambientShadowRadius(dark: Bool) -> CGFloat { dark ? 12 : 10 }
            nonisolated static func ambientShadowY(dark: Bool) -> CGFloat { dark ? 5 : 4 }

            nonisolated static let labelToken = Adaptive(
                light: .init(hex: 0x181C24),
                dark: .init(hex: 0xF2F4F8),
                highContrastLight: .init(hex: 0x000000),
                highContrastDark: .init(hex: 0xFFFFFF)
            )
            nonisolated static let nsLabel = labelToken.nsColor
            nonisolated static let label = labelToken.color

            nonisolated static let keycapFillToken = Adaptive(
                light: .init(hex: 0xEFF2F7),
                dark: .init(hex: 0x2B303B),
                highContrastLight: .init(hex: 0xE6EAF2),
                highContrastDark: .init(hex: 0x2B303B)
            )
            nonisolated static let nsKeycapFill = keycapFillToken.nsColor
            nonisolated static let keycapFill = keycapFillToken.color

            nonisolated static let keycapBorderToken = Adaptive(
                light: .init(hex: 0x0F172A, alpha: 0.13),
                dark: .init(hex: 0xFFFFFF, alpha: 0.14),
                highContrastLight: .init(hex: 0x181C24, alpha: 0.75),
                highContrastDark: .init(hex: 0xFFFFFF, alpha: 0.75)
            )
            nonisolated static let keycapBorder = keycapBorderToken.color

            nonisolated static let keycapBottomLipToken = Adaptive(
                light: .init(hex: 0x0F172A, alpha: 0.08),
                dark: .init(hex: 0x000000, alpha: 0.40),
                highContrastLight: .init(hex: 0x181C24, alpha: 0.35),
                highContrastDark: .init(hex: 0x000000, alpha: 0.65)
            )
            nonisolated static let keycapBottomLip = keycapBottomLipToken.color

            nonisolated static let keycapGlyphToken = Adaptive(
                light: .init(hex: 0x454C59),
                dark: .init(hex: 0xC5CAD4),
                highContrastLight: .init(hex: 0x000000),
                highContrastDark: .init(hex: 0xFFFFFF)
            )
            nonisolated static let nsKeycapGlyph = keycapGlyphToken.nsColor
            nonisolated static let keycapGlyph = keycapGlyphToken.color
        }

        enum Radius {
            nonisolated static let bar: CGFloat = 12
            nonisolated static let cell: CGFloat = 7
            nonisolated static let keycap: CGFloat = 6.5
            nonisolated static let compactBar: CGFloat = 10
            nonisolated static let notice: CGFloat = 10
            nonisolated static let compactCell: CGFloat = 6
            nonisolated static let badge: CGFloat = 6
            nonisolated static let swatch: CGFloat = 5
        }
    }

    #if canImport(GlossaCore)
    // WHY: Ink is part of the picture the user sends to others, so it never follows the theme.
    enum Ink {
        nonisolated static let colors = [0xE5484D, 0xF76B15, 0xFFC53D, 0x30A46C, 0x3E63DD, 0x8E4EC6, 0x1C2024, 0xFCFCFD].map { InkColor(hex: $0) }
        nonisolated static let standard = colors[0]
        // WHY: Opaque on purpose. The renderer alone makes highlighter ink translucent, so it is never faded twice.
        nonisolated static let highlighter = InkColor(red: 1, green: 0.87, blue: 0.2)
        nonisolated static let lineWidths: [CGFloat] = [2, 4, 8]
        nonisolated static let fontSizes: [CGFloat] = [14, 20, 32]
    }
    #endif

    enum Motion {
        static let touch = Animation.easeOut(duration: 0.11)
        static let feedback = Animation.easeOut(duration: 0.16)
        static let selection = Animation.timingCurve(0.2, 0.8, 0.25, 1, duration: 0.20)

        private struct Entrance: ViewModifier {
            let opacity: Double
            func body(content: Content) -> some View { content.opacity(opacity) }
        }

        // WHY: A fast response can replace the waiting label before the fade ends.
        static func reveal(reducedMotion: Bool) -> AnyTransition {
            guard !reducedMotion else { return .identity }
            let fade = AnyTransition.modifier(active: Entrance(opacity: 0.72), identity: Entrance(opacity: 1))
            return .asymmetric(insertion: fade.animation(touch), removal: .identity)
        }
    }

    private static func dynamic(light: UInt32, dark: UInt32, increased: (UInt32, UInt32)? = nil) -> Color {
        Color(nsColor: nsDynamic(light: light, dark: dark, increased: increased))
    }

    nonisolated static func nsDynamic(light: UInt32, dark: UInt32, increased: (UInt32, UInt32)? = nil) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = Theme.isDark(appearance)
            if Accessibility.current(for: appearance).increasesContrast {
                return rgb(isDark ? (increased?.1 ?? dark) : (increased?.0 ?? light))
            }
            return rgb(isDark ? dark : light)
        }
    }

    nonisolated private static func rgb(_ hex: UInt32) -> NSColor {
        NSColor(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}

// WHY: Command Line Tools lack the State macro plugin. This alias selects the SwiftUI property wrapper.
typealias ViewState = SwiftUICore.State
