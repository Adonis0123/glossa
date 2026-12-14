import GlossaCore

/// Shared wording for native menus, windows and accessibility labels.
enum UIStrings {
    static var chinese: Bool { InterfaceLocale.shared.language.isChinese }

    static func text(_ english: String, _ simplifiedChinese: String) -> String {
        chinese ? simplifiedChinese : english
    }

    static let appName = "Glossa"

    enum Menu {
        static var reopen: String { text("Reopen Last Screenshot", "打开上次截图") }
        static var forget: String { text("Forget Last Screenshot", "清除上次截图") }
        static var translateText: String { text("Translate Text…", "输入翻译…") }
        static var translateImage: String { text("Capture and Translate…", "截图翻译…") }
        static var selectImageText: String { text("Capture Text…", "截图选词…") }
        static var selectClipboardText: String { text("Select Text in Clipboard Image", "从剪贴板图片选词") }
        static var translateClipboardImage: String { text("Translate Clipboard Image", "翻译剪贴板图片") }
        static var settings: String { text("Settings…", "设置…") }
        static var checkForUpdates: String { text("Check for Updates…", "检查更新…") }
        static var setUp: String { text("Setup Guide…", "使用指南…") }
        static var triggerOff: String { text("Trigger Key is off — grant Accessibility…", "快捷键不可用，前往授权…") }
        static var quit: String { text("Quit Glossa", "退出 Glossa") }
        static let debug = "Debug"
        static let debugHover = "Show Sample Popover (Hover Translate)"
        static let debugFallback = "Show Sample Popover (Fallback)"
        static let debugError = "Show Sample Popover (Language Pack Missing)"
        static let debugNoText = "Show Sample Popover (No Text)"
        static let debugImage = "Open Image Window with Sample Image"
        static let debugAppearance = "Toggle Dark Appearance"
    }

    enum Popover {
        static var makeDefault: String { text("Set as Default", "设为默认") }
        static var move: String { text("Drag to move", "拖动浮窗") }
        static var resize: String { text("Drag to resize", "调整大小") }
        static var autoDetect: String { text("Auto-detect", "自动检测") }
        static func detected(_ name: String) -> String { text("Auto · \(name)", "自动 · \(name)") }
        static var translating: String { text("Translating…", "翻译中…") }
        static var reading: String { text("Reading text…", "正在读取文字…") }
        static var original: String { text("Original", "原文") }
        static var translation: String { text("Translation", "译文") }
        static var copyOriginal: String { text("Copy Original", "复制原文") }
        static var copyPreview: String { text("Copy Preview", "复制预览") }
        static var preview: String { text("Preview", "本机预览") }
        static func previewNote(_ engine: String) -> String { text("Apple preview · Waiting for \(engine)…", "本机预览 · 正在等待 \(engine)…") }
        static var copyTranslation: String { text("Copy Translation", "复制译文") }
        static var copyFailed: String { text("Copy failed", "复制失败") }
        static var selectionHint: String { text("Select text and press ⌘C", "选中文字后按 ⌘C 复制") }
        static var copyHint: String { text("Select → ⌘C", "选中后按 ⌘C") }
        static var sentence: String { text("Show Sentence", "返回原句") }
        static var edit: String { text("Edit original", "编辑原文") }
        static var input: String { text("Type or paste text", "输入或粘贴原文") }
        static var submit: String { text("Translate", "翻译") }
        static var cancel: String { text("Cancel", "取消") }
        static var tryEnglish: String { text("Try English", "按英语翻译") }
        static var currentEngine: String { text("Current translation engine", "本次翻译引擎") }
        static func using(_ engine: String) -> String {
            text("Using \(engine). Click to switch engines.", "当前使用 \(engine)，点击切换引擎。")
        }
        static func lookup(_ word: String) -> String { text("Look up “\(word)”", "查询“\(word)”") }
        static var sourceLanguage: String { text("Source language", "原文语言") }
        static var targetLanguage: String { text("Target language", "译文语言") }
        static var recent: String { text("Recent", "最近使用") }
        static var copied: String { text("Copied", "已复制") }
        static var noText: String { text("No text found here", "这里没有识别到文字") }
        static func noTextHint(_ key: String) -> String {
            text("Select text or point at a word and press \(key). For images, capture an area.", "选中文字或指向单词后按 \(key)，也可以直接输入。")
        }
        static func fellBack(to engine: String, reason: String) -> String { text("Switched to \(engine) — \(reason)", "已切换到 \(engine)。\(reason)") }
        static var close: String { text("Close", "关闭") }
        static var retry: String { text("Try Again", "重试") }
    }

