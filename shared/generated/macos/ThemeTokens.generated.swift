// Generated from shared/tokens/theme.json by shared/scripts/generate.py.
// Reference Swift artifact proving L1 token parity with Sources/Glossa/Theme.swift.

enum GeneratedThemeTokens {
    struct ColorToken: Equatable {
        let light: UInt32
        let dark: UInt32
        let highContrastLight: UInt32
        let highContrastDark: UInt32
    }

    struct PaletteTokens: Equatable {
        let id: String
        let windowBackground: ColorToken
        let card: ColorToken
        let popover: ColorToken
        let border: ColorToken
        let foreground: ColorToken
        let muted: ColorToken
        let mutedForeground: ColorToken
        let hover: ColorToken
        let input: ColorToken
        let primary: ColorToken
        let primaryHover: ColorToken
        let primaryActive: ColorToken
        let primaryForeground: ColorToken
        let control: ColorToken
        let selected: ColorToken
        let accentForeground: ColorToken
        let ring: ColorToken
        let ringHalo: ColorToken
        let tintBorder: ColorToken
    }

    static let amber = PaletteTokens(
        id: "amber",
        windowBackground: ColorToken(light: 0xFDFDFD, dark: 0x101010, highContrastLight: 0xFFFFFF, highContrastDark: 0x000000),
        card: ColorToken(light: 0xFFFFFF, dark: 0x161616, highContrastLight: 0xFFFFFF, highContrastDark: 0x121212),
        popover: ColorToken(light: 0xFFFFFF, dark: 0x161616, highContrastLight: 0xFFFFFF, highContrastDark: 0x121212),
        border: ColorToken(light: 0xECECEC, dark: 0x282828, highContrastLight: 0x454545, highContrastDark: 0xDADADA),
        foreground: ColorToken(light: 0x171717, dark: 0xEFEFEF, highContrastLight: 0x000000, highContrastDark: 0xFFFFFF),
        muted: ColorToken(light: 0xF6F6F6, dark: 0x212121, highContrastLight: 0xF6F6F6, highContrastDark: 0x212121),
        mutedForeground: ColorToken(light: 0x636363, dark: 0x9E9E9E, highContrastLight: 0x171717, highContrastDark: 0xF5F5F5),
        hover: ColorToken(light: 0xF2F2F2, dark: 0x242424, highContrastLight: 0xF2F2F2, highContrastDark: 0x242424),
        input: ColorToken(light: 0xDCDCDC, dark: 0x383838, highContrastLight: 0x454545, highContrastDark: 0xDADADA),
        primary: ColorToken(light: 0xFFC61A, dark: 0xE6B52E, highContrastLight: 0xFFC61A, highContrastDark: 0xE6B52E),
        primaryHover: ColorToken(light: 0xF7B900, dark: 0xF0C24A, highContrastLight: 0xF7B900, highContrastDark: 0xF0C24A),
        primaryActive: ColorToken(light: 0xE8AB00, dark: 0xD2A024, highContrastLight: 0xE8AB00, highContrastDark: 0xD2A024),
        primaryForeground: ColorToken(light: 0x1C1512, dark: 0x1C1512, highContrastLight: 0x000000, highContrastDark: 0x000000),
        control: ColorToken(light: 0xC08600, dark: 0xC08600, highContrastLight: 0x9A6B00, highContrastDark: 0xC08600),
        selected: ColorToken(light: 0xFFF3CC, dark: 0x2E240E, highContrastLight: 0xFFF3CC, highContrastDark: 0x2A2109),
        accentForeground: ColorToken(light: 0x745000, dark: 0xF2C85B, highContrastLight: 0x4B3400, highContrastDark: 0xFFE79D),
        ring: ColorToken(light: 0xB07A00, dark: 0xF2C85B, highContrastLight: 0x4B3400, highContrastDark: 0xFFE79D),
        ringHalo: ColorToken(light: 0xFFE08A, dark: 0x4D3C12, highContrastLight: 0xFFE08A, highContrastDark: 0x372B0C),
        tintBorder: ColorToken(light: 0xEBD48F, dark: 0x54431A, highContrastLight: 0x4B3400, highContrastDark: 0xFFE79D)
    )

