import GlossaCore

enum UIStrings {
    static var chinese: Bool { InterfaceLocale.shared.language.isChinese }

    static func text(_ english: String, _ simplifiedChinese: String) -> String {
        chinese ? simplifiedChinese : english
    }

    static let appName = "Glossa"

    enum Menu {
        static var openImage: String { text("Open Image…", "打开图片…") }
        static var reopen: String { text("Reopen Last Screenshot", "打开上次截图") }
        static var forget: String { text("Forget Last Screenshot", "清除上次截图") }
        static var translateText: String { text("Translate Text…", "输入翻译…") }
        static var translateImage: String { text("Capture and Translate…", "截图翻译…") }
        static var selectImageText: String { text("Capture Text…", "截图选词…") }
        static var selectClipboardText: String { text("Select Text in Clipboard Image", "从剪贴板图片选词") }
        static var translateClipboardImage: String { text("Translate Clipboard Image", "翻译剪贴板图片") }
        static var snip: String { text("Snip…", "截图…") }
        static var pinClipboard: String { text("Pin Clipboard", "贴出剪贴板内容") }
        static var hidePins: String { text("Hide Pins", "隐藏贴图") }
        static var showPins: String { text("Show Pins", "显示贴图") }
        static var makePinsClickable: String { text("Make All Pins Clickable", "让所有贴图恢复点按") }
        static var settings: String { text("Settings…", "设置…") }
        static var checkForUpdates: String { text("Check for Updates…", "检查更新…") }
        static var setUp: String { text("Setup Guide…", "使用指南…") }
        static var triggerOff: String { text("Shortcuts Off — Allow Accessibility…", "快捷键已关闭，打开「辅助功能」…") }
        static var quit: String { text("Quit Glossa", "退出 Glossa") }
        static let debug = "Debug"
        static let debugHover = "Show Sample Popover (Hover Translate)"
        static let debugFallback = "Show Sample Popover (Fallback)"
        static let debugError = "Show Sample Popover (Language Pack Missing)"
        static let debugNoText = "Show Sample Popover (No Text)"
        static let debugImage = "Open Image Window with Sample Image"
        static let debugAppearance = "Toggle Dark Appearance"
    }

    enum Writing {
        static var working: String { text("Translating…", "正在翻译…") }
        static var escape: String { text("Esc to cancel", "按 Esc 取消") }
        static var replaced: String { text("Now in English · Press again to go back", "已换成英文 · 再按一次换回中文") }
        static var restored: String { text("Your Chinese is back", "已换回中文") }
        static var notRestored: String { text("Couldn’t bring your Chinese back.", "没能换回中文。") }
        static var noChinese: String { text("No Chinese to translate here", "这里没有要翻译的中文") }
        static var unreadable: String { text("Can’t read the whole text here. Use the input window instead.", "这里读不到完整的文字，可以改用输入窗口") }
        static var needsSelection: String { text("Select the Chinese you want to translate first", "请先选中要翻译的中文") }
        static var fieldChanged: String { text("The text field changed, so nothing was replaced.", "输入框有变化，没有替换。") }
        static var notTaken: String { text("This app didn’t accept the translation.", "这个应用没有接收译文。") }
        static var changedCode: String { text("Code or a skill name was altered, so nothing was replaced.", "代码或 skill 名被改动，没有替换。") }
        static var dismiss: String { text("Dismiss", "关闭") }
    }

