# Glossa 的引擎选择与主题

目标设计快照，写于 2026-12-14，不随代码更新。与代码冲突时以代码为准，并报告不一致。

## 组件

| 名称 | 类型 | 职责 | 代码路径 |
|---|---|---|---|
| 偏好设置 | 本机存储 | 保存主题和默认引擎，短暂记录引擎可用状态 | [SettingsStore](../../Sources/Glossa/SettingsStore.swift) |
| 主题选择 | 界面 | 显示三套配色并跟随系统外观 | [ThemePicker](../../Sources/Glossa/ThemePicker.swift)、[Theme](../../Sources/Glossa/Theme.swift) |
| 翻译控制器 | 应用逻辑 | 区分单次与默认引擎，设置等待及切换规则 | [TranslationController](../../Sources/Glossa/TranslationController.swift) |
| 取词浮窗 | 界面 | 区分单词和句子，提供手动切换 | [PopoverModel](../../Sources/Glossa/PopoverModel.swift)、[PopoverView](../../Sources/Glossa/PopoverView.swift) |
| 截图翻译 | 应用逻辑 | 按原文段落保留本次引擎和翻译模式 | [ImageTranslation](../../Sources/Glossa/ImageTranslation.swift) |
| 翻译请求 | 核心逻辑 | 限制首段等待时间，区分查词与整段翻译缓存 | [Translator](../../Sources/GlossaCore/Translator.swift)、[TranslationCache](../../Sources/GlossaCore/TranslationCache.swift) |
| ChatGPT | 外部服务适配 | 根据请求选择释义或翻译指令，读取流式响应 | [ChatGPTEngine](../../Sources/GlossaEngines/ChatGPTEngine.swift)、[HTTP](../../Sources/GlossaEngines/HTTP.swift) |
| 语言包管理 | 系统设置入口 | 检查中英双向离线能力，交给系统管理下载和移除 | [AppleLanguagePacks](../../Sources/Glossa/AppleLanguagePacks.swift)、[EngineSettingsView](../../Sources/Glossa/EngineSettingsView.swift) |

## 关系

| 起点 | 终点 | 动作 | 协议或数据 |
|---|---|---|---|
| 引擎状态检查 | 偏好设置 | 更新可用列表，保留默认值 | `EngineStatus` |
| 用户 | 偏好设置 | 选择默认引擎或主题 | `EngineKind`、`ColorTheme` |
| 偏好设置 | 已打开的窗口 | 同步主题，保留选区和翻译 | `Theme.current`、窗口背景色 |
| 取词浮窗 | 翻译控制器 | 指定本次引擎，标记单词释义 | `TranslationRequest.isTermLookup` |
| 截图翻译 | 翻译控制器 | 使用本次选定的引擎翻译整段 | `TranslationRequest` |
| 翻译控制器 | 翻译请求 | 对 ChatGPT 关闭本地预览和自动切换，最多等首段 30 秒 | `fallback = nil` |
| 翻译请求 | ChatGPT | 发送用户指定的文字，按模式分别复用结果 | `TranslationRequest` |
| 取词浮窗 | 翻译控制器 | 等待 1.5 秒或失败后，用户可主动改用可用的 Apple 翻译 | `pickEngine(.apple)` |
| 语言包管理 | 系统设置 | 打开「翻译语言」，由用户确认下载或移除 | `NSWorkspace` |
| 返回设置窗口 | 语言包管理 | 重新检查中英双向安装状态 | `AppleTranslationEngine.status()` |
