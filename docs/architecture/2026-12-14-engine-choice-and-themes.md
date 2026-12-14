# Glossa 的引擎选择与主题

本文件为 2026-12-14 的目标设计快照，不随代码更新。若与代码冲突，以代码为准并上报差异。

## 组件

| 名称 | 类型 | 职责 | 代码路径 |
|---|---|---|---|
| 偏好设置 | 本机存储 | 持久化主题与默认引擎，临时缓存引擎可用状态 | [SettingsStore](../../Sources/Glossa/SettingsStore.swift) |
| 主题选择 | 界面 | 展示三套配色方案，并跟随系统外观切换 | [ThemePicker](../../Sources/Glossa/ThemePicker.swift)、[Theme](../../Sources/Glossa/Theme.swift) |
| 翻译控制器 | 应用逻辑 | 区分单次选定引擎与默认引擎，配置等待与切换策略 | [TranslationController](../../Sources/Glossa/TranslationController.swift) |
| 取词浮窗 | 界面 | 识别单词与句子输入，提供手动切换入口 | [PopoverModel](../../Sources/Glossa/PopoverModel.swift)、[PopoverView](../../Sources/Glossa/PopoverView.swift) |
| 截图翻译 | 应用逻辑 | 按原文段落维持本次选定的引擎与翻译模式 | [ImageTranslation](../../Sources/Glossa/ImageTranslation.swift) |
| 翻译请求 | 核心逻辑 | 控制首段响应超时，隔离查词与整段翻译的缓存 | [Translator](../../Sources/GlossaCore/Translator.swift)、[TranslationCache](../../Sources/GlossaCore/TranslationCache.swift) |
| ChatGPT | 外部服务适配 | 按请求类型选用释义或翻译指令，解析流式响应 | [ChatGPTEngine](../../Sources/GlossaEngines/ChatGPTEngine.swift)、[HTTP](../../Sources/GlossaEngines/HTTP.swift) |
| 语言包管理 | 系统设置入口 | 检测中英双向离线支持状态，由系统管理下载与移除 | [AppleLanguagePacks](../../Sources/Glossa/AppleLanguagePacks.swift)、[EngineSettingsView](../../Sources/Glossa/EngineSettingsView.swift) |

## 关系

| 起点 | 终点 | 动作 | 协议或数据 |
|---|---|---|---|
| 引擎状态检查 | 偏好设置 | 刷新可用引擎列表，保留当前默认设置 | `EngineStatus` |
| 用户 | 偏好设置 | 设定默认引擎或界面主题 | `EngineKind`、`ColorTheme` |
| 偏好设置 | 已打开的窗口 | 同步应用主题，维持当前选区与译文 | `Theme.current`、窗口背景色 |
| 取词浮窗 | 翻译控制器 | 指定本次使用的引擎，标记为单词释义模式 | `TranslationRequest.isTermLookup` |
| 截图翻译 | 翻译控制器 | 按本次选定的引擎执行整段翻译 | `TranslationRequest` |
| 翻译控制器 | 翻译请求 | 对 ChatGPT 禁用本地预览与自动回退，首段最多等待 30 秒 | `fallback = nil` |
| 翻译请求 | ChatGPT | 发送用户选定文本，按翻译模式分别复用缓存结果 | `TranslationRequest` |
| 取词浮窗 | 翻译控制器 | 等待 1.5 秒或请求失败后，允许用户手动切换至可用的 Apple 翻译 | `pickEngine(.apple)` |
| 语言包管理 | 系统设置 | 跳转至「翻译语言」界面，由用户确认下载或移除 | `NSWorkspace` |
| 返回设置窗口 | 语言包管理 | 重新检测中英双向语言包的安装状态 | `AppleTranslationEngine.status()` |