    enum Popover {
        static func pasteBack(_ app: String) -> String { app.isEmpty ? text("Paste Back", "贴回") : text("Paste into \(app)", "贴回 \(app)") }
        static var pasteBackHelp: String { text("Press Return to paste the translation. Glossa never sends it for you.", "按回车贴回译文，不会替你发送。按 Shift + 回车换行。") }
        static var pasteBackFailed: String { text("Not pasted. Copy the translation instead.", "没有贴回，请复制译文。") }
        static var makeDefault: String { text("Set as Default", "设为默认") }
        static var move: String { text("Drag to move", "拖动浮窗") }
        static var resize: String { text("Drag to resize", "调整大小") }
        static var autoDetect: String { text("Auto-detect", "自动检测") }
        static func detected(_ name: String) -> String { text("Auto · \(name)", "自动 · \(name)") }
        static var translating: String { text("Translating…", "翻译中…") }
        static var reading: String { text("Reading text…", "正在识别文字…") }
        static var original: String { text("Original", "原文") }
        static var translation: String { text("Translation", "译文") }
        static var copyOriginal: String { text("Copy Original", "复制原文") }
        static var copyPreview: String { text("Copy Preview", "复制预览") }
        static var preview: String { text("Preview", "本机预览") }
        static func previewNote(_ engine: String) -> String { text("Apple Preview · Waiting for \(engine)…", "本机预览 · 等待 \(engine)…") }
        static var copyTranslation: String { text("Copy Translation", "复制译文") }
        static var copyFailed: String { text("Copy failed", "复制失败") }
        static var selectionHint: String { text("Select text and press ⌘C", "选中文字后按 ⌘C 复制") }
        static var copyHint: String { text("Select → ⌘C", "选中后按 ⌘C") }
        static var sentence: String { text("Show Sentence", "返回原句") }
        static var edit: String { text("Edit Original", "编辑原文") }
        static var input: String { text("Type or paste text", "输入或粘贴原文") }
        static var submit: String { text("Translate", "翻译") }
        static var cancel: String { text("Cancel", "取消") }
        static var tryEnglish: String { text("Try English", "按英语翻译") }
        static var currentEngine: String { text("Current translation engine", "当前翻译引擎") }
        static func using(_ engine: String) -> String {
            text("Using \(engine). Click to switch.", "当前使用 \(engine)，点击切换。")
        }
        static func lookup(_ word: String) -> String { text("Look up “\(word)”", "查询“\(word)”") }
        static var sourceLanguage: String { text("Source language", "原文语言") }
        static var targetLanguage: String { text("Target language", "译文语言") }
        static var recent: String { text("Recent", "最近使用") }
        static var copied: String { text("Copied", "已复制") }
        static var noText: String { text("No text found here", "这里没识别到文字") }
        static func noTextHint(_ key: String) -> String {
            text("Point at a word or select text, then press \(key). For images, drag to capture.", "指向单词或选中文字，再按 \(key)。图片里的字可以框选。")
        }
        static func fellBack(to engine: String, reason: String) -> String { text("Switched to \(engine) — \(reason)", "已切换到 \(engine)。\(reason)") }
        static var close: String { text("Close", "关闭") }
        static var retry: String { text("Try Again", "重试") }
        static var retranslate: String { text("Retranslate", "重新翻译") }
        static var selectionFloatAction: String { text("Translate", "翻译") }
        static var selectionFloatTooltip: String { text("Translate selection with Glossa", "用 Glossa 翻译所选文字") }
        static var readSelection: String { text("Read Selection Aloud", "朗读选中内容") }
        static var stopReading: String { text("Stop Reading", "停止朗读") }
        static var slowSpeech: String { text("Slow shadowing (0.75×)", "慢速跟读（0.75×）") }
        static var normalSpeech: String { text("Normal speed (1.0×)", "常速朗读（1.0×）") }
        static var speechFellBack: String { text("Cloud speech unavailable — playing on device.", "云端朗读暂不可用，已改用本机朗读。") }
    }

