# Glossa

[简体中文](README.zh-CN.md) · [Install](#install) · [Shortcuts](#shortcuts) · [Privacy](#privacy) · [Build from source](#build-from-source)

Glossa is a macOS menu bar app for translating text and selecting words in screenshots.

**Copy a booking code without retyping it.**

Press `⇧F6`, drag across the ticket, click `MAPLE42`, and press `Return`. Glossa copies just those seven characters and closes the window. Text recognition runs on your Mac. You can translate later if you need to.

![A red train beside a glacier lake on a Vancouver to Jasper ticket, with Glossa highlighting only the booking code MAPLE42](docs/images/select-en.jpg)

**Try it with the sample ticket.** Open **Setup Guide → Try It** from the macOS menu bar, click `MAPLE42`, press `Return`, and paste into Notes to see those seven characters. No account, language packs, or screen permissions are needed.

- Press `⇧F5` to type on the left and read the translation on the right.
- Press `F5` over a word to look up its meaning in context.
- Press `F6` to capture a region and translate it in place.

## Install

**macOS 26 or later · Apple silicon and Intel**. A Windows version is planned.

1. Go to [Glossa Releases](https://github.com/Adonis0123/glossa/releases) and download **`Glossa.dmg`**. If the file is missing, there is no public installer yet. Developers can [build from source](#build-from-source).
2. Double-click `Glossa.dmg` and drag **Glossa** into **Applications**.
3. Open **Glossa** from Applications. Click its icon in the menu bar and choose **Setup Guide → Try It**.

![Drag Glossa on the left to the Applications folder on the right in Finder](docs/images/install.png)

**First launch blocked?** Community builds use the project’s own signature and have no Apple notarization. Only if you have verified the source and trust this build, follow [Apple’s instructions](https://support.apple.com/en-us/102445) in **System Settings → Privacy & Security**. Stop if macOS reports malware or a damaged app.

<details>
<summary><strong>First launch, permissions and updates</strong></summary>

![Glossa Setup Guide with a practice ticket and controls for each permission](docs/images/setup-en.png)

| What you want to do | Permission needed |
|---|---|
| Type text, try the sample ticket or select text in a pasted image | None |
| Use global shortcuts, read selected text or look up text under the pointer | Accessibility |
| Capture a screen region or read a word in an image under the pointer | Screen Recording |

Open **Setup Guide** from the menu bar anytime. Click **Allow** only for the features you plan to use. You can also download the language pair there for offline Apple Translation. If macOS prompts you to reopen Glossa, launch the copy inside Applications.

**Settings → Software Update** displays the current build and update channel. Releases with an update key can check for new versions, verify signed downloads and install updates when you quit. Automatic checks and downloads are optional. Local builds must be updated manually. See the [release guide](docs/release.md).

</details>

## Shortcuts

| Default | Action |
|---|---|
| `⇧F6` | **Capture Text**. Drag over a region, then click a word or drag across lines. |
| `F6` | **Capture and Translate**. Translate a region and copy the original image by default. |
| `F7` | **Reopen Last Screenshot** with its text, edits and results intact. |
| `F5` | **Look up text**. Reads selected text first, or the sentence under your pointer. |
| `⇧F5` | **Type to translate.** Write or paste on the left and read the translation on the right. |

While drawing a capture box, press **`Tab`** to switch between selecting text and translating without moving the rectangle. Hold Space to reposition it, hold `⌥` for a magnifier, or press `Esc` to cancel.

Every shortcut is optional. Remove a binding with × or Delete in **Settings → Shortcuts**. **Clear All** turns off the global keyboard listener so you can use the menu bar instead, and **Undo Clear** brings your bindings back. Hold `fn` if your top row controls media. Upgrades keep your custom shortcuts and cleared bindings. If you previously used `⌥T` for lookups, it remains as a second key under **Point or select**.

## Copy exactly what you need

- **One word or code.** Press `⇧F6` and drag. You can click a word before recognition finishes, and a small ring marks your target. Press `⌘C` to copy and keep the window open, or `Return` to copy and close. Clicking a time, a ratio like `16:9`, an email address or a code like `AX-941` selects the entire token. Double-click to expand across consecutive Chinese characters.
- **Multiple lines.** Drag across the image, Shift-click to extend, or switch to **Text** (`⌘2`). Switch back to **Image** (`⌘1`) without losing your selection, even when the same word appears twice. Press `⌘A` to select everything. With nothing selected, `⌘C` copies all recognized text. Press `Esc` once to clear a selection and again to close the window.
- **An image already on your clipboard.** Choose **Select Text in Clipboard Image** from the menu bar. Inside the image window, `⌘V` follows your current mode. Pasting an image does not overwrite the screen capture saved for `F7`. If your clipboard no longer holds an image, copy it again and retry from the prompt.

By default, Capture Text leaves your clipboard alone until you copy. If you usually want all lines, enable **Settings → Screenshots → Copy all text on Capture Text**. To translate from here, select a passage and click **Translate Selection**, or clear the selection to translate the whole image. Glossa reuses the text it already recognized.

## Read a word in context

![Glossa highlighting jumps in the English sentence and 跳过 in the Chinese translation](docs/images/hover-en.png)

Point at *jumps* and press `F5`. Glossa shows what the word means in that sentence. You can select another phrase, look it up and return to the original sentence. Click the pencil to edit the source text.

If an app does not expose its text, Glossa reads the area around your pointer instead. Apple Translation can highlight matching words on macOS 26.4 or later with a compatible SDK. When a match is uncertain, you can still look up the word on its own.

## Type on the left, read on the right

![Glossa translating 苹果 on the left side into Apple on the right side](docs/images/input-en.png)

Press **`⇧F5`** or choose **Translate Text** from the menu bar. Press the shortcut again to return focus to the same draft. You can select and copy text from either side, or click the arrows between languages to translate the result back.

When language packs are installed, Apple Translation updates short text as you pause. For online engines or long pastes, press `Return` or click **Translate**. Press `⇧Return` for a new line. Pressing `Esc` closes the window and discards the draft.

Click the pencil to edit any lookup, including one inside a screenshot. Glossa keeps the previous translation on screen until you press `Return` to translate the edit or `Esc` to cancel.

## Translate the whole picture

![Glossa displaying the rail ticket beside its Chinese translation with time, platform, seat and booking code preserved](docs/images/capture-en.jpg)

By default, the **original image** is ready to paste as soon as you finish a capture with `F6`, while Glossa translates. Switch between **Compare**, **Translation** and **Text** with `⌘1`, `⌘2` and `⌘3`. In Text view, fixing a misread line retranslates only that paragraph, and editing the translation redraws the image locally. You can retry only failed paragraphs, copy the translated image with `⇧⌘C` or save a PNG with `⌘S`.

If you close the window, press `F7` to bring it back with completed work preserved. If you closed it mid-translation, choose **Resume Translation**. When no screenshot is saved, `F7` passes through to other apps.

## Choose a translator

**Apple Translation is the default.** With language packs installed, Apple Translation runs locally on your Mac. Glossa translates Chinese to English and other languages to Simplified Chinese. You can change either language above the result.

![Glossa engine settings for Apple Translation showing installed languages and the Manage Languages button](docs/images/engines-en.png)

Open **Settings → Engines → Apple Translation** to check English and Simplified Chinese. If either is missing, click **Download Guide**. **Manage Languages** opens System Settings so you can add or remove packs shared with other apps. Glossa rechecks automatically when you return.

You can also sign in with ChatGPT where supported, use your signed-in Claude Code installation, or enter a Google Cloud Translation or OpenAI-compatible API key. Providers may charge for usage. Glossa never imports credentials from other apps. See [engine access](docs/adr/0002-engines-use-only-the-users-own-officially-permitted-access.md).

You can switch engines for a single translation right from the result, or click **Set as Default** for future ones. Connecting a new provider does not override your current choice. On upgrade, Glossa keeps manual selections and resets auto-selected engines back to Apple.

- **ChatGPT** stays selected even if a reply takes more than five seconds. You can retry or switch to Apple Translation manually. This applies to screenshot translations as well.
- Other online engines may display a labelled Apple preview for short English–Chinese text. If an engine fails or does not respond within five seconds, Glossa can finish with Apple Translation.

## Make Glossa yours

Pick **Mist Indigo**, **Teal** or **Sky Blue** in **Settings → General**. Open windows update right away. You can also change the app interface language here without affecting your translation languages.

![Glossa General settings showing Mist Indigo selected alongside Teal and Sky Blue](docs/images/settings-en.png)

## Privacy

- **Capture Text stays local.** Selecting and copying text sends no translation requests. If you translate a selection with an online engine, only that selected text leaves your Mac. Whole-image translation sends recognized text, while screenshot pixels stay on your Mac.
- Glossa collects no telemetry and writes no translation history to disk. Credentials are stored in a private file readable only by your user account. Configured translation services and signed update checks connect directly to their providers.
- **Settings → Screenshots** lets you toggle automatic image copy, automatic text copy and keeping one capture in memory independently. Forgetting the capture keeps the open document intact, and quitting clears in-memory history. Neither clears your clipboard or saved files. Automatic copies stay local to your Mac and respect newer clipboard writes, though clipboard managers may keep their own copies.
- In **Settings → Privacy**, you can clear and disable the in-memory cache. It holds up to 128 completed translations for up to two minutes. When both reuse and screenshot retention are enabled, one pointer crop of up to 4 MiB can be reused for two seconds after verifying fresh pixels.

## Build from source

Use Swift 6.2 or later and the Command Line Tools for macOS 26. Full Xcode is optional. From the project root, run `swift build` and `swift test`.

For a local install, [set up a stable code-signing identity](docs/release.md#local-development) once, then run `scripts/install-dev.sh`. The script verifies the build, keeps a rollback copy and opens the installed app bundle through Launch Services. For UI work, run `scripts/preview.sh pickSelected`. Always launch the app bundle. Running the SwiftPM executable directly from a shell is unsupported.

[Contributing](CONTRIBUTING.md) · [Specification](docs/spec.md) · [Glossary](GLOSSARY.md) · [Capture and updates](docs/architecture/2026-12-14-text-capture-and-updates.md) · [Releases](docs/release.md) · [GPL-3.0](LICENSE)
