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
        let border: ColorToken
        let foreground: ColorToken
        let muted: ColorToken
        let mutedForeground: ColorToken
        let hover: ColorToken
        let input: ColorToken
        let primary: ColorToken
        let primaryHover: ColorToken
        let primaryActive: ColorToken
        let selected: ColorToken
        let accentForeground: ColorToken
        let ring: ColorToken
        let ringHalo: ColorToken
        let tintBorder: ColorToken
    }

    static let indigo = PaletteTokens(
        id: "indigo",
        windowBackground: ColorToken(light: 0xF2F3F7, dark: 0x111217, highContrastLight: 0xFFFFFF, highContrastDark: 0x000000),
        card: ColorToken(light: 0xFFFFFF, dark: 0x1F2025, highContrastLight: 0xFFFFFF, highContrastDark: 0x121212),
        border: ColorToken(light: 0xDFE1E8, dark: 0x343A44, highContrastLight: 0x454545, highContrastDark: 0xDADADA),
        foreground: ColorToken(light: 0x1C222B, dark: 0xEAECF2, highContrastLight: 0x000000, highContrastDark: 0xFFFFFF),
        muted: ColorToken(light: 0xEFF0F5, dark: 0x242933, highContrastLight: 0xEFF0F5, highContrastDark: 0x242933),
        mutedForeground: ColorToken(light: 0x60646C, dark: 0xB0B4BA, highContrastLight: 0x181818, highContrastDark: 0xF7F7F7),
        hover: ColorToken(light: 0xE7E8EF, dark: 0x2B313C, highContrastLight: 0xE7E8EF, highContrastDark: 0x2B313C),
        input: ColorToken(light: 0xD9D9E0, dark: 0x43484E, highContrastLight: 0x454545, highContrastDark: 0xDADADA),
        primary: ColorToken(light: 0x3E63DD, dark: 0x3E63DD, highContrastLight: 0x3E63DD, highContrastDark: 0x3E63DD),
        primaryHover: ColorToken(light: 0x3358D4, dark: 0x3358D4, highContrastLight: 0x3358D4, highContrastDark: 0x3358D4),
        primaryActive: ColorToken(light: 0x324FB1, dark: 0x324FB1, highContrastLight: 0x324FB1, highContrastDark: 0x324FB1),
        selected: ColorToken(light: 0xE7ECFB, dark: 0x2C3453, highContrastLight: 0xE7ECFB, highContrastDark: 0x2C3453),
        accentForeground: ColorToken(light: 0x3A5BC7, dark: 0x9EB1FF, highContrastLight: 0x1F2D5C, highContrastDark: 0xFFFFFF),
        ring: ColorToken(light: 0x3E63DD, dark: 0x9EB1FF, highContrastLight: 0x1F2D5C, highContrastDark: 0xFFFFFF),
        ringHalo: ColorToken(light: 0xCDD6F6, dark: 0x40465E, highContrastLight: 0xCDD6F6, highContrastDark: 0x40465E),
        tintBorder: ColorToken(light: 0xC2CCEE, dark: 0x576085, highContrastLight: 0x1F2D5C, highContrastDark: 0xFFFFFF)
    )

    static let teal = PaletteTokens(
        id: "teal",
        windowBackground: ColorToken(light: 0xEFF6F5, dark: 0x091413, highContrastLight: 0xFFFFFF, highContrastDark: 0x000000),
        card: ColorToken(light: 0xFDFFFF, dark: 0x1A2221, highContrastLight: 0xFFFFFF, highContrastDark: 0x121212),
        border: ColorToken(light: 0xDBE4E1, dark: 0x303D3B, highContrastLight: 0x454545, highContrastDark: 0xDADADA),
        foreground: ColorToken(light: 0x192724, dark: 0xE5ECEA, highContrastLight: 0x000000, highContrastDark: 0xFFFFFF),
        muted: ColorToken(light: 0xEBF3F2, dark: 0x1E2B2A, highContrastLight: 0xEBF3F2, highContrastDark: 0x1E2B2A),
        mutedForeground: ColorToken(light: 0x5F6563, dark: 0xADB5B2, highContrastLight: 0x181818, highContrastDark: 0xF7F7F7),
        hover: ColorToken(light: 0xE3EBEA, dark: 0x263332, highContrastLight: 0xE3EBEA, highContrastDark: 0x263332),
        input: ColorToken(light: 0xD7DAD9, dark: 0x444947, highContrastLight: 0x454545, highContrastDark: 0xDADADA),
        primary: ColorToken(light: 0x007D79, dark: 0x007D79, highContrastLight: 0x007D79, highContrastDark: 0x007D79),
        primaryHover: ColorToken(light: 0x006B68, dark: 0x006B68, highContrastLight: 0x006B68, highContrastDark: 0x006B68),
        primaryActive: ColorToken(light: 0x005A57, dark: 0x005A57, highContrastLight: 0x005A57, highContrastDark: 0x005A57),
        selected: ColorToken(light: 0xE3F4F3, dark: 0x254543, highContrastLight: 0xE3F4F3, highContrastDark: 0x254543),
        accentForeground: ColorToken(light: 0x04706D, dark: 0x89C7C3, highContrastLight: 0x014A47, highContrastDark: 0xFFFFFF),
        ring: ColorToken(light: 0x007D79, dark: 0x89C7C3, highContrastLight: 0x014A47, highContrastDark: 0xFFFFFF),
        ringHalo: ColorToken(light: 0xBBDDDC, dark: 0x374D4B, highContrastLight: 0xBBDDDC, highContrastDark: 0x374D4B),
        tintBorder: ColorToken(light: 0xB0D3D2, dark: 0x4B6B68, highContrastLight: 0x014A47, highContrastDark: 0xFFFFFF)
    )

    static let sky = PaletteTokens(
        id: "sky",
        windowBackground: ColorToken(light: 0xF3F5F9, dark: 0x0E1419, highContrastLight: 0xFFFFFF, highContrastDark: 0x000000),
        card: ColorToken(light: 0xFEFEFF, dark: 0x1C2025, highContrastLight: 0xFFFFFF, highContrastDark: 0x121212),
        border: ColorToken(light: 0xDCE1EA, dark: 0x2E3B46, highContrastLight: 0x454545, highContrastDark: 0xDADADA),
        foreground: ColorToken(light: 0x18232B, dark: 0xE8EDF2, highContrastLight: 0x000000, highContrastDark: 0xFFFFFF),
        muted: ColorToken(light: 0xEDF1F7, dark: 0x1B2A36, highContrastLight: 0xEDF1F7, highContrastDark: 0x1B2A36),
        mutedForeground: ColorToken(light: 0x60646C, dark: 0xB0B4BA, highContrastLight: 0x181818, highContrastDark: 0xF7F7F7),
        hover: ColorToken(light: 0xE5E9F0, dark: 0x23323E, highContrastLight: 0xE5E9F0, highContrastDark: 0x23323E),
        input: ColorToken(light: 0xD9D9E0, dark: 0x43484E, highContrastLight: 0x454545, highContrastDark: 0xDADADA),
        primary: ColorToken(light: 0x0073BD, dark: 0x0073BD, highContrastLight: 0x0073BD, highContrastDark: 0x0073BD),
        primaryHover: ColorToken(light: 0x0062A3, dark: 0x0062A3, highContrastLight: 0x0062A3, highContrastDark: 0x0062A3),
        primaryActive: ColorToken(light: 0x00528A, dark: 0x00528A, highContrastLight: 0x00528A, highContrastDark: 0x00528A),
        selected: ColorToken(light: 0xEDF4FB, dark: 0x1E3F59, highContrastLight: 0xEDF4FB, highContrastDark: 0x1E3F59),
        accentForeground: ColorToken(light: 0x0067A9, dark: 0x6BB9FE, highContrastLight: 0x004170, highContrastDark: 0xFFFFFF),
        ring: ColorToken(light: 0x0073BD, dark: 0x6BB9FE, highContrastLight: 0x004170, highContrastDark: 0xFFFFFF),
        ringHalo: ColorToken(light: 0xBCDAEE, dark: 0x31485D, highContrastLight: 0xBCDAEE, highContrastDark: 0x31485D),
        tintBorder: ColorToken(light: 0xAFCFE4, dark: 0x3F6384, highContrastLight: 0x004170, highContrastDark: 0xFFFFFF)
    )

    enum Status {
        static let success = ColorToken(light: 0x27A644, dark: 0x27A644, highContrastLight: 0x27A644, highContrastDark: 0x27A644)
        static let successText = ColorToken(light: 0x193B2D, dark: 0x3DD68C, highContrastLight: 0x193B2D, highContrastDark: 0xFAF9F5)
        static let successSoft = ColorToken(light: 0xD8ECD9, dark: 0x263A29, highContrastLight: 0xD8ECD9, highContrastDark: 0x263A29)
        static let warningText = ColorToken(light: 0xA44D00, dark: 0xFFCA16, highContrastLight: 0x641723, highContrastDark: 0xFAF9F5)
        static let warningSoft = ColorToken(light: 0xF8EDC4, dark: 0x4E451D, highContrastLight: 0xF8EDC4, highContrastDark: 0x4E451D)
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
