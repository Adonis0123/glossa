# Windows 从安装到首次离线翻译

目标设计快照，写于 2026-12-17，不随代码更新；与代码冲突时以代码为准，并报告不一致

## 组件

| 名称 | 类型 | 职责 | 代码路径 |
| --- | --- | --- | --- |
| Windows 打包脚本 | PowerShell | 从同一次自包含发布生成安装版、便携版和校验清单。 | [pack.ps1](../../windows/scripts/pack.ps1) |
| App | WPF 应用 | 决定启动入口，持有离线包状态，退出时取消下载。 | [App.xaml.cs](../../windows/src/Glossa.App/App.xaml.cs) |
| 使用指南 | 窗口 | 说明下载大小，在本机试译固定例句，提供免下载的车票练习。 | [OnboardingViewModel.cs](../../windows/src/Glossa.App/ViewModels/OnboardingViewModel.cs) |
| 引擎设置 | 窗口 | 用文字包状态判断本机翻译是否可用。 | [SettingsViewModel.cs](../../windows/src/Glossa.App/ViewModels/SettingsViewModel.cs) |
| OfflineSetupViewModel | 应用级状态 | 合并重复操作，记录进度、错误和两种能力的就绪状态。 | [OfflineSetupViewModel.cs](../../windows/src/Glossa.App/ViewModels/OfflineSetupViewModel.cs) |
| LiveOfflineModelCoordinator | 资源协调器 | 先准备文字翻译，再准备增强截图识字。 | [OfflineModelCoordinator.cs](../../windows/src/Glossa.App/Services/OfflineModelCoordinator.cs) |
| BergamotPackManager | 翻译资源 | 管理双向翻译模型，校验下载文件。 | [OnDeviceTranslationEngine.cs](../../windows/src/Glossa.Engines/OnDeviceTranslationEngine.cs) |
| RapidOcrModelManager | 识字资源 | 管理截图识字模型与字典。 | [LocalOcrReader.cs](../../windows/src/Glossa.Capture/LocalOcrReader.cs) |
| EngineTrialRunner | 引擎测试 | 只向指定引擎提交固定例句，绕过缓存和备用引擎。 | [EngineProviderAndTrialRunner.cs](../../windows/src/Glossa.Engines/EngineProviderAndTrialRunner.cs) |

## 关系

| 起点 | 终点 | 动作 | 协议或数据 |
| --- | --- | --- | --- |
| App | 两个窗口 | 传入同一份离线包状态和当前设置。 | OfflineSetupViewModel、Settings |
| 两个窗口 | OfflineSetupViewModel | 请求下载或取消，关窗时只解除订阅。 | WPF 数据绑定 |
| OfflineSetupViewModel | LiveOfflineModelCoordinator | 发起一次下载，忽略已结束任务的进度。 | IProgress、CancellationToken |
| LiveOfflineModelCoordinator | BergamotPackManager | 只在缺包时准备中英模型。 | HTTPS、SHA-256 |
| LiveOfflineModelCoordinator | RapidOcrModelManager | 文字包就绪后补齐识字资源。 | HTTPS、SHA-256 |
| LiveOfflineModelCoordinator | OfflineSetupViewModel | 分阶段报告就绪状态。 | OfflineModelReadiness |
| OfflineSetupViewModel | 两个窗口 | 通知进度变化，识字失败时保留文字翻译能力。 | INotifyPropertyChanged |
| 使用指南 | EngineTrialRunner | 用户点击试译后只选本机引擎。 | EngineDefaults.TestSentence、OnDevice |
