import Foundation
import GlossaCore
import SwiftUI

struct LanguagePair: Equatable, Sendable {
    var source: String
    var target: String

    static let englishChinese = LanguagePair(source: "en", target: "zh-Hans")

    init(source: String, target: String) {
        self.source = LanguageCatalog.id(for: Locale.Language(identifier: source))
        self.target = LanguageCatalog.id(for: Locale.Language(identifier: target))
    }

    var title: String {
        "\(LanguageCatalog.displayName(source)) ↔ \(LanguageCatalog.displayName(target))"
    }
}

enum LanguageCatalog {
    static let all: [String] = [
        "zh-Hans", "en", "zh-Hant", "ja", "ko", "fr", "de", "es", "it", "pt-BR", "ru", "ar", "vi", "th", "id", "tr", "nl", "pl", "uk", "hi",
    ]

    static let recentLimit = 4

    @concurrent static func detect(in text: String) async -> String? {
        TargetLanguageRule.detect(String(text.prefix(1024))).map(id(for:))
    }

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

    // WHY: Foundation’s full language names can be too long for a chip.
    private static let shortNames = [
        "zh-Hans": "Chinese (Simplified)",
        "zh-Hant": "Chinese (Traditional)",
        "pt-BR": "Portuguese (Brazil)",
    ]

    // WHY: Engine identifiers such as zh and catalog identifiers such as zh-Hans can denote the same language.
    static func id(for language: Locale.Language) -> String {
        let maximal = language.maximalIdentifier
        return all.first { Locale.Language(identifier: $0).maximalIdentifier == maximal } ?? language.minimalIdentifier
    }

    static func recents(_ recents: [String], using id: String, limit: Int = recentLimit) -> [String] {
        var result = [id]
        for existing in recents where !result.contains(existing) {
            result.append(existing)
        }
        return Array(result.prefix(limit))
    }
}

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

    var sourceButton: some View { sourceMenu(sourceLabel).padding(.leading, -4).fixedSize() }
    var targetButton: some View { targetMenu(LanguageCatalog.displayName(target)).padding(.leading, -4).fixedSize() }

    private func menus(source title: String, target targetTitle: String) -> some View {
        HStack(spacing: 0) {
            sourceMenu(title)
            direction
            targetMenu(targetTitle)
        }
        .padding(.leading, -4)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func sourceMenu(_ title: String) -> some View {
        let controlSize = Theme.PopoverChrome.headerControlSize
        return Menu {
            choice(UIStrings.Popover.autoDetect, current: source == nil) { pickSource(nil) }
            Divider()
            ForEach(LanguageCatalog.all, id: \.self) { id in
                choice(LanguageCatalog.displayName(id), current: source == id) { pickSource(id) }
            }
        } label: {
            HStack(spacing: 5) {
                Text(title)
                MenuChevron()
            }
            .foregroundStyle(Theme.PopoverChrome.secondaryInk)
            .padding(.horizontal, 4)
            .frame(minWidth: controlSize, minHeight: controlSize)
            .contentShape(Rectangle())
        }
        .contentShape(Rectangle())
        .help(UIStrings.Popover.sourceLanguage + " · " + sourceLabel)
        .accessibilityLabel(UIStrings.Popover.sourceLanguage)
        .accessibilityValue(sourceLabel)
        .neutralMenu()
        .font(.system(size: Theme.FontSize.base, weight: .medium))
        .lineLimit(1)
    }

    @ViewBuilder var direction: some View {
        if let swap {
            SwapDirectionButton(action: swap)
        } else {
            Image(systemName: "arrow.right")
                .font(.system(size: Theme.FontSize.sm, weight: .medium))
                .foregroundStyle(Theme.PopoverChrome.mutedInk)
                .frame(width: 28, height: Theme.PopoverChrome.headerControlSize)
                .accessibilityHidden(true)
        }
    }

    private func targetMenu(_ targetTitle: String) -> some View {
        let controlSize = Theme.PopoverChrome.headerControlSize
        return Menu {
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
            HStack(spacing: 5) {
                Text(targetTitle).fontWeight(.semibold)
                MenuChevron()
            }
            .foregroundStyle(Theme.PopoverChrome.primaryInk)
            .padding(.horizontal, 4)
            .frame(minWidth: controlSize, minHeight: controlSize)
            .contentShape(Rectangle())
        }
        .contentShape(Rectangle())
        .help(UIStrings.Popover.targetLanguage + " · " + LanguageCatalog.displayName(target))
        .accessibilityLabel(UIStrings.Popover.targetLanguage)
        .accessibilityValue(LanguageCatalog.displayName(target))
        .neutralMenu()
        .font(.system(size: Theme.FontSize.base, weight: .medium))
        .lineLimit(1)
    }

    private func choice(_ title: String, current: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if current { Label(title, systemImage: "checkmark") } else { Text(title) }
        }
    }
}

private struct SwapDirectionButton: View {
    let action: () -> Void
    @ViewState private var turns = 0
    @ViewState private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reducedMotion

    var body: some View {
        let title = UIStrings.text("Reverse translation", "反向翻译")
        let size = Theme.PopoverChrome.headerControlSize
        Button {
            turns += 1
            action()
        } label: {
            Image(systemName: "arrow.left.arrow.right")
                .font(.system(size: 11.5, weight: .semibold))
                .rotationEffect(.degrees(reducedMotion ? 0 : Double(turns) * 180))
                .foregroundStyle(hovering ? Theme.PopoverChrome.primaryInk : Theme.PopoverChrome.secondaryInk)
                .frame(width: size, height: size)
                .background {
                    Circle()
                        .fill(hovering ? Theme.PopoverChrome.swapHoverFill : Theme.PopoverChrome.swapFill)
                        .shadow(color: Theme.PopoverChrome.swapShadow, radius: hovering ? 2.5 : 1.25, x: 0, y: 1)
                }
                .overlay {
                    Circle().strokeBorder(Theme.PopoverChrome.swapRing, lineWidth: 0.5)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .animation(reducedMotion ? nil : Theme.Motion.selection, value: turns)
        .animation(reducedMotion ? nil : Theme.Motion.touch, value: hovering)
        .help(title)
        .accessibilityLabel(title)
    }
}