    enum Errors {
        static func permissionMissing(_ permission: Permission) -> String {
            text("Glossa needs \(name(of: permission)) permission to read text on screen.", "请允许 Glossa 使用“\(name(of: permission))”来读取屏幕文字。")
        }
        static func openPermission(_ permission: Permission) -> String { text("Open \(name(of: permission)) Settings", "打开\(name(of: permission))设置") }
        static func languagePackMissing(_ pair: String) -> String {
            text("The Apple Translation language pack for \(pair) is not installed.", "请先下载 \(pair) 的 Apple 翻译语言包。")
        }
        static var downloadLanguagePacks: String { text("Download Language Packs", "下载语言包") }
        static func engineNotSetUp(_ detail: String) -> String { text("This Translation Engine is not set up yet. \(detail)", "引擎尚未就绪，请检查登录状态和设置。") }
        static var openEngineSettings: String { text("Open Engine Settings", "设置翻译引擎") }
        static var unauthorized: String { text("The engine rejected the key or sign-in.", "登录已失效，或密钥不可用。") }
        static var rateLimited: String { text("The engine is rate limiting requests. Try again shortly.", "请求过于频繁，请稍后再试。") }
        static var timeout: String { text("The engine did not answer in time.", "引擎响应超时。") }
        static func network(_ detail: String) -> String { text("Network error: \(detail)", "网络连接失败，请重试或切换到本机翻译。") }
        static func unsupported(_ language: String) -> String {
            if chinese { return "暂不支持这组语言。请改选原文语言或切换引擎。" }
            if language.hasPrefix("Apple Translation does not support ") { return language + ". Choose another language or engine." }
            return "This engine does not support \(language). Choose another language or engine."
        }
        static func generic(_ detail: String) -> String { text("Translation failed: \(detail)", "翻译失败。请检查原文语言，或切换引擎重试。") }

        static func name(of permission: Permission) -> String {
            switch permission {
            case .accessibility: text("Accessibility", "辅助功能")
            case .screenRecording: text("Screen Recording", "屏幕录制")
            }
        }
    }

    enum Engines {
        /// Engine chip label; the default engine is marked so the user can see which one new translations use.
        static func chipTitle(_ kind: EngineKind, isDefault: Bool) -> String {
            isDefault ? text("\(name(kind)) · Default", "\(name(kind)) · 默认") : name(kind)
        }

        static func name(_ kind: EngineKind) -> String {
            switch kind {
            case .chatGPT: "ChatGPT"
            case .apiKey: text("API Key", "自定义 API")
            case .claudeCode: "Claude Code"
            case .apple: text("Apple Translation", "Apple 翻译")
            case .googleCloud: "Google Cloud"
            }
        }
    }

    enum Image {
        static var resume: String { text("Resume Translation", "继续翻译") }
        static var clipboardEmpty: String { text("No image on the clipboard. Copy an image and try again.", "剪贴板里没有图片。请先复制一张图片。") }
        static var noCapture: String { text("No screenshot to reopen", "还没有可打开的截图") }
        static var firstCapture: String {
            text("Capture Text lets you copy words without translating. Only your last screenshot stays in memory.",
                 "选词时不自动翻译。最近一张截图只保存在内存里。")
        }
        static var windowTitle: String { text("Image Translate", "截图翻译") }
        static var selectText: String { text("Capture Text", "截图选词") }
        static var copyAll: String { text("Copy All Text", "复制全部文字") }
        static var translateAll: String { text("Translate Image", "翻译整图") }
        static func copySelection(_ count: Int) -> String {
            text("Copy Selection (\(count))", "复制选中 · \(count) 字")
        }
        static var translateSelection: String { text("Translate Selection", "翻译选中内容") }
        static func selectionHint(_ key: String) -> String {
            text("Select text on either side and press ⌘C to copy. Press \(key) to translate a selection on the left.", "选中后按 ⌘C 复制。按 \(key) 翻译选中的原文。")
        }
        static var noTextHint: String { text("No text found. Paste a clearer image with ⌘V or capture another area.", "未识别到文字。按 ⌘V 粘贴图片，或重新截图。") }
        static var saveFailed: String { text("Couldn’t save the image. Try a different location.", "图片保存失败，请换个位置重试。") }
        static var copyAvailable: String { text("Copy Finished Text", "复制已译部分") }
        static var retryFailed: String { text("Retry Failed", "只重试失败段落") }
        static func failed(_ count: Int, of total: Int) -> String { text("\(count) of \(total) failed.", "共 \(total) 段，\(count) 段失败。") }
        static var readFailed: String { text("Couldn’t read this image. Try again or paste a clearer image.", "图片读取失败。请重试或粘贴更清晰的图片。") }
        static var analyzing: String { text("Reading text in the image…", "正在识别文字…") }
        static var starting: String { text("Starting text recognition. You can copy the image now.", "首次识别需要一些时间，原图可先复制。") }
        static var zoomIn: String { text("Zoom in", "放大") }
        static var zoomOut: String { text("Zoom out", "缩小") }
        static var fit: String { text("Fit to window", "适应窗口") }
        static var originalNotSelectable: String { text("The original image on the right cannot be selected. Turn off Show original to select the translation.", "当前展示原图。切回译图即可选择译文。") }
        static var regionHint: String { text("Space to move    ⌥ to magnify    Arrows to adjust    Esc to cancel", "空格移动    ⌥ 放大    方向键微调    Esc 取消") }
        static var regionShort: String { text("Drag to capture · Esc to cancel", "拖动截图 · Esc 取消") }
        static func regionSize(width: Int, height: Int) -> String { "\(width) × \(height) px" }
        static var captureFailed: String { text("Couldn’t capture the screen. Select an area again.", "截屏失败，请重新框选。") }
        static var showOriginal: String { text("Show original", "显示原图") }
        static var saveImage: String { text("Save Translation…", "保存译图…") }
        static var saving: String { text("Saving…", "正在保存…") }
        static var finishing: String { text("Placing translations on the image…", "正在排版译图…") }
        static var paintFailed: String { text("The image could not be drawn. You can still copy the translation.", "译图排版失败，仍可复制译文。") }
        static var saveFileName: String { text("Glossa Translation.png", "Glossa 译图.png") }
        static func translatingBlocks(done: Int, of total: Int) -> String { text("Translating… \(done) of \(total) paragraphs", "正在翻译 \(done) / \(total) 段") }
        static func translatedBlocks(_ count: Int) -> String { chinese ? "已完成 \(count) 段" : (count == 1 ? "Translated 1 paragraph" : "Translated \(count) paragraphs") }
    }

