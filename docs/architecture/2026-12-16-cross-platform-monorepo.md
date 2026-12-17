# Glossa 跨平台单仓与共享契约架构

目标设计快照，写于 2026-12-16，不随代码更新；与代码冲突时以代码为准，并报告不一致

## 组件

| 名称 | 类型 | 职责 | 代码路径 |
| --- | --- | --- | --- |
| L1 共享声明契约 | JSON 数据源 | 统一定义三套主题色板与高对比度色值、中英双语文案模板、提示词与防注入规则、缓存与超时常量。 | [theme.json](../../shared/tokens/theme.json)、[common.json](../../shared/strings/common.json)、[macos.json](../../shared/strings/macos.json)、[windows.json](../../shared/strings/windows.json)、[prompts.json](../../shared/engines/prompts.json)、[defaults.json](../../shared/engines/defaults.json) |
| 契约代码生成器与一致性校验器 | Python 标准库脚本 | 从 L1 JSON 确定性生成 Windows C# 强类型契约与 macOS Swift 参考产物，并静态校验与 macOS 源码 100% 对齐。 | [generate.py](../../shared/scripts/generate.py)、[check_macos_parity.py](../../shared/scripts/check_macos_parity.py) |
| L2 跨平台一致性向量与异步账本 | JSON 测试套件 | 提供 SSE 流解析、语种路由、句子定位、UTF-8 字节缓存、快捷键升级与 HTTP 错误映射向量，以及跨端异步待办账本。 | [shared/conformance/](../../shared/conformance/)、[conformance-pending.json](../../windows/conformance-pending.json) |
| macOS 核心与翻译引擎 | Swift 模块 (`GlossaCore` / `GlossaEngines`) | 实现纯领域逻辑、Apple Translation 本机翻译及在线引擎流式请求，秘密存于 0600 权限文件。 | [Sources/GlossaCore/](../../Sources/GlossaCore/)、[Sources/GlossaEngines/](../../Sources/GlossaEngines/) |
| macOS 屏幕捕获与界面宿主 | Swift 模块 (`GlossaCapture` / `Glossa`) | 通过 `AXUIElement`、`CGEventTap`、Vision OCR 与 AppKit/SwiftUI 提供菜单栏常驻、不抢焦点浮窗、截图工作台与 Sparkle 更新。 | [Sources/GlossaCapture/](../../Sources/GlossaCapture/)、[Sources/Glossa/](../../Sources/Glossa/) |
| Windows 生成契约与领域核心 | .NET 10 类库 (`Glossa.Core`) | 承载生成的 `ThemeTokens`、`UIStrings`、`EngineDefaults` 以及语种判定、句子切分、字节级缓存、批处理与回退编排。 | [windows/src/Glossa.Core/](../../windows/src/Glossa.Core/)、[windows/src/Glossa.Core/Generated/](../../windows/src/Glossa.Core/Generated/) |
| Windows 翻译引擎与凭据存储 | .NET 10 类库 (`Glossa.Engines`) | 实现 DPAPI 当前用户加密存储、无重定向 `SafeHttp`、字节级 `SseParser`、量化 MarianMT / Opus-MT ONNX 离线神经翻译（纯 C# SentencePiece Unigram + ONNX Runtime Beam-2）及 ChatGPT / Claude Code / Gemini / Google Cloud / 自定义 API 适配器。 | [windows/src/Glossa.Engines/](../../windows/src/Glossa.Engines/) |
| Windows 键盘钩子与屏幕识别 | .NET 10 类库 (`Glossa.Capture`) | 通过 `WH_KEYBOARD_LL` 配合异步焦点缓存、UIPI 提权检测、UIA 选区/悬停读取、`ExcludeClipboardContentFromMonitorProcessing` 无损剪贴板、`PerMonitorV2` 捕获、官方 PaddlePaddle PP-OCRv5 Mobile ONNX + WinRT OCR 回退与本机语音合成提供原生捕获。 | [windows/src/Glossa.Capture/](../../windows/src/Glossa.Capture/) |
| Windows 系统托盘与桌面界面 | .NET 10 WPF 应用 (`Glossa.App`) | 组装托盘菜单、`WS_EX_NOACTIVATE` 结果浮窗、定格屏幕框选、图片翻译工作台、设置与新手引导、Velopack + Ed25519 更新校验及 `--preview` / `--snapshot` 渲染入口。 | [windows/src/Glossa.App/](../../windows/src/Glossa.App/)、[windows/scripts/](../../windows/scripts/) |
| 路径隔离 CI 与解耦发布流水线 | GitHub Actions 工作流 | 按变更路径分别触发 `ubuntu-latest` 契约门禁、`macos-26` Swift 构建和 `windows-latest` .NET 10 构建；按 `v*` 与 `win-v*` 标签独立发布双端安装包。 | [ci-shared.yml](../../.github/workflows/ci-shared.yml)、[ci.yml](../../.github/workflows/ci.yml)、[ci-windows.yml](../../.github/workflows/ci-windows.yml)、[release.yml](../../.github/workflows/release.yml)、[release-windows.yml](../../.github/workflows/release-windows.yml) |

