目标设计快照，写于 2027-01-01，不随代码更新；与代码冲突时以代码为准，并报告不一致。

# Glossa 剪贴板历史与资料库 架构快照

## 组件表

| 名称 | 类型 | 职责一句 | 代码路径 |
| --- | --- | --- | --- |
| GlossaCore/Clipboard | Core 纯数据模型 | 定义条目、分类、查询、归档、偏好、模板空格、疑似密钥判断，以及面板、资料库和设置共用的 `ClipStoring` 接口。 | `Sources/GlossaCore/Clipboard/` |
| ClipStore | 加密存储（actor） | 唯一写盘的地方：历史与资料库共用一张表，用是否有分类区分；负责去重、到期、撤销、合并导入。 | `Sources/GlossaClipboard/ClipStore.swift` |
| ClipFile | 数据库文件 | 用 SQLCipher 整体加密，按版本迁移；读不出时把旧文件移到一旁保留。 | `Sources/GlossaClipboard/ClipFile.swift` |
| ClipFiles | 复制的文件 | 记住文件的位置，移动后找回；按设置把缓存目录里的文件另存一份（默认关闭）；判断读取某个文件夹是否会触发 macOS 询问。 | `Sources/GlossaClipboard/ClipFiles.swift` |
| FilePictures | 文件缩略图 | 生成缩略图，读取视频时长。 | `Sources/GlossaCapture/Clipboard/FilePictures.swift` |
| Transfer | 导入导出格式 | 读 Markdown（文件夹或 ZIP）、CSV、Alfred、Raycast、滴答清单和自有格式；写自有格式、密码加密备份、Markdown、CSV、Alfred 和 Raycast。 | `Sources/GlossaClipboard/Transfer/` |
| ClipboardWatcher | 剪贴板监听 | 每 250 毫秒看一次计数，跳过机密标记、排除的应用和 Glossa 借用期间的内容。 | `Sources/GlossaCapture/Clipboard/ClipboardWatcher.swift` |
| ClipboardLoan | 剪贴板归属账本 | 记录哪些写入不是新复制，让取词、F8 和历史互不干扰。 | `Sources/GlossaCapture/Clipboard/ClipboardLoan.swift` |
| ClipPaster、PasteQueue | 粘贴 | 写剪贴板并模拟 ⌘V；逐条粘贴时，等目标应用读完再换下一条。 | `Sources/GlossaCapture/Clipboard/` |
| ClipRecorder | 记录协调 | 按顺序存入复制内容，读取图片文字，保留打不开存储的提示；历史关闭时不建库。 | `Sources/Glossa/Clipboard/ClipRecorder.swift` |
| ClipboardService | 接线 | 把记录、粘贴、解锁、AI、贴图和各窗口接到一起，界面只见闭包。 | `Sources/Glossa/Clipboard/ClipboardService.swift` |
| ClipGate | 解锁 | 用触控 ID 或登录密码放行私密分类，60 秒有效，锁屏即失效。 | `Sources/Glossa/Clipboard/ClipGate.swift` |
| Panel、Library、Transfer | 界面 | 快速面板、资料库窗口、导入导出窗口。 | `Sources/Glossa/Clipboard/` |
| ShortcutConflict、ShortcutUse | 快捷键冲突 | 查 macOS 自用键、被独占的键和已知软件的默认键，只提醒不拦截。 | `Sources/Glossa/ShortcutConflict.swift`、`Sources/GlossaCapture/ShortcutUse.swift` |

## 关系表

| 起点 | 终点 | 动作 | 协议或数据 |
| --- | --- | --- | --- |
| ClipboardWatcher | ClipRecorder | 交出一次新复制 | `ClipCapture` |
| ClipRecorder | ClipStore | 按复制顺序存入，写回图片文字，应用保留时长 | `add`、`setRecognizedText`、`setRetention` |
| ClipRecorder | ClipStore | 存入文件后，在后台记住位置并按需另存 | `follow` |
| ClipDelivery、Panel、Library | ClipStore | 粘贴或显示前，查文件现在在哪里 | `files(of:) -> [ClipFilePlace]` |
| ClipStore | ClipFile | 在一个事务里先写盘，再更新内存 | `Change`、GRDB 事务 |
| ClipStore | Panel、Library、ClipRecorder | 通知内容有变，各方重新查询 | `changes`（每个监听者一条 `AsyncStream`） |
| Panel、Library | ClipStore | 查询、改名、归类、删除、撤销 | `ClipStoring` |
| Panel | ClipboardService | 请求粘贴、排队、贴图、翻译、AI | `ClipPanelActions` |
| ClipboardService | ClipGate | 涉及私密分类且开启保护时，先请求解锁 | `open() -> Bool` |
| ClipboardService | ClipPaster | 写入所选条目，确认前台应用没变后粘贴 | `[PasteboardItemSnapshot]`、剪贴板计数 |
| ClipPaster、FieldWriter、SelectionReader | ClipboardLoan | 登记自己的写入或借用 | 剪贴板计数 |
| ClipboardWatcher | ClipboardLoan | 判断这次变化是不是新复制 | 剪贴板计数 |
| ClipboardService | GlossaEngines | 发送用户点选的文字；私密分类从不发送 | `ClipAssistant`、`Translator` |
| Transfer 界面 | Transfer 格式、ClipStore | 先预览再合并，合并结果与预览不符就拒绝；导出时按分类读取 | `ClipArchive`、`ClipImportPreview` |
| ClipboardService | Pins | 把条目钉到屏幕，并标明是否私密 | `PinBoarding.pin(from:at:annotating:isPrivate:)` |

## 数据位置

`~/Library/Application Support/Glossa/Clipboard/` 下有 `clips.db`（整体加密）和 `clips.key`（随机 32 字节，仅当前用户可读）。两个文件一起搬才能在另一台 Mac 打开。能使用这个账户的人也能打开它。

`Files/` 放缓存文件的副本，只在用户打开开关后才有。不加密，仅当前用户可读，条目删除后最多约 70 分钟内清掉；「保留到退出」时不留副本。
