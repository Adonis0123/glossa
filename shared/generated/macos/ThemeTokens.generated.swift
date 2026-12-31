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
        let selected: ColorToken
        let accentForeground: ColorToken
        let ring: ColorToken
        let ringHalo: ColorToken
        let tintBorder: ColorToken
    }

    static let teal = PaletteTokens(
        id: "teal",
        windowBackground: ColorToken(light: 0xF7F6F2, dark: 0x111317, highContrastLight: 0xFFFFFF, highContrastDark: 0x000000),
        card: ColorToken(light: 0xFFFFFF, dark: 0x181B21, highContrastLight: 0xFFFFFF, highContrastDark: 0x121212),
        popover: ColorToken(light: 0xFDFCFA, dark: 0x1A1D24, highContrastLight: 0xFFFFFF, highContrastDark: 0x121212),
        border: ColorToken(light: 0xE4E2DC, dark: 0x2A2F38, highContrastLight: 0x454545, highContrastDark: 0xDADADA),
        foreground: ColorToken(light: 0x16181D, dark: 0xF3F5F8, highContrastLight: 0x000000, highContrastDark: 0xFFFFFF),
        muted: ColorToken(light: 0xEFECE6, dark: 0x20242C, highContrastLight: 0xEFECE6, highContrastDark: 0x20242C),
        mutedForeground: ColorToken(light: 0x535964, dark: 0xA6AEBA, highContrastLight: 0x181818, highContrastDark: 0xF7F7F7),
        hover: ColorToken(light: 0xEAE7E0, dark: 0x262B35, highContrastLight: 0xEAE7E0, highContrastDark: 0x262B35),
        input: ColorToken(light: 0xD6D3CB, dark: 0x3C424F, highContrastLight: 0x454545, highContrastDark: 0xDADADA),
        primary: ColorToken(light: 0x00A870, dark: 0x24DA9A, highContrastLight: 0x00A870, highContrastDark: 0x24DA9A),
        primaryHover: ColorToken(light: 0x14BD83, dark: 0x44E5AC, highContrastLight: 0x14BD83, highContrastDark: 0x44E5AC),
        primaryActive: ColorToken(light: 0x009966, dark: 0x12C084, highContrastLight: 0x009966, highContrastDark: 0x12C084),
        primaryForeground: ColorToken(light: 0x03140E, dark: 0x03140E, highContrastLight: 0x010A07, highContrastDark: 0x010A07),
        selected: ColorToken(light: 0xE0F5EE, dark: 0x1B3E38, highContrastLight: 0xE0F5EE, highContrastDark: 0x1A332E),
        accentForeground: ColorToken(light: 0x055E40, dark: 0x7AF2C6, highContrastLight: 0x02402A, highContrastDark: 0xB0F8DF),
        ring: ColorToken(light: 0x009E69, dark: 0x24DA9A, highContrastLight: 0x02402A, highContrastDark: 0xB0F8DF),
        ringHalo: ColorToken(light: 0xC4EBDD, dark: 0x244D45, highContrastLight: 0xC4EBDD, highContrastDark: 0x203F39),
        tintBorder: ColorToken(light: 0xA8DFCB, dark: 0x2D6B5D, highContrastLight: 0x02402A, highContrastDark: 0xB0F8DF)
    )

    static let amber = PaletteTokens(
        id: "amber",
        windowBackground: ColorToken(light: 0xF7F6F2, dark: 0x111317, highContrastLight: 0xFFFFFF, highContrastDark: 0x000000),
        card: ColorToken(light: 0xFFFFFF, dark: 0x181B21, highContrastLight: 0xFFFFFF, highContrastDark: 0x121212),
        popover: ColorToken(light: 0xFDFCFA, dark: 0x1A1D24, highContrastLight: 0xFFFFFF, highContrastDark: 0x121212),
        border: ColorToken(light: 0xE4E2DC, dark: 0x2A2F38, highContrastLight: 0x454545, highContrastDark: 0xDADADA),
        foreground: ColorToken(light: 0x16181D, dark: 0xF3F5F8, highContrastLight: 0x000000, highContrastDark: 0xFFFFFF),
        muted: ColorToken(light: 0xEFECE6, dark: 0x20242C, highContrastLight: 0xEFECE6, highContrastDark: 0x20242C),
        mutedForeground: ColorToken(light: 0x535964, dark: 0xA6AEBA, highContrastLight: 0x181818, highContrastDark: 0xF7F7F7),
        hover: ColorToken(light: 0xEAE7E0, dark: 0x262B35, highContrastLight: 0xEAE7E0, highContrastDark: 0x262B35),
        input: ColorToken(light: 0xD6D3CB, dark: 0x3C424F, highContrastLight: 0x454545, highContrastDark: 0xDADADA),
        primary: ColorToken(light: 0xF26A06, dark: 0xFF8F2B, highContrastLight: 0xF26A06, highContrastDark: 0xFF8F2B),
        primaryHover: ColorToken(light: 0xFC7A19, dark: 0xFFA24C, highContrastLight: 0xFC7A19, highContrastDark: 0xFFA24C),
        primaryActive: ColorToken(light: 0xE05D00, dark: 0xF07810, highContrastLight: 0xE05D00, highContrastDark: 0xF07810),
        primaryForeground: ColorToken(light: 0x120801, dark: 0x120801, highContrastLight: 0x080300, highContrastDark: 0x080300),
        selected: ColorToken(light: 0xFDEDE1, dark: 0x423124, highContrastLight: 0xFDEDE1, highContrastDark: 0x36271C),
        accentForeground: ColorToken(light: 0x8A3500, dark: 0xFFC48A, highContrastLight: 0x5E2300, highContrastDark: 0xFFE0C2),
        ring: ColorToken(light: 0xE65F00, dark: 0xFF8F2B, highContrastLight: 0x5E2300, highContrastDark: 0xFFE0C2),
        ringHalo: ColorToken(light: 0xFAD8BE, dark: 0x523B29, highContrastLight: 0xFAD8BE, highContrastDark: 0x422F20),
        tintBorder: ColorToken(light: 0xF2C29B, dark: 0x7A5230, highContrastLight: 0x5E2300, highContrastDark: 0xFFE0C2)
    )

    static let sky = PaletteTokens(
        id: "sky",
        windowBackground: ColorToken(light: 0xF7F6F2, dark: 0x111317, highContrastLight: 0xFFFFFF, highContrastDark: 0x000000),
        card: ColorToken(light: 0xFFFFFF, dark: 0x181B21, highContrastLight: 0xFFFFFF, highContrastDark: 0x121212),
        popover: ColorToken(light: 0xFDFCFA, dark: 0x1A1D24, highContrastLight: 0xFFFFFF, highContrastDark: 0x121212),
        border: ColorToken(light: 0xE4E2DC, dark: 0x2A2F38, highContrastLight: 0x454545, highContrastDark: 0xDADADA),
        foreground: ColorToken(light: 0x16181D, dark: 0xF3F5F8, highContrastLight: 0x000000, highContrastDark: 0xFFFFFF),
        muted: ColorToken(light: 0xEFECE6, dark: 0x20242C, highContrastLight: 0xEFECE6, highContrastDark: 0x20242C),
        mutedForeground: ColorToken(light: 0x535964, dark: 0xA6AEBA, highContrastLight: 0x181818, highContrastDark: 0xF7F7F7),
        hover: ColorToken(light: 0xEAE7E0, dark: 0x262B35, highContrastLight: 0xEAE7E0, highContrastDark: 0x262B35),
        input: ColorToken(light: 0xD6D3CB, dark: 0x3C424F, highContrastLight: 0x454545, highContrastDark: 0xDADADA),
        primary: ColorToken(light: 0x0096DC, dark: 0x38C2FA, highContrastLight: 0x0096DC, highContrastDark: 0x38C2FA),
        primaryHover: ColorToken(light: 0x17A8EC, dark: 0x5ECEFC, highContrastLight: 0x17A8EC, highContrastDark: 0x5ECEFC),
        primaryActive: ColorToken(light: 0x0087C7, dark: 0x14ACEB, highContrastLight: 0x0087C7, highContrastDark: 0x14ACEB),
        primaryForeground: ColorToken(light: 0x03111C, dark: 0x03111C, highContrastLight: 0x01080E, highContrastDark: 0x01080E),
        selected: ColorToken(light: 0xE0F2FB, dark: 0x1F3A49, highContrastLight: 0xE0F2FB, highContrastDark: 0x19303D),
        accentForeground: ColorToken(light: 0x004D7A, dark: 0x8ADAFF, highContrastLight: 0x003554, highContrastDark: 0xBDEEFF),
        ring: ColorToken(light: 0x008FD1, dark: 0x38C2FA, highContrastLight: 0x003554, highContrastDark: 0xBDEEFF),
        ringHalo: ColorToken(light: 0xC2E5F8, dark: 0x27495C, highContrastLight: 0xC2E5F8, highContrastDark: 0x203B4A),
        tintBorder: ColorToken(light: 0xA3D6F2, dark: 0x34647E, highContrastLight: 0x003554, highContrastDark: 0xBDEEFF)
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
