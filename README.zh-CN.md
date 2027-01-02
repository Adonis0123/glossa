# ![Keyling 键灵](docs/images/keyling.webp)

<p align="center">
  <a href="README.md">English</a> ·
  <a href="#安装">安装</a> ·
  <a href="#原地换成英文">写英文</a> ·
  <a href="#读屏和复制">读屏</a> ·
  <a href="#截图和贴图">截图贴图</a> ·
  <a href="#剪贴板历史">剪贴板</a> ·
  <a href="#快捷键">快捷键</a> ·
  <a href="#隐私">隐私</a>
</p>

<p align="center">
  <strong>按一个键，眼前的事就地办好。</strong><br>
  写中文，按 <kbd>F8</kbd> 原地变成英文；指着一个词，按 <kbd>F4</kbd> 看它在这句话里的意思。<br>
  在 Mac 上还能截图、贴图，找回你复制过的内容。<br>
  免费开源，原生应用。不用账号和 API Key 就能开始，也能接上你自己的 AI。
</p>

![Orca 聊天框里的中文需求，按一次快捷键变成英文，再按一次变回中文，skill 名、图片和代码名都没有动](docs/images/write-zh-CN.webp)

<p align="center">
  <strong><a href="https://github.com/Adonis0123/keyling/releases/latest/download/Glossa.dmg">↓ macOS 安装包 (.dmg)</a></strong> · macOS 26+ · Apple 芯片（不支持 Intel）· <a href="https://github.com/Adonis0123/keyling/releases/latest">版本说明</a> · <a href="#macos-install">macOS 安装说明</a><br>
  <strong><a href="https://github.com/Adonis0123/keyling/releases/download/win-v0.6.1/Glossa-win-Setup.exe">↓ Windows 安装包</a></strong> · <a href="https://github.com/Adonis0123/keyling/releases/download/win-v0.6.1/Glossa-win-x64-0.6.1-portable.zip">便携版 ZIP</a> · <a href="https://github.com/Adonis0123/keyling/releases/tag/win-v0.6.1">0.6.1 版本说明</a> · <a href="#windows-install">Windows 安装说明</a>
</p>

<p align="center">
  <a href="#windows-install"><img alt="Windows 10 22H2 / 11 x64" src="https://img.shields.io/badge/Windows-10%2022H2%20%2F%2011%20x64-1c1512?style=flat"></a>
  <a href="#macos-install"><img alt="macOS 26+" src="https://img.shields.io/badge/macOS-26%2B-1c1512?style=flat&amp;logo=apple&amp;logoColor=white"></a>
  <a href="https://github.com/Adonis0123/keyling/actions/workflows/ci-windows.yml"><img alt="Windows 构建与测试" src="https://github.com/Adonis0123/keyling/actions/workflows/ci-windows.yml/badge.svg?branch=main"></a>
  <a href="https://github.com/Adonis0123/keyling/actions/workflows/ci.yml"><img alt="macOS 构建与测试" src="https://github.com/Adonis0123/keyling/actions/workflows/ci.yml/badge.svg?branch=main"></a>
  <a href="LICENSE"><img alt="GPL-3.0 许可证" src="https://img.shields.io/badge/License-GPL--3.0-1c1512?style=flat"></a>
</p>

<p align="center"><sub>Keyling 键灵原名 Glossa（macOS 0.16、Windows 0.5 及更早版本）。下载文件仍沿用旧名。旧版查词用 F5，输入翻译用 Shift+F5。</sub></p>

## 一个键做一件事

