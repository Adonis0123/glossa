目标设计快照，写于 2026-12-30，不随代码更新；与代码冲突时以代码为准，并报告不一致。

# Glossa Snip & Pin Compositor 架构快照

## 组件表

| 名称 | 类型 | 职责一句 | 代码路径 |
| --- | --- | --- | --- |
| GlossaCore/Snip | Core 纯数据模型（`GlossaCore`） | 定义截图帧、选区裁剪、标注节点与文档、内存历史环形缓冲、区域索引、贴图项、像素取色及快捷键映射等零 UI 依赖数据结构。 | `Sources/GlossaCore/Snip/` |
| GlossaCanvas | 离屏矢量与脱敏渲染库（`GlossaCanvas`） | 负责将 `AnnotationDocument` 渲染到 `CGContext` 或合成位图，支持命中测试、擦除层隔离与不可逆遮罩/马赛克/模糊脱敏。 | `Sources/GlossaCanvas/` |
| GlossaCapture/Regions | 系统窗口与控件探测（`GlossaCapture`） | 通过 Quartz 窗口列表与带超时保护的异步 Accessibility 查询识别屏幕上的窗口和界面控件边界。 | `Sources/GlossaCapture/Regions/` |
| SnipShell | 截图与贴图协调外壳（`Glossa`） | 编排截屏冻结、热键分发、结果交付、统一剪贴板占位写入与文件保存，并通过 Lanes 注入各功能实现。 | `Sources/Glossa/SnipShell/` |
| SnipOverlay | 全屏冻结选区界面（`Glossa`） | 在每个显示器展示冻结画面，提供窗口/控件吸附、放大镜取色、历史回放、跨屏选区调整及标注宿主窗口管理。 | `Sources/Glossa/SnipOverlay/` |
| Annotate | 跨屏标注编辑器与工具栏（`Glossa`） | 维护单一 `AnnotationDocument` 与撤销栈并同步多屏画布视图，处理图形绘制、文字输入、遮罩提交与输出指令。 | `Sources/Glossa/Annotate/` |
| Pins | 浮动贴图面板与看板（`Glossa`） | 在内存中管理置顶图片、文字卡片与色卡贴图，支持缩放、旋转、缩略图、穿透、二次标注、就地 OCR/翻译与剪贴板恢复。 | `Sources/Glossa/Pins/` |
| SnipText | 脱敏文字识别与翻译桥接（`Glossa`） | 在送入本地 OCR 或翻译引擎前封堵遮罩像素并附带 `TextCover` 二次过滤，确保被遮挡文字不会泄露或被选中。 | `Sources/Glossa/SnipText/` |

## 关系表

| 起点 | 终点 | 动作 | 协议或数据 |
| --- | --- | --- | --- |
| SnipShell | GlossaCapture/Regions | 冻结屏幕前并行查询可见窗口层级与屏幕边界 | `RegionDetecting` → `RegionIndex`（`[DetectedRegion]`） |
| SnipShell | SnipOverlay | 启动全屏选区会话、透传热键并接收最终截图结果 | `SnipOverlayPresenting`、`SnipSession` → `SnipResult` |
| SnipOverlay | GlossaCapture/Regions | 指针悬停时按窗口 PID 异步查询下层控件边界 | `RegionDetecting.elements(at:in:)` → `[DetectedRegion]` |
| SnipOverlay | Annotate | 挂载多屏画布视图与工具栏，并在选区变更或离开前提交标注 | `AnnotationEditing`、`[EditorSource]`、`AnnotationDocument`、`SnipOutput` |
| Annotate | GlossaCanvas | 在画布绘制矢量/遮罩图层并执行点击命中测试 | `AnnotationRendering.draw(_:over:frame:in:)`、`node(at:in:tolerance:)` |
| SnipShell | GlossaCanvas | 复制、保存或快速保存带标注截图前将图层压平为位图 | `AnnotationRendering.flatten(_:over:frame:)` → `CGImage` |
| SnipShell | Pins | 将选区图片或色卡转为置顶贴图，并同步贴图窗口 ID 与菜单状态 | `PinBoarding`、`PinnedItem`、`Set<CGWindowID>` |
| SnipShell | SnipText | 对请求取字或翻译的截图先封堵遮罩再构建文字工作区或早期识别头 | `SnipTextServing`、`SnipTextCrop`（`CGImage` + `TextCover`）、`ImagePurpose` |
| Pins | Annotate | 在贴图上进入二次标注并在复制/导出/关闭前提交在途标注 | `AnnotationEditing`、`EditorSource`、`AnnotationDocument` |
| Pins | SnipText | 对贴图执行就地文字识别或翻译前统一经过遮罩封堵与过滤 | `SnipTextServing.perform(_:on:annotations:)` → `SnipTextResult` |
| Pins | SnipShell | 经由统一导出器声明剪贴板顺序、复制图像/文本或保存 PNG 文件 | `SnipExporter`、`ImageClipboard.Claim`、`CGImage` / `String` |
| GlossaCore/Snip | GlossaCanvas / GlossaCapture/Regions / SnipShell / SnipOverlay / Annotate / Pins / SnipText | 提供跨模块共享的不可变值类型与状态原语 | `CaptureFrame`、`ScreenCrop`、`AnnotationDocument`、`CaptureHistoryRing`、`PinnedItem`、`PixelSample` |