    static let blue = PaletteTokens(
        id: "blue",
        windowBackground: ColorToken(light: 0xFDFDFD, dark: 0x101010, highContrastLight: 0xFFFFFF, highContrastDark: 0x000000),
        card: ColorToken(light: 0xFFFFFF, dark: 0x161616, highContrastLight: 0xFFFFFF, highContrastDark: 0x121212),
        popover: ColorToken(light: 0xFFFFFF, dark: 0x161616, highContrastLight: 0xFFFFFF, highContrastDark: 0x121212),
        border: ColorToken(light: 0xECECEC, dark: 0x282828, highContrastLight: 0x454545, highContrastDark: 0xDADADA),
        foreground: ColorToken(light: 0x171717, dark: 0xEFEFEF, highContrastLight: 0x000000, highContrastDark: 0xFFFFFF),
        muted: ColorToken(light: 0xF6F6F6, dark: 0x212121, highContrastLight: 0xF6F6F6, highContrastDark: 0x212121),
        mutedForeground: ColorToken(light: 0x636363, dark: 0x9E9E9E, highContrastLight: 0x171717, highContrastDark: 0xF5F5F5),
        hover: ColorToken(light: 0xF2F2F2, dark: 0x242424, highContrastLight: 0xF2F2F2, highContrastDark: 0x242424),
        input: ColorToken(light: 0xDCDCDC, dark: 0x383838, highContrastLight: 0x454545, highContrastDark: 0xDADADA),
        primary: ColorToken(light: 0x0F67E0, dark: 0x146CE2, highContrastLight: 0x0F67E0, highContrastDark: 0x146CE2),
        primaryHover: ColorToken(light: 0x0C5AC6, dark: 0x1871E8, highContrastLight: 0x0C5AC6, highContrastDark: 0x1871E8),
        primaryActive: ColorToken(light: 0x0950B1, dark: 0x0F5BC2, highContrastLight: 0x0950B1, highContrastDark: 0x0F5BC2),
        primaryForeground: ColorToken(light: 0xFFFFFF, dark: 0xFFFFFF, highContrastLight: 0xFFFFFF, highContrastDark: 0xFFFFFF),
        control: ColorToken(light: 0x0F67E0, dark: 0x146CE2, highContrastLight: 0x0F67E0, highContrastDark: 0x146CE2),
        selected: ColorToken(light: 0xE6F0FD, dark: 0x162C4A, highContrastLight: 0xE6F0FD, highContrastDark: 0x11223A),
        accentForeground: ColorToken(light: 0x0B56C4, dark: 0x66ABFF, highContrastLight: 0x063782, highContrastDark: 0xB8D8FF),
        ring: ColorToken(light: 0x0F67E0, dark: 0x59A4FF, highContrastLight: 0x063782, highContrastDark: 0xB8D8FF),
        ringHalo: ColorToken(light: 0xC7DDFB, dark: 0x1E3D66, highContrastLight: 0xC7DDFB, highContrastDark: 0x162C4A),
        tintBorder: ColorToken(light: 0xA6CBF8, dark: 0x29538A, highContrastLight: 0x063782, highContrastDark: 0xB8D8FF)
    )

