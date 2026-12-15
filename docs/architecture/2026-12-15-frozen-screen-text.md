# Glossa 冻结屏幕识别

目标设计快照，写于 2026-12-15，不随代码更新。若与代码冲突，以代码为准并报告差异。

截图选词的等待几乎全部来自 Vision 识别。截图选词改为从屏幕冻结时开始识别，框选只负责裁剪结果。截图翻译仍只识别框选的小图，因为它更看重文字准确。此前行为见[截图选词与应用更新](2026-12-14-text-capture-and-updates.md)。

## 组件

| 名称 | 职责 | 代码路径 |
|---|---|---|
| 屏幕文字 | 保存一块屏幕的识别结果，按区域裁出整词。拿不准时返回空，改为识别小图。 | [ScreenText](../../Sources/GlossaCore/ScreenText.swift) |
| 整屏识别 | 按像素数把屏幕切成最多 4 条横带同时识别，合并接缝处的重复行。 | [ScreenTextReader](../../Sources/GlossaCapture/ScreenTextReader.swift) |
| 冻结文字 | 管理一次截图的识别任务，先读指针所在屏幕。交出选区后丢弃其余文字。 | [FrozenText](../../Sources/Glossa/FrozenText.swift) |
| 屏幕词框 | 查找指针下的词和它所在的段落。 | [ScreenWords](../../Sources/Glossa/ScreenWords.swift) |

```mermaid
flowchart LR
    A[按键并冻结屏幕] --> B[整屏识别]
    A --> C{用户操作}
    C -->|点一个词| D[裁出所在段落并选中该词]
    C -->|框选| E{整屏识别完成了吗}
    B --> E
    B --> D
    E -->|完成| F[直接裁剪结果，立即可选]
    E -->|未完成| G[整屏与小图竞速，先到先用]
    F --> H[后台细读小图]
    G --> H
    H -->|用户还没碰文字| I[换成更准的文字]
```

## 实测

M4 Max，macOS 27.2.1，合成的 3456×2234 中英文与代码画面。小图为 1440×600 像素，每档 9 次。不含窗口首次绘制。

直接点词抽测 203 个词，选对 97.3%–100%，到选中的中位数约 4 毫秒。

| 指标 | 改动前 | 改动后 |
|---|---|---|
| 冻结 0.6 秒后松手，到可以选词的中位数 | 191–231 毫秒 | 0.8–1.1 毫秒 |
| 冻结 0.8 秒后松手，到可以选词的中位数 | 239–243 毫秒 | 2.0–2.4 毫秒 |
| 冻结 0.15 秒后松手，到可以选词的中位数 | 180–239 毫秒 | 185–197 毫秒 |
| 点击词的左侧、中间、右侧，选对的比例 | 96.5%–98.6% | 97.6%–99.1% |

整屏分成两条横带识别约需 0.47 秒，一次识别整屏约需 0.64 秒，点词选对率分别为 98.3% 和 95.8%。再切细没有收益。放大图片、关闭语言校正对结果没有明显影响。

固定中英双语识别的耗时约为自动判断语言的 2 倍，错字率约为 2 到 4 倍，因此仍以自动判断为主。

## 已知风险

点词时如果整屏识别还没完成或失败，会改为截取指针附近 900×160 点的区域。

一次测试中，系统为某个测试程序缓存的 Vision 模型出现异常，错字率从 1.1% 升到 7.7%，重启程序后仍存在。移走该程序自己的缓存后恢复。尚未确认 Glossa 是否会遇到，成因未知。

## 术语

| 术语 | 在这里指什么 | 来源 |
|---|---|---|
| Speculative execution，推测执行 | 还不知道用户要哪块区域，就先识别整屏 | [Wikipedia](https://en.wikipedia.org/wiki/Speculative_execution) |
| Prefetch，预取 | 用户按下时就开始准备，松手时直接使用 | [instant.page](https://instant.page/) |
| Perceived latency，感知延迟 | 0.1 秒以内，用户会觉得是立即响应 | [Nielsen Norman Group](https://www.nngroup.com/articles/response-times-3-important-limits/) |
| Hit tolerance，命中余量 | 点偏几个像素，仍算点中旁边的词 | [PDFium](https://pdfium.googlesource.com/pdfium/+/refs/heads/main/public/fpdf_text.h) |
| Word boundary，词边界 | 词不只靠空格和标点划分，中文尤其如此 | [UAX #29](https://www.unicode.org/reports/tr29/) |
| Smart selection，智能选择 | 点一下就选中完整的时间、邮箱或编号 | [Google Research](https://research.google/blog/predicting-text-selections-with-federated-learning/) |
| Rule precision，规则精度 | 多条规则同时命中时，优先采用更明确的一条 | [iTerm2](https://iterm2.com/documentation-smart-selection.html) |
| Hints mode，提示模式 | 给屏幕上的文字标上按键，用键盘直接选取。尚未实现。 | [kitty](https://sw.kovidgoyal.net/kitty/kittens/hints/) |
