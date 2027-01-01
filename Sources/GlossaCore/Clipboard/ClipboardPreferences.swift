import Foundation

public enum ClipRetention: Int, Codable, Sendable, CaseIterable {
    case untilQuit = 0, week = 7, month = 30, quarter = 90

    public var isOnDisk: Bool { self != .untilQuit }
    public var days: Int? { isOnDisk ? rawValue : nil }
}

public struct ClipboardPreferences: Codable, Sendable, Equatable {
    // WHY: Watching every copy is a larger promise than acting on one shortcut, so the user turns it on.
    public var isOn = false
    public var retention = ClipRetention.month
    public var pastesOnReturn = true
    // WHY: Off, like the unlock below. The history never leaves this Mac and is encrypted, so losing a copied key would cost the user more than keeping it.
    public var expiresSecrets = false
    // WHY: Off until asked for, because it sends the text being saved to the chosen AI engine.
    public var suggestsWithAI = false
    // WHY: Private items are masked in lists either way. This adds Touch ID or the password.
    public var protectsPrivateItems = false
    // WHY: Off until asked for, because macOS then asks whether Glossa may read the Desktop, Documents and Downloads folders.
    public var showsFilePictures = false
    // WHY: Off until asked for. The copies are not encrypted, and macOS may ask before Glossa reads another app's files. Without them a file that
    // its chat app deleted cannot be pasted any more.
    public var copiesPassingFiles = false
    // WHY: Bundle identifiers. These apps mostly mark secrets themselves, but their browser extensions and older versions may not.
    public var ignoredApps = Self.defaultIgnoredApps

    public static let secretLifetime: TimeInterval = 600
    public static let defaultIgnoredApps = [
        "com.apple.Passwords", "com.apple.keychainaccess", "com.1password.1password", "com.agilebits.onepassword7",
        "com.bitwarden.desktop", "org.keepassxc.keepassxc", "com.dashlane.dashlanephonefinal", "com.lastpass.LastPass",
    ]

    public init() {}

    public init(from decoder: Decoder) throws {
        let keys = try decoder.container(keyedBy: CodingKeys.self), standard = Self()
        func read<Value: Decodable>(_ key: CodingKeys, _ fallback: Value) -> Value {
            (try? keys.decodeIfPresent(Value.self, forKey: key)) ?? fallback
        }
        isOn = read(.isOn, standard.isOn)
        retention = read(.retention, standard.retention)
        pastesOnReturn = read(.pastesOnReturn, standard.pastesOnReturn)
        suggestsWithAI = read(.suggestsWithAI, standard.suggestsWithAI)
        protectsPrivateItems = read(.protectsPrivateItems, standard.protectsPrivateItems)
        expiresSecrets = read(.expiresSecrets, standard.expiresSecrets)
        showsFilePictures = read(.showsFilePictures, standard.showsFilePictures)
        copiesPassingFiles = read(.copiesPassingFiles, standard.copiesPassingFiles)
        ignoredApps = read(.ignoredApps, standard.ignoredApps)
    }
}
