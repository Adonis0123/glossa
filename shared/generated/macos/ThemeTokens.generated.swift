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
        primary: ColorToken(light: 0x4A56C8, dark: 0x525EC9, highContrastLight: 0x4A56C8, highContrastDark: 0x525EC9),
        primaryHover: ColorToken(light: 0x3E49B0, dark: 0x5A66D1, highContrastLight: 0x3E49B0, highContrastDark: 0x5A66D1),
        primaryActive: ColorToken(light: 0x3540A3, dark: 0x4652BE, highContrastLight: 0x3540A3, highContrastDark: 0x4652BE),
        selected: ColorToken(light: 0xEAEFFC, dark: 0x272D47, highContrastLight: 0xEAEFFC, highContrastDark: 0x272D47),
        accentForeground: ColorToken(light: 0x424EB8, dark: 0xA3AEFF, highContrastLight: 0x1F2863, highContrastDark: 0xFFFFFF),
        ring: ColorToken(light: 0x4A56C8, dark: 0xA3AEFF, highContrastLight: 0x1F2863, highContrastDark: 0xFFFFFF),
        ringHalo: ColorToken(light: 0xD2D8F5, dark: 0x3D435C, highContrastLight: 0xD2D8F5, highContrastDark: 0x3D435C),
        tintBorder: ColorToken(light: 0xC5CDF0, dark: 0x535B80, highContrastLight: 0x1F2863, highContrastDark: 0xFFFFFF)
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
        primary: ColorToken(light: 0x177874, dark: 0x1B7D79, highContrastLight: 0x177874, highContrastDark: 0x1B7D79),
        primaryHover: ColorToken(light: 0x126360, dark: 0x1D827E, highContrastLight: 0x126360, highContrastDark: 0x1D827E),
        primaryActive: ColorToken(light: 0x0F5855, dark: 0x18706C, highContrastLight: 0x0F5855, highContrastDark: 0x18706C),
        selected: ColorToken(light: 0xE6F3F2, dark: 0x213D3B, highContrastLight: 0xE6F3F2, highContrastDark: 0x213D3B),
        accentForeground: ColorToken(light: 0x146B68, dark: 0x86C7C3, highContrastLight: 0x084745, highContrastDark: 0xFFFFFF),
        ring: ColorToken(light: 0x177874, dark: 0x86C7C3, highContrastLight: 0x084745, highContrastDark: 0xFFFFFF),
        ringHalo: ColorToken(light: 0xC1DEDC, dark: 0x354B49, highContrastLight: 0xC1DEDC, highContrastDark: 0x354B49),
        tintBorder: ColorToken(light: 0xB3D4D2, dark: 0x496966, highContrastLight: 0x084745, highContrastDark: 0xFFFFFF)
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
        primary: ColorToken(light: 0x226EB5, dark: 0x2671B8, highContrastLight: 0x226EB5, highContrastDark: 0x2671B8),
        primaryHover: ColorToken(light: 0x1B5B97, dark: 0x2B78C2, highContrastLight: 0x1B5B97, highContrastDark: 0x2B78C2),
        primaryActive: ColorToken(light: 0x174F85, dark: 0x2365A3, highContrastLight: 0x174F85, highContrastDark: 0x2365A3),
        selected: ColorToken(light: 0xE9F2FA, dark: 0x1E384F, highContrastLight: 0xE9F2FA, highContrastDark: 0x1E384F),
        accentForeground: ColorToken(light: 0x1D62A3, dark: 0x7DBCF5, highContrastLight: 0x0A3E6B, highContrastDark: 0xFFFFFF),
        ring: ColorToken(light: 0x226EB5, dark: 0x7DBCF5, highContrastLight: 0x0A3E6B, highContrastDark: 0xFFFFFF),
        ringHalo: ColorToken(light: 0xC2D9ED, dark: 0x31475B, highContrastLight: 0xC2D9ED, highContrastDark: 0x31475B),
        tintBorder: ColorToken(light: 0xB3CEE6, dark: 0x42627F, highContrastLight: 0x0A3E6B, highContrastDark: 0xFFFFFF)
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
