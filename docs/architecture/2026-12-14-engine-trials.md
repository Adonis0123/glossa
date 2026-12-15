# Glossa 的引擎试译与 Gemini

本文件为 2026-12-14 的目标设计快照，不随代码更新。若与代码冲突，以代码为准并上报差异。

## 组件

| 名称 | 类型 | 职责 | 代码路径 |
|---|---|---|---|
| 通用设置 | 界面 | 检查所选引擎是否已配置。缺少密钥时打开对应设置，保留原来的默认引擎 | [SettingsView](../../Sources/Glossa/SettingsView.swift) |
| 引擎设置 | 界面 | 显示本机配置、密钥输入、使用条件和试译入口 | [EngineSettingsView](../../Sources/Glossa/EngineSettingsView.swift) |
| 试译 | 单次任务 | 用同一句英文试译，记录首字与全文耗时。取消或切换设置时清除结果 | [EngineTrial](../../Sources/Glossa/EngineTrial.swift) |
| 引擎选择 | 服务 | 按用户选择提供引擎，检查本机所需的配置 | [EngineProvider](../../Sources/GlossaEngines/EngineProvider.swift) |
| 密钥存储 | 本机存储 | 分别保存 Gemini、Google Cloud、自定义 API 的密钥 | [FileSecretStore](../../Sources/GlossaEngines/FileSecretStore.swift) |
| 翻译控制器 | 应用服务 | 处理取词、输入和截图翻译。仅为 Google Cloud 提供本机预览和自动切换 | [TranslationController](../../Sources/Glossa/TranslationController.swift) |
| 翻译任务 | 核心逻辑 | 管理首字超时、取消、结果复用和备用引擎 | [Translator](../../Sources/GlossaCore/Translator.swift) |
| AI 翻译指令 | 共享规则 | 区分单词、原文和要求保留的数字及占位符 | [HTTP](../../Sources/GlossaEngines/HTTP.swift) |
| Gemini | 翻译引擎 | 发送独立请求，过滤思考内容、截断和拦截结果 | [GeminiEngine](../../Sources/GlossaEngines/GeminiEngine.swift) |
| 流式传输 | 网络 | 逐段读取文本，拒绝重定向，处理结束事件 | [HTTP](../../Sources/GlossaEngines/HTTP.swift) |
| Apple 翻译 | 本机引擎 | 复用翻译会话。符合条件的英文短句使用已安装的低延迟语言包 | [AppleTranslationEngine](../../Sources/GlossaEngines/AppleTranslationEngine.swift) |

## 调用关系

| 起点 | 终点 | 动作 | 协议或数据 |
|---|---|---|---|
| 通用设置 | 引擎选择 | 只检查配置，不发试译请求 | `EngineStatus` |
| 通用设置 | 引擎设置 | 缺少配置时跳到所选引擎 | `EngineKind` |
| 引擎设置 | 试译 | 点「试译」才开始，点「取消」停止 | 固定英文例句，目标为简体中文 |
| 试译 | 引擎选择 | 只创建指定引擎 | `EngineProviding` |
| 试译 | 翻译任务 | 不读缓存、不切换引擎。首字最多等待 15 秒 | `TranslationRequest`、`TranslationEvent` |
| 翻译控制器 | 翻译任务 | 四个 AI 引擎等待首字最多 30 秒。浮窗等到 1.5 秒时，可手动改用已就绪的 Apple 翻译 | `EngineKind.isAI` |
| 翻译任务 | AI 翻译指令 | 四个 AI 共用一套指令。单独查词可以解释词义，整段和截图按原文翻译 | `translationInstructions(for:)` |
| 翻译任务 | Gemini | 发送本次原文和翻译指令，截图只发送要翻译的文字 | `TranslationEngine` |
| Gemini | 密钥存储 | 只读取单独配置的 Gemini 密钥 | `SecretKey.geminiKey` |
| Gemini | 流式传输 | 调用 `streamGenerateContent`。只在收到正文及 `STOP` 后确认完成 | HTTPS 和服务器发送事件（SSE） |
| 翻译任务 | Apple 翻译 | 按源语言、目标语言和策略复用会话 | `TranslationSession` |

「已配置」只表示本机找到了所需配置。账号是否有权限、服务是否可达，需要等真实请求返回才能判断。试译不读取剪贴板，在线请求可能计入用量。接入方式和地区限制见[引擎接入决策](../adr/0002-engines-use-only-the-users-own-officially-permitted-access.md)。