    static let green = PaletteTokens(
        id: "green",
        windowBackground: ColorToken(light: 0xFDFDFD, dark: 0x101010, highContrastLight: 0xFFFFFF, highContrastDark: 0x000000),
        card: ColorToken(light: 0xFFFFFF, dark: 0x161616, highContrastLight: 0xFFFFFF, highContrastDark: 0x121212),
        popover: ColorToken(light: 0xFFFFFF, dark: 0x161616, highContrastLight: 0xFFFFFF, highContrastDark: 0x121212),
        border: ColorToken(light: 0xECECEC, dark: 0x282828, highContrastLight: 0x454545, highContrastDark: 0xDADADA),
        foreground: ColorToken(light: 0x171717, dark: 0xEFEFEF, highContrastLight: 0x000000, highContrastDark: 0xFFFFFF),
        muted: ColorToken(light: 0xF6F6F6, dark: 0x212121, highContrastLight: 0xF6F6F6, highContrastDark: 0x212121),
        mutedForeground: ColorToken(light: 0x636363, dark: 0x9E9E9E, highContrastLight: 0x171717, highContrastDark: 0xF5F5F5),
        hover: ColorToken(light: 0xF2F2F2, dark: 0x242424, highContrastLight: 0xF2F2F2, highContrastDark: 0x242424),
        input: ColorToken(light: 0xDCDCDC, dark: 0x383838, highContrastLight: 0x454545, highContrastDark: 0xDADADA),
        primary: ColorToken(light: 0x171717, dark: 0xEBEBEB, highContrastLight: 0x171717, highContrastDark: 0xEBEBEB),
        primaryHover: ColorToken(light: 0x292929, dark: 0xF5F5F5, highContrastLight: 0x292929, highContrastDark: 0xF5F5F5),
        primaryActive: ColorToken(light: 0x0D0D0D, dark: 0xD8D8D8, highContrastLight: 0x0D0D0D, highContrastDark: 0xD8D8D8),
        primaryForeground: ColorToken(light: 0xFCFCFC, dark: 0x141414, highContrastLight: 0xFFFFFF, highContrastDark: 0x000000),
        control: ColorToken(light: 0x171717, dark: 0x0E9C68, highContrastLight: 0x171717, highContrastDark: 0x0E9C68),
        selected: ColorToken(light: 0xE4F7EF, dark: 0x143327, highContrastLight: 0xE4F7EF, highContrastDark: 0x10281F),
        accentForeground: ColorToken(light: 0x087C54, dark: 0x53DCA6, highContrastLight: 0x044D33, highContrastDark: 0xA6F4D5),
        ring: ColorToken(light: 0x10A870, dark: 0x53DCA6, highContrastLight: 0x044D33, highContrastDark: 0xA6F4D5),
        ringHalo: ColorToken(light: 0xC6EFE0, dark: 0x1B4737, highContrastLight: 0xC6EFE0, highContrastDark: 0x143327),
        tintBorder: ColorToken(light: 0x9FE3C8, dark: 0x23614A, highContrastLight: 0x044D33, highContrastDark: 0xA6F4D5)
    )

