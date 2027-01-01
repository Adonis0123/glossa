#if DEBUG
import AppKit
import GlossaCapture
import GlossaClipboard
import GlossaCore

// WHY: Fixed content for previews. Every name, number and text here is invented.
enum SampleClips {
    static let prompts = ClipCategory(name: UIStrings.text("Prompts", "提示词"), symbol: "text.quote", tint: .green)
    static let birthdays = ClipCategory(name: UIStrings.text("Birthdays", "生日"), symbol: "gift", tint: .pink)
    static let documents = ClipCategory(name: UIStrings.text("IDs", "证件"), symbol: "person.text.rectangle", tint: .orange, isPrivate: true)
    static let other = ClipCategory(name: UIStrings.text("Other", "其他"), symbol: "tray", tint: .gray)
    static let categories = [prompts, birthdays, documents, other]

    nonisolated(unsafe) private static var sampleFolders: [URL] = []

    static let question = "Can I book a window seat on the 9:24 train to Jasper?"

    static let archive: ClipArchive = {
        func item(_ title: String?, _ text: String, _ category: ClipCategory?, _ kind: ClipKind = .text, minutesAgo: Double) -> ClipArchive.Item {
            var item = ClipArchive.Item(title: title, text: text, category: category?.name, kind: kind)
            item.createdAt = Date.now.addingTimeInterval(-minutesAgo * 60)
            return item
        }
        return ClipArchive(categories: categories, items: [
            item(nil, question, nil, minutesAgo: 1),
            item(nil, "https://github.com/sparkle-project/Sparkle", nil, .link, minutesAgo: 4),
            item(nil, "#FFC61A", nil, .color, minutesAgo: 9),
            item(nil, "swift test -j 2 --filter GlossaClipboardTests", nil, minutesAgo: 16),
            item(nil, "会议改到周四下午三点，地点不变。请大家提前十分钟到，带上各自负责部分的最新数据。", nil, minutesAgo: 32),
            item(UIStrings.text("Fix a bug", "处理 bug"), "先复现问题，再找根因。\n\n环境：{{环境}}\n现象：{{现象}}\n\n修复前写一个会失败的测试，修复后确认它通过。", prompts, minutesAgo: 900),
            item(UIStrings.text("Polish the interface", "UI 优化"), "检查间距、对齐、颜色和文案。先截图，再逐项修改，改完并排对比。", prompts, minutesAgo: 1_500),
            item(UIStrings.text("Avoid repeating mistakes", "避免 AI 再犯错"), "把这次的错误写成一条规则：什么情况下会出错，正确做法是什么，怎么检查。", prompts, minutesAgo: 2_200),
        ] + SamplePrompts.all.enumerated().map { item($1.title, $1.text, prompts, minutesAgo: 2_300 + Double($0) * 300) } + [
            item(UIStrings.text("Lin", "小林"), "1994-01-12", birthdays, minutesAgo: 9_000),
            item(UIStrings.text("Passport", "护照"), "E00000042", documents, minutesAgo: 12_000),
            item(UIStrings.text("Parcel address", "收件地址"), "示例市示例路 100 号 8 楼", other, minutesAgo: 15_000),
        ])
    }()

    static let library = ClipArchive(categories: categories, items: archive.items.filter { $0.category != nil })

    // WHY: An archive carries no source app, no expiry and no pictures. Real copies do.
    static func fillHistory(of store: ClipStore) async {
        func add(_ kind: ClipKind, _ text: String, _ type: NSPasteboard.PasteboardType, _ data: Data, minutesAgo: Double, _ change: (inout ClipCapture) -> Void = { _ in }) async {
            var capture = ClipCapture(kind: kind, items: [.init(representations: [.init(type: type.rawValue, data: data)])], text: text,
                                      date: .now.addingTimeInterval(-minutesAgo * 60))
            capture.source = ClipSource(bundleID: "com.apple.Safari", name: "Safari")
            change(&capture)
            _ = try? await store.add(capture)
        }
        for item in archive.items.reversed() where item.category == nil {
            await add(item.kind, item.text, .string, Data(item.text.utf8), minutesAgo: Date.now.timeIntervalSince(item.createdAt ?? .now) / 60)
        }
        await add(.text, "483920", .string, Data("483920".utf8), minutesAgo: 24) { $0.expiresAt = .now.addingTimeInterval(480) }
        // WHY: Its own folder for each run, so nothing of anyone else is overwritten. A short path, because previews show it.
        let own = URL(filePath: "/tmp/keyling-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory), folder = own.appending(path: "Reports")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        sampleFolders.append(own)
        if sampleFolders.count == 1 { atexit { for folder in SampleClips.sampleFolders { try? FileManager.default.removeItem(at: folder) } } }
        let files = ["Quarterly report.pdf", "Notes.md", "Demo.mov", "Old draft.key"].map { folder.appending(path: $0) }
        for file in files[...1] { try? Data("Sample".utf8).write(to: file) }
        if let image = try? StubImages.sample() { try? await FilePictures.film(image, to: files[2]) }
        for (age, group) in [(13.0, files[...1]), (3, files[2...2]), (14, files[3...])] {
            await add(.file, group.map(\.lastPathComponent).joined(separator: "\n"), .fileURL, Data(group.first!.absoluteString.utf8), minutesAgo: age) { $0.fileURLs = Array(group) }
        }
        if let image = try? StubImages.sample(), let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) {
            await add(.image, "", .png, png, minutesAgo: 6) { $0.pixelSize = ClipPixelSize(width: image.width, height: image.height) }
        }
        for picture in await store.imagesAwaitingText(limit: 1) {
            try? await store.setRecognizedText("Welcome to Keyling\nPoint at any sentence on screen and press the Trigger Key.", for: picture)
        }
    }
}
#endif
