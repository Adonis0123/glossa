目标设计快照，写于 2026-12-13，不随代码更新。与代码冲突时以代码为准，并报告不一致。

## 从取词到复制

| 名称 | 类型 | 职责 | 代码路径 |
| --- | --- | --- | --- |
| 取词 | macOS 适配 | 优先读取选区，再读指针附近的文字，必要时使用图像识别。 | `Sources/GlossaCapture/SelectionReader.swift`、`Sources/GlossaCapture/OCRPointerTextReader.swift` |
| 语种判断 | 领域逻辑 | 从同一份候选推断原文语言和默认翻译方向，手选优先。 | `Sources/GlossaCore/Language.swift` |
| 翻译调度 | 领域逻辑 | 按用户选择调用引擎，区分首段超时、空结果和主动取消。 | `Sources/GlossaCore/Translator.swift` |
| 短时缓存 | 内存 | 仅在当前配置下复用完整结果，有容量和时间限制。 | `Sources/GlossaCore/TranslationCache.swift`、`Sources/Glossa/SettingsStore.swift` |
| Apple 翻译 | 本机适配 | 选择已安装的语言包，按语言和策略复用会话。 | `Sources/GlossaEngines/AppleTranslationEngine.swift` |
| 浮窗和图片窗口 | 界面 | 展示处理进度、错误和可选中的文字，分别提供原文和译文复制。 | `Sources/Glossa/PopoverView.swift`、`Sources/Glossa/ImageWindow.swift` |

## 数据流

| 起点 | 终点 | 动作 | 数据或接口 |
| --- | --- | --- | --- |
| 取词 | 浮窗 | 交付选区或带高亮词的句子 | `SourceText` |
| 菜单栏或浮窗 | 语种判断 | 用户主动提交输入或编辑的文字 | `TranslationController.submitText` |
| 浮窗和图片窗口 | 语种判断 | 识别语种，整张图片共用一个目标语言 | `TargetLanguageRule` |
| 图片窗口 | 翻译调度 | 合并相同段落，按原序放回结果，重试时保留成功段落 | `TranslationRequest` |
| 浮窗 | 翻译调度 | 切换语言或引擎后丢弃旧请求事件 | `TranslationEvent`、`generation` |
| 翻译调度 | 短时缓存 | 按原文、原语言、目标语言和主引擎查找，完成后才写入 | `TranslationCache` |
| 翻译调度 | 所选引擎 | 无可复用结果时请求翻译 | `TranslationEngine.translate` |
| 翻译调度 | Apple 翻译 | 用户选 Apple，或其他引擎失败、首段超时后使用。等待中英短文时可预览，预览与正式译文分开 | `TranslationSession` |
| 窗口 | 系统剪贴板 | 用户按 ⌘C 复制选区，或按按钮复制一侧全文 | `NSPasteboard` |