    static let neutral = PaletteTokens(
        id: "neutral",
        windowBackground: ColorToken(light: 0xFDFDFD, dark: 0x101010, highContrastLight: 0xFFFFFF, highContrastDark: 0x000000),
        card: ColorToken(light: 0xFFFFFF, dark: 0x161616, highContrastLight: 0xFFFFFF, highContrastDark: 0x121212),
        popover: ColorToken(light: 0xFFFFFF, dark: 0x161616, highContrastLight: 0xFFFFFF, highContrastDark: 0x121212),
        border: ColorToken(light: 0xECECEC, dark: 0x282828, highContrastLight: 0x454545, highContrastDark: 0xDADADA),
        foreground: ColorToken(light: 0x171717, dark: 0xEFEFEF, highContrastLight: 0x000000, highContrastDark: 0xFFFFFF),
        muted: ColorToken(light: 0xF6F6F6, dark: 0x212121, highContrastLight: 0xF6F6F6, highContrastDark: 0x212121),
        mutedForeground: ColorToken(light: 0x636363, dark: 0x9E9E9E, highContrastLight: 0x171717, highContrastDark: 0xF5F5F5),
        hover: ColorToken(light: 0xF2F2F2, dark: 0x242424, highContrastLight: 0xF2F2F2, highContrastDark: 0x242424),
        input: ColorToken(light: 0xDCDCDC, dark: 0x383838, highContrastLight: 0x454545, highContrastDark: 0xDADADA),
        primary: ColorToken(light: 0x171717, dark: 0xEBEBEB, highContrastLight: 0x171717, highContrastDark: 0xEBEBEB),
        primaryHover: ColorToken(light: 0x292929, dark: 0xF5F5F5, highContrastLight: 0x292929, highContrastDark: 0xF5F5F5),
        primaryActive: ColorToken(light: 0x0D0D0D, dark: 0xD8D8D8, highContrastLight: 0x0D0D0D, highContrastDark: 0xD8D8D8),
        primaryForeground: ColorToken(light: 0xFCFCFC, dark: 0x141414, highContrastLight: 0xFFFFFF, highContrastDark: 0x000000),
        control: ColorToken(light: 0x171717, dark: 0x858585, highContrastLight: 0x171717, highContrastDark: 0x858585),
        selected: ColorToken(light: 0xEFEFEF, dark: 0x262626, highContrastLight: 0xEAEAEA, highContrastDark: 0x202020),
        accentForeground: ColorToken(light: 0x171717, dark: 0xEFEFEF, highContrastLight: 0x000000, highContrastDark: 0xFFFFFF),
        ring: ColorToken(light: 0x171717, dark: 0xEFEFEF, highContrastLight: 0x000000, highContrastDark: 0xFFFFFF),
        ringHalo: ColorToken(light: 0xDCDCDC, dark: 0x383838, highContrastLight: 0xDCDCDC, highContrastDark: 0x2E2E2E),
        tintBorder: ColorToken(light: 0xCFCFCF, dark: 0x454545, highContrastLight: 0x171717, highContrastDark: 0xEFEFEF)
    )

    enum Status {
        static let success = ColorToken(light: 0x27A644, dark: 0x27A644, highContrastLight: 0x27A644, highContrastDark: 0x27A644)
        static let successText = ColorToken(light: 0x193B2D, dark: 0x3DD68C, highContrastLight: 0x193B2D, highContrastDark: 0xFAF9F5)
        static let successSoft = ColorToken(light: 0xD8ECD9, dark: 0x263A29, highContrastLight: 0xD8ECD9, highContrastDark: 0x263A29)
        static let warningText = ColorToken(light: 0xA44D00, dark: 0xFFA057, highContrastLight: 0x641723, highContrastDark: 0xFAF9F5)
        static let warningSoft = ColorToken(light: 0xFFE3CC, dark: 0x4A2A12, highContrastLight: 0xFFE3CC, highContrastDark: 0x4A2A12)
        static let dangerText = ColorToken(light: 0x641723, dark: 0xFF9592, highContrastLight: 0x641723, highContrastDark: 0xFAF9F5)
        static let dangerSoft = ColorToken(light: 0xF8DFDC, dark: 0x462E2C, highContrastLight: 0xF8DFDC, highContrastDark: 0x462E2C)
        static let dangerBorder = ColorToken(light: 0xE4A09A, dark: 0x924F4D, highContrastLight: 0xE4A09A, highContrastDark: 0x924F4D)
        static let shadowTint = ColorToken(light: 0x000000, dark: 0x000000, highContrastLight: 0x000000, highContrastDark: 0x000000)
    }

    enum Radius {
        static let sm: Double = 4
        static let md: Double = 6
        static let lg: Double = 8
        static let xl: Double = 10
    }

    enum FontSize {
        static let xs: Double = 11
        static let sm: Double = 12
        static let base: Double = 13
        static let md: Double = 14
        static let lg: Double = 16
        static let xl: Double = 20
    }

    enum Motion {
        static let touchMs = 110
        static let feedbackMs = 160
        static let selectionMs = 200
        static let revealInitialOpacity = 0.72
    }
}
