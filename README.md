# ![Keyling](docs/images/keyling.webp)

<p align="center">
  <a href="README.zh-CN.md">简体中文</a> ·
  <a href="#install">Install</a> ·
  <a href="#write-english-in-place">Write</a> ·
  <a href="#read-and-copy-from-the-screen">Read</a> ·
  <a href="#snip-and-pin">Snip and pin</a> ·
  <a href="#clipboard-history">Clipboard</a> ·
  <a href="#shortcuts">Shortcuts</a> ·
  <a href="#privacy">Privacy</a>
</p>

<p align="center">
  <strong>Press a key. Whatever is in front of you gets done, right there.</strong><br>
  Write in Chinese and press <kbd>F8</kbd> to turn it into English. Point at a word and press <kbd>F4</kbd> to see what it means here.<br>
  On a Mac you can also snip, pin and find what you copied.<br>
  Free, open source and native. Start without an account or an API key, or plug in your own AI.
</p>

![A Chinese prompt in an Orca chat box turns into English after one press of the shortcut, then back into Chinese after another. The skill name, image and code name stay in place.](docs/images/write-en.webp)

<p align="center">
  <strong><a href="https://github.com/Adonis0123/keyling/releases/latest/download/Glossa.dmg">↓ macOS disk image (.dmg)</a></strong> · macOS 26+ · Apple silicon (Intel not supported) · <a href="https://github.com/Adonis0123/keyling/releases/latest">Release notes</a> · <a href="#macos-install">macOS setup</a><br>
  <strong><a href="https://github.com/Adonis0123/keyling/releases/download/win-v0.6.1/Glossa-win-Setup.exe">↓ Windows installer</a></strong> · <a href="https://github.com/Adonis0123/keyling/releases/download/win-v0.6.1/Glossa-win-x64-0.6.1-portable.zip">Portable ZIP</a> · <a href="https://github.com/Adonis0123/keyling/releases/tag/win-v0.6.1">0.6.1 release notes</a> · <a href="#windows-install">Windows setup</a>
</p>

<p align="center">
  <a href="#windows-install"><img alt="Windows 10 22H2 / 11 x64" src="https://img.shields.io/badge/Windows-10%2022H2%20%2F%2011%20x64-1c1512?style=flat"></a>
  <a href="#macos-install"><img alt="macOS 26+" src="https://img.shields.io/badge/macOS-26%2B-1c1512?style=flat&amp;logo=apple&amp;logoColor=white"></a>
  <a href="https://github.com/Adonis0123/keyling/actions/workflows/ci-windows.yml"><img alt="Windows build and tests" src="https://github.com/Adonis0123/keyling/actions/workflows/ci-windows.yml/badge.svg?branch=main"></a>
  <a href="https://github.com/Adonis0123/keyling/actions/workflows/ci.yml"><img alt="macOS build and tests" src="https://github.com/Adonis0123/keyling/actions/workflows/ci.yml/badge.svg?branch=main"></a>
  <a href="LICENSE"><img alt="GPL-3.0 license" src="https://img.shields.io/badge/License-GPL--3.0-1c1512?style=flat"></a>
</p>

<p align="center"><sub>Keyling was called Glossa up to macOS 0.16 and Windows 0.5. Download files keep the old name. Those versions use F5 and Shift+F5 in place of F4 and Shift+F4.</sub></p>

## One key for each job