## 关系

| 起点 | 终点 | 动作 | 协议或数据 |
| --- | --- | --- | --- |
| L1 共享声明契约 | 契约代码生成器与一致性校验器 | 输入主题色板、双语文案及引擎默认参数。 | UTF-8 JSON (`shared/{tokens,strings,engines}/*.json`) |
| 契约代码生成器与一致性校验器 | Windows 生成契约与领域核心 | 生成零外部依赖的强类型 C# 静态契约源码。 | `Glossa.Core.Generated` (`ThemeTokens.g.cs`、`UIStrings.g.cs`、`EngineDefaults.g.cs`) |
| 契约代码生成器与一致性校验器 | macOS 屏幕捕获与界面宿主 | 静态解析 Swift 源码并比对色值、文案与提示词常量，零侵入保证双端一致。 | Python AST/正则校验报告 (`check_macos_parity.py` → exit 0) |
| L2 跨平台一致性向量与异步账本 | Windows 生成契约与领域核心 | 驱动 xUnit 逐条执行语种、句子定位、缓存与快捷键迁移回归用例。 | `shared/conformance/*.json` + `windows/conformance-pending.json` |
| L2 跨平台一致性向量与异步账本 | Windows 翻译引擎与凭据存储 | 驱动 xUnit 校验字节级 SSE 解析、HTTP 状态码映射与端点安全规则。 | `sse-parser.json`、`http-errors.json` |
| Windows 键盘钩子与屏幕识别 | Windows 生成契约与领域核心 | 将捕获到的悬停句与焦点词范围、划词文本或 OCR 段落封装为领域模型。 | `SourceText`、`OcrParagraph`、`TriggerAction` |
| Windows 系统托盘与桌面界面 | Windows 键盘钩子与屏幕识别 | 订阅全局快捷键事件、调用定格屏幕框选、OCR 识别与本机语音朗读。 | `KeyboardHookMonitor`、`ScreenCaptureService`、`LocalOcrReader`、`ISpeechService` |
| Windows 系统托盘与桌面界面 | Windows 翻译引擎与凭据存储 | 通过 `Translator` 发起流式翻译、引擎试译或离线语言包状态查询，并读写加密密钥。 | `ITranslationEngine` (`IAsyncEnumerable<string>`)、`ISecretStore` (DPAPI) |
| Windows 翻译引擎与凭据存储 | Windows 生成契约与领域核心 | 读取共享系统提示词模板、缓存上限与超时阈值，抛出统一分类异常。 | `EngineDefaults`、`TranslationRequest`、`EngineException` |
| 路径隔离 CI 与解耦发布流水线 | 契约代码生成器与一致性校验器 | 在每次涉及 `shared/**` 的推送或 PR 上验证生成产物无漂移且 macOS 一致性通过。 | `python3 shared/scripts/generate.py --check`、`check_macos_parity.py` |
| 路径隔离 CI 与解耦发布流水线 | Windows 系统托盘与桌面界面 | 在 `windows-latest` 上编译测试 `.NET 10` 解决方案，并在 `win-v*` 标签触发时打包签名发布。 | `dotnet test`、Velopack 安装包、Portable ZIP、Ed25519 签名 |
