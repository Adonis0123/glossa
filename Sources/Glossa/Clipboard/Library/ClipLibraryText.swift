import AppKit
import GlossaCore
import SwiftUI

enum ClipLibraryText {
    static func name(_ clip: Clip) -> String {
        if let title = clip.title, !title.isEmpty { return title }
        switch clip.kind {
        case .image: return UIStrings.text("Image", "图片")
        case .file: return clip.fileURLs.first?.lastPathComponent ?? UIStrings.text("File", "文件")
        default: return line(clip.preview).isEmpty ? UIStrings.text("Untitled", "未命名") : line(clip.preview)
        }
    }

    // WHY: An untitled private item must not show its text as its name.
    static func hiddenName(_ clip: Clip) -> String {
        clip.title.flatMap { $0.isEmpty ? nil : $0 } ?? UIStrings.text("Private item", "私密内容")
    }

    static func detail(_ clip: Clip) -> String {
        switch clip.kind {
        case .image: return clip.pixelSize.map { "\($0.width) × \($0.height)" } ?? ""
        case .file:
            let more = clip.fileURLs.count - 1
            guard more < 1 else { return UIStrings.text("\(more + 1) files", "\(more + 1) 个文件") }
            return clip.fileURLs.first.map { ($0.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath } ?? ""
        default:
            let text = clip.preview.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            return (clip.title?.isEmpty == false ? text : Array(text.dropFirst())).prefix(3).joined(separator: " ")
        }
    }

    static func line(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).lazy.map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""
    }

    // WHY: The whole text must be a date. "1/2" stays a fraction, because its order depends on the country.
    static func countdown(_ text: String, from now: Date = .now) -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines), calendar = Calendar(identifier: .gregorian)
        guard text.count < 24, let match = text.wholeMatch(of: /(?:\d{4}\s*[-\/.年]\s*)?(\d{1,2})\s*[-\/.月]\s*(\d{1,2})\s*[日号]?/),
              text.contains("月") || text.contains(/^\d{4}|^\d{2}-\d{2}$/), let month = Int(match.1), let day = Int(match.2),
              (1...12).contains(month), (1...31).contains(day) else { return nil }
        let today = calendar.startOfDay(for: now)
        guard let next = calendar.nextDate(after: today.addingTimeInterval(-1), matching: DateComponents(month: month, day: day), matchingPolicy: .nextTime),
              let days = calendar.dateComponents([.day], from: today, to: next).day, days <= 30 else { return nil }
        return switch days {
        case 0: UIStrings.text("today", "今天")
        case 1: UIStrings.text("tomorrow", "明天")
        default: UIStrings.text("in \(days) days", "\(days) 天后")
        }
    }

    // WHY: ClipTemplate decides what counts as a blank. This only finds where those names stand.
    static func blanks(in text: String) -> [NSRange] {
        let names = Set(ClipTemplate(text).variables)
        guard !names.isEmpty else { return [] }
        return text.matches(of: /\{\{([^{}]+)\}\}/).compactMap { match in
            let start = match.range.lowerBound
            guard names.contains(match.output.1.trimmingCharacters(in: .whitespaces)),
                  start == text.startIndex || !"${".contains(text[text.index(before: start)]) else { return nil }
            return NSRange(match.range, in: text)
        }
    }
}

enum ClipLibraryStyle {
    static let size = CGSize(width: 720, height: 520)
    static let minimum = CGSize(width: 660, height: 420)
    static let sidebar: CGFloat = 190
    static let list: CGFloat = 212
    static let row: CGFloat = 54
    static let expansion = Animation.easeOut(duration: 0.14)
    static let removal = Animation.easeOut(duration: 0.12)
    static let symbols = ["text.quote", "gift", "person.text.rectangle", "tray", "folder", "star",
                          "link", "envelope", "creditcard", "house", "airplane", "chevron.left.forwardslash.chevron.right"]

    static func name(_ tint: ClipCategory.Tint) -> String {
        switch tint {
        case .gray: UIStrings.text("Gray", "灰色")
        case .green: UIStrings.text("Green", "绿色")
        case .blue: UIStrings.text("Blue", "蓝色")
        case .purple: UIStrings.text("Purple", "紫色")
        case .pink: UIStrings.text("Pink", "粉色")
        case .orange: UIStrings.text("Orange", "橙色")
        case .yellow: UIStrings.text("Yellow", "黄色")
        }
    }
}
