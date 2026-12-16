# Glossa 整句朗读

目标设计快照，写于 2026-12-16，不随代码更新。与代码冲突时以代码为准，并报告不一致。

## 组件

| 名称 | 类型 | 职责 | 代码路径 |
| --- | --- | --- | --- |
| 朗读按钮 | SwiftUI 视图 | 在查词、截图翻译和输入窗口提供原文或译文朗读。 | [SpeechButton.swift](../../Sources/Glossa/SpeechButton.swift)、[PopoverView.swift](../../Sources/Glossa/PopoverView.swift)、[TextComposer.swift](../../Sources/Glossa/TextComposer.swift)、[ImageWindowView.swift](../../Sources/Glossa/ImageWindowView.swift) |
| 翻译控制器 | 窗口状态 | 通过 SpeechSource 提供当前一栏的完整文字和语言。截图按段落合并断行。内容改变或关闭时停止朗读。 | [TranslationController.swift](../../Sources/Glossa/TranslationController.swift)、[ImageTranslation.swift](../../Sources/Glossa/ImageTranslation.swift) |
| 朗读请求 | 值类型 | 保留全文。只给有明确过去时间的英语 read 添加兼容的发音标注。 | [SpeechPlayback.swift](../../Sources/Glossa/SpeechPlayback.swift)、[Languages.swift](../../Sources/Glossa/Languages.swift) |
| 共享朗读器 | 主线程服务 | 所有窗口共用一个播放位置，首次有可朗读的原文时，用固定短语静默预热一次。 | [AppEnvironment.swift](../../Sources/Glossa/AppEnvironment.swift)、[SpeechPlayback.swift](../../Sources/Glossa/SpeechPlayback.swift) |
| 声音设置 | SwiftUI 视图 | 按语言试听和选择声音，只保存声音标识。 | [SpeechSettings.swift](../../Sources/Glossa/SpeechSettings.swift)、[SettingsStore.swift](../../Sources/Glossa/SettingsStore.swift) |
| 声音列表 | 值类型 | 筛选本机常规 Apple 声音，按地区和音质选择。 | [SpeechVoice.swift](../../Sources/Glossa/SpeechVoice.swift) |
| 语音合成器 | macOS 服务 | 在本机合成和播放声音。 | AVFAudio 的 `AVSpeechSynthesizer` |

## 关系

| 起点 | 终点 | 动作 | 协议或数据 |
| --- | --- | --- | --- |
| 朗读按钮 | 翻译控制器 | 指定要听原文还是译文。 | `SpeechSide` |
| 翻译控制器 | 朗读请求 | 取原文、当前草稿或已完成的译文，保留标点和换行。 | `SpeechRequest` |
| 翻译控制器 | 共享朗读器 | 开始朗读或停止当前窗口的声音。 | 窗口标识、栏位、朗读请求 |
| 声音设置 | 共享朗读器 | 播放固定例句。切换语言、声音或离开设置时停止试听。 | SpeechRequest |
| 共享朗读器 | 声音列表 | 按语言取偏好。系统声音变化时刷新列表，缺失的偏好暂用自动选择。 | SpeechVoices |
| 共享朗读器 | 语音合成器 | 预热时丢弃所有音频。预热超时后换新合成器。播放时切换栏位会停止上一段。 | `AVSpeechUtterance` |
| 语音合成器 | 共享朗读器 | 报告开始、读完或取消，朗读器忽略旧请求的回调。 | `AVSpeechSynthesizerDelegate` |
| 共享朗读器 | 朗读按钮 | 显示当前栏的停止按钮或重试提示。 | Swift Observation |