    enum Settings {
        static var windowTitle: String { text("Glossa Settings", "Glossa 设置") }
        static var general: String { text("General", "通用") }
        static var engines: String { text("Engines", "翻译引擎") }
        static var privacy: String { text("Privacy", "隐私") }
        static var triggerKey: String { text("Point or select", "指向或选中翻译") }
        static var triggerKeyHelp: String { text("Point at a word or select text to translate it.", "把鼠标放在单词上，或先选中一段文字。") }
        static var printableKeyHelp: String { text("This key only translates outside text fields so you can still type.", "输入文字时，此键不会触发翻译。") }
        static var duplicateKey: String { text("Already assigned. Choose a different shortcut.", "快捷键已被占用，请换一个。") }
        static var cancelRecording: String { text("Delete clears the shortcut. Esc cancels.", "按删除键清除，按 Esc 取消。") }
        static var imageKeyHelp: String { text("Drag to capture an area. Press Esc to cancel.", "拖动框选，松开鼠标开始翻译。") }
        static var anywhereKey: String { text("Point or select · second shortcut", "指向或选中翻译 · 第二个快捷键") }
        static var addLookupKey: String { text("Add a second lookup shortcut", "添加第二个取词快捷键") }
        static var inputKey: String { text("Type to translate", "输入翻译") }
        static var inputKeyHelp: String { text("Type or paste on the left. Read the result on the right.", "左边输入或粘贴，右边查看译文。") }
        static var imageKey: String { text("Capture and translate", "截图翻译") }
        static var recordPrompt: String { text("Press keys…", "按下快捷键…") }
        static var launchAtLogin: String { text("Launch at login", "登录时启动") }
        static var preferredEngine: String { text("Default engine", "默认引擎") }
        static var status: String { text("Status", "状态") }
        static var ready: String { text("Ready", "可用") }
        static var checking: String { text("Checking…", "正在检查…") }
        static var signIn: String { text("Sign in with ChatGPT", "登录 ChatGPT") }
        static var signOut: String { text("Sign Out", "退出登录") }
        static var signedIn: String { text("Signed in", "已登录") }
        static var notSignedIn: String { text("Not signed in", "未登录") }
        static var model: String { text("Model", "模型") }
        static var baseURL: String { text("Base URL", "服务地址") }
        static var apiKey: String { text("API key", "API 密钥") }
        static var googleKey: String { text("Google Cloud API key", "Google Cloud 密钥") }
        static var claudePath: String { text("claude path", "程序路径") }
        static var claudePathPlaceholder: String { text("Look up on PATH", "从 PATH 中查找") }
        static var modelPlaceholder: String { text("Provider's fastest model", "服务商的默认快速模型") }
        static var keyPlaceholder: String { text("Paste key", "粘贴密钥") }
        static var save: String { text("Save", "保存") }
        static var saved: String { text("Saved", "已保存") }
        static var remove: String { text("Remove", "移除") }
        static var confirmRemoval: String { text("Remove the saved key from this Mac?", "从这台 Mac 移除已保存的密钥？") }
        static var removeKey: String { text("Remove Key", "移除密钥") }
        static var keyStored: String { text("A key is saved on this Mac.", "密钥已保存在这台 Mac 上。") }
        static var privacyNote: String { text("Glossa sends text only to your chosen translation engine. Apple Translation runs on this Mac. Glossa checks for updates and sends no analytics.", "Apple 翻译在本机运行。选用在线引擎时，只向该引擎发送待译文字。Glossa 会检查更新，不收集使用数据。") }
        static var secretNote: String { text("Keys and sign-in tokens are stored in a file only your account can open.", "登录令牌和密钥保存在仅当前用户可读的文件中。") }
        static var reuse: String { text("Reuse recent translations", "复用近期译文") }
        static var reuseDetail: String { text("Up to 128 translations for 2 minutes. With screenshot retention on, one hover crop stays in memory for 2 seconds to speed up nearby lookups. Turning this off clears both.", "最多缓存 128 条短译文，保留 2 分钟。若允许保留截图，取词区域也会在内存中保留 2 秒。关闭后两者立即清除。") }
        static var accountFailed: String { text("Couldn’t complete the account change. Check your connection and try again.", "无法更改登录状态，请检查网络后重试。") }
        static var keyFailed: String { text("Couldn’t update this key. Check that Glossa can save files and try again.", "密钥保存失败，请检查文件写入权限后重试。") }
        static var working: String { text("Working…", "处理中…") }
        static var removed: String { text("Key removed", "已移除密钥") }
        static var geminiNote: String { text("If you use a free-tier Gemini API key, Google may use your requests to improve its products.", "使用免费版 Gemini 密钥时，Google 可能会用请求内容改进产品。") }
        static var openSetUp: String { text("Open Setup…", "打开引导…") }
        static var setUpRow: String { text("Permissions and language packs", "权限与语言包") }
    }

