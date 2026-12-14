本文件为 2026-12-13 记录的目标设计快照，不随代码同步更新。若与实际代码不一致，以代码为准并报告差异。

## 从取词到复制

| 名称 | 类型 | 职责 | 代码路径 |
| --- | --- | --- | --- |
| 取词 | macOS 适配 | 先读取当前选区，其次读取指针附近文字，必要时回退到图像识别。 | `Sources/GlossaCapture/SelectionReader.swift`、`Sources/GlossaCapture/OCRPointerTextReader.swift` |
| 语种判断 | 领域逻辑 | 基于同一份候选文本推断原文语种与默认翻译方向，手动选择优先。 | `Sources/GlossaCore/Language.swift` |
| 翻译调度 | 领域逻辑 | 按用户设置调用翻译引擎，区分首段超时、空结果与主动取消。 | `Sources/GlossaCore/Translator.swift` |
| 短时缓存 | 内存 | 仅在当前配置一致时复用完整译文，受容量和过期时间限制。 | `Sources/GlossaCore/TranslationCache.swift`、`Sources/Glossa/SettingsStore.swift` |
| Apple 翻译 | 本机适配 | 选用本机已安装的语言包，按语种和策略复用翻译会话。 | `Sources/GlossaEngines/AppleTranslationEngine.swift` |
| 浮窗和图片窗口 | 界面 | 展示处理进度、错误信息与可选中文本，支持分别复制原文和译文。 | `Sources/Glossa/PopoverView.swift`、`Sources/Glossa/ImageWindow.swift` |

## 数据流

| 起点 | 终点 | 动作 | 数据或接口 |
| --- | --- | --- | --- |
| 取词 | 浮窗 | 传入选中文本或包含高亮词的句子 | `SourceText` |
| 菜单栏或浮窗 | 语种判断 | 用户主动提交输入或修改后的文本 | `TranslationController.submitText` |
| 浮窗和图片窗口 | 语种判断 | 识别文本语种，整张图片共用同一目标语言 | `TargetLanguageRule` |
| 图片窗口 | 翻译调度 | 去重合并相同段落，按原顺序回填结果，重试时保留已成功段落 | `TranslationRequest` |
| 浮窗 | 翻译调度 | 切换语种或引擎后丢弃旧请求的回调事件 | `TranslationEvent`、`generation` |
| 翻译调度 | 短时缓存 | 按原文、源语言、目标语言与主引擎查询，翻译完成后再写入 | `TranslationCache` |
| 翻译调度 | 所选引擎 | 未命中可用缓存时发起翻译请求 | `TranslationEngine.translate` |
| 翻译调度 | Apple 翻译 | 用户选择 Apple 引擎，或其他引擎失败、首段超时后调用。等待中英短文期间可提供预览，预览结果与正式译文分开展示 | `TranslationSession` |
| 窗口 | 系统剪贴板 | 用户按 ⌘C 复制选中内容，或点击按钮复制单侧全文 | `NSPasteboard` |
