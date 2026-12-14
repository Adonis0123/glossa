# Glossa

[简体中文](README.zh-CN.md) · [Install](#install) · [Shortcuts](#shortcuts) · [Privacy](#privacy) · [Build from source](#build-from-source)

**Copy one word from a screenshot. Translate the rest only if you need it.**

Press `⇧F6`, drag over a ticket and click the booking code. Press `Return` to copy just that code and close the window. It works offline, right on your Mac.

Glossa lives in the macOS menu bar. Point to a word and press `F5` to see what it means in context. Want to read the whole ticket? Capture it with `F6` to see the translation in place.

![An English rail ticket in Glossa. Only the booking code MAPLE42 is selected. The rest of the ticket stays visible.](docs/images/select-en.png)

**Try the ticket above.** From the menu bar, choose **Setup Guide → Try It**. Click `MAPLE42` and press `Return`. Paste into Notes and you should see just those seven characters. No account, language packs or screen access required.

## Install

**Requires macOS 26 or later.** Glossa is currently available [from source](#build-from-source). There is no public installer yet. A Windows version is planned.

When a signed build is posted to [Releases](https://github.com/Adonis0123/glossa/releases), download the `.dmg`, drag **Glossa** to **Applications** and open that copy. Look for Glossa in the menu bar at the top of your screen. See the release notes for its signing and Apple notarization status.

<details>
<summary><strong>First launch, permissions and updates</strong></summary>

![Glossa Setup Guide with a practice ticket and separate permission controls](docs/images/setup-en.png)

| To do this | Allow this |
|---|---|
| Type text, try the ticket or select text in an image you paste | No system permissions |
| Use global shortcuts or read a selection in another app | Accessibility |
| Capture a region or read a word from screen pixels | Screen Recording |

Open **Setup Guide** from the menu bar whenever you need it. Choose **Allow** only for features you use. Download the language pair there for offline Apple Translation. If macOS asks you to reopen the app, open the copy in Applications.

**Settings → Updates** shows the build and its update channel. A release with an update key can check for new versions, verify signed downloads and install an update when you quit. Automatic checks and downloads are optional. Local builds require a manual install. See the [release guide](docs/release.md).

</details>

## Shortcuts

| Default | What happens |
|---|---|
| `⇧F6` | **Capture Text**. Drag over a region. Click a word or drag across lines. |
| `F6` | **Capture and Translate**. Copy the original image to the clipboard and start translating. |
| `F7` | **Reopen Last Screenshot** with its existing text, edits and results. |
| `F5` | **Look up text**. Read a selection first, or the sentence under your pointer. |
| `⇧F5` | **Type to translate.** Edit the original on the left and read the translation on the right. |

Already drawing a box? Press **`Tab`** to switch between selecting text and translating. The same rectangle stays in place. Move it with Space, hold `⌥` for a magnifier, or press `Esc` to cancel.

All shortcuts are optional. Clear a binding with × or Delete in **Settings → Shortcuts**. **Clear All** stops the global keyboard listener. Use the menu bar instead, or **Undo Clear** to restore your bindings. Hold `fn` if the top row controls media. Upgrades preserve existing shortcuts and cleared bindings. If you used `⌥T` for lookups, it stays under **Point or select** as a second key.

## Copy exactly what you need

- **One word.** Press `⇧F6` and drag. You can click a word before recognition finishes. A small ring marks your spot. Use `⌘C` to keep the window open or `Return` to copy and close. Click a time, a ratio such as `16:9`, an email address or a code like `AX-941` to select the whole value. Double-click to extend a selection across consecutive Chinese characters.
- **Several lines.** Drag across the image, Shift-click to extend, or switch to **Text** (`⌘2`). Switch back to **Image** (`⌘1`) without losing your place, even if the same word appears twice. `⌘A` selects everything. With no selection, `⌘C` copies all recognized text. `Esc` clears the selection before closing.
- **An image you already have.** Choose **Select Text in Clipboard Image** from the menu. In the image window, `⌘V` uses the current mode. Pasting an image leaves the last screen capture available on `F7`. If the clipboard no longer contains an image, copy it again and retry from the same prompt.

Capture Text leaves your clipboard alone until you copy. If you generally want every line, turn on **Settings → Screenshots → Copy all text on Capture Text**. To translate, select a passage and click **Translate Selection**, or clear it and translate the whole image. Glossa reuses the text it already recognized.

## Read a word in context

![Glossa highlights jumps in the original sentence and 跳过 in its Chinese translation](docs/images/hover-en.png)

Point at *jumps* and press `F5`. The translation shows how the word is used in this sentence. Select a different phrase, look it up and return to the original sentence. Use the pencil to correct the original.

When another app does not expose text, Glossa can read the area around the pointer. Apple Translation can highlight matching words on macOS 26.4 or later with a compatible SDK. When the match is uncertain, you can still look up the word separately.

## Type on the left, read on the right

![Glossa translates 苹果 on the left to Apple on the right](docs/images/input-en.png)

Press **`⇧F5`** or choose **Translate Text** from the menu bar. Press the shortcut again to focus the same draft. Select and copy text on either side. Use the arrows between the languages to translate the result back.

With the language packs installed, Apple Translation updates short text as you pause. For an online engine or a long paste, press `Return` or click **Translate** to submit. Use `⇧Return` for a new line. Closing the window with `Esc` discards the draft.

Click the pencil to edit a lookup, including one inside a screenshot. Glossa keeps the original translation visible until you press `Return` to translate the edit or `Esc` to cancel it.

## Translate the whole picture

![Glossa shows the ticket beside a Chinese translation, preserving the time, platform, seat and booking code](docs/images/capture-en.png)

After `F6`, you can paste the **original image** in another app while Glossa translates. Switch between **Compare**, **Translation** and **Text** with `⌘1`, `⌘2` and `⌘3`. In Text, fix a misread line to translate just that paragraph. Editing the translation redraws the image locally. Retry only failed paragraphs, copy the translated image with `⇧⌘C` or save a PNG with `⌘S`.

Close the window and press `F7` to return. Completed work is reused. If you closed it early, choose **Resume Translation**. With no saved screenshot, the key passes through to other apps.

## Choose a translator

**Apple Translation is the default.** With language packs installed, translations run on this Mac. Glossa translates Chinese to English and other languages to Simplified Chinese. Change either language above the result.

![Apple Translation in Glossa, showing installed languages and the button to manage them](docs/images/engines-en.png)

Go to **Settings → Engines → Apple Translation** to check English and Simplified Chinese. If either is missing, choose **Download Guide**. **Manage Languages** opens System Settings, where you can download other languages or remove a language. Other apps use these same packs. Glossa checks again when you return.

You can sign in with ChatGPT where supported, use your signed-in Claude Code installation, or supply a Google Cloud Translation or OpenAI-compatible API key. Providers may charge for usage. Glossa never imports another app’s credentials. See [engine access](docs/adr/0002-engines-use-only-the-users-own-officially-permitted-access.md).

Switch engines for one translation from the result. **Set as Default** changes future translations. Connecting a provider leaves your choice intact. When upgrading, Glossa keeps manual choices and restores Apple for engines it previously selected automatically.

- **ChatGPT** stays selected even when it takes longer than five seconds to reply. You can retry or switch to Apple Translation yourself. This applies to screenshot translations too.
- Other online engines may show a labelled Apple preview for short English–Chinese text. If they fail or stay silent for five seconds, Glossa can finish with Apple Translation.

## Make Glossa yours

Choose **Mist Indigo**, **Teal** or **Sky Blue** in **Settings → General**. Open windows update immediately. You can also change the interface language here without changing your translation languages.

![Glossa General settings with Mist Indigo selected, next to Teal and Sky Blue](docs/images/settings-en.png)

## Privacy

- **Capture Text runs locally.** Selecting and copying text makes no translation request. If you explicitly translate a selection with an online engine, it receives only that text from the image. Whole-image translation sends recognized text. Screenshot pixels stay on your Mac.
- No telemetry or translation history on disk. Credentials live in a private file readable only by your user account. Configured services and signed update checks connect directly to their providers.
- **Settings → Screenshots** controls automatic image copy, automatic text copy and keeping one capture in memory separately. Forgetting the capture preserves the open document. Quitting clears in-memory history. Neither action clears your clipboard or files you saved. Automatic copies are local to your Mac and respect newer writes. Clipboard managers may keep their own copies.
- **Settings → Privacy** clears and disables reuse of up to 128 completed translations held for up to two minutes. When both reuse and screenshot retention are on, one pointer crop of up to 4 MiB can be reused for two seconds after checking fresh pixels.

## Build from source

Use a Mac with Swift 6.2 or newer and the Command Line Tools for macOS 26. From the project root, run `swift build` and `swift test`. Full Xcode is optional.

For a local install, [set up a stable code-signing identity](docs/release.md#local-development) once, then run `scripts/install-dev.sh`. It verifies the new app, keeps a rollback copy and opens the installed bundle through Launch Services. For UI work, use `scripts/preview.sh pickSelected`. Always launch the app bundle. Running the executable directly from a shell is unsupported.

[Contributing](CONTRIBUTING.md) · [Specification](docs/spec.md) · [Glossary](GLOSSARY.md) · [Capture and updates](docs/architecture/2026-12-14-text-capture-and-updates.md) · [Releases](docs/release.md) · [GPL-3.0](LICENSE)