| 按键 | 会发生什么 | macOS | Windows |
|:---:|---|:---:|:---:|
| <kbd>F8</kbd> | [刚写好的中文变成英文](#原地换成英文)，还在原来的输入框里。 | ✓ | ✓ |
| <kbd>F4</kbd> | [指着一个词](#读屏和复制)，看它在这句话里的意思。 | ✓ | ✓ |
| <kbd>F6</kbd> | 框住屏幕上的一块，直接看译文。 | ✓ | ✓ |
| <kbd>Shift</kbd> + <kbd>F6</kbd> | 从屏幕画面里选字复制。 | ✓ | ✓ |
| <kbd>F1</kbd> | [截图、标注、打码](#截图和贴图)，窗口和控件会自动框好。 | ✓ | |
| <kbd>F3</kbd> | 把图片、文字或颜色贴在屏幕最上层。 | ✓ | |
| <kbd>⌥⌘C</kbd> | [找回复制过的内容](#剪贴板历史)，图片里的字也能搜到。 | ✓ | |

## 原地换成英文

**支持 macOS 26+ 与 Windows。** 用中文给 AI 写需求，写完按 <kbd>F8</kbd>，框里的中文就变成英文。再按一次，换回你写的中文。

- **其他内容不动。** 图片、`/skill` 名、`@文件`、代码和链接都照原样留着。
- **发不发由你决定。** Keyling 不会替你按发送。
- **意思不对就当场换引擎。** Apple 翻译约 0.7 秒，可以离线用，但会把「超过十秒就重试一次」译成 “try again after more than ten seconds”。在文字旁的提示条上改选 Gemini，同一句就译成 “If any take longer than ten seconds, retry once”。Gemini 需要 1 到 1.5 秒，你写的内容会发给 Google。

已经测过的地方：macOS 与 Windows 上的普通输入框、Orca 聊天框，以及 Windows Terminal、Orca 终端和 Ghostty 里的 Claude Code 和 Codex。从 macOS 0.9.0 升级后，默认按键从 <kbd>⌥F5</kbd> 换成 <kbd>F8</kbd>，自己设过的按键不变。远程桌面、普通命令行，以及不让其他软件读取内容的输入框（比如在线文档）可能用不了；草稿长到一屏显示不下时，Keyling 不会改动它。这些情况请用 <kbd>Shift</kbd> + <kbd>F4</kbd>。其他终端还没测过。

## 读屏和复制

![Keyling 在一句话里解释 book 这个词的意思](docs/images/card-read-zh-CN.jpg)

**这个词在这里是什么意思？** 指着它按 <kbd>F4</kbd>。Keyling 会翻译整句话，找得到对应时，原文和译文里的这个词会一起标亮。[更多查词用法](#翻译技巧)。

![Keyling 把英文车票和中文译图并排显示](docs/images/card-region-zh-CN.jpg)

**去几号站台？** 按 <kbd>F6</kbd> 框住车票。[看 macOS 上的原图和译图](docs/images/capture-zh-CN.jpg)，就能分清 **12** 是站台，**8A** 是座位。

**只想复制预订代码？** 按 <kbd>Shift</kbd> + <kbd>F6</kbd> 框住车票，点 `MAPLE42`，再按回车。Keyling 复制这 7 个字符后就会关窗。两个平台都能离线操作。

## 截图和贴图

**目前只有 macOS 版支持。** 按 <kbd>F1</kbd>，屏幕定格，指针下的窗口或控件会自动框好。点一下就选中它，也可以自己拖一块。

![用 Keyling 标注过的截图和标注工具栏](docs/images/card-snip-zh-CN.jpg)

- **直接在截图上标注。** 方框、箭头、直线、画笔、文字、序号、荧光笔、聚光灯、尺寸标注都有，每个工具对应一个字母键。
- **不想给人看的，遮住再发。** 可以用纯色块、智能填充、马赛克或模糊。密码和个人信息请用纯色块。复制和保存出去的图片，遮挡已经合在画面里。
- **屏幕上的颜色都能取。** 按 <kbd>I</kbd>，用放大镜对准，点一下就复制颜色。按一下 <kbd>Shift</kbd> 在 HEX 和 RGB 之间切换。
- **贴在眼前。** 按 <kbd>⌘T</kbd> 把截图贴到其他窗口上面，按 <kbd>F3</kbd> 贴出刚复制的图片、文字或颜色。滚动缩放，双击关闭。
- **贴图也能读。** 右键点贴图，可以选取里面的文字，也可以原地翻译。
- **截过的还能找回。** 截图时按 <kbd>,</kbd> 翻看最近 10 张。它们只在内存里，退出 Keyling 就没了，贴图也一样。

按 <kbd>回车</kbd> 复制，按 <kbd>⌘S</kbd> 保存。框好以后按 <kbd>F6</kbd> 可以翻译这块，按 <kbd>Shift</kbd> + <kbd>F6</kbd> 可以选取并复制里面的字。

## 剪贴板历史

![剪贴板面板，列出最近复制的内容和搜索框](docs/images/card-clipboard-zh-CN.jpg)

**目前只有 macOS 版支持。** 在「设置 → 剪贴板」里打开，按 <kbd>⌥⌘C</kbd> 找到之前复制过的内容，按回车粘贴。

- **打字就能找。** 文字、文件名和图片里的字都能搜到。按 <kbd>⌘1</kbd> 到 <kbd>⌘9</kbd> 直接粘贴，按 <kbd>⇧回车</kbd> 去掉格式再粘贴。
- **常用的存进资料库。** 按 <kbd>⌘S</kbd> 起个标题，归到你自己的分类，比如提示词、生日、证件。资料库的内容不会过期。点 **+** 新建分类，右键可编辑或删除；在资料库里点「AI 修改」，说出想怎么改，满意了再替换原文。提示词里写上 `{{名字}}`，粘贴前 Keyling 会先让你填。
- **图片、视频、文件都能带上。** 复制的图片会完整保存。视频和其他文件只记住位置，改名或移动后照样能粘贴；原文件不在了，Keyling 会告诉你。
- **一次粘贴多条。** 用 <kbd>Tab</kbd> 选中几条，按回车合在一起粘贴，按 <kbd>⌥回车</kbd> 则每按一次 <kbd>⌘V</kbd> 贴一条。
- **顺手处理。** 按 <kbd>⌘K</kbd> 可以翻译，用你的 AI 引擎润色或精简提示词，也能给图片加标注、贴到屏幕上。
- **搬进来，带得走。** 能导入 Markdown 笔记（文件夹或 ZIP）、CSV 表格、Alfred 和 Raycast 片段、滴答清单备份。除滴答清单外，这些格式也都能导出，还能导出成有密码保护的备份。

Alfred 也用 <kbd>⌥⌘C</kbd>。请关掉它的剪贴板历史，或给 Keyling 换一个快捷键。

## 安装

<a id="windows-install"></a>
### Windows

适用于 **Windows 10 22H2 或 Windows 11 的 x64 电脑**。安装版和便携版都自带 .NET。
切换版本前，请先在托盘点「退出 Keyling」。否则打开的仍是正在运行的版本。

1. 下载并运行 [**Glossa-win-Setup.exe**](https://github.com/Adonis0123/keyling/releases/download/win-v0.6.1/Glossa-win-Setup.exe)。安装程序会检查 Visual C++ 运行库。安装包暂时没有 Authenticode 发布者签名。可在[发布页](https://github.com/Adonis0123/keyling/releases/tag/win-v0.6.1)核对文件的 SHA-256 校验值。
2. 首次打开，在「使用指南」里点「下载」。中英双向翻译和增强截图识字合计约 254 MB。无需账号。关掉指南后，下载会继续。在系统托盘点 Keyling，打开「设置 → 翻译引擎」即可查看进度。
3. 文字包就绪后，点「试译例句」。在输入框里按 **F8** 原地变英文，指向或选中文字按 **F4**，输入翻译按 **Shift+F4**，框选截图按 **F6**。0.5.1 及更早版本用的是 **F5** 和 **Shift+F5**。下载期间也可以用车票练习选词。

**看完译文后，点窗外就能收起。** 未固定的 F4 查词浮窗也可以按 <kbd>Esc</kbd> 收起。想留着对照，点右上角的图钉。编辑草稿时可以切回其他应用，输入窗口会保留。

在「设置 → 翻译引擎」选择 Gemini 或 Google Cloud，点密钥栏旁的链接打开对应的官网。想让 Keyling 登录后自动进托盘，可在「设置 → 通用」勾选「登录时启动」。[分步安装指引](install.md#windows)。

**从 0.1.3 或更早版本升级**，先退出 Keyling，再运行一次 0.6.1 安装包。设置和已下载的模型都会保留。从 0.1.4 起，安装版默认每 12 小时检查更新。Keyling 在后台下载，退出时验证签名和文件后安装。在「设置 → 更新」可以手动检查、立即重启安装或关闭自动更新。

想免安装使用，可将 [便携版 ZIP](https://github.com/Adonis0123/keyling/releases/download/win-v0.6.1/Glossa-win-x64-0.6.1-portable.zip) 完整解压，再打开最外层的 `Keyling.exe`。更新时请将新版 ZIP 解压到新文件夹。两种版本共用当前 Windows 账户的设置与模型。如果本机引擎无法加载，请查看 [Microsoft Visual C++ x64 安装说明](https://learn.microsoft.com/zh-cn/cpp/windows/latest-supported-vc-redist?view=msvc-170)，安装后从托盘退出并重开 Keyling。

<a id="macos-install"></a>
### macOS

当前社区版由开发者自行签名，未经 Apple 公证，需要 **macOS 26 或更高版本**。请用 **Safari 或 Chrome** 从发布页直接[下载 Glossa.dmg](https://github.com/Adonis0123/keyling/releases/latest/download/Glossa.dmg)，不要在 Mac App Store 版飞书、微信等沙盒聊天应用内保存安装包——它们可能附加 `0x0004` 隔离标记，导致点「仍要打开」后仍报 `-10810` 或 `Operation not permitted`（遇到时请用浏览器重新下载）。ZIP 包供应用内更新使用。

**首次启动应用时，macOS 会拦一下。** 在 macOS 15 及以上版本，首次启动 **Keyling** 需要手动放行（视系统版本而定，**Glossa.dmg** 也可能被拦截）。弹窗提示 Apple 无法验证它是否包含恶意软件，意思是 Apple 没有检查过这个文件，并没有说查出了恶意软件。

1. 在终端运行 `shasum -a 256 ~/Downloads/Glossa.dmg`，和[对应版本的发布页](https://github.com/Adonis0123/keyling/releases)里 `SHA256SUMS.txt` 的 **Glossa.dmg** 那一行对比。不一致就删掉文件。
2. 打开 **Glossa.dmg**，把 **Keyling** 拖进「应用程序」，再推出磁盘映像。（如果你的系统版本连 **Glossa.dmg** 也拦截，先点「完成」，按第 3 步先放行 **Glossa.dmg**。）
3. 从「应用程序」启动 **Keyling**。弹出「无法验证」提示时，点「完成」（Done）——蓝色的「移到废纸篓」（Move to Trash）会删掉应用。确认校验值一致且你信任这个项目后，打开「系统设置 → 隐私与安全性」，往下滚动到「安全性」，点 **Keyling** 旁边的「仍要打开」（Open Anyway）并确认。在屏幕顶部的菜单栏找到那双眼睛（0.16 及更早版本是 **T** 图标）。详见 [Apple 官方说明](https://support.apple.com/zh-cn/102445)。

**如果提示文件已损坏、包含恶意软件或会损坏电脑，请停下来。** 不要打开这份文件。

**试试上面这张车票。** 点菜单栏的「设置 → 使用指南 → 试试选词」。点一下 `MAPLE42`，按回车，再到备忘录粘贴。从自带的车票里复制文字，无需登录、下载语言包或授予系统权限。

<a id="ai-install"></a>
**让 AI 带我在 Mac 上安装**

复制下面这段话，粘贴给常用的 AI。已经卡住了？再附上弹窗里的文件名和提示原文就够了。请隐去个人信息。

```text
带我在 Mac 上装好 Keyling，直到从示例车票复制出 MAPLE42。
从我当前画面开始。每次只用中文给一个动作和预期结果，等我回复再继续。
只在不清楚进度时问我看到了什么。跳过已完成的步骤。
安装指南 https://raw.githubusercontent.com/Adonis0123/keyling/main/install.md
只用 https://github.com/Adonis0123/keyling/releases 的 Glossa.dmg。
「Apple 无法验证」既不能证明安全，也不等于检出恶意软件。
若正被这个弹窗挡住，先只提示点「完成」保留文件，等我回复。
核对同版 SHA-256。不能读取我指定的文件就教我核对，不要猜。
核对来源时只问公开发布页或版本号，不要索要临时下载链接、完整截图或文件。
来源不明、校验不符、文件损坏或明确有害时停止。不要绕过防护。
改动电脑前先问我。不要索要密码或代我确认。
菜单栏里那双眼睛就是 Keyling。点它 → 设置 → 使用指南 → 试试选词。
点 MAPLE42，按回车会替换剪贴板，粘贴核对即可。示例无需授权。
```

也可以直接把[安装指引](install.md)交给 AI。无需上传安装包或桌面截图。

<details>
<summary>哪些功能需要授权？</summary>

| 想做的事 | 需要的权限 |
|---|---|
| 手动输入、试用车票、从粘贴的图片里选词 | 无需授权 |
| 用全局快捷键，读取其他应用里选中或指向的文字 | 辅助功能 |
| 框选屏幕，识别图片里指针下的字 | 屏幕录制 |

从菜单栏打开「设置 → 使用指南」。用到哪项功能，再点对应的「去授权」。这里也能下载离线语言包。如果系统提示重新打开 Keyling，请从「应用程序」启动。

![使用指南里的示例车票、权限开关和离线语言包状态](docs/images/setup-zh-CN.png)

</details>

<details>
<summary>查看安装示意图、开启自动更新或替换本地构建</summary>

![在访达中把 Keyling 拖进「应用程序」](docs/images/install.png)

将 Keyling 拖进「应用程序」后再打开。

打开「设置 → 软件更新」。如果看到「本地构建」，先退出 Keyling。把安装包里的 Keyling 拖进「应用程序」，选「替换」。手动替换一次就能在应用内更新，原来的设置会保留。

有匹配的补丁时，Keyling 只下载改动的部分。没有匹配的补丁，或补丁下载、校验失败时，Keyling 会自动下载完整 ZIP。手动确认更新后，可以关掉设置继续翻译。更新准备好后，可选「重启并安装」或「退出时安装」。

想让 Keyling 自动更新，先打开「自动检查更新」，再打开「后台下载，退出时安装」。Keyling 会在安装前验证更新。详见[发布指南](docs/release.md)。

</details>

## 快捷键

| 默认按键 | 用法 |
|:---:|---|
| <kbd>F4</kbd> | 优先翻译选中的文字。没有选中文字时，查指针下的词在句中的意思。 |
| <kbd>Shift</kbd> + <kbd>F4</kbd> | 左边输入或粘贴，右边看译文。写中文后按 <kbd>回车</kbd>，英文会贴回原来的输入框或终端。 |
| <kbd>F8</kbd> | 在应用和网页的输入框里，把写好的中文原地换成英文，再按一次换回中文。终端里的 Claude Code 和 Codex 也能用。 |
| <kbd>F6</kbd> | 框选一块屏幕，翻译整张截图。默认复制原图。 |
| <kbd>Shift</kbd> + <kbd>F6</kbd> | 框一块区域，再从里面选字。Mac 上屏幕定格后点一个词，就能直接复制。 |
| <kbd>F7</kbd> | 打开上次截图，接着看译文或修改。 |
| <kbd>F1</kbd> | 截图和标注，仅 macOS。 |
| <kbd>F3</kbd> | 贴出刚复制的内容，按 <kbd>Shift</kbd> + <kbd>F3</kbd> 隐藏或显示全部贴图，仅 macOS。 |
| <kbd>⌥⌘C</kbd> | 打开剪贴板历史，需先在设置里开启，仅 macOS。 |

**框到一半想换模式？** 按 <kbd>Tab</kbd> 切换选词和翻译。按住空格移动选框，按 <kbd>Esc</kbd> 取消。想放大边缘，在 Windows 上按住 <kbd>Alt</kbd>，在 Mac 上按住 <kbd>⌥</kbd>。

<details>
<summary>Mac 上的媒体键与自定义快捷键</summary>

如果键盘顶排用来控制音量或播放，同时按住 <kbd>fn</kbd>。所有快捷键都能留空。在「设置 → 快捷键」里点 ×，或在录制时按 <kbd>Delete</kbd>，就能清除一个按键。

点「全部清除」会停用已分配的快捷键，菜单栏照常可用。点「撤销清除」就能恢复。升级会保留你改过或清空的按键。

</details>

## 翻译技巧

**这里的 book 是什么意思？** 不用选中文字。把指针移到下面两句的 *book* 上，分别按一次 <kbd>F4</kbd>。

Can I book a window seat?

I left my book on the train.

第一句里，*book* 是「预订」。第二句里，它指的是「书」。

**在浮窗里换模型。** Mac 上点浮窗左下角的引擎名，在「切换模型」里选一个，同一句话会马上重译，方便对比速度和译文。选择只对这个浮窗有效，想一直用就点「设为默认」。

**在浮窗里换词。** Windows 和 Mac 都支持。译文出现后，单击第一句原文里的 *seat*。有对应译词时，浮窗会一起高亮「座位」。单击不会发出新的翻译请求。拖动可选中并复制文字。单独查词后，点「返回原句」就能继续读。

**在 Windows 上试试短语。** 选择离线英译中，指向 “The plane will take off at noon.” 里的 *off*，按 <kbd>F4</kbd>。浮窗会把 *take off* 对应的「起飞」标出来。换成 “She took her coat off.”，*took … off* 就是「脱」。只想查 *off*，可以在浮窗里拖选这个词。找不到对应译词时，点「查常见义」。

<p align="center">
  <img src="docs/images/windows-popover-hover-zh-CN.png" width="380" alt="Windows 浮窗里的 book 在订座时表示「预订」">
  <img src="docs/images/hover-zh-CN.png" width="380" alt="macOS 浮窗同时高亮 book 和「预订」">
</p>

**调整浮窗字号。** 在 **F4** 和 **Shift+F4** 浮窗顶部点 **A−** 或 **A+**，原文和译文一起缩放，范围为 70% 到 160%。点百分比恢复「自动」。窄窗里用 **Aa** 菜单。浮窗和截图翻译分别记住字号。

「自动」会按窗口大小调整字号。双栏查词完成后，还会检查两栏能否放下全文。输入时字号保持稳定。点进浮窗后，也可以按 **Ctrl−** / **⌘−** 缩小、**Ctrl+** / **⌘+** 放大、**Ctrl+0** / **⌘0** 恢复自动。

**朗读与跟读**。点原文或译文旁的喇叭，或在窗口内按 **⌘L** / **Ctrl+L**（朗读原文）、**⌘⇧L** / **Ctrl+Shift+L**（朗读译文），即可立即流式出声。先选中任意词句再朗读，会直接朗读选中片段。点 **1.0×** 或按 **⌘⌥L** / **Ctrl+Alt+L** 可切换 **0.75×** 慢速跟读。再按一次停止，点另一栏即时切换。

输入的草稿还没翻译也能听。截图翻译支持直接朗读选中片段或按段落朗读整栏，并自动清理 OCR 断行、规范化时间、数字、币种与编号读法。

打开「设置 → 朗读」，可按需下载默认的离线神经语音包（**Matcha zh-en**，133 MB）、可选的高质感进阶多音色包（**Kokoro v1.0**，350 MB）或轻量 **Piper** 语种包，全部经 SHA-256 校验且仅在内存中流式合成播放、绝不落盘。未下载语音包时，Keyling 会静默回退到系统原生语音（macOS `AVSpeechSynthesizer` / Windows WinRT OneCore）。可选的云端神经朗读（Gemini、Google Cloud 或兼容 OpenAI 接口）默认严格关闭，需手动开启。

浮窗挡住正文时，拖动顶部六个点就能挪开。点窗外收起查词结果，点图钉保留译文。

如果读不到应用里的文字，Keyling 会识别指针附近的屏幕内容。Mac 上的双语高亮支持所有 AI 引擎，词语对应跟在译文后面一起返回。用 Apple 翻译时需要 macOS 26.4 或更高版本，构建 Keyling 的开发工具也要支持词语对齐。找不到可靠匹配时，仍可单独查词。

<details>
<summary>输入一段话、反向翻译或修改查词结果</summary>

![输入翻译窗口左边是「苹果」，右边是 Apple](docs/images/input-zh-CN.png)

按 <kbd>Shift</kbd> + <kbd>F4</kbd>，或在托盘、菜单栏点「输入翻译」。再按一次快捷键就能回到草稿。两边都能选词复制。点语言之间的双向箭头，可以把译文换到左边再译回去。

装好离线语言包后，输入短句停一下就能看到译文。使用在线引擎或粘贴长文时，按回车或点「翻译」提交。按 <kbd>Shift</kbd> + <kbd>Enter</kbd> 换行。

点铅笔图标可以改原文，截图里的浮窗也能改。旧译文会先留在原地。按回车翻译改后的内容，按 <kbd>Esc</kbd> 撤销修改。

</details>

<details>
<summary>从图片里复制一个词、几行字或全文</summary>

Windows 上按 <kbd>Ctrl+1</kbd> 看图片，按 <kbd>Ctrl+2</kbd> 看文字。按 <kbd>Ctrl+C</kbd> 复制后继续操作，按 <kbd>Enter</kbd> 复制后关窗。

**Mac 上的操作**

<p align="center">
  <img src="docs/images/select-zh-CN.jpg" width="640" alt="车票上只选中了 MAPLE42，可复制或翻译选中内容">
</p>

- **识别时就能点选。** 小圆圈会标出你点的位置。单击能选中完整的时间、`16:9` 这样的比例、邮箱或 `AX-941` 这样的编号。双击可连选汉字，遇到标点、空格或换行就停。
- **拖动选多行。** 按住 Shift 再点一下能扩展选区。按 <kbd>⌘2</kbd> 切到「文字」，按 <kbd>⌘1</kbd> 切回「原图」。同一个词出现两次，选区也会停在原处。
- **复制后继续选。** 按 <kbd>⌘C</kbd> 复制选中的字。没选中时会复制全部识别文字。按 <kbd>⌘A</kbd> 全选。选好后按回车会复制并关闭窗口。按一次 <kbd>Esc</kbd> 清空选区，再按一次关闭窗口。
- **图片已经在剪贴板里。** 在图片窗口按 <kbd>⌘V</kbd>；或者按 <kbd>F3</kbd> 贴出图片，再右键点「选取文字」或「翻译」。<kbd>⌘V</kbd> 会沿用当前模式，<kbd>F7</kbd> 记住的截图也会保留。如果剪贴板内容变了，重新复制图片再点「重试」。

除了在 Mac 上点词直接复制，截图选词默认不改动剪贴板。经常需要全文，可以在「设置 → 截图与贴图」（Windows 上是「截图」）里打开「截图选词后自动复制全部文字」。

点「翻译选中内容」只翻译当前选区。清空选区后点「翻译整图」，Keyling 会沿用刚才的识别结果。

</details>

<details>
<summary>改一行识别结果、导出译图或继续上次翻译</summary>

按 <kbd>F6</kbd> 框选后，Keyling 默认会复制**原图**。不用等译文就能去别处粘贴。

| 视图 | 用法 |
|---|---|
| <kbd>Ctrl+1</kbd> / <kbd>⌘1</kbd> 双图对照 | 对照原图和译图，两边都能选词复制。 |
| <kbd>Ctrl+2</kbd> / <kbd>⌘2</kbd> 译图 | 按 <kbd>Ctrl+Shift+C</kbd> / <kbd>⇧⌘C</kbd> 复制译图，按 <kbd>Ctrl+S</kbd> / <kbd>⌘S</kbd> 保存 PNG。 |
| <kbd>Ctrl+3</kbd> / <kbd>⌘3</kbd> 文字 | 改正识别错的字，只重译那一段。直接改译文，Keyling 会在本机重绘图片。 |

**调整译文字号。** Keyling 默认按每段的可用空间自动排版。点截图翻译工具栏的 **A−** 或 **A+**，可在 70% 到 160% 之间调整。点百分比恢复「自动」。在较窄的 macOS 窗口中，可打开 **Aa** 菜单。Keyling 会记住你的选择，在本机重绘译图。复制和保存都会保留新排版。

只有几段没译出来时，可以单独重试。中途关掉了窗口，按 <kbd>F7</kbd>，点「继续翻译」，已完成的部分会保留。没有可恢复的截图时，其他应用仍能使用 <kbd>F7</kbd>。

</details>

## 选择翻译引擎

Windows 默认用「离线翻译」，macOS 默认用 Apple 翻译。下载一次语言包就能用，都无需账号或密钥。

| 翻译引擎 | 需要准备什么 |
|---|---|
| 离线翻译 · Windows | 在「使用指南」或「设置 → 翻译引擎」下载中英双向语言包。 |
| Apple 翻译 · macOS | 在 Mac 上下载语言包。 |
| ChatGPT | 登录支持此功能的 ChatGPT 账号。 |
| Gemini | 从 [Google AI Studio](https://aistudio.google.com/apikey) 获取密钥，先阅读下方的使用条件。 |
| Claude Code | 在本机安装并登录 Claude Code。 |
| Google Cloud Translation | 在 [Google Cloud 控制台](https://console.cloud.google.com/apis/credentials) 获取该服务的密钥。 |
| 自定义 API | 兼容 OpenAI 的服务地址和密钥。 |

在查词浮窗底部可以临时切换引擎。想一直用它，请在「设置 → 翻译引擎」中设为默认。登录或保存密钥不会改变默认引擎。在线服务可能按用量收费。

<details>
<summary>管理语言包、试译和配置 Gemini</summary>

在 Windows 上，打开「设置 → 翻译引擎 → 离线翻译」查看进度或重试。在 Mac 上，打开「设置 → 翻译引擎 → Apple 翻译 → 管理语言包」进入系统设置。移除语言包会影响共用它的其他 Mac 应用。

**先试一句。** 在「设置 → 翻译引擎」里配置好引擎，点「试译」。Keyling 把页面上的英文例句译成中文，显示首字和全文各用了多久。试译只用这个引擎，不读剪贴板，也不复用旧译文。在线试译可能计入用量。

![macOS 的 Apple 翻译设置，包含语言包状态和「试译」按钮](docs/images/engines-zh-CN.png)

**等得有点久？** ChatGPT、Claude Code、自定义 API 和 Gemini 会边翻边显示。等了 1.5 秒还没收到回复，如果语言包可用，你可以切到本机引擎。中英短句使用 Google Cloud 时，Keyling 可以先显示本机预览，必要时自动切换。

**使用独立的 Gemini 入口。** 选「Gemini」，填入从 [Google AI Studio](https://aistudio.google.com/apikey) 获取的密钥，确认符合条件后保存。Gemini 3.5 Flash-Lite 使用单独的密钥，和 Google Cloud Translation 分开。之前在「自定义 API」里配置的 Gemini 可以继续用。换到独立入口时，需要重新填写密钥。

请先阅读 [Google 使用条款](https://aistudio.google.com/docs/terms)，确认所在[地区受支持](https://aistudio.google.com/docs/available-regions)。Gemini API 仅供年满 18 岁、出于专业或商业目的开发应用的人使用。向欧洲经济区、英国或瑞士的用户提供客户端时，须使用付费服务。使用免费服务时，Google 可能用原文和译文改进产品，也可能由人工审核。请勿发送敏感内容。

![Gemini 设置页，单独填写密钥并确认使用条件](docs/images/gemini-zh-CN.png)

**查菜单上的英文。** 单独查 `Open` 时，Apple 可能给出其他意思。英译简体中文时，Keyling 会给部分常用菜单词补上「打开」这样的译法。点旁边的按钮就能单独复制。

</details>

<details>
<summary>更换界面语言或主题颜色</summary>

在「设置 → 通用」、翻译浮窗顶栏里可随时切换 Keyling 黄（默认）、Arc 澄空蓝、Arc 翡翠绿或 Arc 极简炭墨，打开的窗口会同步换色。单独切换界面语言不会影响翻译方向。

![通用设置里已选中 Keyling 黄，还可选 Arc 澄空蓝、Arc 翡翠绿或 Arc 极简炭墨](docs/images/settings-zh-CN.png)

</details>

## 隐私

**用自带的离线引擎时，你翻译的文字和截图都留在电脑上。** macOS 上是 Apple 翻译，Windows 上是离线翻译，刚装好用的就是它。 文字识别（OCR）始终在本机完成，选中和复制都不会发出翻译请求。

选了在线引擎，它会收到你要翻译的文字。用能看图的 AI 引擎（ChatGPT、Gemini、Claude Code 和多数 API Key 模型）翻译整张图时，Keyling 还会发送一份缩小的原图，帮它纠正识别错误。只想发送识别出的文字，就在图片翻译窗口里关掉「AI 看图」。在 Mac 上，截图打码后直接翻译，图片不会发出去。保存或复制后再打开、粘贴，Keyling 就认不出它打过码，可能会把这张打过码的图发出去。只想发文字，请先关掉「AI 看图」。Google Cloud 翻译只会收到文字。

Keyling 不收集使用数据，也不把翻译历史写入磁盘。macOS 上的剪贴板历史默认关闭，由你决定是否打开。翻译时直连你选择的引擎，软件更新单独检查。Windows 用系统的数据保护接口（DPAPI）为当前账户加密保存密钥。macOS 上的凭据文件仅当前用户可读。Keyling 不读取其他应用保存的登录凭据。

<details>
<summary>管理剪贴板、上次截图和翻译缓存</summary>

- 「设置 → 截图与贴图」（Windows 上是「截图」）里的自动复制原图、自动复制文字、保留上次截图都能单独开关。「清除截图」不影响已打开的窗口。退出 Keyling 会清空内存记录。两种操作都保留剪贴板内容和已保存的文件。
- 使用截图选词时，Keyling 会在本机先识别定格的屏幕，松手就能选字。选区以外的文字在你选完或取消时立即丢弃。
- 按 <kbd>F8</kbd> 时会短暂借用剪贴板来粘贴，用完放回你原来复制的内容（Windows 会排除临时粘贴内容，不进 Win+V 剪贴板历史）。在 macOS 终端里还会复制当前屏幕上的文字，用来找到你的草稿；剪贴板工具可能会记下这次复制。
- 自动复制只写入本机剪贴板，不会盖掉你之后复制的内容。第三方剪贴板工具可能会另存一份。
- **快捷键冲突（macOS）**会在「设置 → 快捷键」里标出来。macOS 自己用的，以及别的软件独占的快捷键，都能查到。多数软件的登记方式从外面看不见，所以像 Alfred 这样的常见软件，只能提示「可能」冲突。
- **剪贴板历史（macOS）**只存在你的 Mac 上，数据库整体加密，默认保留 30 天。密钥是一个仅当前用户可读的文件：只拿到数据库打不开，但能使用你账户的人可以打开。密码管理器标记为机密的内容，以及你排除的应用，都不会记录。私密分类的内容在列表里打码，也不会发给 AI 引擎；其他内容只有你点了 AI 或翻译才会发送。另有一个默认关闭的开关：存入资料库时，把这条内容的开头发给 AI 来建议标题，私密分类和疑似密钥除外。Keyling 自己复制的截图和文字也会进入历史；不想要的话，把 Keyling 加入排除的应用。第一次粘贴桌面、文稿或下载里的文件时，macOS 会问是否允许 Keyling 访问这个文件夹；不允许的话，macOS 会把文件从剪贴板里拿掉。文件本身不会存进历史，除非你打开「留存聊天软件等缓存里的文件」。这类文件会被自动清理，打开后 Keyling 会另存一份，不加密，单个最多 200 MB，总共 2 GB，这条内容删除后不久也会删掉。想更严格，可以在设置里打开「用触控 ID 解锁」和「疑似密钥 10 分钟后清除」。
- 在「设置 → 隐私」里可以清空并关闭翻译复用。内存中最多暂存 128 条已完成的译文，最长保留 2 分钟。同时开启复用和截图保留后，指针附近最多暂存一张 4 MiB 的小图。只有在 2 秒内确认像素完全一致时才会复用。

</details>

## 从源码构建

Keyling 在同一仓库中维护两套独立编译的原生桌面端，通过 `shared/` 共享声明式主题色板、中英双语文案、引擎提示词以及跨平台一致性测试向量（`shared/conformance/`）。

### macOS（Swift 6.2+ / AppKit + SwiftUI）

需要 Swift 6.2 或更高版本，以及支持 macOS 26 的命令行开发工具，无需安装完整的 Xcode。在项目根目录运行以下命令：

```sh
swift build
swift test
```

首次本地安装前，请先[准备固定的代码签名证书](docs/release.md#local-development)，再运行 `scripts/install-dev.sh`。脚本会校验构建，保留可回退的旧版本，再由 macOS 启动应用。预览界面可运行 `scripts/preview.sh pickSelected`。请始终通过应用包启动，勿在终端直接执行程序文件。

<a id="windows-原生客户端"></a>
### Windows（C# / .NET 10 + WPF）

Windows 原生端（`windows/Glossa.sln`）支持 Windows 10 22H2（64 位）与 Windows 11，不依赖 WebView 或跨语言 FFI：

- **原生取词与窗口**：`WS_EX_NOACTIVATE` 不抢焦点结果浮窗、`WH_KEYBOARD_LL` 配合异步焦点/输入法状态缓存的单键条件拦截、UI Automation 指向与选区读取、自动排除 `Win+V` 剪贴板历史污染的无损 `Ctrl+C` 回退，以及 `PerMonitorV2` 混合缩放多屏无边框定格截图。
- **本机 OCR、离线翻译与凭据安全**：官方 `PaddlePaddle` PP-OCRv5 Mobile ONNX 模型（约 21.4 MB）与 WinRT `Windows.Media.Ocr` 双路本地识别、按需下载的量化 MarianMT / Opus-MT（`Xenova/opus-mt-en-zh` 与 `Xenova/opus-mt-zh-en`，纯 C# SentencePiece Unigram 分词 + ONNX Runtime Beam-2 CPU 推理）离线神经翻译包、Windows 本机语音朗读、DPAPI 当前账户加密密钥存储（`%LOCALAPPDATA%\Glossa\secrets.dat`）。Windows 版本单独使用 `win-v*` 标签。详见 [Windows 功能说明](docs/windows/spec.md)和[更新签名与发布指南](docs/windows/release.md)。

```powershell
# 校验共享契约并构建测试 Windows 解决方案（需 .NET 10 SDK）
python shared/scripts/generate.py --check
dotnet build windows/Glossa.sln
dotnet test windows/Glossa.sln

# 启动隔离的内置桩预览窗口，或批量渲染全部明暗与主题配色截图
powershell -ExecutionPolicy Bypass -File windows/scripts/preview.ps1 -Scene popover-hover
powershell -ExecutionPolicy Bypass -File windows/scripts/screenshots.ps1

# 在 windows/build/releases 生成安装版和便携版。脚本自动匹配 Velopack 版本。
powershell -ExecutionPolicy Bypass -File windows/scripts/pack.ps1
```

**遇到识别错误？** [提交问题](https://github.com/Adonis0123/keyling/issues/new)时，请用虚构内容复现，附上操作系统版本和预期文字。请勿上传私人截图或登录凭据。

[参与开发](CONTRIBUTING.md) · [Windows 功能说明](docs/windows/spec.md) · [发布指南](docs/release.md) · [GPL-3.0](LICENSE)