    enum Errors {
        static func permissionMissing(_ permission: Permission) -> String {
            text("Allow Glossa to use \(name(of: permission)) so it can read text on screen.", "请允许 Glossa 使用“\(name(of: permission))”读取屏幕文字。")
        }
        static func openPermission(_ permission: Permission) -> String { text("Open \(name(of: permission)) Settings", "打开\(name(of: permission))设置") }
        static func languagePackMissing(_ pair: String) -> String {
            text("Download the Apple Translation language pack for \(pair) first.", "请先下载 \(pair) 的 Apple 翻译语言包。")
        }
        static var downloadLanguagePacks: String { text("Download Language Packs", "下载语言包") }
        static func engineNotSetUp(_ detail: String) -> String { text("This engine isn’t ready yet. \(detail)", "请先登录或检查翻译引擎的设置。") }
        static var openEngineSettings: String { text("Open Engine Settings", "设置翻译引擎") }
        static var unauthorized: String { text("Your sign-in expired or the API key isn’t valid. Check your engine settings.", "登录已过期或密钥无效。请检查引擎设置。") }
        static var rateLimited: String { text("Too many requests. Wait a moment and try again.", "请求过于频繁，请稍后再试。") }
        static var timeout: String { text("Engine timed out.", "引擎响应超时。") }
        static func network(_ detail: String) -> String { text("Network error: \(detail)", "网络连接失败，请重试或切换到本机翻译。") }
        static func unsupported(_ language: String) -> String {
            if chinese { return "这个引擎不支持这组语言。请改选原文语言，或换个引擎。" }
            if language.hasPrefix("Apple Translation does not support ") { return language + ". Choose another language or engine." }
            return "This engine doesn't support \(language). Try another language or engine."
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
            case .gemini: "Gemini"
            }
        }
    }

    enum Image {
        static var resume: String { text("Resume Translation", "继续翻译") }
        static var clipboardEmpty: String { text("There’s no image on your clipboard. Copy an image first.", "剪贴板里没有图片，先复制一张再试。") }
        static var noCapture: String { text("No screenshot to reopen", "没有可打开的截图") }
        static var firstCapture: String {
            text("Select and copy text without translating. Only your latest screenshot stays in memory.",
                 "截图选词不会自动翻译，内存里只保留最近一张截图。")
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
            text("Select text on either side and press ⌘C to copy. Select text on the left and press \(key) to translate it.", "两边都可以选中文字后按 ⌘C 复制。选中左侧原文，按 \(key) 翻译。")
        }
        static var noTextHint: String { text("No text found. Press ⌘V to paste a clearer image, or take another screenshot.", "没识别出文字。可以按 ⌘V 粘贴更清晰的图，或重新截图。") }
        static var saveFailed: String { text("Couldn’t save the image. Choose another folder and try again.", "图片保存失败，请换个位置重试。") }
        static var copyAvailable: String { text("Copy Finished Text", "复制已译部分") }
        static var retryFailed: String { text("Retry Failed", "只重试失败段落") }
        static func failed(_ count: Int, of total: Int) -> String { text("\(count) of \(total) failed.", "共 \(total) 段，\(count) 段失败。") }
        static var readFailed: String { text("Couldn’t read this image. Try again or paste a clearer image.", "图片读取失败。请重试或粘贴更清晰的图片。") }
        static var analyzing: String { text("Reading text in the image…", "正在识别文字…") }
        static var starting: String { text("Recognizing text for the first time. You can still copy the image now.", "第一次识别会久一点。你可以先复制原图。") }
        static var zoomIn: String { text("Zoom In", "放大") }
        static var zoomOut: String { text("Zoom Out", "缩小") }
        static var fit: String { text("Fit to Window", "适应窗口") }
        static var originalNotSelectable: String { text("Turn off Show Original to select text in the translation.", "现在显示的是原图，切回译图就能选中译文。") }
        static var regionHint: String { text("Space to move    ⌥ to magnify    Arrows to adjust    Esc to cancel", "空格移动    ⌥ 放大    方向键微调    Esc 取消") }
        static var regionShort: String { text("Drag to capture · Esc to cancel", "拖动截图 · Esc 取消") }
        static func regionSize(width: Int, height: Int) -> String { "\(width) × \(height) px" }
        static var captureFailed: String { text("Couldn’t capture the screen. Drag to select an area again.", "截屏失败，请重新拖动框选。") }
        static var showOriginal: String { text("Show Original", "显示原图") }
        static var saveImage: String { text("Save Translation…", "保存译图…") }
        static var saving: String { text("Saving…", "正在保存…") }
        static var finishing: String { text("Placing translations on the image…", "正在排版译图…") }
        static var paintFailed: String { text("Couldn’t create the translated image. You can still copy the translation.", "没能生成译图，但你还可以复制译文。") }
        static var saveFileName: String { text("Glossa Translation.png", "Glossa 译图.png") }
        static func translatingBlocks(done: Int, of total: Int) -> String { text("Translating… \(done) of \(total) paragraphs", "正在翻译 \(done) / \(total) 段") }
        static func translatedBlocks(_ count: Int) -> String { chinese ? "已翻译 \(count) 段" : (count == 1 ? "Translated 1 paragraph" : "Translated \(count) paragraphs") }
        static var switchEngine: String { text("Translation engine", "切换翻译引擎") }
        static var switchModel: String { text("Model", "切换模型") }
        static var moreModels: String { text("More models in Settings…", "在设置中配置更多模型…") }
        static var needsSetup: String { text("Needs setup", "待配置") }
        static var defaultBadge: String { text("Default", "默认") }
        static var visionAssist: String { text("AI Vision", "AI 看图") }
        static var visionAssistTooltip: String { text("Send the image with OCR regions to the selected AI model to fix recognition errors and translate. Turn off to send recognized text only.", "将原图与 OCR 区域发给所选 AI 模型，结合画面纠错并翻译；关闭后仅发送识别出的文字。") }
        static func visionReading(_ engine: String) -> String { text("Reading image with \(engine)…", "正在用 \(engine) 看图翻译…") }
        static var coveredNote: String { text("Part of this image is covered, so only the visible text was translated.", "图片有遮盖，只翻译了露出来的文字。") }
        static func visionFallbackNote(_ engine: String) -> String { text("\(engine) couldn’t read this image directly; translated recognized text instead.", "\(engine) 暂不支持直接读图，已改用识别文字翻译。") }
    }

    enum Settings {
        static var windowTitle: String { text("Glossa Settings", "Glossa 设置") }
        static var general: String { text("General", "通用") }
        static var engines: String { text("Engines", "翻译引擎") }
        static var privacy: String { text("Privacy", "隐私") }
        static var triggerKey: String { text("Point or select", "指向或选中翻译") }
        static var triggerKeyHelp: String { text("Point at a word or select text to translate.", "指向单词，或先选中一段文字。") }
        static var printableKeyHelp: String { text("This key only works outside text fields so you can keep typing.", "打字时这个键不会触发翻译。") }
        static var duplicateKey: String { text("That shortcut is already in use. Pick another one.", "这个快捷键已被占用，换一个试试。") }
        static var cancelRecording: String { text("Press Delete to clear, or Esc to cancel.", "按 Delete 清除，按 Esc 取消。") }
        static var imageKeyHelp: String { text("Drag to select an area. Press Esc to cancel.", "拖动框选，松开后翻译整图。按 Esc 取消。") }
        static var anywhereKey: String { text("Point or select · second shortcut", "指向或选中翻译 · 第二个快捷键") }
        static var addLookupKey: String { text("Add a second lookup shortcut", "添加第二个取词快捷键") }
        static var inputKey: String { text("Type to translate", "输入翻译") }
        static var writingEngine: String { text("Engine for in-place English", "原地换英文的引擎") }
        static var writingEngineHelp: String { text("AI engines understand instructions better. Apple Translation is faster.", "AI 引擎更懂需求描述，Apple 翻译更快。") }
        static var sameAsDefault: String { text("Same as default", "跟随默认引擎") }
        static var replaceKey: String { text("Replace with translation", "原地换成英文") }
        static var replaceKeyHelp: String { text("Turn Chinese into English in any app’s text field. Press again to go back.", "把输入框里的中文换成英文，再按一次换回。") }
        static var inputKeyHelp: String { text("Type or paste on the left. Read the translation on the right.", "左侧输入或粘贴，右侧查看译文。") }
        static var imageKey: String { text("Capture and translate", "截图翻译") }
        static var recordPrompt: String { text("Press keys…", "按下快捷键…") }
        static var launchAtLogin: String { text("Launch at login", "登录时启动") }
        static var preferredEngine: String { text("Default engine", "默认引擎") }
        static var status: String { text("Status", "状态") }
        static var configured: String { text("Configured", "已配置") }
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
        static var modelPlaceholder: String { text("Provider’s fastest model", "服务商的默认快速模型") }
        static var keyPlaceholder: String { text("Paste key", "粘贴密钥") }
        static var save: String { text("Save", "保存") }
        static var saved: String { text("Saved", "已保存") }
        static var remove: String { text("Remove", "移除") }
        static var confirmRemoval: String { text("Remove this saved key from your Mac?", "要从这台 Mac 移除已保存的密钥吗？") }
        static var removeKey: String { text("Remove Key", "移除密钥") }
        static var keyStored: String { text("A key is saved on this Mac.", "密钥已保存在这台 Mac 上。") }
        static var privacyNote: String { text("Apple Translation runs on this Mac. Remote engines receive the text you translate, plus the scaled image when AI Vision is turned on for Image Translate. Supported builds check for updates independently, and Glossa collects no analytics.", "Apple 翻译在本机运行。选在线引擎时，仅发送你要翻译的文字；图片翻译开启 AI 看图时，会一并发送缩放后的图片（可随时关闭）。支持更新的版本独立检查更新，Glossa 不收集使用数据。") }
        static var secretNote: String { text("API keys and sign-in tokens are saved in a file only your macOS account can read.", "密钥和登录令牌仅保存在当前账户可读的文件中。") }
        static var reuse: String { text("Reuse recent translations", "复用近期译文") }
        static var reuseDetail: String { text("Keeps up to 128 translations for 2 minutes. With screenshot retention on, one hover crop stays in memory for 2 seconds for faster nearby lookups. Turning this off clears both.", "最多缓存 128 条译文，保留 2 分钟。开启截图保留时，取词区域会在内存中保留 2 秒。关闭后立即清空。") }
        static var accountFailed: String { text("Couldn’t update your sign-in status. Check your network and try again.", "无法更新登录状态，请检查网络后重试。") }
        static var keyFailed: String { text("Couldn’t save this key. Make sure Glossa can write files and try again.", "密钥保存失败，请确认 Glossa 有写入权限后重试。") }
        static var working: String { text("Working…", "处理中…") }
        static var removed: String { text("Key removed", "已移除密钥") }
        static var geminiNote: String { text("With a free-tier Gemini API key, Google may use your requests to improve its products.", "使用免费版 Gemini 密钥时，Google 可能会用你的请求改进产品。") }
        static var openSetUp: String { text("Open Setup…", "打开引导…") }
        static var setUpRow: String { text("Permissions and language packs", "权限与语言包") }
        static var modelTierFastest: String { text("Fastest", "最快") }
        static var modelTierFastestDefault: String { text("Fastest · Default", "最快 · 默认") }
        static var modelTierBalanced: String { text("Balanced", "均衡") }
        static var modelTierAccurate: String { text("Accurate", "精准") }
        static var modelTierLightweight: String { text("Lightweight", "轻量") }
        static var modelAutoFastest: String { text("Auto (Fastest)", "自动（最快）") }
        static var modelCustomOption: String { text("Custom…", "自定义…") }
        static var customModelPlaceholder: String { text("Enter model ID", "输入模型 ID") }
        static var refreshModels: String { text("Refresh", "刷新模型") }
        static var refreshingModels: String { text("Refreshing…", "拉取中…") }
        static var providerPreset: String { text("Provider", "服务商") }
        static var providerCustom: String { text("Custom", "自定义") }
        static func modelsLoadedCount(_ count: Int) -> String { text("Loaded \(count) models from account.", "已拉取 \(count) 个可用模型。") }
        static var modelsFetchEmpty: String { text("No compatible text models found. Using presets.", "未发现可用文本模型，已保留预设列表。") }
        static var modelsFetchFailed: String { text("Couldn’t fetch models. Presets and custom model IDs still work.", "拉取模型失败，仍可使用预设或手动输入模型 ID。") }
        static var modelsFetchNeedsConfig: String { text("Save your key or sign in first to fetch models.", "请先保存密钥或登录，再拉取可用模型。") }
        static var selectionFloat: String { text("Show translate button after selecting text", "划词后显示翻译浮标") }
        static var selectionFloatHelp: String { text("Show a small Glossa button near your pointer after selecting text in Chrome or other apps.", "在 Chrome 或其他软件里用鼠标选中文字后，在光标旁显示浮标，点击即可翻译。") }
        static var speechSpeed: String { text("Playback speed", "朗读语速") }
        static var speechNormalSpeed: String { text("1.0× Normal", "1.0× 常速") }
        static var speechSlowSpeed: String { text("0.75× Slow shadowing", "0.75× 慢速跟读") }
        static var speechOfflinePacks: String { text("Offline neural voices", "离线神经语音包") }
        static var speechDefaultPack: String { text("Bilingual Fast Pack · Matcha zh-en (133 MB)", "默认中英轻量包 · Matcha zh-en（133 MB）") }
        static var speechDefaultPackDetail: String { text("25 ms first-audio latency, natural Chinese & English code-switching, runs completely offline.", "约 25 毫秒出声，支持中英混排自然朗读，完全本机离线运行。") }
        static var speechHighFidelityPack: String { text("High-Fidelity Pack · Kokoro v1.0 (350 MB)", "高质感进阶语音包 · Kokoro v1.0（350 MB）") }
        static var speechHighFidelityPackDetail: String { text("Studio-grade English (US/UK) and Chinese multi-speaker voices including af_heart, bf_emma, and zf_xiaoxiao.", "提供美音、英音与中文多音色（含 af_heart、bf_emma、zf_xiaoxiao），英文准确度极高。") }
        static var speechLanguagePacks: String { text("Additional language packs (Piper)", "按需扩展语种包（Piper）") }
        static var speechCloudSection: String { text("Cloud Read Aloud (Optional)", "云端朗读（可选）") }
        static var speechCloudToggle: String { text("Enable cloud speech synthesis", "启用云端神经朗读") }
        static var speechCloudDisclosure: String { text("Off by default. When enabled, text you read aloud is sent to your chosen cloud provider using your saved key. Audio stays in memory and is never written to disk.", "默认关闭（纯离线）。开启后，仅在你点击朗读时把文字发给你选定的云端服务商（复用已有密钥）；音频仅留内存，绝不落盘。") }
        static var speechCloudProvider: String { text("Cloud provider", "云端服务商") }
        static var speechFallbackNote: String { text("When no offline neural pack is downloaded, Glossa silently uses your system’s built-in voice.", "未下载离线神经语音包时，Glossa 会静默使用系统内置语音。") }
    }

    enum Onboarding {
        static var windowTitle: String { text("Glossa Setup Guide", "Glossa 使用指南") }
        static var heading: String { text("Welcome to Glossa", "欢迎使用 Glossa") }
        static func intro(trigger: String, image: String) -> String {
            text("Point at a word or select text and press \(trigger). Press \(image) to capture an area. Select part of a result and press ⌘C to copy it.", "指向或选中后按 \(trigger)，截图按 \(image)。")
        }
        static var packReady: String { text("Ready for offline translation on this Mac.", "已准备好在本机离线翻译。") }
        static var packUnsupported: String { text("Apple Translation doesn’t support this language pair. Choose another engine.", "Apple 翻译不支持这组语言，换个引擎试试。") }
        static var packFailed: String { text("Couldn’t install the language pack. Check your internet connection and try again.", "语言包没装上，检查网络后再试一次。") }
        static var installing: String { text("Preparing download…", "正在准备下载…") }
        static var permissions: String { text("Permissions", "系统权限") }
        static var accessibilityDetail: String { text("Needed for global shortcuts, hovering, and selected text. You can still use the menu bar without it.", "用于全局快捷键、指向取词和划词。不授权也能用菜单栏。") }
        static var screenRecordingDetail: String { text("Needed for screenshots and words under the pointer in images. Pasted images don’t need this permission.", "截图和指向图片取词需要这个权限。粘贴图片不用授权。") }
        static var granted: String { text("Granted", "已允许") }
        static var grant: String { text("Allow…", "去授权…") }
        static var openSettings: String { text("Open Settings", "打开系统设置") }
        static var languagePacks: String { text("Apple Language Packs", "离线翻译") }
        static func languagePacksDetail(_ pair: String) -> String {
            text("Apple Translation runs on your Mac. Download \(pair) to translate offline.", "Apple 翻译在本机运行。下载 \(pair) 语言包就能离线翻译。")
        }
        static var download: String { text("Download…", "下载…") }
        static var installed: String { text("Installed", "已安装") }
        static var notInstalled: String { text("Not installed", "未安装") }
        static var aiEngine: String { text("AI Engine (Optional)", "其他引擎") }
        static var aiEngineRow: String { text("Translate with your own AI", "连接自己的翻译服务") }
        static var aiEngineReadyDetail: String { text("Choose your default engine in Settings.", "在设置中选择默认翻译引擎。") }
        static var engineSettings: String { text("Engine Settings…", "管理引擎…") }
        static func aiEngineReady(_ names: [String]) -> String {
            if chinese { return names.joined(separator: "、") + " 已配置" }
            let list = names.count <= 1 ? names.joined() : names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
            return names.count > 1 ? "\(list) are configured" : "\(list) is configured"
        }
        static var aiEngineDetail: String { text("Use ChatGPT, Claude Code, Gemini, or an OpenAI-compatible API.", "可选 ChatGPT、Claude Code、Gemini 或兼容 OpenAI 的自定义 API。") }
        static var setUpEngine: String { text("Set Up an AI Engine…", "连接引擎…") }
        static var done: String { text("Done", "完成") }
    }
}
