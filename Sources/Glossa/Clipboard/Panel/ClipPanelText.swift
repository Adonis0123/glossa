import Foundation
import GlossaCore

// WHY: What a row may show. Views and VoiceOver read only this, so a private item has one place where it is masked.
struct ClipPanelRow {
    let clip: Clip
    let category: ClipCategory?
    let isPrivate: Bool
    let title: String?
    let body: String
    let detail: String?
    var badge: String?
    var blanks = 0

    init(_ clip: Clip, category: ClipCategory?, words: [String] = [], blanks: (String) -> [String] = { _ in [] }, now: Date = .now) {
        self.clip = clip
        self.category = category
        // WHY: A category that is not loaded yet counts as private. Showing a document for one frame is already a leak.
        isPrivate = clip.isInLibrary && category?.isPrivate != false
        title = clip.title.flatMap { $0.isEmpty ? nil : $0 }
        guard !isPrivate else {
            body = ClipPanelText.masked(clip)
            detail = nil
            return
        }
        switch clip.kind {
        case .link:
            let link = ClipPanelText.link(clip.preview)
            body = title == nil ? link.name : link.address
            detail = title == nil ? link.address : nil
        case .file:
            body = ClipPanelText.fileNames(clip)
            detail = clip.fileURLs.first.map { ClipPanelText.folder(of: $0) }
        case .color:
            body = clip.preview.trimmingCharacters(in: .whitespacesAndNewlines)
            detail = ColorText.parse(clip.preview).map { "RGB " + ColorText.channels($0) }
        case .image:
            let words = ClipPanelText.lines(clip.preview)
            body = clip.hasRecognizedText && !words.isEmpty ? words : ClipPanelText.pixels(clip) ?? UIStrings.text("Image", "图片")
            detail = nil
        case .text:
            body = ClipPanelText.lines(ClipPanelText.excerpt(clip.preview, around: words))
            detail = nil
        }
        guard clip.isInLibrary else { return }
        badge = [clip.preview, title].compactMap { $0 }.lazy.compactMap { ClipPanelText.countdown($0, from: now) }.first
        self.blanks = clip.kind == .text ? blanks(clip.preview).count : 0
    }

    // WHY: The owner's title names an item, and its text stands beside the list. Only a search needs the second line, to show where the words were found.
    static func height(of clip: Clip, isMatch: Bool) -> CGFloat {
        if clip.kind == .image { return 62 }
        if clip.title?.isEmpty == false { return isMatch ? 54 : 34 }
        if clip.isInLibrary { return 54 }
        return switch clip.kind {
        case .text, .image: 50
        case .link, .file: 48
        case .color: 42
        }
    }

    var spoken: String {
        [title, body, detail, badge, category?.name, isPrivate ? UIStrings.text("Private", "私密") : nil, clip.source?.name]
            .compactMap { $0 }.joined(separator: ", ")
    }
}

enum ClipPanelText {
    // WHY: A cut-off preview does not hold the real ending.
    static func masked(_ clip: Clip) -> String { masked(clip.characterCount <= Clip.previewLimit ? clip.preview : "", kind: clip.kind) }

    // WHY: The one mask for lists and import previews. The last four characters tell two documents apart, but of a short code they are most of it.
    static func masked(_ text: String, kind: ClipKind) -> String {
        let dots = "••••••", text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard kind == .text, (8...Clip.previewLimit).contains(text.count) else { return dots }
        return dots + " " + text.suffix(4)
    }

