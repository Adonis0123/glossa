# Windows 安装版的自动更新

目标设计快照，写于 2026-12-18，不随代码更新；与代码冲突时以代码为准，并报告不一致

## 组件

| 名称 | 类型 | 职责 | 代码路径 |
| --- | --- | --- | --- |
| Release Windows | 发布流程 | 从 Windows 标签构建、签名和发布，不更改 macOS 的 Latest 链接。 | [release-windows.yml](../../.github/workflows/release-windows.yml) |
| 打包脚本 | PowerShell | 将公钥写入应用，生成安装包、便携版和完整更新包。 | [pack.ps1](../../windows/scripts/pack.ps1) |
| 签名脚本 | Node.js | 核对密钥、包名、大小和摘要，签署原始清单并自验。 | [sign-update.mjs](../../windows/scripts/sign-update.mjs) |
| App | WPF 应用 | 管理进程生命周期，决定退出安装还是重启安装。 | [App.xaml.cs](../../windows/src/Glossa.App/App.xaml.cs) |
| 更新设置 | 视图模型 | 显示当前版本和进度，提供开关、重试和重启入口。 | [UpdatePanelViewModel.cs](../../windows/src/Glossa.App/ViewModels/UpdatePanelViewModel.cs) |
| AppUpdaterService | 应用服务 | 控制检查频率，一次只执行一项更新操作。 | [AppUpdaterService.cs](../../windows/src/Glossa.App/Services/Updates/AppUpdaterService.cs) |
| WindowsReleaseFeed | 网络服务 | 按 Windows 正式版标签读取清单和签名，限制下载大小及重定向。 | [WindowsReleaseFeed.cs](../../windows/src/Glossa.App/Services/Updates/WindowsReleaseFeed.cs) |
| UpdateSignatureVerifier | 验证器 | 用应用内的公钥验证清单。 | [UpdateSignatureVerifier.cs](../../windows/packaging/UpdateSignatureVerifier.cs) |
| WindowsUpdateInstaller | 安装服务 | 缓存已验证的包和签名清单，安装前复查并调用 Velopack。 | [WindowsUpdateInstaller.cs](../../windows/src/Glossa.App/Services/Updates/WindowsUpdateInstaller.cs) |

## 关系

| 起点 | 终点 | 动作 | 协议或数据 |
| --- | --- | --- | --- |
| Release Windows | 打包脚本 | 从同一份自包含程序生成三个包。 | 版本号、公钥 |
| Release Windows | 签名脚本 | 只在发布时提供私钥，发布前确认签名正确。 | Ed25519、releases.win.json.sig |
| App | AppUpdaterService | 启动 30 秒后检查，随后每 12 小时检查一次。关闭开关或退出即停止调度。 | AutomaticUpdates、CancellationToken |
| 更新设置 | AppUpdaterService | 手动检查、下载或重启，关窗不打断下载。 | WPF 数据绑定 |
| AppUpdaterService | WindowsReleaseFeed | 匿名查询正式版，下载比当前版本新的完整包。 | GitHub Releases、HTTPS |
| WindowsReleaseFeed | UpdateSignatureVerifier | 验证明文清单，限制版本、包名和包类型。 | 原始字节、签名、内置公钥 |
| WindowsUpdateInstaller | Velopack | 安装前复核清单和文件，传入指定包。退出时不重启，主动重启时启动新版。 | SHA-256、Update.exe |
