# Glossa

A desktop translator that translates text anywhere on screen — under the pointer, in a selection, or inside an image — with one key press.

## Language

### Ways to translate

**Hover Translate**:
Translating the sentence under the mouse pointer when the Trigger Key is pressed, with the word under the pointer highlighted. Apple Translation can also highlight the corresponding span in the translated sentence when the system returns an unambiguous match.
_Avoid_: mouseover, 取词, scan popup

**Selection Translate**:
Translating the text the user has selected when the Trigger Key is pressed.
_Avoid_: 划线翻译, highlight translate

**Translate Text**:
Type or paste Source Text in the left pane and see the translation in the right pane. The input shortcut defaults to `⇧F5`. Short Apple Translation drafts update on device after typing pauses. Submitting a draft explicitly is required for remote engines.

**Capture Text**

A local-only image workflow that stops after recognition. Select a word or a passage and copy it, or explicitly request translation of the selection or the entire image.

**Image Translate**:
Translating the text found in an image: a screen region the user draws after pressing the Image Shortcut, or an image the user brings in from the clipboard.
_Avoid_: OCR translate, screenshot translate, 粘贴图片翻译

**Image Text Copy**:
Letting the user select and copy text inside an image, the original text or its translation, as if it were ordinary text.
_Avoid_: OCR copy, 图片划线复制

**Image workspace**

A single window with image and text views for Capture Text, and comparison, translated image and text views for Image Translate. Translation state, selections and edits belong to an individual image document.

**Last Screenshot**

The most recent completed screen crop, its recognized text, translation progress and saved edits. When enabled, this lives only in memory, even after closing its window. Pasting a different image leaves it available.

**Original Image**

The pixels selected on the frozen display. Editing the recognized text or its translation never changes this image.

### Triggering and results

**Trigger Key**:
An optional key that starts Hover Translate or Selection Translate, `F5` by default.
_Avoid_: hotkey, shortcut

**Image Shortcut**:
An optional key that starts Image Translate by letting the user draw a screen region, `F6` by default.
_Avoid_: screenshot key, capture hotkey

**Capture Text Shortcut**

The optional key for Capture Text. New installations default to `⇧F6`. During a capture, Tab changes the purpose of the existing rectangle.

**Reopen Shortcut**

An optional shortcut that opens the Last Screenshot, `F7` by default when free. Reopening neither reads the clipboard nor starts another engine request. The menu item is available even with the key unassigned.

**Source Text**:
The text Glossa decided to translate, from a submitted draft, the pointer, a selection, or an image.
_Avoid_: input, original

**Result Popover**:
The small floating panel near the pointer that shows the Source Text and translation. Either accepts text selection and plain-text copy.
_Avoid_: bubble, tooltip, popup window

**Apple Preview**:
An optional on-device translation while a compatible engine is still working. ChatGPT never shows a local preview. The first nonblank answer from that engine replaces the preview.

### Engines

**Translation Engine**:
A way of turning Source Text into a translation that runs on the user's own machine or the user's own account; Glossa itself provides no translation service.
_Avoid_: provider, backend, translator

**AI Engine**:
A Translation Engine backed by an AI model the user already pays for or owns, such as their Claude, ChatGPT, or Grok subscription.
_Avoid_: LLM backend, AI provider

**Target Language**:
The language a translation is written in; Chinese Source Text goes to English, everything else goes to Chinese.
_Avoid_: output language

### Look

**Design System**

Shared colours, type sizes and radii live in [Theme.swift](Sources/Glossa/Theme.swift).

**Accent Theme**

Choose Mist Indigo (default), Teal or Sky Blue in Settings → General. The accent marks primary actions, selection and focus. Success uses a separate colour in light and dark appearances.
