import GlossaCore

struct ClipPanelMenuItem: Identifiable {
    enum Group: Int { case paste, engine, image, library, view, delete }

    struct Context {
        var clips: [Clip]
        var returnCopies = false
        var usesEngine: Bool
        // WHY: Nil when the item on screen is not private.
        var isCovered: Bool?
        var isResized = false
        var assistant: EngineKind?
        var canUndo: Bool
        var isPaused: Bool
    }

    let command: ClipPanelCommand
    let group: Group
    let title: String
    let symbol: String
    var keys: String?
    // WHY: Names the engine that would receive the text, or says why the row leads to the settings instead.
    var note: String?
    var isEnabled = true

    var id: ClipPanelCommand { command }

    static func items(for context: Context) -> [ClipPanelMenuItem] {
        let clips = context.clips, clip = clips.count == 1 ? clips.first : nil
        var items: [ClipPanelMenuItem] = []
        func add(_ command: ClipPanelCommand, _ group: Group, _ title: (String, String), _ symbol: String, _ keys: String? = nil, note: String? = nil) {
            items.append(Self(command: command, group: group, title: UIStrings.text(title.0, title.1), symbol: symbol, keys: keys, note: note))
        }
        if !clips.isEmpty {
            if context.returnCopies { add(.accept, .paste, ("Copy", "复制"), "doc.on.doc", "⏎") } else {
                add(.accept, .paste, clip == nil ? ("Paste \(clips.count) items", "粘贴 \(clips.count) 条") : ("Paste", "粘贴"), "arrow.turn.down.left", "⏎")
            }
            if clips.contains(where: { $0.kind != .image }) { add(.acceptPlain, .paste, context.returnCopies ? ("Copy as plain text", "复制为纯文本") : ("Paste as plain text", "粘贴为纯文本"), "textformat", "⇧⏎") }
            if clip == nil {
                add(.acceptQueue, .paste, ("Paste one by one", "逐条粘贴"), "list.number", "⌥⏎")
                if clips.allSatisfy({ $0.kind != .image && $0.kind != .file }) {
                    add(.pasteJoined(" "), .paste, ("Paste joined with spaces", "用空格连接后粘贴"), "arrow.right.and.line.vertical.and.arrow.left")
                    add(.pasteJoined(", "), .paste, ("Paste joined with commas", "用逗号连接后粘贴"), "text.append")
                }
            }
            if !context.returnCopies { add(.copy, .paste, ("Copy", "复制"), "doc.on.doc", "⌘C") }
        }
        if context.usesEngine {
            add(.translate, .engine, ("Translate", "翻译"), "character.bubble", "⌘T")
            if let engine = context.assistant {
                let name = UIStrings.Engines.name(engine)
                add(.improve, .engine, ("Improve prompt", "优化提示词"), "wand.and.stars", note: name)
                add(.shorten, .engine, ("Shorten", "精简"), "text.redaction", note: name)
                add(.instruct, .engine, ("Custom instruction…", "自定义要求…"), "text.bubble", note: name)
            } else {
                add(.openEngines, .engine, ("Connect an AI engine…", "连接 AI 引擎…"), "sparkles", note: UIStrings.text("Improve, shorten, custom", "优化、精简、自定义"))
            }
        }
        if let clip {
            if clip.kind == .image {
                add(.copyImageText, .image, ("Copy text in image", "复制图中文字"), "text.viewfinder", "⇧⌘C")
                add(.annotate, .image, ("Annotate", "标注"), "pencil.tip.crop.circle", "⇧⌘A")
            }
            if clip.kind != .file { add(.pin, .image, ("Pin to screen", "贴到屏幕"), "pin", "⌘P") }
        }
        if !clips.isEmpty {
            let isInLibrary = clips.allSatisfy(\.isInLibrary)
            add(.save, .library, isInLibrary ? ("Move to category…", "移到其他分类…") : ("Save to library…", "存入资料库…"), isInLibrary ? "folder" : "tray.and.arrow.down", "⌘S")
        }
        if let clip {
            add(.rename, .library, ("Rename", "重命名"), "character.cursor.ibeam", "⌘R")
            if clip.isInLibrary { add(.edit, .library, ("Edit in library", "在资料库中编辑"), "square.and.pencil", "⌘E") }
        }
        add(.newItem, .library, ("New library item", "新建资料"), "plus", "⌘N")
        add(.newCategory, .library, ("New category…", "新建分类…"), "folder.badge.plus")
        if let isCovered = context.isCovered {
            add(.reveal, .view, isCovered ? ("Show private item", "显示私密内容") : ("Hide private item", "遮住私密内容"), isCovered ? "eye" : "eye.slash", "⌘Y")
        }
        add(.nextKind, .view, ("Filter by kind", "按类型筛选"), "line.3.horizontal.decrease", "⌘F")
        add(.setPaused(!context.isPaused), .view, context.isPaused ? ("Resume recording", "继续记录") : ("Pause recording", "暂停记录"),
            context.isPaused ? "play" : "pause")
        if context.isResized { add(.resetLayout, .view, ("Reset panel size", "恢复默认尺寸"), "arrow.up.left.and.arrow.down.right") }
        if context.canUndo { add(.undo, .delete, ("Undo", "撤销"), "arrow.uturn.backward", "⌘Z") }
        if !clips.isEmpty { add(.delete, .delete, clip == nil ? ("Delete \(clips.count) items", "删除 \(clips.count) 条") : ("Delete", "删除"), "trash", "⌘⌫") }
        return items
    }
}