| Press | What happens | macOS | Windows |
|:---:|---|:---:|:---:|
| <kbd>F8</kbd> | [The Chinese you typed becomes English](#write-english-in-place), in the same text box. | ✓ | ✓ |
| <kbd>F4</kbd> | [Point at a word](#read-and-copy-from-the-screen) and see what it means in that sentence. | ✓ | ✓ |
| <kbd>F6</kbd> | Drag over part of the screen and read it in your language. | ✓ | ✓ |
| <kbd>Shift</kbd> + <kbd>F6</kbd> | Select and copy text from a picture of your screen. | ✓ | ✓ |
| <kbd>F1</kbd> | [Snip, mark up and redact](#snip-and-pin) a window, a control or an area. | ✓ | |
| <kbd>F3</kbd> | Pin a picture, text or color on top of your work. | ✓ | |
| <kbd>⌥⌘C</kbd> | [Find something you copied](#clipboard-history), even the words inside a picture. | ✓ | |

## Write English in place

**macOS 26+ and Windows.** Write to your coding agent in Chinese, then press <kbd>F8</kbd>. The Chinese in the box becomes English. Press it again to get your Chinese back.

- **The rest stays put.** Attached images, `/skill` names, `@file` mentions, code and links are kept as you wrote them.
- **You press send.** Keyling never sends the message for you.
- **Wrong meaning? Switch engines on the spot.** Apple Translation takes about 0.7 seconds and works offline, but it turned “超过十秒就重试一次” into “try again after more than ten seconds”. Pick Gemini on the small bar beside your text and the same line becomes “If any take longer than ten seconds, retry once”. That takes 1 to 1.5 seconds and sends your text to Google.

Tested in ordinary macOS and Windows text fields, the Orca chat box, and Claude Code and Codex running in Windows Terminal, Orca's terminal or Ghostty. Updating from macOS 0.9.0 moves the default key from <kbd>⌥F5</kbd> to <kbd>F8</kbd>, unless you chose your own. It may not work in remote desktops, at a plain shell prompt, or in fields that keep other software from reading them, such as online documents, and it leaves a draft alone when the draft is too long to fit on screen. Use <kbd>Shift</kbd> + <kbd>F4</kbd> for those. Other terminals are untested.

## Read and copy from the screen

![Keyling explains the word book inside a sentence about a window seat](docs/images/card-read-en.jpg)

**What does this word mean here?** Point at it and press <kbd>F4</kbd>. Keyling translates the whole sentence and highlights your word in both languages when it finds a match. [More about lookups](#translation-tips).

![A train ticket next to its Chinese translation in Keyling](docs/images/card-region-en.jpg)

**Which platform is it?** Press <kbd>F6</kbd> and drag over the ticket. [See the translated labels on macOS](docs/images/capture-en.jpg). **12** is the platform and **8A** is the seat.

**Need just the booking code?** Press <kbd>Shift</kbd> + <kbd>F6</kbd>, select the ticket, click `MAPLE42` and press <kbd>Enter</kbd>. Keyling copies those seven characters and closes the window. This works offline on both platforms.

<a id="snip-and-pin"></a>
## Snip and pin

**macOS only.** Press <kbd>F1</kbd>. The screen freezes and Keyling frames the window or control under your pointer. Click to take it, or drag your own area.

![A snip marked up with Keyling, with its annotation toolbar](docs/images/card-snip-en.jpg)

- **Mark it up in place.** Draw boxes, arrows, lines and freehand ink, or add text, numbered steps, a highlighter, a spotlight and measurements. Every tool has a single-letter key.
- **Hide what others should not see.** Cover it with a solid block, smart fill, mosaic or blur. For passwords and personal details, use the solid block. Copied and saved pictures have the cover baked in.
- **Pick any color.** Press <kbd>I</kbd>, aim with the magnifier and click to copy the color. Tap <kbd>Shift</kbd> to switch between HEX and RGB.
- **Keep it in view.** Press <kbd>⌘T</kbd> to pin the snip on top of your other windows, or <kbd>F3</kbd> to pin the picture, text or color you just copied. Scroll to zoom, double-click to close.
- **Read a pin.** Right-click it to select its text or translate it where it sits.
- **Go back.** While snipping, press <kbd>,</kbd> to step through your last 10 captures. They stay in memory and are gone when you quit, as are your pins.

Press <kbd>Return</kbd> to copy or <kbd>⌘S</kbd> to save. From the same frame, <kbd>F6</kbd> translates it and <kbd>Shift</kbd> + <kbd>F6</kbd> opens it so you can select and copy the text.

## Clipboard history

![The clipboard panel with recent clips and a search field](docs/images/card-clipboard-en.jpg)

**macOS only.** Turn it on in **Settings → Clipboard**, then press <kbd>⌥⌘C</kbd> to find what you copied earlier and <kbd>Return</kbd> to paste it.

- **Find it by typing.** Search covers text, file names and the words inside pictures. <kbd>⌘1</kbd> to <kbd>⌘9</kbd> paste directly, <kbd>⇧Return</kbd> pastes without formatting.
- **Keep what you use often.** <kbd>⌘S</kbd> files a clip in your library under a category you name, such as prompts, birthdays or IDs. Library items have titles and never expire. Add a category with **+**, right-click one to edit or delete it, and use **Edit with AI** in the library to rework a text before you accept it. Write `{{name}}` in a prompt and Keyling asks for it before pasting.
- **Pictures, videos and files.** A copied picture is kept whole. Videos and other files are remembered by where they are, even after you move or rename them, and Keyling says so when the original is gone.
- **Several at once.** Select with <kbd>Tab</kbd>, then press <kbd>Return</kbd> to paste them together, or <kbd>⌥Return</kbd> to paste one with each <kbd>⌘V</kbd>.
- **Do something with it.** <kbd>⌘K</kbd> translates, improves or shortens a prompt with your AI engine, annotates a picture or pins it to the screen.
- **Bring it along.** Import Markdown notes (a folder or a ZIP file), a CSV table, Alfred or Raycast snippets, or a TickTick backup. Export to the same formats except TickTick, or to a backup protected by a password.

Alfred uses <kbd>⌥⌘C</kbd> too. Turn off its clipboard history or choose another shortcut.

## Install

<a id="windows-install"></a>
### Windows

Both builds include .NET and run on **x64 PCs with Windows 10 22H2 or Windows 11**.
If Keyling is already running, choose **Quit Keyling** from the tray before switching builds. Otherwise, Windows will bring the running copy forward.

1. Download and run [**Glossa-win-Setup.exe**](https://github.com/Adonis0123/keyling/releases/download/win-v0.6.1/Glossa-win-Setup.exe). Setup checks for the Visual C++ runtime. The installer has no Authenticode publisher signature. Check the SHA-256 hashes on the [release page](https://github.com/Adonis0123/keyling/releases/tag/win-v0.6.1).
2. In the Setup Guide, choose **Download** for offline English ↔ Chinese translation and enhanced screenshot recognition (about 254 MB). No account is required. You can close the guide while the download runs. Open Keyling in the system tray and go to **Settings → Engines** to check progress.
3. Choose **Try offline** as soon as text translation is ready. Press **F8** to turn Chinese in a text field into English, **F4** over text or a selection, **Shift+F4** to type, or **F6** to capture a region. Version 0.5.1 and earlier use **F5** and **Shift+F5** instead of **F4** and **Shift+F4**. Try selecting text on the practice ticket while the download runs.

**Click outside an unpinned F4 result to dismiss it.** You can also press <kbd>Esc</kbd>. Pin the result to keep it open. You can switch to another app while editing a draft without closing it.

In **Settings → Engines**, choose Gemini or Google Cloud and follow the link beside the key field to visit the provider. To start quietly in the tray, turn on **Settings → General → Launch at login**. [Step-by-step installation help](install.md#windows).

**Upgrading from 0.1.3 or earlier?** Quit Keyling and run the 0.6.1 installer once. Your settings and downloaded models stay in place. From 0.1.4, the installed app checks for updates every 12 hours, downloads in the background and verifies the signed update before installing on quit. Open **Settings → Updates** to check now, restart to install or turn off automatic updates.

For a portable copy, extract **all** of [the portable ZIP](https://github.com/Adonis0123/keyling/releases/download/win-v0.6.1/Glossa-win-x64-0.6.1-portable.zip) and open the top-level `Keyling.exe`. To update, extract the new ZIP into a fresh folder. Both builds share settings and models for the current Windows account. If the local engine cannot load, check [Microsoft's Visual C++ x64 instructions](https://learn.microsoft.com/en-us/cpp/windows/latest-supported-vc-redist?view=msvc-170), then quit Keyling from the tray and reopen it.

<a id="macos-install"></a>
### macOS

The community build is self-signed and has no Apple notarization. [Download Glossa.dmg](https://github.com/Adonis0123/keyling/releases/latest/download/Glossa.dmg) directly in **Safari or Chrome** for **macOS 26 or later**. Avoid saving it in sandboxed Mac App Store versions of Feishu or WeChat: they may set quarantine flag `0x0004`, which can trigger `-10810` or `Operation not permitted` even after **Open Anyway** (download again in your browser if that happens). The ZIP is for in-app updates.

**macOS will block the first launch.** On macOS 15 and later, you need to approve **Keyling** at first launch (depending on the macOS version, **Glossa.dmg** may be blocked too). The alert says Apple could not verify it is free of malware — that means Apple has not checked this file, not that malware was found.

1. Run `shasum -a 256 ~/Downloads/Glossa.dmg` in Terminal. Compare the result with the **Glossa.dmg** line in `SHA256SUMS.txt` on the [matching release page](https://github.com/Adonis0123/keyling/releases). If they differ, delete the file.
2. Open **Glossa.dmg**, drag **Keyling** into **Applications**, then eject the disk image. (If macOS blocks **Glossa.dmg** on your system, click **Done** and approve **Glossa.dmg** using step 3 first.)
3. Launch **Keyling** from **Applications**. When macOS says it could not verify the app, click **Done** — the blue **Move to Trash** button deletes it. If the checksum matched and you trust this project, open **System Settings → Privacy & Security**, scroll down to **Security**, click **Open Anyway** next to **Keyling**, and confirm. Look for the pair of eyes in the menu bar at the top of the screen (a **T** up to 0.16). See [Apple’s guidance](https://support.apple.com/en-us/102445).

**Stop if the alert says the file is damaged, contains malware or will damage your Mac.** Do not open that copy.

**Try the ticket above.** Choose **Settings → Setup Guide → Try It** from the menu bar. Click `MAPLE42`, press <kbd>Return</kbd> and paste into Notes. Copying from the built-in ticket needs no account, language packs or system permissions.

<a id="ai-install"></a>
**Install on a Mac with AI**

Copy this into your assistant. If you're stuck, add just the file name and the exact alert, with personal details removed.

```text
Help me install Keyling on my Mac and copy MAPLE42 from the sample ticket.
Start where I am. Give one action and its expected result, then wait for me.
If my stage is unknown, just ask what I see. Skip steps I already completed.
Guide https://raw.githubusercontent.com/Adonis0123/keyling/main/install.md
Use only Glossa.dmg from https://github.com/Adonis0123/keyling/releases.
“Apple cannot verify” means neither confirmed malware nor confirmed safety.
If that alert is open, first suggest Done to keep the file, then wait.
Check the file I select against that release's SHA-256 locally if possible.
Otherwise show me how. Never guess. Ask only for a public release page or
version, never temporary download links, full screenshots or my files.
Stop for unknown origin, mismatch, damage or a threat.
Never bypass protections or ask for passwords.
Leave confirmations to me. Ask before changing my Mac.
The pair of eyes in the menu bar is Keyling. Click it → Settings → Setup Guide → Try It.
Click MAPLE42 and press Return to replace the clipboard. Paste to check.
No permissions are needed for the sample.
```

You can also share the [installation guide](install.md) with your assistant. Keep your installer and desktop screenshots private.

<details>
<summary>Which permissions do I need?</summary>

| Action | Permission |
|---|---|
| Type text, try the ticket or select text in a pasted image | None |
| Use global shortcuts or read selected text and words under the pointer in other apps | Accessibility |
| Capture a screen region or read a word in an image under the pointer | Screen Recording |

Open **Settings → Setup Guide** from the menu bar. Click **Allow** for the features you use. You can download language packs here too. If macOS asks you to reopen Keyling, launch it from Applications.

![Setup Guide with the practice ticket, permissions and offline language packs](docs/images/setup-en.png)

</details>

<details>
<summary>Installer, updates and replacing a local build</summary>

![Drag Keyling from the disk image into Applications](docs/images/install.png)

Drag Keyling into Applications before opening it.

Open **Settings → Updates**. If it says **Local build**, quit Keyling, drag the copy from the DMG into Applications and choose **Replace**. This one-time step keeps your settings and enables in-app updates.

Keyling downloads just the changes when a compatible patch is available. It uses the full ZIP if the patch is missing or fails. After you approve an update, you can close Settings while it downloads. Choose **Restart Keyling** when ready, or **Install on Quit** to keep working.

For automatic updates, turn on **Check for updates automatically**, then **Download in the background and install on quit**. Keyling verifies the download before installation. [Release guide](docs/release.md)

</details>

## Shortcuts

| Default | What you can do |
|:---:|---|
| <kbd>F4</kbd> | Translate your selection, or point at a word to see it in its sentence. |
| <kbd>Shift</kbd> + <kbd>F4</kbd> | Type or paste a draft on the left and read the translation on the right. Press <kbd>Return</kbd> / <kbd>Enter</kbd> to paste English back into the text field or terminal you came from. |
| <kbd>F8</kbd> | Turn the Chinese you wrote in an app or web text field into English in place. Press it again to bring the Chinese back. Also works in Claude Code and Codex inside a terminal. |
| <kbd>F6</kbd> | Translate a screen region and copy the original image by default. |
| <kbd>Shift</kbd> + <kbd>F6</kbd> | Drag an area and select text inside it. On a Mac, click a word anywhere on the frozen screen to copy it right away. |
| <kbd>F7</kbd> | Reopen the last screenshot with its edits and translations. |
| <kbd>F1</kbd> | Snip and annotate. macOS only. |
| <kbd>F3</kbd> | Pin what you copied. <kbd>Shift</kbd> + <kbd>F3</kbd> hides or shows all pins. macOS only. |
| <kbd>⌥⌘C</kbd> | Open clipboard history once you turn it on. macOS only. |

**Already drawing the box?** Press <kbd>Tab</kbd> to switch between copying text and translating. Hold Space to move the box, <kbd>Alt</kbd> on Windows or <kbd>⌥</kbd> on Mac to magnify the edge, and <kbd>Esc</kbd> to cancel.

<details>
<summary>Media keys and custom shortcuts on macOS</summary>

Hold <kbd>fn</kbd> if the top row controls media. Every shortcut is optional. In **Settings → Shortcuts**, click × or press <kbd>Delete</kbd> while recording a shortcut to clear it.

**Clear All** disables the assigned shortcuts. The menu still works. **Undo Clear** restores the previous set. Updates keep your custom and cleared shortcuts.

</details>

## Translation tips

**What does *book* mean here?** Point at *book* in each sentence and press <kbd>F4</kbd> without selecting any text.

Can I book a window seat?

I left my book on the train.

In Simplified Chinese, *book* translates to 预订 (to reserve) in the first sentence and 书 (a book) in the second.

**Compare models.** On Mac, click the engine name at the bottom left of the lookup window and pick one under **Model**. The same sentence is translated again right away, so you can compare speed and wording. The choice counts for this window only. Choose **Set as Default** to keep it.

**Look up another word.** On Windows and Mac, click *seat* in the original sentence once the translation appears. Keyling highlights the matching translation when available. Clicking a word sends no new request. Drag to select and copy text. If you open a word on its own, choose **Show Sentence** to go back.

**Try a phrase on Windows.** With offline English to Chinese translation, point at *off* in “The plane will take off at noon.” and press <kbd>F4</kbd>. Keyling can highlight 起飞 for *take off*. In “She took her coat off.”, the same word belongs to *took … off* (脱). Drag over *off* to look up just that word. If Keyling can’t match a word to the translation, choose **Look up general meaning**.

<p align="center">
  <img src="docs/images/windows-popover-hover-en.png" width="380" alt="Windows lookup for book in a sentence about a window seat">
  <img src="docs/images/hover-en.png" width="380" alt="macOS lookup highlights book and its translation 预订">
</p>

**Adjust popover text size.** In **F4** and **Shift+F4** popovers, click **A−** or **A+** to resize both sides from 70% to 160%. Click the percentage to return to **Auto**. Narrow popovers put these controls in the **Aa** menu. Keyling remembers this preference separately from Image Translate.

Auto uses the window size and checks how much room a completed lookup needs in both columns. While typing, the size stays steady. With the popover focused, use **Ctrl−** / **⌘−** to shrink, **Ctrl+** / **⌘+** to enlarge, or **Ctrl+0** / **⌘0** to reset.

**Read aloud.** Click the speaker beside the original or the finished translation—or press **⌘L** / **Ctrl+L** (original) and **⌘⇧L** / **Ctrl+Shift+L** (translation)—to hear the sentence aloud. Select any span first to read only your selection without opening word lookup. Click **1.0×** or press **⌘⌥L** / **Ctrl+Alt+L** to switch into **0.75×** slow shadowing mode. Click again to stop, or switch sides immediately.

You can play a draft before translating it. In Image Translate, each speaker reads your selection or the entire column in paragraph order, with OCR line breaks, times, numbers, and codes normalized automatically.

Open **Settings → Read Aloud** to install the default offline neural voice pack (**Matcha zh-en**, 133 MB), the optional high-fidelity **Kokoro v1.0** multi-speaker pack (350 MB), or lightweight **Piper** language packs—all verified by SHA-256 and streamed purely in memory. Without downloaded packs, Keyling silently falls back to the native system voice (macOS `AVSpeechSynthesizer` / Windows WinRT OneCore). Optional cloud neural speech (Gemini, Google Cloud, or OpenAI-compatible) stays strictly off by default until you turn it on.

Drag the six dots at the top to move the result. Click outside to dismiss a lookup, or pin it to keep the translation in view.

If the app doesn’t expose its text, Keyling reads the screen around the pointer. On Mac, matching highlights work with every AI engine, which lists the word pairs right behind its translation. With Apple Translation they need macOS 26.4 or later and a compatible build. If the match is uncertain, you can look up the word on its own.

<details>
<summary>Type a draft, translate it back or edit a lookup</summary>

![Translate Text showing 苹果 on the left and Apple on the right](docs/images/input-en.png)

Press <kbd>Shift</kbd> + <kbd>F4</kbd> or choose **Translate Text** from the tray or menu bar. Press the shortcut again to return to your draft. Copy from either pane, or click the arrows between the languages to translate the result back.

With the offline packs installed, short drafts translate when you pause typing. For long pastes or online engines, press <kbd>Enter</kbd> or click **Translate**. Use <kbd>Shift</kbd> + <kbd>Enter</kbd> for a new line.

Click the pencil to edit a lookup, including one inside a screenshot. The old translation stays visible until you press <kbd>Return</kbd> to translate the edit or <kbd>Esc</kbd> to cancel it.

</details>

<details>
<summary>Copy a word, a few lines or all the text in an image</summary>

On Windows, switch between **Image** and **Text** with <kbd>Ctrl+1</kbd> and <kbd>Ctrl+2</kbd>. Use <kbd>Ctrl+C</kbd> to copy and keep working, or <kbd>Enter</kbd> to copy and close.

**On Mac**

<p align="center">
  <img src="docs/images/select-en.jpg" width="640" alt="Only MAPLE42 selected on the train ticket, with Copy Selection and Translate Selection available">
</p>

- **Click before recognition finishes.** A ring marks your target. A click can select a whole time, ratio like `16:9`, email address or code like `AX-941`. Double-click to select adjacent Chinese characters up to punctuation, a space or a line break.
- **Select across lines.** Drag, then Shift-click to extend. Switch to **Text** with <kbd>⌘2</kbd> and back to **Image** with <kbd>⌘1</kbd>. Your selection stays on the same occurrence, even if a word appears twice.
- **Copy and keep working.** <kbd>⌘C</kbd> copies your selection, or all recognized text if nothing is selected. <kbd>⌘A</kbd> selects everything. <kbd>Return</kbd> copies a selection and closes the window. <kbd>Esc</kbd> clears the selection, then closes the window on a second press.
- **Already copied an image?** Press <kbd>⌘V</kbd> in the image window, or press <kbd>F3</kbd> to pin the image, then right-click it and choose **Select Text** or **Translate**. <kbd>⌘V</kbd> uses the current mode and leaves the screenshot saved for <kbd>F7</kbd> intact. If the clipboard has changed, copy the image again and retry.

By default, **Capture Text** leaves the clipboard alone until you copy or, on a Mac, click a word. To copy every line automatically, turn on **Copy all text on Capture Text** in **Settings → Capture & Pins** (**Screenshots** on Windows).

Click **Translate Selection** for just the passage you picked. Clear the selection to translate the whole image. Keyling reuses the text it already recognized.

</details>

<details>
<summary>Correct one line, export the translated image or resume a translation</summary>

With <kbd>F6</kbd>, Keyling copies the **original image** by default while it translates. You can paste it right away.

| View | What you can do |
|---|---|
| <kbd>Ctrl+1</kbd> / <kbd>⌘1</kbd> Compare | Read the original and translation side by side. Select and copy text from either image. |
| <kbd>Ctrl+2</kbd> / <kbd>⌘2</kbd> Translation | Copy the translated image with <kbd>Ctrl+Shift+C</kbd> / <kbd>⇧⌘C</kbd> or save a PNG with <kbd>Ctrl+S</kbd> / <kbd>⌘S</kbd>. |
| <kbd>Ctrl+3</kbd> / <kbd>⌘3</kbd> Text | Correct a recognition error to retranslate just that paragraph. Edit the translation to redraw the image locally. |

**Adjust translation text.** Keyling fits each paragraph to the available space. Use **A−** and **A+** in the Image Translate toolbar to adjust the size from 70% to 160%. Click the percentage to return to **Auto**. In a narrow macOS window, open the **Aa** menu. Keyling remembers your choice and redraws the image locally. Copying or saving the image keeps the new layout.

Retry just the paragraphs that failed. If you closed the window mid-translation, press <kbd>F7</kbd> and choose **Resume Translation**. Completed work stays intact. Without a saved screenshot, <kbd>F7</kbd> passes through to other apps.

</details>

## Choose a translator

Windows uses Offline Translation and macOS uses Apple Translation. Download the language packs once. Neither needs an account or an API key.

| Engine | What you need |
|---|---|
| Offline Translation · Windows | English ↔ Chinese packs in **Setup Guide** or **Settings → Engines**. |
| Apple Translation · macOS | Language packs on your Mac. |
| ChatGPT | Sign in with a supported ChatGPT account. |
| Gemini | A [Google AI Studio key](https://aistudio.google.com/apikey). Review the usage terms below. |
| Claude Code | A local installation you’ve already signed in to. |
| Google Cloud Translation | A [Google Cloud API key](https://console.cloud.google.com/apis/credentials) for Cloud Translation. |
| API Key | An OpenAI-compatible endpoint and its key. |

Switch engines at the bottom of the result for one lookup. Choose your default in **Settings → Engines**. Connecting an engine leaves your default alone. Online services may charge for usage.

<details>
<summary>Manage language packs and test an engine</summary>

On Windows, **Settings → Engines → Offline Translation** shows download progress and lets you retry. On macOS, **Settings → Engines → Apple Translation → Manage Languages** opens the system language settings. Removing a pack affects other Mac apps that use it.

**Try one sentence.** In **Settings → Engines**, configure an engine and click **Test Translation**. Keyling translates the English example into Chinese and shows the time to first text and completion. It skips the cache, never reads your clipboard and uses only that engine. Online tests may count toward your quota.

![Apple Translation settings on macOS with language packs and Test Translation](docs/images/engines-en.png)

**Slow reply?** ChatGPT, Claude Code, API Key and Gemini show text as it arrives. After 1.5 seconds without a reply, you can switch to the local engine if its language packs are available. Google Cloud can use a local preview and automatic fallback for short English–Chinese requests.

**Use the dedicated Gemini engine.** Choose **Gemini**, enter a key from [Google AI Studio](https://aistudio.google.com/apikey), confirm eligibility and save. Gemini 3.5 Flash-Lite uses its own key, separate from Google Cloud Translation. An existing Gemini configuration under **API Key** still works. Enter your key again to use the dedicated engine.

Read [Google’s terms](https://aistudio.google.com/docs/terms) and check [supported regions](https://aistudio.google.com/docs/available-regions). The Gemini API is for developers aged 18 or older building for professional or business use. Distributing a client to users in the EEA, UK or Switzerland requires paid services. Google may use free-tier input and output for product improvement, including human review. Leave out sensitive information.

![Gemini settings with a separate key field and eligibility information](docs/images/gemini-en.png)

**Reading a menu?** For common English commands like `Open`, Keyling can show a separate Simplified Chinese menu meaning such as 打开 when Apple translates the word differently. Click the adjacent copy button to copy just that meaning.

</details>

<details>
<summary>Change the interface language or accent color</summary>

In **Settings → General**, choose **Keyling Yellow** (the default), **Arc Blue**, **Arc Emerald** or **Arc Charcoal** (or switch directly from the translation popover header). Open windows update immediately. Changing the interface language leaves your translation languages alone.

![General settings with Keyling Yellow selected alongside Arc Blue, Arc Emerald and Arc Charcoal](docs/images/settings-en.png)

</details>

## Privacy

**With the built-in offline engine, the text and screenshots you translate stay on your device.** That is Apple Translation on macOS and Offline Translation on Windows, and it is what Keyling starts with. Text recognition (OCR) always runs there too, and copying text sends no translation request.

If you choose an online engine, it receives the text you translate. When you translate a whole image with an AI engine that can read pictures (ChatGPT, Gemini, Claude Code and most API Key models), Keyling also sends a scaled copy of the image so the engine can correct recognition errors. Turn off **AI Vision** in the Image Translate window to send only the recognized text. On a Mac, a snip you redact and translate straight away is never sent as an image. Once you save or copy it and open or paste it again, Keyling no longer knows it was redacted and may send the redacted picture. Turn off **AI Vision** first if only text should leave your Mac. Google Cloud Translation receives text only.

Keyling collects no telemetry and writes no translation history to disk. Clipboard history on macOS is off until you turn it on. It connects directly to your chosen engine. Updates are checked separately. Windows encrypts saved credentials for your current account using DPAPI. On macOS the credentials file is readable only by your user. Keyling does not read other apps’ saved credentials.

<details>
<summary>Control the clipboard, last screenshot and translation cache</summary>

- **Settings → Capture & Pins** (**Screenshots** on Windows) has separate switches for copying images, copying text and keeping the last screenshot. **Forget Captures** leaves your open window intact. Quitting clears in-memory history. Neither action clears the clipboard or deletes saved files.
- While **Capture Text** is open, Keyling reads the frozen screen on this Mac so text is ready when you let go. Text outside your selection is discarded when you finish or cancel.
- <kbd>F8</kbd> borrows the clipboard for a moment to paste, then puts back what you had copied (Windows excludes temporary pastes from Win+V Clipboard History). In a macOS terminal it also copies the visible text to find your draft; clipboard managers may keep that copy.
- Automatic copies use the local clipboard and respect newer copies. Clipboard managers may keep their own copies.
- **Shortcut conflicts (macOS)** show up in **Settings → Shortcuts**. Keyling knows the shortcuts macOS uses and those another app holds exclusively. Most apps register keys in a way nobody can see, so for a few known ones, such as Alfred, it can only say that they may use the same key.
- **Clipboard history (macOS)** stays on your Mac in an encrypted database, for 30 days unless you choose otherwise. The key is a file only your user account can read, so a copied database is useless on its own, but anyone who can use your account can open it. Keyling skips what password managers mark as secret and the apps you exclude. Items in a private category are masked in lists and never sent to an AI engine. Anything else is sent only when you pick an AI or translate action. One switch, off by default, also sends the start of an item you are saving to suggest a title; it skips private categories and likely secrets. Screenshots and text that Keyling itself copies are part of the history too; exclude Keyling if you do not want them. The first time you paste a file from your Desktop, Documents or Downloads, macOS asks whether Keyling may read that folder; without it, macOS removes the file from the clipboard. Files are not copied into the history, unless you turn on **Keep files from chat apps and caches**. Those apps delete their files after a while, so Keyling then keeps a copy, unencrypted, up to 200 MB each and 2 GB in all, and deletes it soon after the clip. For more caution, the settings can ask for Touch ID and clear likely keys and one-time codes after 10 minutes.
- **Settings → Privacy** lets you clear or disable reuse. The cache holds up to 128 completed translations for up to two minutes. With reuse and screenshot retention enabled, Keyling can reuse one pointer crop of up to 4 MiB for two seconds after checking that the pixels still match.

</details>

## Build from source

Keyling ships two native apps from one monorepo, sharing declarative design tokens, bilingual UI copy, engine prompts (`shared/`), and cross-platform conformance fixtures (`shared/conformance/`).

### macOS (Swift 6.2+ / AppKit + SwiftUI)

Use Swift 6.2 or later and the Command Line Tools for macOS 26. Full Xcode is optional. Run these commands from the project root.

```sh
swift build
swift test
```

For a local install, [set up a stable code-signing identity](docs/release.md#local-development) once, then run `scripts/install-dev.sh`. The script verifies the build, keeps a rollback copy and opens the installed app through Launch Services. For UI work, run `scripts/preview.sh pickSelected`. Always launch the app bundle. Running the SwiftPM executable directly is unsupported.

<a id="windows-native-client"></a>
### Windows (C# / .NET 10 + WPF)

The native Windows client (`windows/Glossa.sln`) targets Windows 10 22H2 (64-bit) and Windows 11 with zero cross-platform WebView or FFI overhead:

- **Capture & windowing**: Non-activating `WS_EX_NOACTIVATE` Result Popover, `WH_KEYBOARD_LL` conditional single-key shortcut monitor with async focus/IME tracking, UI Automation text & selection lookup, lossless `Ctrl+C` fallback excluding temporary reads from `Win+V` Clipboard History, and `PerMonitorV2` borderless multi-monitor screen capture.
- **Local OCR, offline translation & secrets**: Official `PaddlePaddle` PP-OCRv5 Mobile ONNX models (~21.4 MB) with WinRT `Windows.Media.Ocr` fallback, on-demand quantized MarianMT / Opus-MT (`Xenova/opus-mt-en-zh` & `Xenova/opus-mt-zh-en`) ONNX Runtime Beam-2 CPU offline neural translation with pure-C# SentencePiece Unigram tokenization, local Windows OneCore Read Aloud voices, DPAPI current-user credential encryption (`%LOCALAPPDATA%\Glossa\secrets.dat`). Windows releases use separate `win-v*` tags. See the [Windows specification](docs/windows/spec.md) and [signed update release guide](docs/windows/release.md).

```powershell
# Verify shared L1 contracts and build/test the Windows solution (.NET 10 SDK)
python shared/scripts/generate.py --check
dotnet build windows/Glossa.sln
dotnet test windows/Glossa.sln

# Launch isolated stubbed UI previews or batch-render all scene screenshots
powershell -ExecutionPolicy Bypass -File windows/scripts/preview.ps1 -Scene popover-hover
powershell -ExecutionPolicy Bypass -File windows/scripts/screenshots.ps1

# Build setup and portable packages in windows/build/releases using the pinned Velopack version.
powershell -ExecutionPolicy Bypass -File windows/scripts/pack.ps1
```

**Found a recognition error?** [Open an issue](https://github.com/Adonis0123/keyling/issues/new) with a made-up example, your OS version and the text you expected. Keep private screenshots and credentials out of issues.

[Contributing](CONTRIBUTING.md) · [Windows Spec](docs/windows/spec.md) · [Release guide](docs/release.md) · [GPL-3.0](LICENSE)
