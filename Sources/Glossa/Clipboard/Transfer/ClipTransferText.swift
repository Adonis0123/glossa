import Foundation
import GlossaClipboard
import GlossaCore

@MainActor
enum ClipTransferText {
    static func items(_ count: Int) -> String {
        UIStrings.text(count == 1 ? "1 item" : "\(count.formatted()) items", "\(count.formatted()) 条")
    }

    static func name(_ source: ClipImportSource) -> String {
        switch source {
        case .glossa: UIStrings.text("Keyling backup", "Keyling 备份")
        case .markdown: UIStrings.text("Markdown notes", "Markdown 笔记")
        case .alfred: UIStrings.text("Alfred snippets", "Alfred 片段")
        case .raycast: UIStrings.text("Raycast snippets", "Raycast 片段")
        case .tickTick: UIStrings.text("TickTick backup", "滴答清单备份")
        case .csv: UIStrings.text("CSV table", "CSV 表格")
        }
    }

    static func name(_ format: ClipExportFormat) -> String {
        switch format {
        case .encrypted: UIStrings.text("Encrypted backup", "加密备份")
        case .glossa: UIStrings.text("Plain backup", "明文备份")
        case .markdown: UIStrings.text("Markdown files", "Markdown 文件")
        case .alfred: UIStrings.text("Alfred snippets", "Alfred 片段")
        case .csv: UIStrings.text("CSV table", "CSV 表格")
        case .raycast: UIStrings.text("Raycast snippets", "Raycast 片段")
        }
    }

    static func detail(_ format: ClipExportFormat) -> String {
        switch format {
        case .encrypted: UIStrings.text("Recommended. Every item, locked with a password. Files are kept as locations only.", "推荐。包含全部条目，用密码锁住。文件只记录位置，不含文件本身。")
        case .glossa: UIStrings.text("Every item, as readable JSON. Files are kept as locations only.", "包含全部条目，JSON 格式，可直接读取。文件只记录位置，不含文件本身。")
        case .markdown: UIStrings.text("A ZIP file with one folder per category, for note apps such as Obsidian.", "ZIP 压缩包，每个分类一个文件夹，适合 Obsidian 等笔记软件。")
        case .alfred: UIStrings.text("Titles and text, as one collection.", "只有标题和正文，合成一个片段集。")
        case .csv: UIStrings.text("Titles, text and categories, for spreadsheets.", "标题、正文和分类，可用表格软件打开。")
        case .raycast: UIStrings.text("Titles and text, without categories.", "只有标题和正文，不带分类。")
        }
    }

    static func name(_ policy: ClipDuplicatePolicy) -> String {
        switch policy {
        case .skip: UIStrings.text("Skip", "跳过")
        case .keepBoth: UIStrings.text("Keep both", "都保留")
        case .replaceSameTitle: UIStrings.text("Update same title", "更新同标题的")
        }
    }

    static func detail(_ policy: ClipDuplicatePolicy, sameTitle: Int) -> String {
        switch policy {
        case .skip where sameTitle > 0:
            UIStrings.text("Same text is skipped. \(items(sameTitle)) with a title you already have but other text will be added.",
                           "正文相同的跳过。另有 \(items(sameTitle))标题相同、正文不同，会新增。")
        case .skip: UIStrings.text("Same text in the same category is skipped.", "同一分类里正文相同的会跳过。")
        case .keepBoth: UIStrings.text("Everything in the file is added, even what you already have.", "文件里的全部新增，已有的也会再加一份。")
        case .replaceSameTitle: UIStrings.text("Your item with the same title and category gets the text from the file.", "同一分类里标题相同的，正文换成文件里的。")
        }
    }

    static func importProblem(_ error: any Error) -> String {
        switch error as? ClipTransferError {
        case .newerVersion:
            UIStrings.text("A newer Keyling wrote this file. Update Keyling, then import it again.", "这个文件由更新版本的 Keyling 导出。请先更新 Keyling，再导入。")
        case .unknownFormat:
            UIStrings.text("Keyling can’t read this file. Choose a Keyling backup, Markdown notes, an Alfred, Raycast or TickTick export, or a CSV file with a Text column.",
                           "无法读取这个文件。请选择 Keyling 备份、Markdown 笔记、Alfred、Raycast 或滴答清单的导出文件，或带「正文」列的 CSV。")
        case .tooLarge:
            UIStrings.text("This file is larger than 512 MB. Export it in parts, one category at a time, then import each part.",
                           "文件超过 512 MB。请按分类分几次导出，再逐个导入。")
        case .empty:
            UIStrings.text("There is nothing to import in this file. Check that you exported the right list.", "文件里没有可导入的内容。请确认导出的是正确的列表。")
        case .needsPassword, .wrongPassword, nil:
            UIStrings.text("The file could not be opened. Check that it is still there and that you may read it.", "打不开这个文件。请确认它还在原处，并且你有读取权限。")
        }
    }

    static func exportProblem(_ error: any Error) -> String {
        switch error as? ClipTransferError {
        case .tooLarge:
            UIStrings.text("That is more than 512 MB. Choose fewer categories and export the rest separately.", "内容超过 512 MB。请少选几个分类，其余的分开导出。")
        case .empty:
            UIStrings.text("There is no text to export here. Choose another format or category.", "没有可导出的文字。请换一种格式或分类。")
        default:
            UIStrings.text("The file could not be saved. Check the free space, or choose another folder.", "文件没能保存。请检查剩余空间，或换一个文件夹。")
        }
    }

    static func hint(_ obstacle: ClipExportModel.Obstacle) -> String {
        switch obstacle {
        case .nothingChosen: UIStrings.text("Choose what to export.", "请选择要导出的内容。")
        case .nothingToExport: UIStrings.text("Nothing to export here.", "这里没有可导出的内容。")
        case .noPassword: UIStrings.text("Set a password.", "请设置密码。")
        case .notRepeated: UIStrings.text("The passwords don’t match yet.", "两次密码还不一致。")
        }
    }
}
