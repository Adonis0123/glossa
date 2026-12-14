import Foundation
import SwiftUI

/// An Apple Translation language pair, as catalog identifiers.
struct LanguagePair: Equatable, Sendable {
    var source: String
    var target: String

    /// First-run onboarding offers English ↔ Chinese (Simplified).
    static let englishChinese = LanguagePair(source: "en", target: "zh-Hans")

    /// Normalises engine identifiers such as "zh" to catalog ones such as "zh-Hans".
    init(source: String, target: String) {
        self.source = LanguageCatalog.id(for: Locale.Language(identifier: source))
        self.target = LanguageCatalog.id(for: Locale.Language(identifier: target))
    }

    var title: String {
        "\(LanguageCatalog.displayName(source)) ↔ \(LanguageCatalog.displayName(target))"
    }
}

/// Target Languages offered in the Result Popover, as BCP-47 identifiers.
enum LanguageCatalog {
    static let all: [String] = [
        "zh-Hans", "en", "zh-Hant", "ja", "ko", "fr", "de", "es", "it", "pt-BR", "ru", "ar", "vi", "th", "id", "tr", "nl", "pl", "uk", "hi",
    ]

    /// How many recent Target Languages the popover keeps.
    static let recentLimit = 4

    static func displayName(_ id: String) -> String {
        if UIStrings.chinese {
            switch id {
            case "zh-Hans": return "简体中文"
            case "zh-Hant": return "繁体中文"
            default: return Locale(identifier: "zh-Hans").localizedString(forIdentifier: id) ?? id
            }
        }
        return shortNames[id] ?? Locale(identifier: "en").localizedString(forIdentifier: id) ?? id
    }

    /// Names that read better in a chip than Foundation's "Chinese, Simplified".
    private static let shortNames = [
        "zh-Hans": "Chinese (Simplified)",
        "zh-Hant": "Chinese (Traditional)",
        "pt-BR": "Portuguese (Brazil)",
    ]

    /// The catalog identifier for a language, so "zh-Hans" and Locale.Language("zh-Hans") compare equal.
    static func id(for language: Locale.Language) -> String {
        let maximal = language.maximalIdentifier
        return all.first { Locale.Language(identifier: $0).maximalIdentifier == maximal } ?? language.minimalIdentifier
    }

    /// Puts `id` first, removes duplicates and keeps at most `limit` entries.
    static func recents(_ recents: [String], using id: String, limit: Int = recentLimit) -> [String] {
        var result = [id]
        for existing in recents where !result.contains(existing) {
            result.append(existing)
        }
        return Array(result.prefix(limit))
    }
}

/// Both windows keep the current pair visible, with recent targets first in the menu.
struct LanguageMenus: View {
    let source: String?
    let detected: String?
    let target: String
    let recents: [String]
    let pickSource: (String?) -> Void
    let pickTarget: (String) -> Void
    var swap: (() -> Void)?

    private var sourceLabel: String {
        if let source { return LanguageCatalog.displayName(source) }
        if let detected { return UIStrings.Popover.detected(LanguageCatalog.displayName(detected)) }
        return UIStrings.Popover.autoDetect
    }

    private func shortName(_ id: String) -> String {
        if id == "zh-Hans" { return UIStrings.text("Chinese", "简中") }
        if id == "zh-Hant" { return UIStrings.text("Traditional", "繁中") }
        return id.uppercased()
    }

    private var shortSource: String {
        if let source { return shortName(source) }
        if let detected { return shortName(detected) }
        return UIStrings.Popover.autoDetect
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            menus(source: sourceLabel, target: LanguageCatalog.displayName(target)).fixedSize()
            menus(source: shortSource, target: shortName(target))
        }
    }

    var sourceButton: some View { sourceMenu(sourceLabel).fixedSize() }
    var targetButton: some View { targetMenu(LanguageCatalog.displayName(target)).fixedSize() }

    private func menus(source title: String, target targetTitle: String) -> some View {
        HStack(spacing: 5) {
            sourceMenu(title)
            direction
            targetMenu(targetTitle)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func sourceMenu(_ title: String) -> some View {
        Menu {
            choice(UIStrings.Popover.autoDetect, current: source == nil) { pickSource(nil) }
            Divider()
            ForEach(LanguageCatalog.all, id: \.self) { id in
                choice(LanguageCatalog.displayName(id), current: source == id) { pickSource(id) }
            }
        } label: {
            Text(title).foregroundStyle(Theme.mutedForeground).frame(minHeight: 28)
        }
        .help(UIStrings.Popover.sourceLanguage + " · " + sourceLabel)
        .accessibilityLabel(UIStrings.Popover.sourceLanguage)
        .accessibilityValue(sourceLabel)
        .menuStyle(.borderlessButton)
        .font(.system(size: Theme.FontSize.base, weight: .medium))
        .lineLimit(1)
    }

    @ViewBuilder var direction: some View {
        if let swap {
            IconAction(UIStrings.text("Reverse translation", "反向翻译"), "arrow.left.arrow.right", action: swap)
        } else {
            Image(systemName: "arrow.right")
                .font(.system(size: Theme.FontSize.sm, weight: .medium))
                .foregroundStyle(Theme.mutedForeground)
                .frame(width: 28, height: 28)
                .accessibilityHidden(true)
        }
    }

    private func targetMenu(_ targetTitle: String) -> some View {
        Menu {
            let recent = LanguageCatalog.recents(recents, using: target)
            Section(UIStrings.Popover.recent) {
                ForEach(recent, id: \.self) { id in
                    choice(LanguageCatalog.displayName(id), current: target == id) { pickTarget(id) }
                }
            }
            Divider()
            ForEach(LanguageCatalog.all.filter { !recent.contains($0) }, id: \.self) { id in
                Button(LanguageCatalog.displayName(id)) { pickTarget(id) }
            }
        } label: {
            Text(targetTitle).fontWeight(.semibold).foregroundStyle(Theme.foreground).frame(minHeight: 28)
        }
        .help(UIStrings.Popover.targetLanguage + " · " + LanguageCatalog.displayName(target))
        .accessibilityLabel(UIStrings.Popover.targetLanguage)
        .accessibilityValue(LanguageCatalog.displayName(target))
        .menuStyle(.borderlessButton)
        .font(.system(size: Theme.FontSize.base, weight: .medium))
        .lineLimit(1)
    }

    private func choice(_ title: String, current: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if current { Label(title, systemImage: "checkmark") } else { Text(title) }
        }
    }
}
