# Glossa Mac 重新翻译

目标设计快照，写于 2026-12-18，不随代码更新。与代码冲突时以代码为准，并报告不一致。

## 组件

| 名称 | 类型 | 职责 | 代码路径 |
| --- | --- | --- | --- |
| 文字结果 | SwiftUI 视图 | 查词、输入或图片选词有结果后，提供重新翻译按钮。 | [PopoverView.swift](../../Sources/Glossa/PopoverView.swift)、[TextComposer.swift](../../Sources/Glossa/TextComposer.swift) |
| 文字翻译 | 窗口状态 | 沿用当前原文、语言和所选引擎，忽略翻译期间的重复操作。 | [TranslationController.swift](../../Sources/Glossa/TranslationController.swift)、[PopoverModel.swift](../../Sources/Glossa/PopoverModel.swift) |
| 图片对照窗口 | SwiftUI 视图 | 提供整图和单段重译，覆盖手改译文前询问用户。 | [ImageWindowView.swift](../../Sources/Glossa/ImageWindowView.swift)、[ImageTranscript.swift](../../Sources/Glossa/ImageTranscript.swift) |
| 图片翻译 | 窗口状态 | 从校正后的原文选取待翻译段落，保留其余段落和原图。 | [ImageTranslation.swift](../../Sources/Glossa/ImageTranslation.swift) |
| 翻译请求 | 核心逻辑 | 处理单次、批量翻译和允许的备用引擎。 | [Translator.swift](../../Sources/GlossaCore/Translator.swift)、[ParagraphBatch.swift](../../Sources/GlossaCore/ParagraphBatch.swift) |
| 本机内存 | 结果缓存 | 短时保存符合复用条件的完整结果。 | [TranslationCache.swift](../../Sources/GlossaCore/TranslationCache.swift) |
| 所选引擎 | 翻译服务 | 依照每种引擎的约定翻译所选文字。 | [TranslationEngine.swift](../../Sources/GlossaCore/TranslationEngine.swift) |

## 关系

| 起点 | 终点 | 动作 | 协议或数据 |
| --- | --- | --- | --- |
| 文字结果 | 文字翻译 | 点击重新翻译，或输入未变时按回车。 | `PopoverAction.retry` |
| 图片对照窗口 | 图片翻译 | 重译整图或指定段落，默认保留手改译文。 | `paragraph` 与 `replacingEdits` |
| 文字翻译 | 翻译请求 | 跳过窗口的缓存读取，用当前原文发起新请求。 | `TranslationRequest` |
| 图片翻译 | 翻译请求 | 合并相同的待译段落，跳过编号等无需翻译的内容。 | `TranslationRequest` 数组 |
| 翻译请求 | 本机内存 | 重译时不读取旧结果，启用复用后只写入主引擎的完整译文。 | `bypassCacheReads` |
| 翻译请求 | 所选引擎 | 普通请求未命中缓存或用户主动重译时，按既有引擎策略发送文字。 | `TranslationEngine` 与 `ParagraphBatchEngine` |
