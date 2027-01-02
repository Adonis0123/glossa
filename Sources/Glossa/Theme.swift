import AppKit
#if canImport(GlossaCore)
import GlossaCore
#endif
import Observation
import SwiftUI

enum ColorTheme: String, CaseIterable, Sendable {
    case amber, blue, green, neutral

    static let `default`: Self = .amber

    nonisolated static func migrated(from rawValue: String) -> Self? {
        switch rawValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "blue", "sky", "skyblue", "sky-blue", "pacific-azure", "arc-blue",
             "teal", "indigo", "ink", "optical-jade", "mineral-teal", "ceramic-slate":
            .blue
        case "green", "arc-emerald":
            .green
        case "neutral", "charcoal", "arc-neutral", "arc-charcoal":
            .neutral
        case "amber", "solar-amber", "solarambler", "arc-amber":
            .amber
        default:
            nil
        }
    }

    @MainActor var colors: Theme.Palette {
        switch self {
        case .blue: Theme.blue
        case .green: Theme.green
        case .neutral: Theme.neutral
        case .amber: Theme.amber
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
        let windowBackground, nsCard, nsPopover, nsBorder: NSColor
        let foreground, muted, mutedForeground, hover, input: Color
        let primary, primaryHover, primaryActive, primaryForeground, control: Color
        let selected, accentForeground, ring, ringHalo, tintBorder: Color
    }

    fileprivate static let green = Palette(
        windowBackground: nsDynamic(light: 0xF5F5F6, dark: 0x1B1B1D, increased: (0xFFFFFF, 0x000000)),
        nsCard: nsDynamic(light: 0xFFFFFF, dark: 0x262628, increased: (0xFFFFFF, 0x121212)),
        nsPopover: Adaptive(light: .init(hex: 0xFFFFFF, alpha: 0.96), dark: .init(hex: 0x161616, alpha: 0.94), highContrastLight: .init(hex: 0xFFFFFF), highContrastDark: .init(hex: 0x121212), isSurface: true).nsColor,
        nsBorder: nsDynamic(light: 0xEDEDEF, dark: 0x343437, increased: (0x454545, 0xDADADA)),
        foreground: dynamic(light: 0x171717, dark: 0xEFEFEF, increased: (0x000000, 0xFFFFFF)),
        muted: dynamic(light: 0xEEEEF0, dark: 0x2E2E31),
        mutedForeground: dynamic(light: 0x636363, dark: 0xA2A2A2, increased: (0x171717, 0xF5F5F5)),
        hover: dynamic(light: 0xEAEAED, dark: 0x333336),
        input: dynamic(light: 0xDCDCDC, dark: 0x434347, increased: (0x454545, 0xDADADA)),
        primary: dynamic(light: 0x171717, dark: 0xEBEBEB),
        primaryHover: dynamic(light: 0x292929, dark: 0xF5F5F5),
        primaryActive: dynamic(light: 0x0D0D0D, dark: 0xD8D8D8),
        primaryForeground: dynamic(light: 0xFCFCFC, dark: 0x141414, increased: (0xFFFFFF, 0x000000)),
        control: dynamic(light: 0x0E9C68, dark: 0x0E9C68, increased: (0x087C54, 0x0E9C68)),
        selected: dynamic(light: 0xE4F7EF, dark: 0x143327, increased: (0xE4F7EF, 0x10281F)),
        accentForeground: dynamic(light: 0x087C54, dark: 0x53DCA6, increased: (0x044D33, 0xA6F4D5)),
        ring: dynamic(light: 0x10A870, dark: 0x53DCA6, increased: (0x044D33, 0xA6F4D5)),
        ringHalo: dynamic(light: 0xC6EFE0, dark: 0x1B4737, increased: (0xC6EFE0, 0x143327)),
        tintBorder: dynamic(light: 0x9FE3C8, dark: 0x23614A, increased: (0x044D33, 0xA6F4D5))
    )

    fileprivate static let blue = Palette(
        windowBackground: nsDynamic(light: 0xF5F5F6, dark: 0x1B1B1D, increased: (0xFFFFFF, 0x000000)),
        nsCard: nsDynamic(light: 0xFFFFFF, dark: 0x262628, increased: (0xFFFFFF, 0x121212)),
        nsPopover: Adaptive(light: .init(hex: 0xFFFFFF, alpha: 0.96), dark: .init(hex: 0x161616, alpha: 0.94), highContrastLight: .init(hex: 0xFFFFFF), highContrastDark: .init(hex: 0x121212), isSurface: true).nsColor,
        nsBorder: nsDynamic(light: 0xEDEDEF, dark: 0x343437, increased: (0x454545, 0xDADADA)),
        foreground: dynamic(light: 0x171717, dark: 0xEFEFEF, increased: (0x000000, 0xFFFFFF)),
        muted: dynamic(light: 0xEEEEF0, dark: 0x2E2E31),
        mutedForeground: dynamic(light: 0x636363, dark: 0xA2A2A2, increased: (0x171717, 0xF5F5F5)),
        hover: dynamic(light: 0xEAEAED, dark: 0x333336),
        input: dynamic(light: 0xDCDCDC, dark: 0x434347, increased: (0x454545, 0xDADADA)),
        primary: dynamic(light: 0x0F67E0, dark: 0x146CE2),
        primaryHover: dynamic(light: 0x0C5AC6, dark: 0x1871E8),
        primaryActive: dynamic(light: 0x0950B1, dark: 0x0F5BC2),
        primaryForeground: dynamic(light: 0xFFFFFF, dark: 0xFFFFFF, increased: (0xFFFFFF, 0xFFFFFF)),
        control: dynamic(light: 0x0F67E0, dark: 0x146CE2),
        selected: dynamic(light: 0xE6F0FD, dark: 0x162C4A, increased: (0xE6F0FD, 0x11223A)),
        accentForeground: dynamic(light: 0x0B56C4, dark: 0x66ABFF, increased: (0x063782, 0xB8D8FF)),
        ring: dynamic(light: 0x0F67E0, dark: 0x59A4FF, increased: (0x063782, 0xB8D8FF)),
        ringHalo: dynamic(light: 0xC7DDFB, dark: 0x1E3D66, increased: (0xC7DDFB, 0x162C4A)),
        tintBorder: dynamic(light: 0xA6CBF8, dark: 0x29538A, increased: (0x063782, 0xB8D8FF))
    )

    fileprivate static let neutral = Palette(
        windowBackground: nsDynamic(light: 0xF5F5F6, dark: 0x1B1B1D, increased: (0xFFFFFF, 0x000000)),
        nsCard: nsDynamic(light: 0xFFFFFF, dark: 0x262628, increased: (0xFFFFFF, 0x121212)),
        nsPopover: Adaptive(light: .init(hex: 0xFFFFFF, alpha: 0.96), dark: .init(hex: 0x161616, alpha: 0.94), highContrastLight: .init(hex: 0xFFFFFF), highContrastDark: .init(hex: 0x121212), isSurface: true).nsColor,
        nsBorder: nsDynamic(light: 0xEDEDEF, dark: 0x343437, increased: (0x454545, 0xDADADA)),
        foreground: dynamic(light: 0x171717, dark: 0xEFEFEF, increased: (0x000000, 0xFFFFFF)),
        muted: dynamic(light: 0xEEEEF0, dark: 0x2E2E31),
        mutedForeground: dynamic(light: 0x636363, dark: 0xA2A2A2, increased: (0x171717, 0xF5F5F5)),
        hover: dynamic(light: 0xEAEAED, dark: 0x333336),
        input: dynamic(light: 0xDCDCDC, dark: 0x434347, increased: (0x454545, 0xDADADA)),
        primary: dynamic(light: 0x171717, dark: 0xEBEBEB),
        primaryHover: dynamic(light: 0x292929, dark: 0xF5F5F5),
        primaryActive: dynamic(light: 0x0D0D0D, dark: 0xD8D8D8),
        primaryForeground: dynamic(light: 0xFCFCFC, dark: 0x141414, increased: (0xFFFFFF, 0x000000)),
        control: dynamic(light: 0x171717, dark: 0x858585),
        selected: dynamic(light: 0xE6E6E6, dark: 0x353535, increased: (0xEAEAEA, 0x202020)),
        accentForeground: dynamic(light: 0x171717, dark: 0xEFEFEF, increased: (0x000000, 0xFFFFFF)),
        ring: dynamic(light: 0x171717, dark: 0xEFEFEF, increased: (0x000000, 0xFFFFFF)),
        ringHalo: dynamic(light: 0xDCDCDC, dark: 0x383838, increased: (0xDCDCDC, 0x2E2E2E)),
        tintBorder: dynamic(light: 0xCFCFCF, dark: 0x454545, increased: (0x171717, 0xEFEFEF))
    )

    fileprivate static let amber = Palette(
        windowBackground: nsDynamic(light: 0xF5F5F6, dark: 0x1B1B1D, increased: (0xFFFFFF, 0x000000)),
        nsCard: nsDynamic(light: 0xFFFFFF, dark: 0x262628, increased: (0xFFFFFF, 0x121212)),
        nsPopover: Adaptive(light: .init(hex: 0xFFFFFF, alpha: 0.96), dark: .init(hex: 0x161616, alpha: 0.94), highContrastLight: .init(hex: 0xFFFFFF), highContrastDark: .init(hex: 0x121212), isSurface: true).nsColor,
        nsBorder: nsDynamic(light: 0xEDEDEF, dark: 0x343437, increased: (0x454545, 0xDADADA)),
        foreground: dynamic(light: 0x171717, dark: 0xEFEFEF, increased: (0x000000, 0xFFFFFF)),
        muted: dynamic(light: 0xEEEEF0, dark: 0x2E2E31),
        mutedForeground: dynamic(light: 0x636363, dark: 0xA2A2A2, increased: (0x171717, 0xF5F5F5)),
        hover: dynamic(light: 0xEAEAED, dark: 0x333336),
        input: dynamic(light: 0xDCDCDC, dark: 0x434347, increased: (0x454545, 0xDADADA)),
        primary: dynamic(light: 0xFFC61A, dark: 0xE6B52E),
        primaryHover: dynamic(light: 0xF7B900, dark: 0xF0C24A),
        primaryActive: dynamic(light: 0xE8AB00, dark: 0xD2A024),
        primaryForeground: dynamic(light: 0x1C1512, dark: 0x1C1512, increased: (0x000000, 0x000000)),
        control: dynamic(light: 0xFFA800, dark: 0xF7A51C, increased: (0x9A6B00, 0xC08600)),
        selected: dynamic(light: 0xFFEFC7, dark: 0x45351A, increased: (0xFFF3CC, 0x2A2109)),
        accentForeground: dynamic(light: 0x7A4B00, dark: 0xFFC861, increased: (0x4B3400, 0xFFE79D)),
        ring: dynamic(light: 0xB07A00, dark: 0xF2C85B, increased: (0x4B3400, 0xFFE79D)),
        ringHalo: dynamic(light: 0xFFE08A, dark: 0x4D3C12, increased: (0xFFE08A, 0x372B0C)),
        tintBorder: dynamic(light: 0xEBD48F, dark: 0x54431A, increased: (0x4B3400, 0xFFE79D))
    )

    nonisolated static func swatchDotToken(for theme: ColorTheme) -> Adaptive {
        switch theme {
        case .green:
            Adaptive(light: .init(hex: 0x10A870), dark: .init(hex: 0x53DCA6))
        case .blue:
            Adaptive(light: .init(hex: 0x0F67E0), dark: .init(hex: 0x59A4FF))
        case .neutral:
            Adaptive(light: .init(hex: 0x171717), dark: .init(hex: 0xEFEFEF))
        case .amber:
            Adaptive(light: .init(hex: 0xFFC61A), dark: .init(hex: 0xE6B52E))
        }
    }
    nonisolated static func swatchDot(for theme: ColorTheme) -> Color { swatchDotToken(for: theme).color }

    static var background: Color { Color(nsColor: windowBackground) }
    static var windowBackground: NSColor { colors.windowBackground }
    static var card: Color { Color(nsColor: nsCard) }
    static var nsPopover: NSColor { colors.nsPopover }
    static var popover: Color { Color(nsColor: nsPopover) }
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
    static var primaryForeground: Color { colors.primaryForeground }
    // WHY: Switches, check boxes and progress bars have no label to carry their state, so the fill itself must reach 3:1 against the card and the white knob. Keyling Yellow in normal contrast is the exception: at 3:1 yellow turns brown, and Increase Contrast restores the ratio.
    static var control: Color { colors.control }
    static var selected: Color { colors.selected }
    static var accent: Color { selected }
    static var accentForeground: Color { colors.accentForeground }
    static var primaryInk: Color { accentForeground }
    static var ring: Color { colors.ring }
    static var ringHalo: Color { colors.ringHalo }
    static var link: Color { accentForeground }
    static var tintBorder: Color { colors.tintBorder }

    static let success = dynamic(light: 0x27A644, dark: 0x27A644)
    static let successText = dynamic(light: 0x193B2D, dark: 0x3DD68C, increased: (0x193B2D, 0xFAF9F5))
    static let successSoft = dynamic(light: 0xD8ECD9, dark: 0x263A29)
    static let warningText = dynamic(light: 0xA44D00, dark: 0xFFA057, increased: (0x641723, 0xFAF9F5))
    static let warningSoft = dynamic(light: 0xFFE3CC, dark: 0x4A2A12)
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
    static let cardRim = Adaptive(light: .init(hex: 0x000000, alpha: 0.07), dark: .init(hex: 0xFFFFFF, alpha: 0.07),
                                  highContrastLight: .init(hex: 0x454545), highContrastDark: .init(hex: 0xDADADA)).color
    static let cardShadow = Adaptive(light: .init(hex: 0x000000, alpha: 0.03), dark: .init(hex: 0x000000, alpha: 0)).color
    // WHY: A theme tint behind every chosen row shouts over the content. Gray says which one, and colour stays with the category icons.
    // The library page is darker than the white panel, so its light gray is deeper to stand out as much.
    static let neutralSelection = dynamic(light: 0xF0F0F2, dark: 0x323235)
    static let neutralSelectionOnPage = dynamic(light: 0xE6E6E9, dark: 0x323235)
    static let neutralRaised = dynamic(light: 0xFFFFFF, dark: 0x47474B)
    static let neutralKeycap = dynamic(light: 0xF0F0F2, dark: 0x2C2C2F)
    // WHY: The filled eye already says "on", so this colour may stay below 3:1 in normal contrast. Increase Contrast restores the ratio.
    static var activeIcon: Color {
        switch Theme.current {
        case .amber: dynamic(light: 0xF09A00, dark: 0xF7A51C, increased: (0x4B3400, 0xFFE79D))
        case .green: dynamic(light: 0x0E9C68, dark: 0x3CCB92, increased: (0x044D33, 0xA6F4D5))
        case .blue, .neutral: ring
        }
    }
    // WHY: Choosing between equals is not a call to action, so the segment is lifted instead of filled with the accent.
    static let segmentTrack = dynamic(light: 0xEEEEF0, dark: 0x1B1B1D)
    // WHY: In dark mode the track for cards has the colour of the page, so on a toolbar it would vanish.
    static let segmentTrackOnPage = dynamic(light: 0xEEEEF0, dark: 0x29292C)
    static let segmentSelected = dynamic(light: 0xFFFFFF, dark: 0x4A4A4E)
    static let segmentForeground = dynamic(light: 0x1D1D1F, dark: 0xFFFFFF, increased: (0x000000, 0xFFFFFF))
    static let segmentRim = Adaptive(light: .init(hex: 0x000000, alpha: 0.05), dark: .init(hex: 0xFFFFFF, alpha: 0),
                                     highContrastLight: .init(hex: 0x000000), highContrastDark: .init(hex: 0xFFFFFF)).color
    static let segmentShadow = Adaptive(light: .init(hex: 0x000000, alpha: 0.14), dark: .init(hex: 0x000000, alpha: 0.40)).color
    // WHY: Subtle top sheen and inner top highlight give primary buttons calm tactile depth under pure white labels.
    static let primaryButtonBevel = LinearGradient(
        stops: [
            .init(color: Adaptive(light: .init(hex: 0xFFFFFF, alpha: 0.24), dark: .init(hex: 0xFFFFFF, alpha: 0.24),
                                  highContrastLight: .init(hex: 0xFFFFFF, alpha: 0), highContrastDark: .init(hex: 0xFFFFFF, alpha: 0)).color, location: 0),
            .init(color: Adaptive(light: .init(hex: 0xFFFFFF, alpha: 0.02), dark: .init(hex: 0xFFFFFF, alpha: 0.02),
                                  highContrastLight: .init(hex: 0xFFFFFF, alpha: 0), highContrastDark: .init(hex: 0xFFFFFF, alpha: 0)).color, location: 1),
        ],
        startPoint: .top,
        endPoint: .bottom
    )
    static var primaryButtonRim: Color {
        switch Theme.current {
        case .green, .neutral:
            Adaptive(light: .init(hex: 0x171717, alpha: 0.90), dark: .init(hex: 0xEFEFEF, alpha: 0.90),
                     highContrastLight: .init(hex: 0x000000, alpha: 1.0), highContrastDark: .init(hex: 0xFFFFFF, alpha: 1.0)).color
        case .blue:
            Adaptive(light: .init(hex: 0x0949A6, alpha: 0.55), dark: .init(hex: 0x000000, alpha: 0.55),
                     highContrastLight: .init(hex: 0x000000, alpha: 0.85), highContrastDark: .init(hex: 0xFFFFFF, alpha: 0.85)).color
        case .amber:
            Adaptive(light: .init(hex: 0xB58500, alpha: 0.45), dark: .init(hex: 0x000000, alpha: 0.45),
                     highContrastLight: .init(hex: 0x000000, alpha: 0.85), highContrastDark: .init(hex: 0xFFFFFF, alpha: 0.85)).color
        }
    }
    static var primaryButtonShadow: Color {
        switch Theme.current {
        case .green, .neutral:
            Adaptive(light: .init(hex: 0x000000, alpha: 0.08), dark: .init(hex: 0x000000, alpha: 0.30),
                     highContrastLight: .init(hex: 0x000000, alpha: 0), highContrastDark: .init(hex: 0x000000, alpha: 0)).color
        case .blue:
            Adaptive(light: .init(hex: 0x0B56C4, alpha: 0.24), dark: .init(hex: 0x0B4599, alpha: 0.38),
                     highContrastLight: .init(hex: 0x000000, alpha: 0), highContrastDark: .init(hex: 0x000000, alpha: 0)).color
        case .amber:
            Adaptive(light: .init(hex: 0x8A6400, alpha: 0.18), dark: .init(hex: 0x000000, alpha: 0.34),
                     highContrastLight: .init(hex: 0x000000, alpha: 0), highContrastDark: .init(hex: 0x000000, alpha: 0)).color
        }
    }
    static var primaryButtonContactShadow: Color {
        Adaptive(light: .init(hex: 0x000000, alpha: 0.05), dark: .init(hex: 0x000000, alpha: 0.26),
                 highContrastLight: .init(hex: 0x000000, alpha: 0), highContrastDark: .init(hex: 0x000000, alpha: 0)).color
    }
    static let copiedButtonTopToken = Adaptive(light: .init(hex: 0x087C54), dark: .init(hex: 0x0A855A))
    static let copiedButtonBottomToken = Adaptive(light: .init(hex: 0x087C54), dark: .init(hex: 0x0A855A))
    static let copiedButtonForeground = Adaptive(light: .init(hex: 0xFFFFFF), dark: .init(hex: 0xFFFFFF)).color
    static let copiedButtonRim = Adaptive(
        light: .init(hex: 0x044D33, alpha: 0.46),
        dark: .init(hex: 0x000000, alpha: 0.55),
        highContrastLight: .init(hex: 0x000000, alpha: 0.85),
        highContrastDark: .init(hex: 0xFFFFFF, alpha: 0.85)
    ).color
    static let copiedButtonShadow = Adaptive(
        light: .init(hex: 0x066946, alpha: 0.24),
        dark: .init(hex: 0x044D33, alpha: 0.38),
        highContrastLight: .init(hex: 0x000000, alpha: 0),
        highContrastDark: .init(hex: 0x000000, alpha: 0)
    ).color
    static let copiedButtonGradient = LinearGradient(
        stops: [
            .init(color: copiedButtonTopToken.color, location: 0),
            .init(color: copiedButtonBottomToken.color, location: 1),
        ],
        startPoint: .top,
        endPoint: .bottom
    )
    nonisolated static func primaryButtonStops(for interaction: HUD.Keycap.Interaction, theme: ColorTheme) -> HUD.Keycap.Stops {
        switch (theme, interaction) {
        case (.green, _), (.neutral, _):
            HUD.Keycap.stops(for: interaction, theme: .neutral)
        case (.blue, _), (.amber, _):
            HUD.Keycap.stops(for: interaction, theme: theme)
        }
    }
    static func primaryButtonGradient(pressed: Bool, hovered: Bool) -> LinearGradient {
        let interaction: HUD.Keycap.Interaction = pressed ? .pressed : hovered ? .hover : .rest
        let pair = primaryButtonStops(for: interaction, theme: Theme.current)
        return LinearGradient(
            stops: [.init(color: pair.top.color, location: 0), .init(color: pair.bottom.color, location: 1)],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    @MainActor
    enum PopoverChrome {
        nonisolated static let radius: CGFloat = 20
        nonisolated static let headerHeight: CGFloat = 44
        nonisolated static let headerControlSize: CGFloat = 32
        nonisolated static let ctaHeight: CGFloat = 34
        nonisolated static let ctaRadius: CGFloat = 11
        nonisolated static let secondaryHeight: CGFloat = 32
        nonisolated static let secondaryRadius: CGFloat = 10

        nonisolated static let secondaryFillToken = Adaptive(
            light: .init(hex: 0xFFFFFF),
            dark: .init(hex: 0x343437),
            highContrastLight: .init(hex: 0xFFFFFF),
            highContrastDark: .init(hex: 0x121212)
        )
        nonisolated static let secondaryFill = secondaryFillToken.color

        nonisolated static let secondaryHoverFillToken = Adaptive(
            light: .init(hex: 0xF5F5F6),
            dark: .init(hex: 0x3C3C3F)
        )
        nonisolated static let secondaryHoverFill = secondaryHoverFillToken.color

        nonisolated static let secondaryPressedFillToken = Adaptive(
            light: .init(hex: 0xEAEAED),
            dark: .init(hex: 0x464649)
        )
        nonisolated static let secondaryPressedFill = secondaryPressedFillToken.color

        nonisolated static let secondaryBorderToken = Adaptive(
            light: .init(hex: 0xDEDEE1),
            dark: .init(hex: 0x434347),
            highContrastLight: .init(hex: 0x454545),
            highContrastDark: .init(hex: 0xDADADA)
        )
        nonisolated static let secondaryBorder = secondaryBorderToken.color

        nonisolated static let secondaryHoverBorderToken = Adaptive(
            light: .init(hex: 0xD0D0D4),
            dark: .init(hex: 0x505054),
            highContrastLight: .init(hex: 0x171717),
            highContrastDark: .init(hex: 0xFFFFFF)
        )
        nonisolated static let secondaryHoverBorder = secondaryHoverBorderToken.color

        nonisolated static let headerToken = Adaptive(
            light: .init(hex: 0xFFFFFF, alpha: 0.96),
            dark: .init(hex: 0x161616, alpha: 0.94),
            highContrastLight: .init(hex: 0xFFFFFF),
            highContrastDark: .init(hex: 0x0E0E0E),
            isSurface: true
        )
        nonisolated static let header = headerToken.color

        nonisolated static let sourceToken = Adaptive(
            light: .init(hex: 0xF8F8F8, alpha: 0.94),
            dark: .init(hex: 0x111111, alpha: 0.94),
            highContrastLight: .init(hex: 0xF6F6F6),
            highContrastDark: .init(hex: 0x0A0A0A),
            isSurface: true
        )
        nonisolated static let source = sourceToken.color

        nonisolated static let resultToken = Adaptive(
            light: .init(hex: 0xFFFFFF, alpha: 0.97),
            dark: .init(hex: 0x161616, alpha: 0.96),
            highContrastLight: .init(hex: 0xFFFFFF),
            highContrastDark: .init(hex: 0x121212),
            isSurface: true
        )
        nonisolated static let result = resultToken.color

        nonisolated static let primaryInkToken = Adaptive(
            light: .init(hex: 0x171717),
            dark: .init(hex: 0xEFEFEF),
            highContrastLight: .init(hex: 0x000000),
            highContrastDark: .init(hex: 0xFFFFFF)
        )
        nonisolated static let nsPrimaryInk = primaryInkToken.nsColor
        nonisolated static let primaryInk = primaryInkToken.color

        nonisolated static let secondaryInkToken = Adaptive(
            light: .init(hex: 0x525252),
            dark: .init(hex: 0xB5B5B5),
            highContrastLight: .init(hex: 0x171717),
            highContrastDark: .init(hex: 0xF5F5F5)
        )
        nonisolated static let nsSecondaryInk = secondaryInkToken.nsColor
        nonisolated static let secondaryInk = secondaryInkToken.color

        nonisolated static let mutedInkToken = Adaptive(
            light: .init(hex: 0x6E6E6E),
            dark: .init(hex: 0x929292),
            highContrastLight: .init(hex: 0x171717),
            highContrastDark: .init(hex: 0xEAEAEA)
        )
        nonisolated static let mutedInk = mutedInkToken.color

        nonisolated static let dividerToken = Adaptive(
            light: .init(hex: 0xECECEC, alpha: 1.0),
            dark: .init(hex: 0x242424, alpha: 1.0),
            highContrastLight: .init(hex: 0x454545, alpha: 1.0),
            highContrastDark: .init(hex: 0xDADADA, alpha: 1.0)
        )
        nonisolated static let divider = dividerToken.color

        nonisolated static let outerRingToken = Adaptive(
            light: .init(hex: 0xE6E6E6, alpha: 1.0),
            dark: .init(hex: 0x2A2A2A, alpha: 1.0),
            highContrastLight: .init(hex: 0x000000, alpha: 0.85),
            highContrastDark: .init(hex: 0xFFFFFF, alpha: 0.55)
        )
        nonisolated static let outerRing = outerRingToken.color

        nonisolated static let specularTopToken = Adaptive(
            light: .init(hex: 0xFFFFFF, alpha: 0.88),
            dark: .init(hex: 0xFFFFFF, alpha: 0.07),
            highContrastLight: .init(hex: 0xFFFFFF, alpha: 0),
            highContrastDark: .init(hex: 0xFFFFFF, alpha: 0.18)
        )
        nonisolated static let specularMidToken = Adaptive(
            light: .init(hex: 0xFFFFFF, alpha: 0.35),
            dark: .init(hex: 0xFFFFFF, alpha: 0.025),
            highContrastLight: .init(hex: 0xFFFFFF, alpha: 0),
            highContrastDark: .init(hex: 0xFFFFFF, alpha: 0.06)
        )
        nonisolated static let specularBottomToken = Adaptive(
            light: .init(hex: 0xFFFFFF, alpha: 0.12),
            dark: .init(hex: 0xFFFFFF, alpha: 0.01),
            highContrastLight: .init(hex: 0xFFFFFF, alpha: 0),
            highContrastDark: .init(hex: 0xFFFFFF, alpha: 0.02)
        )
        nonisolated static let specularGradient = LinearGradient(
            stops: [
                .init(color: specularTopToken.color, location: 0),
                .init(color: specularMidToken.color, location: 0.35),
                .init(color: specularBottomToken.color, location: 1),
            ],
            startPoint: .top,
            endPoint: .bottom
        )

        nonisolated static let troughToken = Adaptive(
            light: .init(hex: 0xF5F5F5),
            dark: .init(hex: 0x202020),
            highContrastLight: .init(hex: 0xEAEAEA),
            highContrastDark: .init(hex: 0x242424)
        )
        nonisolated static let trough = troughToken.color

        nonisolated static let troughRimToken = Adaptive(
            light: .init(hex: 0xECECEC),
            dark: .init(hex: 0x2A2A2A),
            highContrastLight: .init(hex: 0x454545, alpha: 0.85),
            highContrastDark: .init(hex: 0xDADADA, alpha: 0.85)
        )
        nonisolated static let troughRim = troughRimToken.color

        nonisolated static let thumbToken = Adaptive(
            light: .init(hex: 0xFFFFFF),
            dark: .init(hex: 0x2C2C2C),
            highContrastLight: .init(hex: 0xFFFFFF),
            highContrastDark: .init(hex: 0x363636)
        )
        nonisolated static let thumb = thumbToken.color

        nonisolated static let thumbRingToken = Adaptive(
            light: .init(hex: 0x000000, alpha: 0.06),
            dark: .init(hex: 0xFFFFFF, alpha: 0.08),
            highContrastLight: .init(hex: 0x171717, alpha: 0.85),
            highContrastDark: .init(hex: 0xFFFFFF, alpha: 0.85)
        )
        nonisolated static let thumbRing = thumbRingToken.color

        nonisolated static let thumbShadowToken = Adaptive(
            light: .init(hex: 0x000000, alpha: 0.03),
            dark: .init(hex: 0x000000, alpha: 0.16),
            highContrastLight: .init(hex: 0x000000, alpha: 0),
            highContrastDark: .init(hex: 0x000000, alpha: 0)
        )
        nonisolated static let thumbShadow = thumbShadowToken.color

        nonisolated static let swapFillToken = Adaptive(
            light: .init(hex: 0xFFFFFF),
            dark: .init(hex: 0x1E1E1E),
            highContrastLight: .init(hex: 0xFFFFFF),
            highContrastDark: .init(hex: 0x262626)
        )
        nonisolated static let swapFill = swapFillToken.color

        nonisolated static let swapHoverFillToken = Adaptive(
            light: .init(hex: 0xF5F5F5),
            dark: .init(hex: 0x282828)
        )
        nonisolated static let swapHoverFill = swapHoverFillToken.color

        nonisolated static let swapRingToken = Adaptive(
            light: .init(hex: 0xE8E8E8),
            dark: .init(hex: 0x2E2E2E),
            highContrastLight: .init(hex: 0x171717, alpha: 0.85),
            highContrastDark: .init(hex: 0xFFFFFF, alpha: 0.85)
        )
        nonisolated static let swapRing = swapRingToken.color

        nonisolated static let swapShadowToken = Adaptive(
            light: .init(hex: 0x000000, alpha: 0.04),
            dark: .init(hex: 0x000000, alpha: 0.24),
            highContrastLight: .init(hex: 0x000000, alpha: 0),
            highContrastDark: .init(hex: 0x000000, alpha: 0)
        )
        nonisolated static let swapShadow = swapShadowToken.color

        nonisolated static func lookupWashToken(for theme: ColorTheme) -> Adaptive {
            switch theme {
            case .green:
                Adaptive(light: .init(hex: 0x0DB879, alpha: 0.13), dark: .init(hex: 0x0DB879, alpha: 0.20),
                         highContrastLight: .init(hex: 0x087C54, alpha: 0.18), highContrastDark: .init(hex: 0x53DCA6, alpha: 0.26))
            case .blue:
                Adaptive(light: .init(hex: 0x0F67E0, alpha: 0.11), dark: .init(hex: 0x59A4FF, alpha: 0.18),
                         highContrastLight: .init(hex: 0x0B56C4, alpha: 0.18), highContrastDark: .init(hex: 0x66ABFF, alpha: 0.26))
            case .neutral:
                Adaptive(light: .init(hex: 0x171717, alpha: 0.08), dark: .init(hex: 0xEFEFEF, alpha: 0.14),
                         highContrastLight: .init(hex: 0x171717, alpha: 0.15), highContrastDark: .init(hex: 0xEFEFEF, alpha: 0.22))
            case .amber:
                Adaptive(light: .init(hex: 0xFFC61A, alpha: 0.22), dark: .init(hex: 0xFFD34D, alpha: 0.20),
                         highContrastLight: .init(hex: 0xB07A00, alpha: 0.22), highContrastDark: .init(hex: 0xFFD34D, alpha: 0.26))
            }
        }
        static var nsLookupWash: NSColor { lookupWashToken(for: Theme.current).nsColor }

        nonisolated static func lookupUnderlineToken(for theme: ColorTheme) -> Adaptive {
            switch theme {
            case .green:
                Adaptive(light: .init(hex: 0x0DB879, alpha: 0.35), dark: .init(hex: 0x53DCA6, alpha: 0.48),
                         highContrastLight: .init(hex: 0x044D33, alpha: 0.90), highContrastDark: .init(hex: 0xA6F4D5, alpha: 0.90))
            case .blue:
                Adaptive(light: .init(hex: 0x0F67E0, alpha: 0.36), dark: .init(hex: 0x59A4FF, alpha: 0.48),
                         highContrastLight: .init(hex: 0x063782, alpha: 0.90), highContrastDark: .init(hex: 0xB8D8FF, alpha: 0.90))
            case .neutral:
                Adaptive(light: .init(hex: 0x171717, alpha: 0.28), dark: .init(hex: 0xEFEFEF, alpha: 0.38),
                         highContrastLight: .init(hex: 0x000000, alpha: 0.90), highContrastDark: .init(hex: 0xFFFFFF, alpha: 0.90))
            case .amber:
                Adaptive(light: .init(hex: 0xB07A00, alpha: 0.42), dark: .init(hex: 0xFFD34D, alpha: 0.50),
                         highContrastLight: .init(hex: 0x4B3400, alpha: 0.90), highContrastDark: .init(hex: 0xFFE79D, alpha: 0.90))
            }
        }
        static var nsLookupUnderline: NSColor { lookupUnderlineToken(for: Theme.current).nsColor }

        nonisolated static func lookupChipFillToken(for theme: ColorTheme, hovering: Bool = false) -> Adaptive {
            let lAlpha: CGFloat = hovering ? 0.17 : 0.12
            let dAlpha: CGFloat = hovering ? 0.24 : 0.17
            return switch theme {
            case .green:
                Adaptive(light: .init(hex: 0x0DB879, alpha: lAlpha), dark: .init(hex: 0x0DB879, alpha: dAlpha),
                         highContrastLight: .init(hex: 0xE4F7EF), highContrastDark: .init(hex: 0x10281F))
            case .blue:
                Adaptive(light: .init(hex: 0x0F67E0, alpha: hovering ? 0.15 : 0.10), dark: .init(hex: 0x59A4FF, alpha: dAlpha),
                         highContrastLight: .init(hex: 0xE6F0FD), highContrastDark: .init(hex: 0x11223A))
            case .neutral:
                Adaptive(light: .init(hex: 0x171717, alpha: hovering ? 0.10 : 0.065), dark: .init(hex: 0xEFEFEF, alpha: hovering ? 0.16 : 0.11),
                         highContrastLight: .init(hex: 0xEAEAEA), highContrastDark: .init(hex: 0x202020))
            case .amber:
                Adaptive(light: .init(hex: 0xFFC61A, alpha: hovering ? 0.30 : 0.20), dark: .init(hex: 0xFFD34D, alpha: dAlpha),
                         highContrastLight: .init(hex: 0xFFF3CC), highContrastDark: .init(hex: 0x2A2109))
            }
        }
        static func lookupChipFill(hovering: Bool) -> Color { lookupChipFillToken(for: Theme.current, hovering: hovering).color }

        nonisolated static func lookupChipRimToken(for theme: ColorTheme) -> Adaptive {
            switch theme {
            case .green:
                Adaptive(light: .init(hex: 0x087C54, alpha: 0.14), dark: .init(hex: 0x53DCA6, alpha: 0.22),
                         highContrastLight: .init(hex: 0x044D33, alpha: 0.85), highContrastDark: .init(hex: 0xA6F4D5, alpha: 0.85))
            case .blue:
                Adaptive(light: .init(hex: 0x0F67E0, alpha: 0.15), dark: .init(hex: 0x59A4FF, alpha: 0.22),
                         highContrastLight: .init(hex: 0x063782, alpha: 0.85), highContrastDark: .init(hex: 0xB8D8FF, alpha: 0.85))
            case .neutral:
                Adaptive(light: .init(hex: 0x171717, alpha: 0.12), dark: .init(hex: 0xEFEFEF, alpha: 0.16),
                         highContrastLight: .init(hex: 0x171717, alpha: 0.85), highContrastDark: .init(hex: 0xEFEFEF, alpha: 0.85))
            case .amber:
                Adaptive(light: .init(hex: 0xB07A00, alpha: 0.22), dark: .init(hex: 0xFFD34D, alpha: 0.24),
                         highContrastLight: .init(hex: 0x4B3400, alpha: 0.85), highContrastDark: .init(hex: 0xFFE79D, alpha: 0.85))
            }
        }
        static var lookupChipRim: Color { lookupChipRimToken(for: Theme.current).color }
    }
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

    // WHY: Light-touch constant scrim (~15-16%) keeps white windows airy in both OS appearances while an outer cutout shadow lifts the crop.
    enum Overlay {
        nonisolated static let dimToken = Adaptive(
            light: .init(hex: 0x121212, alpha: 0.145),
            dark: .init(hex: 0x000000, alpha: 0.16),
            highContrastLight: .init(hex: 0x0A0A0A, alpha: 0.24),
            highContrastDark: .init(hex: 0x000000, alpha: 0.28)
        )
        nonisolated static let dim = dimToken.nsColor
        nonisolated static let cutoutShadowToken = Adaptive(
            light: .init(hex: 0x000000, alpha: 0.18),
            dark: .init(hex: 0x000000, alpha: 0.26),
            highContrastLight: .init(hex: 0x000000, alpha: 0.28),
            highContrastDark: .init(hex: 0x000000, alpha: 0.34)
        )
        nonisolated static let cutoutShadow = cutoutShadowToken.nsColor
        nonisolated static let cutoutShadowRadius: CGFloat = 15.0
        nonisolated static let cutoutShadowY: CGFloat = 4.0
        nonisolated static let pillFillToken = Adaptive(standard: .init(hex: 0x000000, alpha: 0.72), highContrast: .init(hex: 0x000000), isSurface: true)
        nonisolated static let pillFill = pillFillToken.nsColor
        nonisolated static let pillText = rgb(0xFCFCFB)
        nonisolated static let lightFillToken = Adaptive(standard: .init(hex: 0xFCFCFB, alpha: 0.94), highContrast: .init(hex: 0xFFFFFF), isSurface: true)
        nonisolated static let lightFill = lightFillToken.nsColor

        nonisolated static let reticleInnerToken = Adaptive(
            light: .init(hex: 0xFFFFFF, alpha: 0.92),
            dark: .init(hex: 0xFFFFFF, alpha: 0.44),
            highContrastLight: .init(hex: 0xFFFFFF, alpha: 1.00),
            highContrastDark: .init(hex: 0xFFFFFF, alpha: 1.00)
        )
        nonisolated static let reticleInner = reticleInnerToken.nsColor
        nonisolated static let reticleOuterToken = Adaptive(
            light: .init(hex: 0x121212, alpha: 0.42),
            dark: .init(hex: 0x000000, alpha: 0.62),
            highContrastLight: .init(hex: 0x000000, alpha: 1.00),
            highContrastDark: .init(hex: 0x000000, alpha: 1.00)
        )
        nonisolated static let reticleOuter = reticleOuterToken.nsColor
        nonisolated static let reticleInnerHighContrastWidth: CGFloat = 1.5
        nonisolated static let reticleOuterHighContrastWidth: CGFloat = 1.5

        nonisolated static let cutoutGuardWidth: CGFloat = 0.75
        nonisolated static let cutoutStrokeWidth: CGFloat = 1.25
        nonisolated static let detectStrokeWidth: CGFloat = 1.25
        @MainActor static var detectStroke: NSColor { handleActiveRing }
        nonisolated static let detectInner = rgb(0xFFFFFF).withAlphaComponent(0.92)
        nonisolated static func cutoutInnerToken(for theme: ColorTheme) -> Adaptive {
            switch theme {
            case .neutral:
                Adaptive(light: .init(hex: 0xFFFFFF, alpha: 0.96), dark: .init(hex: 0x161616, alpha: 0.75),
                         highContrastLight: .init(hex: 0xFFFFFF, alpha: 1.00), highContrastDark: .init(hex: 0x000000, alpha: 1.00))
            case .green, .blue, .amber:
                reticleInnerToken
            }
        }
        @MainActor static var cutoutInner: NSColor { cutoutInnerToken(for: Theme.current).nsColor }
        @MainActor static var detectWashToken: Adaptive {
            let primary = Theme.HUD.currentPrimaryPair
            return Adaptive(
                light: .init(hex: primary.light, alpha: 0.07),
                dark: .init(hex: primary.dark, alpha: 0.10),
                highContrastLight: .init(hex: primary.light, alpha: 0.13),
                highContrastDark: .init(hex: primary.dark, alpha: 0.17)
            )
        }
        @MainActor static var detectWash: NSColor { detectWashToken.nsColor }

        nonisolated static let handleSize: CGFloat = 8.0
        nonisolated static let handleCoreSize: CGFloat = 6.75
        nonisolated static let handleActiveSize: CGFloat = 9.5
        nonisolated static let handleCasingWidth: CGFloat = 1.35
        nonisolated static let handleActiveRingWidth: CGFloat = 1.6
        nonisolated static let handleFill = rgb(0xFFFFFF)
        nonisolated static let handleCasingToken = Adaptive(
            light: .init(hex: 0x10A870),
            dark: .init(hex: 0x53DCA6),
            highContrastLight: .init(hex: 0x044D33),
            highContrastDark: .init(hex: 0xA6F4D5)
        )
        nonisolated static let handleCasing = handleCasingToken.nsColor
        nonisolated static let handleShadowToken = Adaptive(
            light: .init(hex: 0x000000, alpha: 0.22),
            dark: .init(hex: 0x000000, alpha: 0.45),
            highContrastLight: .init(hex: 0x000000, alpha: 0.30),
            highContrastDark: .init(hex: 0x000000, alpha: 0.54)
        )
        nonisolated static let handleShadowColor = handleShadowToken.nsColor
        nonisolated static var handleShadow: NSColor { handleShadowColor }
        nonisolated static let handleShadowRadius: CGFloat = 2.0
        nonisolated static let handleShadowY: CGFloat = 1.0

        nonisolated static func handleActiveRingToken(for theme: ColorTheme) -> Adaptive {
            switch theme {
            case .green:
                Adaptive(light: .init(hex: 0x10A870), dark: .init(hex: 0x53DCA6),
                         highContrastLight: .init(hex: 0x044D33), highContrastDark: .init(hex: 0xA6F4D5))
            case .blue:
                Adaptive(light: .init(hex: 0x0F67E0), dark: .init(hex: 0x59A4FF),
                         highContrastLight: .init(hex: 0x063782), highContrastDark: .init(hex: 0xB8D8FF))
            case .neutral:
                Adaptive(light: .init(hex: 0x171717), dark: .init(hex: 0xEFEFEF),
                         highContrastLight: .init(hex: 0x000000), highContrastDark: .init(hex: 0xFFFFFF))
            case .amber:
                Adaptive(light: .init(hex: 0xB07A00), dark: .init(hex: 0xFFD34D),
                         highContrastLight: .init(hex: 0x4B3400), highContrastDark: .init(hex: 0xFFE79D))
            }
        }
        @MainActor static var handleActiveRingToken: Adaptive { handleActiveRingToken(for: Theme.current) }
        @MainActor static var handleActiveRing: NSColor { handleActiveRingToken.nsColor }

        nonisolated static func ocrSelectionWashToken(for theme: ColorTheme) -> Adaptive {
            switch theme {
            case .green:
                Adaptive(light: .init(hex: 0x0DB879, alpha: 0.18), dark: .init(hex: 0x53DCA6, alpha: 0.24),
                         highContrastLight: .init(hex: 0x087C54, alpha: 0.26), highContrastDark: .init(hex: 0xA6F4D5, alpha: 0.32))
            case .blue:
                Adaptive(light: .init(hex: 0x0F67E0, alpha: 0.18), dark: .init(hex: 0x59A4FF, alpha: 0.24),
                         highContrastLight: .init(hex: 0x0B56C4, alpha: 0.26), highContrastDark: .init(hex: 0xB8D8FF, alpha: 0.32))
            case .neutral:
                Adaptive(light: .init(hex: 0xEAB308, alpha: 0.22), dark: .init(hex: 0xFACC15, alpha: 0.26),
                         highContrastLight: .init(hex: 0xCA8A04, alpha: 0.30), highContrastDark: .init(hex: 0xFDE047, alpha: 0.34))
            case .amber:
                Adaptive(light: .init(hex: 0xFFC61A, alpha: 0.32), dark: .init(hex: 0xFFD34D, alpha: 0.28),
                         highContrastLight: .init(hex: 0xB07A00, alpha: 0.30), highContrastDark: .init(hex: 0xFFE79D, alpha: 0.35))
            }
        }
        @MainActor static var ocrSelectionWash: NSColor { ocrSelectionWashToken(for: Theme.current).nsColor }

        nonisolated static func ocrSelectionEdgeToken(for theme: ColorTheme) -> Adaptive {
            switch theme {
            case .green:
                Adaptive(light: .init(hex: 0x10A870, alpha: 0.44), dark: .init(hex: 0x53DCA6, alpha: 0.56),
                         highContrastLight: .init(hex: 0x044D33, alpha: 0.72), highContrastDark: .init(hex: 0xA6F4D5, alpha: 0.76))
            case .blue:
                Adaptive(light: .init(hex: 0x0F67E0, alpha: 0.44), dark: .init(hex: 0x59A4FF, alpha: 0.56),
                         highContrastLight: .init(hex: 0x063782, alpha: 0.72), highContrastDark: .init(hex: 0xB8D8FF, alpha: 0.76))
            case .neutral:
                Adaptive(light: .init(hex: 0x171717, alpha: 0.42), dark: .init(hex: 0xEFEFEF, alpha: 0.55),
                         highContrastLight: .init(hex: 0x000000, alpha: 0.70), highContrastDark: .init(hex: 0xFFFFFF, alpha: 0.75))
            case .amber:
                Adaptive(light: .init(hex: 0xB07A00, alpha: 0.44), dark: .init(hex: 0xFFD34D, alpha: 0.56),
                         highContrastLight: .init(hex: 0x4B3400, alpha: 0.70), highContrastDark: .init(hex: 0xFFE79D, alpha: 0.75))
            }
        }
        @MainActor static var ocrSelectionEdge: NSColor { ocrSelectionEdgeToken(for: Theme.current).nsColor }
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

    // WHY: Floating HUD bars resolve 4-way between warm alabaster glass in Light Mode and deep machined slate glass in Dark Mode while honouring Increase Contrast and Reduce Transparency.
    @MainActor
    enum HUD {
        fileprivate struct AccentPalette: Sendable {
            let primaryLight: UInt32
            let primaryDark: UInt32
            let accentToken, primaryFillToken, primaryHoverToken, primaryActiveToken, primaryForegroundToken: Adaptive
            let nsAccent, nsPrimaryFill, nsPrimaryHover, nsPrimaryActive, nsPrimaryForeground: NSColor
            let accent, primaryFill, primaryHover, primaryActive, primaryForeground: Color
        }

        nonisolated private static func makeAccentPalette(
            accentLight: UInt32, accentDark: UInt32, accentHCLight: UInt32, accentHCDark: UInt32,
            primaryLight: UInt32, primaryDark: UInt32,
            hoverLight: UInt32, hoverDark: UInt32,
            activeLight: UInt32, activeDark: UInt32,
            fgStandard: UInt32, fgDark: UInt32? = nil, fgHC: UInt32, fgHCDark: UInt32? = nil
        ) -> AccentPalette {
            let accentToken = Adaptive(
                light: .init(hex: accentLight),
                dark: .init(hex: accentDark),
                highContrastLight: .init(hex: accentHCLight),
                highContrastDark: .init(hex: accentHCDark)
            )
            let primaryFillToken = Adaptive(light: .init(hex: primaryLight), dark: .init(hex: primaryDark))
            let primaryHoverToken = Adaptive(light: .init(hex: hoverLight), dark: .init(hex: hoverDark))
            let primaryActiveToken = Adaptive(light: .init(hex: activeLight), dark: .init(hex: activeDark))
            let primaryForegroundToken = Adaptive(
                light: .init(hex: fgStandard),
                dark: .init(hex: fgDark ?? fgStandard),
                highContrastLight: .init(hex: fgHC),
                highContrastDark: .init(hex: fgHCDark ?? fgHC)
            )
            return AccentPalette(
                primaryLight: primaryLight,
                primaryDark: primaryDark,
                accentToken: accentToken,
                primaryFillToken: primaryFillToken,
                primaryHoverToken: primaryHoverToken,
                primaryActiveToken: primaryActiveToken,
                primaryForegroundToken: primaryForegroundToken,
                nsAccent: accentToken.nsColor,
                nsPrimaryFill: primaryFillToken.nsColor,
                nsPrimaryHover: primaryHoverToken.nsColor,
                nsPrimaryActive: primaryActiveToken.nsColor,
                nsPrimaryForeground: primaryForegroundToken.nsColor,
                accent: accentToken.color,
                primaryFill: primaryFillToken.color,
                primaryHover: primaryHoverToken.color,
                primaryActive: primaryActiveToken.color,
                primaryForeground: primaryForegroundToken.color
            )
        }

        // WHY: Deep accessible Light accents and luminous Dark accents guarantee >= 4.5:1 standard and >= 7.0:1 high-contrast glyph readability on frosted glass.
        nonisolated private static let greenPalette = makeAccentPalette(
            accentLight: 0x087C54, accentDark: 0x53DCA6, accentHCLight: 0x044D33, accentHCDark: 0xA6F4D5,
            primaryLight: 0x10A870, primaryDark: 0x139D6A,
            hoverLight: 0x0E9966, hoverDark: 0x15A36F,
            activeLight: 0x0B8558, activeDark: 0x0F8A5C,
            fgStandard: 0xFFFFFF, fgHC: 0xFFFFFF
        )
        nonisolated private static let bluePalette = makeAccentPalette(
            accentLight: 0x0B56C4, accentDark: 0x66ABFF, accentHCLight: 0x063782, accentHCDark: 0xB8D8FF,
            primaryLight: 0x0F67E0, primaryDark: 0x166FE6,
            hoverLight: 0x0C5BC9, hoverDark: 0x156DE3,
            activeLight: 0x0949A6, activeDark: 0x1057BA,
            fgStandard: 0xFFFFFF, fgHC: 0xFFFFFF
        )
        nonisolated private static let neutralPalette = makeAccentPalette(
            accentLight: 0x171717, accentDark: 0xEFEFEF, accentHCLight: 0x000000, accentHCDark: 0xFFFFFF,
            primaryLight: 0x171717, primaryDark: 0xEFEFEF,
            hoverLight: 0x262626, hoverDark: 0xFAFAFA,
            activeLight: 0x0A0A0A, activeDark: 0xD8D8D8,
            fgStandard: 0xFDFDFD, fgDark: 0x151515, fgHC: 0xFFFFFF, fgHCDark: 0x000000
        )
        nonisolated private static let amberPalette = makeAccentPalette(
            accentLight: 0x745000, accentDark: 0xF2C85B, accentHCLight: 0x4B3400, accentHCDark: 0xFFE79D,
            primaryLight: 0xFFC61A, primaryDark: 0xE6B52E,
            hoverLight: 0xF7B900, hoverDark: 0xF0C24A,
            activeLight: 0xE8AB00, activeDark: 0xD2A024,
            fgStandard: 0x1C1512, fgHC: 0x000000
        )

        private static var palette: AccentPalette {
            switch Theme.current {
            case .green: greenPalette
            case .blue: bluePalette
            case .neutral: neutralPalette
            case .amber: amberPalette
            }
        }

        fileprivate static var currentPrimaryPair: (light: UInt32, dark: UInt32) {
            (palette.primaryLight, palette.primaryDark)
        }

        nonisolated static let surfaceToken = Adaptive(
            light: .init(hex: 0xFFFFFF, alpha: 0.94),
            dark: .init(hex: 0x1A1A1A, alpha: 0.90),
            highContrastLight: .init(hex: 0xFFFFFF, alpha: 1.00),
            highContrastDark: .init(hex: 0x0E0E0E, alpha: 1.00),
            isSurface: true
        )
        nonisolated static let nsSurface = surfaceToken.nsColor
        nonisolated static let surface = surfaceToken.color

        nonisolated static let surfaceOpaqueToken = Adaptive(
            light: .init(hex: 0xFFFFFF, alpha: 1.00),
            dark: .init(hex: 0x1A1A1A, alpha: 1.00),
            highContrastLight: .init(hex: 0xFFFFFF, alpha: 1.00),
            highContrastDark: .init(hex: 0x0E0E0E, alpha: 1.00),
            isSurface: true
        )
        nonisolated static let nsSurfaceOpaque = surfaceOpaqueToken.nsColor
        nonisolated static let surfaceOpaque = surfaceOpaqueToken.color

        nonisolated static let subBarSurfaceToken = Adaptive(
            light: .init(hex: 0xFFFFFF, alpha: 0.94),
            dark: .init(hex: 0x161616, alpha: 0.90),
            highContrastLight: .init(hex: 0xFFFFFF, alpha: 1.00),
            highContrastDark: .init(hex: 0x0A0A0A, alpha: 1.00),
            isSurface: true
        )
        nonisolated static let nsSubBarSurface = subBarSurfaceToken.nsColor
        nonisolated static let subBarSurface = subBarSurfaceToken.color

        nonisolated static let subBarSurfaceOpaqueToken = Adaptive(
            light: .init(hex: 0xFFFFFF, alpha: 1.00),
            dark: .init(hex: 0x161616, alpha: 1.00),
            highContrastLight: .init(hex: 0xFFFFFF, alpha: 1.00),
            highContrastDark: .init(hex: 0x0A0A0A, alpha: 1.00),
            isSurface: true
        )
        nonisolated static let nsSubBarSurfaceOpaque = subBarSurfaceOpaqueToken.nsColor
        nonisolated static let subBarSurfaceOpaque = subBarSurfaceOpaqueToken.color

        nonisolated static let badgeFillToken = Adaptive(
            light: .init(hex: 0xFFFFFF, alpha: 0.94),
            dark: .init(hex: 0x1A1A1A, alpha: 0.90),
            highContrastLight: .init(hex: 0xFFFFFF, alpha: 1.00),
            highContrastDark: .init(hex: 0x0A0A0A, alpha: 1.00),
            isSurface: true
        )
        nonisolated static let nsBadgeFill = badgeFillToken.nsColor
        nonisolated static let badgeFill = badgeFillToken.color

        nonisolated static func selectedSurfaceToken(for theme: ColorTheme) -> Adaptive {
            switch theme {
            case .green:
                Adaptive(
                    light: .init(hex: 0x0DB879, alpha: 0.13),
                    dark: .init(hex: 0x0DB879, alpha: 0.20),
                    highContrastLight: .init(hex: 0x087C54, alpha: 0.18),
                    highContrastDark: .init(hex: 0x10281F, alpha: 1.00)
                )
            case .blue:
                Adaptive(
                    light: .init(hex: 0x0F67E0, alpha: 0.12),
                    dark: .init(hex: 0x59A4FF, alpha: 0.18),
                    highContrastLight: .init(hex: 0x0B56C4, alpha: 0.18),
                    highContrastDark: .init(hex: 0x11223A, alpha: 1.00)
                )
            case .neutral:
                Adaptive(
                    light: .init(hex: 0x171717, alpha: 0.08),
                    dark: .init(hex: 0xEFEFEF, alpha: 0.14),
                    highContrastLight: .init(hex: 0x171717, alpha: 0.14),
                    highContrastDark: .init(hex: 0x262626, alpha: 1.00)
                )
            case .amber:
                Adaptive(
                    light: .init(hex: 0xFFC61A, alpha: 0.24),
                    dark: .init(hex: 0xFFD34D, alpha: 0.18),
                    highContrastLight: .init(hex: 0xB07A00, alpha: 0.20),
                    highContrastDark: .init(hex: 0x2A2109, alpha: 1.00)
                )
            }
        }
        static var selectedSurfaceToken: Adaptive { selectedSurfaceToken(for: Theme.current) }
        static var nsSelectedSurface: NSColor { selectedSurfaceToken.nsColor }
        static var selectedSurface: Color { selectedSurfaceToken.color }

        nonisolated static func selectedForegroundToken(for theme: ColorTheme) -> Adaptive {
            switch theme {
            case .green:
                Adaptive(light: .init(hex: 0x056140), dark: .init(hex: 0x6BE8B8),
                         highContrastLight: .init(hex: 0x033B27), highContrastDark: .init(hex: 0xB8F7DE))
            case .blue:
                Adaptive(light: .init(hex: 0x0849A3), dark: .init(hex: 0x8CC2FF),
                         highContrastLight: .init(hex: 0x052E6B), highContrastDark: .init(hex: 0xC4DEFF))
            case .neutral:
                Adaptive(light: .init(hex: 0x171717), dark: .init(hex: 0xF5F5F5),
                         highContrastLight: .init(hex: 0x000000), highContrastDark: .init(hex: 0xFFFFFF))
            case .amber:
                Adaptive(light: .init(hex: 0x634400), dark: .init(hex: 0xFFDC6B),
                         highContrastLight: .init(hex: 0x412D00), highContrastDark: .init(hex: 0xFFEBAE))
            }
        }
        static var selectedForegroundToken: Adaptive { selectedForegroundToken(for: Theme.current) }
        static var nsSelectedForeground: NSColor { selectedForegroundToken.nsColor }
        static var selectedForeground: Color { selectedForegroundToken.color }

        nonisolated static func selectedRimToken(for theme: ColorTheme) -> Adaptive {
            switch theme {
            case .green:
                Adaptive(light: .init(hex: 0x0DB879, alpha: 0.30), dark: .init(hex: 0x53DCA6, alpha: 0.36),
                         highContrastLight: .init(hex: 0x033B27, alpha: 0.82), highContrastDark: .init(hex: 0xB8F7DE, alpha: 0.84))
            case .blue:
                Adaptive(light: .init(hex: 0x0F67E0, alpha: 0.32), dark: .init(hex: 0x59A4FF, alpha: 0.38),
                         highContrastLight: .init(hex: 0x052E6B, alpha: 0.82), highContrastDark: .init(hex: 0xC4DEFF, alpha: 0.84))
            case .neutral:
                Adaptive(light: .init(hex: 0x171717, alpha: 0.22), dark: .init(hex: 0xEFEFEF, alpha: 0.30),
                         highContrastLight: .init(hex: 0x000000, alpha: 0.82), highContrastDark: .init(hex: 0xFFFFFF, alpha: 0.84))
            case .amber:
                Adaptive(light: .init(hex: 0xB07A00, alpha: 0.36), dark: .init(hex: 0xFFD34D, alpha: 0.42),
                         highContrastLight: .init(hex: 0x412D00, alpha: 0.82), highContrastDark: .init(hex: 0xFFEBAE, alpha: 0.84))
            }
        }
        static var selectedRimToken: Adaptive { selectedRimToken(for: Theme.current) }
        static var nsSelectedRim: NSColor { selectedRimToken.nsColor }
        static var selectedRim: Color { selectedRimToken.color }

        static var selectedRimGradient: LinearGradient {
            let rim = selectedRim
            return LinearGradient(stops: [.init(color: rim, location: 0), .init(color: rim, location: 1)],
                                  startPoint: .top, endPoint: .bottom)
        }

        nonisolated static let selectedShadowToken = Adaptive(
            light: .init(hex: 0x0F131A, alpha: 0.06),
            dark: .init(hex: 0x000000, alpha: 0.30),
            highContrastLight: .init(hex: 0x000000, alpha: 0.00),
            highContrastDark: .init(hex: 0x000000, alpha: 0.00)
        )
        nonisolated static let selectedShadowColor = selectedShadowToken.color
        nonisolated static let selectedShadowRadius: CGFloat = 1.5
        nonisolated static let selectedShadowY: CGFloat = 0.75

        nonisolated static let hoverToken = Adaptive(
            light: .init(hex: 0x171717, alpha: 0.065),
            dark: .init(hex: 0xFFFFFF, alpha: 0.085),
            highContrastLight: .init(hex: 0xE6E6E6, alpha: 1.00),
            highContrastDark: .init(hex: 0x363636, alpha: 1.00)
        )
        nonisolated static let nsHover = hoverToken.nsColor
        nonisolated static let hover = hoverToken.color

        nonisolated static let pressedToken = Adaptive(
            light: .init(hex: 0x171717, alpha: 0.11),
            dark: .init(hex: 0xFFFFFF, alpha: 0.14),
            highContrastLight: .init(hex: 0xCCCCCC, alpha: 1.00),
            highContrastDark: .init(hex: 0x5E5E5E, alpha: 1.00)
        )
        nonisolated static let nsPressed = pressedToken.nsColor
        nonisolated static let pressed = pressedToken.color

        nonisolated static let elevatedToken = Adaptive(
            light: .init(hex: 0xF5F5F5, alpha: 1.00),
            dark: .init(hex: 0x242424, alpha: 1.00),
            highContrastLight: .init(hex: 0xFAFAFA, alpha: 1.00),
            highContrastDark: .init(hex: 0x1E1E1E, alpha: 1.00)
        )
        nonisolated static let nsElevated = elevatedToken.nsColor
        nonisolated static let elevated = elevatedToken.color

        nonisolated static let outerKeylineWidth: CGFloat = 0.75
        nonisolated static let innerRimWidth: CGFloat = 1.0
        nonisolated static let innerRimHighContrastWidth: CGFloat = 1.0
        nonisolated static let outerKeylineToken = Adaptive(
            light: .init(hex: 0x171717, alpha: 0.09),
            dark: .init(hex: 0xFFFFFF, alpha: 0.10),
            highContrastLight: .init(hex: 0x000000, alpha: 0.48),
            highContrastDark: .init(hex: 0xFFFFFF, alpha: 0.46)
        )
        nonisolated static let nsOuterKeyline = outerKeylineToken.nsColor
        nonisolated static let outerKeyline = outerKeylineToken.color

        nonisolated static let specularTopToken = Adaptive(
            light: .init(hex: 0xFFFFFF, alpha: 0.92),
            dark: .init(hex: 0xFFFFFF, alpha: 0.14),
            highContrastLight: .init(hex: 0xFFFFFF, alpha: 0.00),
            highContrastDark: .init(hex: 0xFFFFFF, alpha: 0.24)
        )
        nonisolated static let nsSpecularTop = specularTopToken.nsColor
        nonisolated static let specularTop = specularTopToken.color

        nonisolated static let specularMidToken = Adaptive(
            light: .init(hex: 0xFFFFFF, alpha: 0.36),
            dark: .init(hex: 0xFFFFFF, alpha: 0.05),
            highContrastLight: .init(hex: 0xFFFFFF, alpha: 0.00),
            highContrastDark: .init(hex: 0xFFFFFF, alpha: 0.08)
        )
        nonisolated static let nsSpecularMid = specularMidToken.nsColor
        nonisolated static let specularMid = specularMidToken.color

        nonisolated static let specularBottomToken = Adaptive(
            light: .init(hex: 0xFFFFFF, alpha: 0.08),
            dark: .init(hex: 0xFFFFFF, alpha: 0.01),
            highContrastLight: .init(hex: 0xFFFFFF, alpha: 0.00),
            highContrastDark: .init(hex: 0xFFFFFF, alpha: 0.02)
        )
        nonisolated static let nsSpecularBottom = specularBottomToken.nsColor
        nonisolated static let specularBottom = specularBottomToken.color

        nonisolated static let highContrastRimToken = Adaptive(
            light: .init(hex: 0xFFFFFF, alpha: 0.00),
            dark: .init(hex: 0xFFFFFF, alpha: 0.24),
            highContrastLight: .init(hex: 0xFFFFFF, alpha: 0.00),
            highContrastDark: .init(hex: 0xFFFFFF, alpha: 0.24)
        )
        nonisolated static let nsHighContrastRim = highContrastRimToken.nsColor
        nonisolated static let highContrastRim = highContrastRimToken.color

        nonisolated static let specularGradient = LinearGradient(
            stops: [
                .init(color: specularTop, location: 0),
                .init(color: specularMid, location: 0.45),
                .init(color: specularBottom, location: 1),
            ],
            startPoint: .top,
            endPoint: .bottom
        )

        nonisolated static func makeSpecularGradient(for appearance: NSAppearance? = nil) -> CGGradient? {
            guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
            let dark = Theme.isDark(appearance)
            let alphas: (CGFloat, CGFloat, CGFloat) = dark ? (0.14, 0.05, 0.01) : (0.92, 0.36, 0.08)
            let colors = [
                CGColor(srgbRed: 1, green: 1, blue: 1, alpha: alphas.0),
                CGColor(srgbRed: 1, green: 1, blue: 1, alpha: alphas.1),
                CGColor(srgbRed: 1, green: 1, blue: 1, alpha: alphas.2),
            ] as CFArray
            let locations: [CGFloat] = [0, 0.45, 1]
            return CGGradient(colorsSpace: space, colors: colors, locations: locations)
        }

        nonisolated static let innerRimToken = Adaptive(
            light: .init(hex: 0x0F131A, alpha: 0.14),
            dark: .init(hex: 0xFFFFFF, alpha: 0.16),
            highContrastLight: .init(hex: 0x0B0D10, alpha: 0.45),
            highContrastDark: .init(hex: 0xFFFFFF, alpha: 0.42)
        )
        nonisolated static let nsInnerRim = innerRimToken.nsColor
        nonisolated static let innerRim = innerRimToken.color

        nonisolated static let dividerToken = Adaptive(
            light: .init(hex: 0x171717, alpha: 0.09),
            dark: .init(hex: 0xFFFFFF, alpha: 0.11),
            highContrastLight: .init(hex: 0x000000, alpha: 0.35),
            highContrastDark: .init(hex: 0xFFFFFF, alpha: 0.35)
        )
        nonisolated static let nsDivider = dividerToken.nsColor
        nonisolated static let divider = dividerToken.color

        nonisolated static let dismissHoverFillToken = Adaptive(
            light: .init(hex: 0xC6302C, alpha: 0.09),
            dark: .init(hex: 0xFF8E8A, alpha: 0.12),
            highContrastLight: .init(hex: 0xF8DFDC, alpha: 1.00),
            highContrastDark: .init(hex: 0x462E2C, alpha: 1.00)
        )
        nonisolated static let dismissHoverFill = dismissHoverFillToken.color

        nonisolated static let dismissHoverForegroundToken = Adaptive(
            light: .init(hex: 0xC6302C),
            dark: .init(hex: 0xFF8E8A),
            highContrastLight: .init(hex: 0x641723),
            highContrastDark: .init(hex: 0xFFB2B5)
        )
        nonisolated static let dismissHoverForeground = dismissHoverForegroundToken.color

        nonisolated static let foregroundToken = Adaptive(
            light: .init(hex: 0x171717),
            dark: .init(hex: 0xEFEFEF),
            highContrastLight: .init(hex: 0x000000),
            highContrastDark: .init(hex: 0xFFFFFF)
        )
        nonisolated static let nsForeground = foregroundToken.nsColor
        nonisolated static let foreground = foregroundToken.color

        nonisolated static var iconPrimary: Color { foreground }
        nonisolated static var nsIconPrimary: NSColor { nsForeground }

        nonisolated static let secondaryToken = Adaptive(
            light: .init(hex: 0x525252),
            dark: .init(hex: 0xB5B5B5),
            highContrastLight: .init(hex: 0x171717),
            highContrastDark: .init(hex: 0xF5F5F5)
        )
        nonisolated static let nsSecondary = secondaryToken.nsColor
        nonisolated static let secondary = secondaryToken.color

        // WHY: Pure zero-chroma muted ink stays >= 4.5:1 even when frosted glass sits over worst-case black or white backdrops.
        nonisolated static let mutedToken = Adaptive(
            light: .init(hex: 0x666666),
            dark: .init(hex: 0x9C9C9C),
            highContrastLight: .init(hex: 0x262626),
            highContrastDark: .init(hex: 0xDEDEDE)
        )
        nonisolated static let nsMuted = mutedToken.nsColor
        nonisolated static let muted = mutedToken.color

        nonisolated static let disabledToken = Adaptive(
            light: .init(hex: 0xA3A9B5),
            dark: .init(hex: 0x525763),
            highContrastLight: .init(hex: 0x767D8C),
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
        static var nsPrimaryForeground: NSColor { palette.nsPrimaryForeground }
        static var primaryForeground: Color { palette.primaryForeground }

        // WHY: Full-capsule icon confirm pills pair high-contrast glyphs with Arc UI emerald, official blue, charcoal and Keyling yellow fills.
        @MainActor
        enum Keycap {
            enum Interaction: CaseIterable, Sendable {
                case rest, hover, pressed
            }

            struct Stops: Sendable, Equatable {
                let top: Adaptive
                let bottom: Adaptive
            }

            nonisolated static let width: CGFloat = 38
            nonisolated static let height: CGFloat = 32
            nonisolated static let size: CGFloat = 32
            nonisolated static let radius: CGFloat = 16
            nonisolated static let glyphSize: CGFloat = 15.5
            nonisolated static let bevelWidth: CGFloat = 0.75
            nonisolated static let outerRimWidth: CGFloat = 0.5
            nonisolated static let shadowRadius: CGFloat = 3.0
            nonisolated static let shadowY: CGFloat = 1.0
            nonisolated static let keyShadowRadius: CGFloat = 1.0
            nonisolated static let keyShadowY: CGFloat = 0.75

            nonisolated static func stops(for interaction: Interaction, theme: ColorTheme) -> Stops {
                let flat: Adaptive = switch (theme, interaction) {
                case (.green, .rest):
                    Adaptive(light: .init(hex: 0x10A870), dark: .init(hex: 0x139D6A),
                             highContrastLight: .init(hex: 0x0C8759), highContrastDark: .init(hex: 0x0C8759))
                case (.green, .hover):
                    Adaptive(light: .init(hex: 0x0D9563), dark: .init(hex: 0x15A670),
                             highContrastLight: .init(hex: 0x0A7A50), highContrastDark: .init(hex: 0x0A7A50))
                case (.green, .pressed):
                    Adaptive(light: .init(hex: 0x0B8558), dark: .init(hex: 0x0F895C),
                             highContrastLight: .init(hex: 0x086945), highContrastDark: .init(hex: 0x086945))
                case (.blue, .rest):
                    Adaptive(light: .init(hex: 0x0F67E0), dark: .init(hex: 0x146CE2),
                             highContrastLight: .init(hex: 0x0B56C4), highContrastDark: .init(hex: 0x146CE2))
                case (.blue, .hover):
                    Adaptive(light: .init(hex: 0x0C5AC6), dark: .init(hex: 0x1871E8),
                             highContrastLight: .init(hex: 0x094BAD), highContrastDark: .init(hex: 0x1871E8))
                case (.blue, .pressed):
                    Adaptive(light: .init(hex: 0x0950B1), dark: .init(hex: 0x0F5BC2),
                             highContrastLight: .init(hex: 0x063B8A), highContrastDark: .init(hex: 0x0F5BC2))
                case (.neutral, .rest):
                    Adaptive(light: .init(hex: 0x171717), dark: .init(hex: 0xEBEBEB),
                             highContrastLight: .init(hex: 0x000000), highContrastDark: .init(hex: 0xFFFFFF))
                case (.neutral, .hover):
                    Adaptive(light: .init(hex: 0x292929), dark: .init(hex: 0xF5F5F5),
                             highContrastLight: .init(hex: 0x171717), highContrastDark: .init(hex: 0xF5F5F5))
                case (.neutral, .pressed):
                    Adaptive(light: .init(hex: 0x0D0D0D), dark: .init(hex: 0xD8D8D8),
                             highContrastLight: .init(hex: 0x000000), highContrastDark: .init(hex: 0xEAEAEA))
                case (.amber, .rest):
                    Adaptive(light: .init(hex: 0xFFC61A), dark: .init(hex: 0xE6B52E),
                             highContrastLight: .init(hex: 0xF7B900), highContrastDark: .init(hex: 0xE6B52E))
                case (.amber, .hover):
                    Adaptive(light: .init(hex: 0xF7B900), dark: .init(hex: 0xF0C24A),
                             highContrastLight: .init(hex: 0xE8AB00), highContrastDark: .init(hex: 0xF0C24A))
                case (.amber, .pressed):
                    Adaptive(light: .init(hex: 0xE8AB00), dark: .init(hex: 0xD2A024),
                             highContrastLight: .init(hex: 0xD69D00), highContrastDark: .init(hex: 0xD2A024))
                }
                return Stops(top: flat, bottom: flat)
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

            nonisolated static func foregroundToken(for theme: ColorTheme) -> Adaptive {
                switch theme {
                case .green, .blue:
                    Adaptive(light: .init(hex: 0xFFFFFF), dark: .init(hex: 0xFFFFFF),
                             highContrastLight: .init(hex: 0xFFFFFF), highContrastDark: .init(hex: 0xFFFFFF))
                case .neutral:
                    Adaptive(light: .init(hex: 0xFCFCFC), dark: .init(hex: 0x141414),
                             highContrastLight: .init(hex: 0xFFFFFF), highContrastDark: .init(hex: 0x000000))
                case .amber:
                    Adaptive(light: .init(hex: 0x1C1512), dark: .init(hex: 0x1C1512),
                             highContrastLight: .init(hex: 0x000000), highContrastDark: .init(hex: 0x000000))
                }
            }
            static var foregroundToken: Adaptive { foregroundToken(for: Theme.current) }
            static var nsForeground: NSColor { foregroundToken.nsColor }
            static var foreground: Color { foregroundToken.color }

            nonisolated static let disabledFillToken = Adaptive(
                light: .init(hex: 0x171717, alpha: 0.08),
                dark: .init(hex: 0xFFFFFF, alpha: 0.10),
                highContrastLight: .init(hex: 0x000000, alpha: 0.12),
                highContrastDark: .init(hex: 0xFFFFFF, alpha: 0.14)
            )
            nonisolated static let nsDisabledFill = disabledFillToken.nsColor
            nonisolated static let disabledFill = disabledFillToken.color

            nonisolated static let disabledForegroundToken = Adaptive(
                light: .init(hex: 0x171717, alpha: 0.30),
                dark: .init(hex: 0xFFFFFF, alpha: 0.30),
                highContrastLight: .init(hex: 0x000000, alpha: 0.45),
                highContrastDark: .init(hex: 0xFFFFFF, alpha: 0.45)
            )
            nonisolated static let nsDisabledForeground = disabledForegroundToken.nsColor
            nonisolated static let disabledForeground = disabledForegroundToken.color

            nonisolated static let bevelTopToken = Adaptive(
                light: .init(hex: 0xFFFFFF, alpha: 0.18),
                dark: .init(hex: 0xFFFFFF, alpha: 0.18),
                highContrastLight: .init(hex: 0xFFFFFF, alpha: 0.24),
                highContrastDark: .init(hex: 0xFFFFFF, alpha: 0.28)
            )
            nonisolated static let bevelTop = bevelTopToken.color

            nonisolated static let bevelBottomToken = Adaptive(
                light: .init(hex: 0xFFFFFF, alpha: 0.02),
                dark: .init(hex: 0xFFFFFF, alpha: 0.02),
                highContrastLight: .init(hex: 0xFFFFFF, alpha: 0.04),
                highContrastDark: .init(hex: 0xFFFFFF, alpha: 0.05)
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
                switch theme {
                case .green:
                    Adaptive(light: .init(hex: 0x0A7A50, alpha: 0.42), dark: .init(hex: 0x000000, alpha: 0.45),
                             highContrastLight: .init(hex: 0x000000), highContrastDark: .init(hex: 0xFFFFFF))
                case .blue:
                    Adaptive(light: .init(hex: 0x0949A6, alpha: 0.48), dark: .init(hex: 0x000000, alpha: 0.50),
                             highContrastLight: .init(hex: 0x000000), highContrastDark: .init(hex: 0xFFFFFF))
                case .neutral:
                    Adaptive(light: .init(hex: 0x171717), dark: .init(hex: 0xDCDCDC),
                             highContrastLight: .init(hex: 0x000000), highContrastDark: .init(hex: 0xFFFFFF))
                case .amber:
                    Adaptive(light: .init(hex: 0xB58500, alpha: 0.48), dark: .init(hex: 0x000000, alpha: 0.42),
                             highContrastLight: .init(hex: 0x000000), highContrastDark: .init(hex: 0xFFFFFF))
                }
            }
            static var outerRimToken: Adaptive { outerRimToken(for: Theme.current) }
            static var nsOuterRim: NSColor { outerRimToken.nsColor }
            static var outerRim: Color { outerRimToken.color }

            nonisolated static func shadowToken(for theme: ColorTheme) -> Adaptive {
                switch theme {
                case .green:
                    Adaptive(light: .init(hex: 0x087C54, alpha: 0.22), dark: .init(hex: 0x000000, alpha: 0.34),
                             highContrastLight: .init(hex: 0x000000, alpha: 0.00), highContrastDark: .init(hex: 0x000000, alpha: 0.00))
                case .blue:
                    Adaptive(light: .init(hex: 0x0B56C4, alpha: 0.24), dark: .init(hex: 0x000000, alpha: 0.36),
                             highContrastLight: .init(hex: 0x000000, alpha: 0.00), highContrastDark: .init(hex: 0x000000, alpha: 0.00))
                case .neutral:
                    Adaptive(light: .init(hex: 0x000000, alpha: 0.14), dark: .init(hex: 0x000000, alpha: 0.34),
                             highContrastLight: .init(hex: 0x000000, alpha: 0.00), highContrastDark: .init(hex: 0x000000, alpha: 0.00))
                case .amber:
                    Adaptive(light: .init(hex: 0x8A6400, alpha: 0.20), dark: .init(hex: 0x000000, alpha: 0.34),
                             highContrastLight: .init(hex: 0x000000, alpha: 0.00), highContrastDark: .init(hex: 0x000000, alpha: 0.00))
                }
            }
            static var shadowColor: Color { shadowToken(for: Theme.current).color }

            nonisolated static func keyShadowToken(for theme: ColorTheme) -> Adaptive {
                let lightHex: UInt32 = switch theme {
                case .green: 0x044D33
                case .blue: 0x052E6B
                case .neutral: 0x000000
                case .amber: 0x4B3400
                }
                return Adaptive(
                    light: .init(hex: lightHex, alpha: 0.10),
                    dark: .init(hex: 0x000000, alpha: 0.32),
                    highContrastLight: .init(hex: 0x000000, alpha: 0.00),
                    highContrastDark: .init(hex: 0x000000, alpha: 0.00)
                )
            }
            static var keyShadowColor: Color { keyShadowToken(for: Theme.current).color }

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

            static func foreground(enabled: Bool = true) -> Color {
                enabled ? foreground : disabledForeground
            }
        }

        enum Loupe {
            nonisolated static let outOfBoundsFillToken = Adaptive(
                light: .init(hex: 0xEAECEF),
                dark: .init(hex: 0x131518),
                highContrastLight: .init(hex: 0xE2E5EA),
                highContrastDark: .init(hex: 0x0B0D10)
            )
            nonisolated static let outOfBoundsFill = outOfBoundsFillToken.nsColor
            nonisolated static let gridBorderToken = Adaptive(
                light: .init(hex: 0x0F131A, alpha: 0.12),
                dark: .init(hex: 0x000000, alpha: 0.24),
                highContrastLight: .init(hex: 0x0B0D10, alpha: 0.45),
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
            dark: .init(hex: 0xFFA057),
            highContrastLight: .init(hex: 0x7C2D12),
            highContrastDark: .init(hex: 0xFFC08A)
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
            light: .init(hex: 0x1B1E24, alpha: 0.72),
            dark: .init(hex: 0xF2F4F7, alpha: 0.88),
            highContrastLight: .init(hex: 0x0B0D10, alpha: 1.00),
            highContrastDark: .init(hex: 0xFFFFFF, alpha: 1.00)
        )
        nonisolated static let swatchActiveRing = swatchActiveRingToken.color

        nonisolated static let swatchHoverRingToken = Adaptive(
            light: .init(hex: 0x0F131A, alpha: 0.24),
            dark: .init(hex: 0xFFFFFF, alpha: 0.30),
            highContrastLight: .init(hex: 0x0B0D10, alpha: 0.55),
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
                light: .init(hex: 0x0F131A, alpha: 0.07),
                dark: .init(hex: 0x000000, alpha: 0.32)
            )
            nonisolated static let nsContactColor = contactToken.nsColor
            nonisolated static let contactColor = contactToken.color
            nonisolated static let contactLightRadius: CGFloat = 3
            nonisolated static let contactDarkRadius: CGFloat = 4
            nonisolated static let contactRadius: CGFloat = 3
            nonisolated static let contactY: CGFloat = 2

            nonisolated static func contactRadius(dark: Bool) -> CGFloat {
                dark ? contactDarkRadius : contactLightRadius
            }

            nonisolated static let ambientToken = Adaptive(
                light: .init(hex: 0x0F131A, alpha: 0.14),
                dark: .init(hex: 0x000000, alpha: 0.48)
            )
            nonisolated static let nsAmbientColor = ambientToken.nsColor
            nonisolated static let ambientColor = ambientToken.color
            nonisolated static let ambientLightRadius: CGFloat = 13
            nonisolated static let ambientDarkRadius: CGFloat = 15
            nonisolated static let ambientLightY: CGFloat = 10
            nonisolated static let ambientDarkY: CGFloat = 12
            nonisolated static let ambientY: CGFloat = 10

            nonisolated static func ambientRadius(dark: Bool) -> CGFloat {
                dark ? ambientDarkRadius : ambientLightRadius
            }

            nonisolated static func ambientY(dark: Bool) -> CGFloat {
                dark ? ambientDarkY : ambientLightY
            }

            nonisolated static let badgeToken = Adaptive(
                light: .init(hex: 0x0F131A, alpha: 0.12),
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
            nonisolated static let keyRadius: CGFloat = 13
            nonisolated static let keyY: CGFloat = 10

            nonisolated static let subBarAmbientToken = Adaptive(
                light: .init(hex: 0x0F131A, alpha: 0.11),
                dark: .init(hex: 0x000000, alpha: 0.36)
            )
            nonisolated static let subBarAmbientColor = subBarAmbientToken.color
            nonisolated static let subBarY: CGFloat = 6
            nonisolated static func subBarRadius(dark: Bool) -> CGFloat { dark ? 13 : 11 }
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
                light: .init(hex: 0xFCFBF9, alpha: 0.94),
                dark: .init(hex: 0x14171C, alpha: 0.90),
                highContrastLight: .init(hex: 0xFFFFFF, alpha: 1.00),
                highContrastDark: .init(hex: 0x090B0E, alpha: 1.00),
                isSurface: true
            )
            nonisolated static let nsSurface = surfaceToken.nsColor
            nonisolated static let surface = surfaceToken.color

            nonisolated static let surfaceOpaqueToken = Adaptive(
                light: .init(hex: 0xFCFBF9, alpha: 1.00),
                dark: .init(hex: 0x14171C, alpha: 1.00),
                highContrastLight: .init(hex: 0xFFFFFF, alpha: 1.00),
                highContrastDark: .init(hex: 0x090B0E, alpha: 1.00),
                isSurface: true
            )
            nonisolated static let surfaceOpaque = surfaceOpaqueToken.color

            nonisolated static let outerKeylineToken = Adaptive(
                light: .init(hex: 0x0F131A, alpha: 0.10),
                dark: .init(hex: 0x000000, alpha: 0.55),
                highContrastLight: .init(hex: 0x0B0D10, alpha: 0.45),
                highContrastDark: .init(hex: 0xFFFFFF, alpha: 0.42)
            )
            nonisolated static let nsOuterKeyline = outerKeylineToken.nsColor
            nonisolated static let outerKeyline = outerKeylineToken.color

            nonisolated static let innerRimTopToken = Adaptive(
                light: .init(hex: 0xFFFFFF, alpha: 0.92),
                dark: .init(hex: 0xFFFFFF, alpha: 0.14),
                highContrastLight: .init(hex: 0xFFFFFF, alpha: 0.00),
                highContrastDark: .init(hex: 0xFFFFFF, alpha: 0.24)
            )
            nonisolated static let innerRimBottomToken = Adaptive(
                light: .init(hex: 0xFFFFFF, alpha: 0.08),
                dark: .init(hex: 0xFFFFFF, alpha: 0.01),
                highContrastLight: .init(hex: 0xFFFFFF, alpha: 0.00),
                highContrastDark: .init(hex: 0xFFFFFF, alpha: 0.02)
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
                light: .init(hex: 0x0F131A, alpha: 0.07),
                dark: .init(hex: 0x000000, alpha: 0.32)
            )
            nonisolated static let contactShadowColor = contactShadowToken.color
            nonisolated static let contactShadowRadius: CGFloat = 3
            nonisolated static let contactShadowY: CGFloat = 2

            nonisolated static let ambientShadowToken = Adaptive(
                light: .init(hex: 0x0F131A, alpha: 0.13),
                dark: .init(hex: 0x000000, alpha: 0.44)
            )
            nonisolated static let ambientShadowColor = ambientShadowToken.color
            nonisolated static func ambientShadowRadius(dark: Bool) -> CGFloat { dark ? 12 : 10 }
            nonisolated static func ambientShadowY(dark: Bool) -> CGFloat { dark ? 6 : 5 }

            nonisolated static let labelToken = Adaptive(
                light: .init(hex: 0x1B1E24),
                dark: .init(hex: 0xF2F4F7),
                highContrastLight: .init(hex: 0x0B0D10),
                highContrastDark: .init(hex: 0xFFFFFF)
            )
            nonisolated static let nsLabel = labelToken.nsColor
            nonisolated static let label = labelToken.color

            nonisolated static let keycapFillToken = Adaptive(
                light: .init(hex: 0xEFECE6),
                dark: .init(hex: 0x262B35),
                highContrastLight: .init(hex: 0xE6E4DD),
                highContrastDark: .init(hex: 0x262B35)
            )
            nonisolated static let nsKeycapFill = keycapFillToken.nsColor
            nonisolated static let keycapFill = keycapFillToken.color

            nonisolated static let keycapBorderToken = Adaptive(
                light: .init(hex: 0x0F131A, alpha: 0.13),
                dark: .init(hex: 0xFFFFFF, alpha: 0.14),
                highContrastLight: .init(hex: 0x0B0D10, alpha: 0.75),
                highContrastDark: .init(hex: 0xFFFFFF, alpha: 0.75)
            )
            nonisolated static let keycapBorder = keycapBorderToken.color

            nonisolated static let keycapBottomLipToken = Adaptive(
                light: .init(hex: 0x0F131A, alpha: 0.08),
                dark: .init(hex: 0x000000, alpha: 0.40),
                highContrastLight: .init(hex: 0x0B0D10, alpha: 0.35),
                highContrastDark: .init(hex: 0x000000, alpha: 0.65)
            )
            nonisolated static let keycapBottomLip = keycapBottomLipToken.color

            nonisolated static let keycapGlyphToken = Adaptive(
                light: .init(hex: 0x3D434F),
                dark: .init(hex: 0xD0D5DF),
                highContrastLight: .init(hex: 0x000000),
                highContrastDark: .init(hex: 0xFFFFFF)
            )
            nonisolated static let nsKeycapGlyph = keycapGlyphToken.nsColor
            nonisolated static let keycapGlyph = keycapGlyphToken.color
        }

        enum Radius {
            nonisolated static let bar: CGFloat = 21
            nonisolated static let cell: CGFloat = 16
            nonisolated static let keycap: CGFloat = 16
            nonisolated static let compactBar: CGFloat = 17
            nonisolated static let notice: CGFloat = 10
            nonisolated static let compactCell: CGFloat = 13
            nonisolated static let badge: CGFloat = 12
            nonisolated static let swatch: CGFloat = 5
        }
    }

    #if canImport(GlossaCore)
    // WHY: Ink is part of the picture the user sends to others, so it stays fixed across themes and excludes purple hues.
    enum Ink {
        nonisolated static let colors = [0xE5484D, 0xF76B15, 0xFFC53D, 0x30A46C, 0x1D70EC, 0x06B6D4, 0x1C2024, 0xFCFCFB].map { InkColor(hex: $0) }
        nonisolated static let standard = colors[0]
        // WHY: Opaque on purpose. The renderer alone makes highlighter ink translucent, so it is never faded twice.
        nonisolated static let highlighter = InkColor(red: 1, green: 0.87, blue: 0.2)
        nonisolated static let lineWidths: [CGFloat] = [2, 4, 8]
        nonisolated static let fontSizes: [CGFloat] = [14, 20, 32]
    }
    #endif

    enum Motion {
        static let touch = Animation.easeOut(duration: 0.11)
        static let keycap = Animation.easeOut(duration: 0.12)
        static let feedback = Animation.easeOut(duration: 0.16)
        static let selection = Animation.timingCurve(0.2, 0.8, 0.25, 1, duration: 0.20)
        static let spring = Animation.spring(response: 0.24, dampingFraction: 1.0)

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

// WHY: scripts/make-dmg.sh compiles this file alone, without the modules.
#if canImport(GlossaCore)
extension ClipCategory.Tint {
    // WHY: The owner chose this colour, so it stays the same in every theme. The system versions adapt to dark mode and to increased contrast.
    var color: Color {
        switch self {
        case .gray: .gray
        case .green: .green
        case .blue: .blue
        case .purple: .purple
        case .pink: .pink
        case .orange: .orange
        case .yellow: .yellow
        }
    }
}
#endif
