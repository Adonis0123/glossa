# Glossa

A desktop translator that translates text anywhere on screen, whether under the pointer, in a selection, or inside an image, with a single key press.

## Language

### Ways to translate

**Hover Translate**:
Translates the sentence under the mouse pointer when the Trigger Key is pressed and highlights the word under the pointer. When the system returns an unambiguous match, Apple Translation also highlights the matching span in the translated sentence.
_Avoid_: mouseover, 取词, scan popup

**Selection Translate**:
Translates the text currently selected when the Trigger Key is pressed.
_Avoid_: 划线翻译, highlight translate

**Translate Text**:
Type or paste Source Text in the left pane to view the translation in the right pane. The input shortcut defaults to `⇧F5`. Short Apple Translation drafts update on device once typing pauses, while remote engines require explicit submission.

**Capture Text**

A local-only image workflow that stops after text recognition. You can select and copy a word or passage, or explicitly request translation of the selection or the entire image.

**Image Translate**:
Translates text found in an image, either from a screen region drawn after pressing the Image Shortcut or from an image pasted from the clipboard.
_Avoid_: OCR translate, screenshot translate, 粘贴图片翻译

**Image Text Copy**:
Lets the user select and copy text inside an image, whether the original text or its translation, just like ordinary text.
_Avoid_: OCR copy, 图片划线复制

**Image workspace**

A single window offering image and text views for Capture Text, plus comparison, translated image, and text views for Image Translate. Translation state, selections, and edits are scoped to each individual image document.

**Last Screenshot**

The most recent screen crop, along with its recognized text, translation progress, and saved edits. When enabled, it stays only in memory after you close the window. Pasting another image leaves it available.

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

An optional key for Capture Text, defaulting to `⇧F6` on new installations. During a capture, pressing Tab switches the purpose of the current rectangle.

**Reopen Shortcut**

An optional shortcut that opens the Last Screenshot, defaulting to `F7` when available. Reopening it does not read the clipboard or trigger a new engine request, and the menu item remains available even when the key is unassigned.

**Source Text**:
The text Glossa selects to translate, whether from a submitted draft, the pointer, a selection, or an image.
_Avoid_: input, original

**Result Popover**:
The small floating panel near the pointer that displays the Source Text and its translation. Both support text selection and plain-text copy.
_Avoid_: bubble, tooltip, popup window

**Apple Preview**:
An optional on-device translation shown while a compatible engine is still running. ChatGPT never shows a local preview, and the first nonblank response from the engine replaces it.

### Engines

**Translation Engine**:
A method for turning Source Text into a translation that runs on the user's own machine or account. Glossa itself provides no translation service.
_Avoid_: provider, backend, translator

**AI Engine**:
A Translation Engine that uses an AI model through your own authorized account or API key. ChatGPT and Claude Code are optional, and availability depends on your plan.
_Avoid_: LLM backend, AI provider

**Target Language**:
The language a translation is written in. Chinese Source Text translates to English, and everything else translates to Chinese.
_Avoid_: output language

### Look

**Design System**

Shared colours, type sizes, and radii are defined in [Theme.swift](Sources/Glossa/Theme.swift).

**Accent Theme**

Choose Mist Indigo (default), Teal, or Sky Blue in Settings → General. The accent highlights primary actions, selection, and focus, while success uses a separate colour in light and dark appearances.
