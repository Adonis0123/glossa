# Glossa 截图选词与应用更新

目标设计快照，写于 2026-12-14，不随代码更新。与代码冲突时以代码为准，并报告不一致。

截图选词和截图翻译共用一份图片。图片来源决定是否保留上次截图，使用目的决定是否启动翻译。此前的行为见[截图与翻译快照](2026-12-13-capture.md)。

## 组件

| 名称 | 类型 | 职责 | 代码路径 |
|---|---|---|---|
| 快捷键 | 配置与事件 | 区分默认、已清空和冲突按键。 | [设置](../../Sources/GlossaCore/Settings.swift)、[按键判断](../../Sources/GlossaCapture/TriggerDecision.swift) |
| 截图入口 | 应用控制器 | 处理菜单、快捷键、粘贴和示例。 | [AppDelegate](../../Sources/Glossa/AppDelegate.swift)、[ImageCaptureFlow](../../Sources/Glossa/ImageCaptureFlow.swift) |
| 框选 | 原生窗口 | 保存冻结画面、选区和当前用途。 | [RegionPicker](../../Sources/Glossa/RegionPicker.swift) |
| 图片工作区 | 内存状态 | 区分屏幕截图、剪贴板图片和演示样张。 | [ImageWorkspace](../../Sources/Glossa/ImageWorkspace.swift) |
| 图片文档 | 状态与任务 | 管理识别、选区、翻译与绘制的生命周期。 | [ImageTranslation](../../Sources/Glossa/ImageTranslation.swift) |
| 本机识别 | Vision | 返回行文字、行框与可用的词框。 | [VisionImageTextReader](../../Sources/GlossaCapture/VisionImageTextReader.swift)、[Capture](../../Sources/GlossaCore/Capture.swift) |
| 原图与文稿 | AppKit、SwiftUI | 把像素映射到字符范围，处理多行选择、复制和滚动。 | [SelectableTextLayer](../../Sources/Glossa/SelectableTextLayer.swift)、[ImageTranscript](../../Sources/Glossa/ImageTranscript.swift)、[TranscriptSelection](../../Sources/Glossa/TranscriptSelection.swift)、[ImageWindow](../../Sources/Glossa/ImageWindow.swift) |
| 翻译 | 语言判断与控制器 | 借用局部语言信息，限制提交内容和缓存复用范围。 | [ImageLanguage](../../Sources/GlossaCore/ImageLanguage.swift)、[TranslationController](../../Sources/Glossa/TranslationController.swift) |
| 使用指南 | 安装与授权 | 分开处理只读启动、免权限试用和按需授权。 | [LaunchContext](../../Sources/Glossa/LaunchContext.swift)、[OnboardingView](../../Sources/Glossa/OnboardingView.swift) |
| 软件更新 | Sparkle | 校验发布通道，提供检查、下载和安装设置。 | [Updater](../../Sources/Glossa/Updater.swift)、[UpdateSettings](../../Sources/Glossa/UpdateSettings.swift) |
| 发布 | 签名与分发 | 构建通用应用，验证安装映像和签名更新包。 | [工作流](../../.github/workflows/release.yml)、[生成更新清单](../../scripts/make-appcast.sh)、[核对清单](../../scripts/verify-update.swift) |

## 关系

| 起点 | 终点 | 动作 | 协议或数据 |
|---|---|---|---|
| 截图入口 | 框选 | `⇧F6` 进入选词，`F6` 进入翻译。拖动时 `Tab` 切换用途。 | `ImagePurpose` |
| 框选 | 图片工作区 | 仅在确认选区后交付裁剪像素。 | `CGImage`、`ImageOrigin.capture` |
| 粘贴或示例 | 图片工作区 | 打开图片，保留最近的屏幕截图。 | `clipboard`、`sample` |
| 图片工作区 | 系统剪贴板 | 截图翻译默认异步写原图。截图选词仅在用户开启后自动写全文。 | 本机剪贴板、`changeCount` |
| 图片文档 | 本机识别 | 复用同一份识别结果。小图等待超过 850 毫秒可启动中英识别，必要时在本机核对英文词界。 | 图片像素 |
| 本机识别 | 原图与文稿 | 用同一阅读顺序组装原文。原图和文字视图按字符位置保留选区。 | `RecognizedLine.Segment`、UTF-16 |
| 原图与文稿 | 系统剪贴板 | 按 `⌘C` 或回车复制。回车写入成功才关闭。 | 纯文本 |
| 原图与文稿 | 翻译 | 用户明确翻译选区后，只提交被选文字。 | `SourceText`、本机语言提示 |
| 图片文档 | 翻译 | 翻译整图时复用段落，局部更正仅重译对应段。 | 段落和请求编号 |
| 翻译 | 原图与文稿 | 换选区后丢弃旧任务结果，译文尽量避开原词。 | 任务代次和选区坐标 |
| 图片工作区 | 图片文档 | 按 `F7` 恢复已有文档。关闭保留选项或退出时清除。 | 最多一个内存引用 |
| 使用指南 | 截图入口 | 打开内置车票，无需读取屏幕。 | `SampleTicket` |
| 发布 | GitHub Releases | 同一版本附带安装映像、更新包、签名清单和校验和。 | DMG、ZIP、XML、SHA-256 |
| 软件更新 | GitHub Releases | 仅已配置的正式版向发布通道请求签名清单和更新包。 | HTTPS、EdDSA |
| 软件更新 | 已安装应用 | 验证来源与归档，按用户设置提示安装或退出时安装。 | Sparkle 2 |
