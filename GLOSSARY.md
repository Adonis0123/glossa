# Glossa

A desktop translator that translates text anywhere on screen, whether under the pointer, in a selection, or inside an image, with a single key press.

## Language

### Ways to translate

**Hover Translate**:
Translates the sentence under your pointer when you press the Trigger Key and highlights the word you are pointing at. When Apple Translation on macOS finds an unambiguous match, it highlights the matching span in the translation too.
_Avoid_: mouseover, 取词, scan popup

**Selection Translate**:
Translates your current text selection when you press the Trigger Key.
_Avoid_: 划线翻译, highlight translate

**Translate Text**:
Type or paste Source Text in the left pane to see the translation on the right. The input shortcut defaults to `⇧F5` (`Shift+F5` on Windows). Short on-device drafts (Apple Translation on macOS, Offline Translation on Windows) update locally when you pause typing, while remote engines wait until you submit.

**Capture Text**

A local-only image workflow that stops after recognizing text. Click a word on the frozen screen or drag an area, then select and copy any word or passage, or choose to translate your selection or the whole image.

**Image Translate**:
Translates text inside an image, whether you draw a screen region with the Image Shortcut or paste an image from the clipboard.
_Avoid_: OCR translate, screenshot translate, 粘贴图片翻译

**Image Text Copy**:
Lets you select and copy text inside an image—either the original or the translation—just like regular text.
_Avoid_: OCR copy, 图片划线复制

**Image workspace**

A single window with image and text views for Capture Text, plus comparison, translated image, and text views for Image Translate. Each image document keeps its own translation state, selections, and edits.

**Last Screenshot**

Your most recent screen crop, along with its recognized text, translation progress, and saved edits. When enabled, it stays in memory only after you close the window, and pasting another image leaves it available.

**Original Image**

The pixels captured from the frozen display. Editing the recognized text or its translation never alters this image.

### Triggering and results

**Trigger Key**:
An optional key that triggers Hover Translate or Selection Translate, defaulting to `F5`.
_Avoid_: hotkey, shortcut

**Image Shortcut**:
An optional key that starts Image Translate by letting you draw a screen region, defaulting to `F6`.
_Avoid_: screenshot key, capture hotkey

**Capture Text Shortcut**

An optional key for Capture Text, defaulting to `⇧F6` (`Shift+F6` on Windows) on new installs. While capturing, press Tab to switch what the current rectangle does.

**Reopen Shortcut**

An optional shortcut that reopens the Last Screenshot, defaulting to `F7` when available. Reopening does not read the clipboard or send a new engine request, and the menu item stays available even if no key is assigned.

**Source Text**:
The text Glossa selects to translate, whether from a submitted draft, the pointer, a selection, or an image.
_Avoid_: input, original

**Result Popover**:
The floating panel near your pointer that shows the Source Text and its translation. You can select and copy plain text from both. A click outside dismisses a lookup. Pin the panel to keep it open. Editing a draft also keeps it open.
_Avoid_: bubble, tooltip, popup window

**Read Aloud**

Plays all the text in the chosen pane using a local system voice on your Mac or Windows PC. A highlighted word or a text selection does not shorten the reading.

**Local Preview** (_labeled **Apple Preview** on macOS and **Offline Preview** on Windows_):
A labeled, on-device translation shown while Google Cloud is still working on a short English–Chinese request. The first nonblank response replaces the preview. AI Engines wait for their own replies.

### Engines

**Translation Engine**:
A way to translate Source Text using your own machine or account. Glossa itself does not provide a translation service.
_Avoid_: provider, backend, translator

**AI Engine**:
A Translation Engine that uses an AI model through your own authorized account or API key. Glossa supports ChatGPT, Claude Code, the Gemini API, and OpenAI-compatible endpoints. Availability depends on your account, plan, and region.
_Avoid_: LLM backend, AI provider

**Test Translation**:
An optional English-to-Chinese translation of a fixed example in Settings → Engines. It measures time to first text and completion without using cached results or another engine.

**Target Language**:
The language a translation is written in. Chinese Source Text translates to English, and everything else translates to Chinese.
_Avoid_: output language

### Look

**Design System**

[shared/tokens/theme.json](shared/tokens/theme.json) defines the cross-platform colors, type sizes, radii, and motion timings, with native bindings in [Theme.swift](Sources/Glossa/Theme.swift) on macOS and [ThemeTokens.g.cs](windows/src/Glossa.Core/Generated/ThemeTokens.g.cs) on Windows.

**Accent Theme**

Choose Mist Indigo (default), Teal, or Sky Blue in Settings → General. Your accent highlights primary actions, selections, and focus, while success states use their own color in light and dark appearances.