    // WHY: Blank lines and indentation would leave the two lines of a row nearly empty.
    static func lines(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).lazy
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            .prefix(4).joined(separator: "\n")
    }

    static func excerpt(_ text: String, around words: [String]) -> String {
        guard let first = words.lazy.compactMap({ text.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) }).first,
              text.distance(from: text.startIndex, to: first.lowerBound) > 60 else { return text }
        let start = text.index(first.lowerBound, offsetBy: -24)
        return "…" + text[start...]
    }

    static func link(_ text: String) -> (name: String, address: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parts = URLComponents(string: text), let host = parts.host else { return (text, text) }
        let site = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        let path = parts.path == "/" ? "" : parts.path
        let slug = path.split(separator: "/").last.map(String.init) ?? site
        return (slug, site + path)
    }

    static func fileNames(_ clip: Clip) -> String {
        guard let first = clip.fileURLs.first else { return lines(clip.preview) }
        let more = clip.fileURLs.count - 1
        return more == 0 ? first.lastPathComponent
            : UIStrings.text("\(first.lastPathComponent) and \(more) more", "\(first.lastPathComponent) 等 \(more + 1) 个文件")
    }

    static func folder(of url: URL) -> String { (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath }

    static func pixels(_ clip: Clip) -> String? { clip.pixelSize.map { "\($0.width) × \($0.height)" } }

    static func bytes(_ count: Int) -> String { Int64(count).formatted(.byteCount(style: .file).locale(locale)) }

    static func time(_ seconds: Double) -> String {
        Duration.seconds(seconds.rounded()).formatted(.time(pattern: seconds >= 3_600 ? .hourMinuteSecond : .minuteSecond))
    }

    static func missing(_ look: ClipPanelImages.FileLook) -> String? {
        guard look.missing > 0 else { return nil }
        return look.places.count == 1 ? UIStrings.text("The original is gone", "原文件不在了")
            : UIStrings.text("\(look.missing) of \(look.places.count) files are gone", "\(look.places.count) 个文件里有 \(look.missing) 个不在了")
    }

    static var locale: Locale { Locale(identifier: UIStrings.chinese ? "zh-Hans" : "en") }

    static func age(_ date: Date, now: Date = .now) -> String {
        if now.timeIntervalSince(date) < 60 { return UIStrings.text("just now", "刚刚") }
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = locale
        formatter.unitsStyle = .short
        return formatter.localizedString(for: date, relativeTo: now)
    }

    static func details(_ clip: Clip, now: Date = .now) -> String {
        var parts = [clip.source?.name, age(clip.usedAt, now: now)]
        switch clip.kind {
        case .image: parts += [pixels(clip), clip.byteCount > 0 ? bytes(clip.byteCount) : nil]
        case .file: break
        default: parts.append(UIStrings.text(clip.characterCount == 1 ? "1 character" : "\(clip.characterCount.formatted()) characters", "\(clip.characterCount.formatted()) 字"))
        }
        if let end = clip.expiresAt {
            let minutes = max(1, Int((end.timeIntervalSince(now) / 60).rounded(.up)))
            parts.append(UIStrings.text("deleted in \(minutes) min", "\(minutes) 分钟后删除"))
        }
        return parts.compactMap { $0 }.joined(separator: " · ")
    }

    static func suggestedTitle(_ clip: Clip) -> String {
        clip.title ?? suggestedTitle(clip.kind == .file ? fileNames(clip) : clip.preview)
    }

    static func suggestedTitle(_ text: String) -> String {
        String((lines(text).split(separator: "\n").first ?? "").prefix(24)).trimmingCharacters(in: .whitespaces)
    }

    private static func date(_ text: String) -> DateComponents? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (4...24).contains(text.count) else { return nil }
        // WHY: The whole text must be a date. "1/2" stays a fraction, because its order depends on the country.
        let forms = [/(?:\d{4}\s*[-\/.年]\s*)(\d{1,2})\s*[-\/.月]\s*(\d{1,2})\s*日?/, /(\d{1,2})月\s*(\d{1,2})[日号]/, /(\d{2})-(\d{2})/]
        for form in forms {
            if let match = text.wholeMatch(of: form), let month = Int(match.1), let day = Int(match.2),
               (1...12).contains(month), (1...31).contains(day) { return DateComponents(month: month, day: day) }
        }
        for (form, monthFirst) in [(/([A-Za-z]{3,9})\.?\s+(\d{1,2})(?:,?\s+\d{4})?/, true), (/(\d{1,2})\s+([A-Za-z]{3,9})(?:,?\s+\d{4})?/, false)] {
            guard let match = text.wholeMatch(of: form), let day = Int(monthFirst ? match.2 : match.1), (1...31).contains(day) else { continue }
            let name = (monthFirst ? match.1 : match.2).lowercased()
            let months = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]
            if let month = months.firstIndex(where: { $0.hasPrefix(name) }) { return DateComponents(month: month + 1, day: day) }
        }
        return nil
    }

    static func countdown(_ text: String, from now: Date) -> String? {
        let calendar = Calendar(identifier: .gregorian), today = calendar.startOfDay(for: now)
        guard let birthday = date(text),
              let next = calendar.nextDate(after: today.addingTimeInterval(-1), matching: birthday, matchingPolicy: .nextTime),
              let days = calendar.dateComponents([.day], from: today, to: next).day, days <= 30 else { return nil }
        return switch days {
        case 0: UIStrings.text("today", "今天")
        case 1: UIStrings.text("tomorrow", "明天")
        default: UIStrings.text("in \(days) days", "\(days) 天后")
        }
    }
}
