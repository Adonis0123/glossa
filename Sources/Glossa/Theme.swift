import AppKit
import Observation
import SwiftUI

enum ColorTheme: String, CaseIterable, Sendable {
    case indigo, teal, sky

    @MainActor var colors: Theme.Palette {
        switch self {
        case .indigo: Theme.indigo
        case .teal: Theme.teal
        case .sky: Theme.sky
        }
    }
}

@MainActor
enum Theme {
    @Observable fileprivate final class Selection {
        var value = ColorTheme.indigo
    }

    // One observable selection for all hosting views. Keep each dynamic NSColor
    // bound to a single palette so AppKit never reuses another palette's cache.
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
        primary: Color(nsColor: rgb(0x3E63DD)),
        primaryHover: Color(nsColor: rgb(0x3358D4)),
        primaryActive: Color(nsColor: rgb(0x324FB1)),
        selected: dynamic(light: 0xE7ECFB, dark: 0x2C3453),
        accentForeground: dynamic(light: 0x3A5BC7, dark: 0x9EB1FF, increased: (0x1F2D5C, 0xFFFFFF)),
        ring: dynamic(light: 0x3E63DD, dark: 0x9EB1FF, increased: (0x1F2D5C, 0xFFFFFF)),
        ringHalo: dynamic(light: 0xCDD6F6, dark: 0x40465E),
        tintBorder: dynamic(light: 0xC2CCEE, dark: 0x576085, increased: (0x1F2D5C, 0xFFFFFF))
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
        primary: Color(nsColor: rgb(0x007D79)),
        primaryHover: Color(nsColor: rgb(0x006B68)),
        primaryActive: Color(nsColor: rgb(0x005A57)),
        selected: dynamic(light: 0xE3F4F3, dark: 0x254543),
        accentForeground: dynamic(light: 0x04706D, dark: 0x89C7C3, increased: (0x014A47, 0xFFFFFF)),
        ring: dynamic(light: 0x007D79, dark: 0x89C7C3, increased: (0x014A47, 0xFFFFFF)),
        ringHalo: dynamic(light: 0xBBDDDC, dark: 0x374D4B),
        tintBorder: dynamic(light: 0xB0D3D2, dark: 0x4B6B68, increased: (0x014A47, 0xFFFFFF))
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
        primary: Color(nsColor: rgb(0x0073BD)),
        primaryHover: Color(nsColor: rgb(0x0062A3)),
        primaryActive: Color(nsColor: rgb(0x00528A)),
        selected: dynamic(light: 0xEDF4FB, dark: 0x1E3F59),
        accentForeground: dynamic(light: 0x0067A9, dark: 0x6BB9FE, increased: (0x004170, 0xFFFFFF)),
        ring: dynamic(light: 0x0073BD, dark: 0x6BB9FE, increased: (0x004170, 0xFFFFFF)),
        ringHalo: dynamic(light: 0xBCDAEE, dark: 0x31485D),
        tintBorder: dynamic(light: 0xAFCFE4, dark: 0x3F6384, increased: (0x004170, 0xFFFFFF))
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

    static let success = dynamic(light: 0x27A644, dark: 0x27A644) // fn-success
    static let successText = dynamic(light: 0x193B2D, dark: 0x3DD68C, increased: (0x193B2D, 0xFAF9F5)) // success-text: green-12 / green-11
    static let successSoft = dynamic(light: 0xD8ECD9, dark: 0x263A29) // fn-success 16% on card
    static let warningText = dynamic(light: 0xA44D00, dark: 0xFFCA16, increased: (0x641723, 0xFAF9F5)) // warning-text
    static let warningSoft = dynamic(light: 0xF8EDC4, dark: 0x4E451D) // fn-warning 20% on card
    static let dangerText = dynamic(light: 0x641723, dark: 0xFF9592, increased: (0x641723, 0xFAF9F5)) // red-12 / red-11
    static let dangerSoft = dynamic(light: 0xF8DFDC, dark: 0x462E2C) // fn-danger 16% on card
    static let dangerBorder = dynamic(light: 0xE4A09A, dark: 0x924F4D) // fn-danger 45% on input
    static let shadowTint = dynamic(light: 0x000000, dark: 0x000000) // shadow-popover

    /// Corner radii (`tokens.json` radius).
    enum Radius {
        static let sm: CGFloat = 4
        static let md: CGFloat = 6
        static let lg: CGFloat = 8
        static let xl: CGFloat = 10
    }

    /// Type sizes (`tokens.json` type.size).
    enum FontSize {
        static let xs: CGFloat = 11
        static let sm: CGFloat = 12
        static let base: CGFloat = 13
        static let md: CGFloat = 14
        static let lg: CGFloat = 16
        static let xl: CGFloat = 20
    }

    enum Motion {
        static let touch = Animation.easeOut(duration: 0.11)
        static let feedback = Animation.easeOut(duration: 0.16)
        static let selection = Animation.timingCurve(0.2, 0.8, 0.25, 1, duration: 0.20)

        private struct Entrance: ViewModifier {
            let opacity: Double
            func body(content: Content) -> some View { content.opacity(opacity) }
        }

        // A fast response can replace the waiting label before the fade ends.
        // Keep it legible from the first frame and retire stale controls immediately.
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
            switch appearance.bestMatch(from: [.accessibilityHighContrastDarkAqua, .accessibilityHighContrastAqua, .darkAqua, .aqua]) {
            case .accessibilityHighContrastDarkAqua: rgb(increased?.1 ?? dark)
            case .accessibilityHighContrastAqua: rgb(increased?.0 ?? light)
            case .darkAqua: rgb(dark)
            default: rgb(light)
            }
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

/// SwiftUI's `@State` property wrapper. The macOS 26 SDK also declares a `State` macro whose plugin
/// ships only with Xcode, so with the Command Line Tools `@State` fails to build; this alias reaches the wrapper.
typealias ViewState = SwiftUICore.State
