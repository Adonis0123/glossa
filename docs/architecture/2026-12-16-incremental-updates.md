# Glossa 社区版增量更新与安装

目标设计快照，写于 2026-12-16，不随代码更新。与代码冲突时以代码为准，并报告不一致。

## 组件

| 名称 | 类型 | 职责 | 代码路径 |
| --- | --- | --- | --- |
| 社区版打包 | 发布工具 | 验证上一版，准备当前签名包和校验清单。 | [prepare-release.py](../../scripts/prepare-release.py)、[共享工具配置](../../.agents/macos-app.json) |
| 补丁生成和验证 | Sparkle 工具 | 限定来源构建，验证补丁签名并还原应用。 | [make-appcast.sh](../../scripts/make-appcast.sh)、[verify-update.swift](../../scripts/verify-update.swift) |
| 发布草稿 | 发布工具 | 在获准上传时携带本次清单里的补丁。 | [release-community.sh](../../scripts/release-community.sh) |
| 更新服务 | Sparkle 2 | 校验更新来源，选择下载文件，执行安装。 | [Info.plist](../../Resources/Info.plist)、[Updater.swift](../../Sources/Glossa/Updater.swift) |
| 下载与安装进度 | Sparkle 用户界面 | 接收用户确认后的进度，管理取消和安装选择。 | [UpdateProgress.swift](../../Sources/Glossa/UpdateProgress.swift) |
| 软件更新 | 设置与菜单栏 | 显示当前状态，允许用户关闭设置后重新查看。 | [UpdateSettings.swift](../../Sources/Glossa/UpdateSettings.swift)、[AppDelegate.swift](../../Sources/Glossa/AppDelegate.swift) |

## 关系

| 起点 | 终点 | 动作 | 协议或数据 |
| --- | --- | --- | --- |
| 社区版打包 | GitHub Releases | 读取上一公开版本，核对签名身份、更新公钥和版本顺序。 | HTTPS、签名清单、旧 ZIP |
| 社区版打包 | 补丁生成和验证 | 提供已验证的上一版和当前候选包，首次发布仅提供候选包。 | ZIP、构建号 |
| 补丁生成和验证 | 社区版打包 | 核对还原结果，返回签名清单和可选补丁。验证失败则停止。 | EdDSA、代码签名、二进制比较 |
| 发布草稿 | GitHub Releases | 上传完整包和已验证的可选补丁。发布需要单独授权。 | DMG、ZIP、appcast.xml、可选 .delta、SHA256SUMS.txt、glossa.rb |
| 更新服务 | GitHub Releases | 兼容时优先请求补丁。没有匹配项或补丁失败时请求完整 ZIP。 | HTTPS、签名清单、构建号 |
| 更新服务 | 下载与安装进度 | 手动同意后报告下载与解压进度。改下完整包时重新计数。 | SPUUserDriver |
| 下载与安装进度 | 软件更新 | 显示可用操作，菜单可重新打开进度页。 | Swift Observation |
| 软件更新 | 更新服务 | 下载时可取消，准备完成后可重启或推迟到退出时安装。 | Sparkle 回调 |
| 更新服务 | 已安装应用 | 若用户开启后台下载，校验后安排退出时安装。 | Sparkle 安装程序 |