    enum Onboarding {
        static var windowTitle: String { text("Glossa Setup Guide", "Glossa 使用指南") }
        static var heading: String { text("Welcome to Glossa", "欢迎使用 Glossa") }
        static func intro(trigger: String, image: String) -> String {
            text("Point at a word or select text and press \(trigger). Press \(image) to capture an area. Select part of a result and press ⌘C to copy it.", "指向或选中后按 \(trigger)，截图按 \(image)。")
        }
        static var packReady: String { text("Ready for offline translation on this Mac.", "已准备好在本机离线翻译。") }
        static var packUnsupported: String { text("Apple Translation doesn’t support this pair. Try a different engine.", "Apple 翻译不支持这组语言，请选择其他引擎。") }
        static var packFailed: String { text("Couldn’t install this language pack. Check your connection and try again.", "语言包安装失败，请检查网络后重试。") }
        static var installing: String { text("Preparing download…", "正在准备下载…") }
        static var permissions: String { text("Permissions", "系统权限") }
        static var accessibilityDetail: String { text("For global shortcuts and text under the pointer. You can always use the menu bar.", "用于全局快捷键、指向和划词。也可以只用菜单栏。") }
        static var screenRecordingDetail: String { text("For screen capture and words in images. Pasted images need no permission.", "用于框选屏幕或指向图片取词。粘贴图片无需此权限。") }
        static var granted: String { text("Granted", "已允许") }
        static var grant: String { text("Allow…", "去授权…") }
        static var openSettings: String { text("Open Settings", "打开系统设置") }
        static var languagePacks: String { text("Apple language packs", "离线翻译") }
        static func languagePacksDetail(_ pair: String) -> String {
            text("Apple Translation works on your Mac. Download \(pair) to translate offline.", "下载 \(pair) 语言包，即可在本机离线翻译。")
        }
        static var download: String { text("Download…", "下载…") }
        static var installed: String { text("Installed", "已安装") }
        static var notInstalled: String { text("Not installed", "未安装") }
        static var aiEngine: String { text("AI Engine (optional)", "其他引擎") }
        static var aiEngineRow: String { text("Translate with your own AI", "连接自己的翻译服务") }
        static var aiEngineReadyDetail: String { text("Choose which Translation Engine Glossa uses in Settings.", "在设置里选择默认翻译引擎。") }
        static var engineSettings: String { text("Engine Settings…", "管理引擎…") }
        static func aiEngineReady(_ names: [String]) -> String {
            if chinese { return names.joined(separator: "、") + " 已就绪" }
            let list = names.count <= 1 ? names.joined() : names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
            return names.count > 1 ? "\(list) are ready" : "\(list) is ready"
        }
        static var aiEngineDetail: String { text("Use your own ChatGPT, Claude Code or API key for better translations.", "可按需连接 ChatGPT、Claude Code 或自己的 API。") }
        static var setUpEngine: String { text("Set Up an AI Engine…", "连接引擎…") }
        static var done: String { text("Done", "完成") }
    }
}
