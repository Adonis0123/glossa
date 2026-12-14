# Glossa v1 spec (macOS)

Terms follow `../GLOSSARY.md`. Decisions with trade-offs are in `adr/`.

## Scope

- macOS 26+, Swift 6, menu-bar app with no Dock icon (ADR 0001). Windows comes later as a separate native app.
- GPL-3.0. A version tag can publish a drag-to-Applications DMG and a signed Sparkle update archive to the same GitHub Release. See [distribution and signing](release.md) for prerequisites. An unsigned update channel stays off. Local builds update manually.
- No telemetry, on-disk translation history or Glossa server. Credentials are stored in the user's private application-support directory with owner-only permissions. A previous store is read only for migration. Screenshot recognition is local. Remote engines receive requested text. Release update checks are independent of translation.

## Ways to translate

| Feature | Entry | Behaviour |
|---|---|---|
| Hover Translate | Trigger Key while the pointer is over text | Translates the sentence under the pointer and highlights the word under it. Text comes from the Accessibility API first, then a screenshot around the pointer plus Vision OCR. |
| Translate Text | `⇧F5`, menu bar → Translate Text… or the pencil in the Result Popover | Type or paste on the left and read the translation on the right. Repeating the shortcut refocuses the same editor. Return submits, Shift-Return inserts a line break. Empty input cannot be submitted. Closing discards the draft. |
| Selection Translate | Trigger Key with text selected | Reads the selection via Accessibility, falling back to a simulated Copy that restores the clipboard only while no newer write is detected. |
| Capture Text | `⇧F6`, Capture Text in the menu, or Select Text in Clipboard Image | Recognize one region on this Mac. Stop when the image and selectable text are ready. Only an explicit translation action may send text to an engine. |
| Image Translate | `F6`, Capture and Translate, or Translate Clipboard Image | Translate the crop or pasted image. Press `Tab` while drawing to switch purposes without redrawing. In the image window, `⌘V` loads a clipboard image in the current mode. |
| Image Text Copy | Same image window | Both panes are selectable and copyable: the original text on the left (from the recognised text) and the translated text on the right. A drag can start anywhere in a pane and selects from the nearest character. Selecting part of the left pane and pressing the Trigger Key translates only that part. |

The Trigger Key defaults to `F5`. On Apple keyboards use `fn F5` if the top row controls media. Plain character keys only trigger outside editable controls. A lookup can have a second optional key. New installations leave that second key unset. Upgrades preserve existing bindings. Only add the new input shortcut when F5 is still the lookup key and Shift-F5 is available. Explicitly cleared shortcuts stay clear.

Every shortcut is optional. Clear one with × or Delete during recording. Esc leaves the binding unchanged. Clear All stops the keyboard listener. Undo Clear restores the previous set. Explicit nulls stay unbound after relaunch. An older saved set without a Reopen Shortcut gets `F7` only if free. With no shortcuts, use the menu bar to translate a selection, type, capture, or reopen. The menu never treats the pointer on the status bar as the desired word. Older settings gain `⇧F6` only when their Image Shortcut is still `F6` and the chord is free. Never reactivate an explicitly unassigned shortcut.

## Screen capture and image workspace

- Either screen shortcut starts a new capture when idle. The overlay reads frozen display pixels. Hold Space to move the rectangle and Option to magnify its edge. Arrow keys adjust the active corner by one physical pixel or ten with Shift. Escape, right-click, an empty selection or a failed crop leaves the previous document and clipboard intact.
- The final crop owns its pixels independently of the frozen displays. By default, only a successful Capture and Translate crop starts automatic image copy. A PNG is encoded off the main thread and written to the local Mac clipboard. The operation is independent of OCR and translation. A newer copy wins if observed before the write. An automatic copy failure offers manual retry. Glossa never automatically copies the translated image.
- For translation the image window shows both images (`⌘1`), the translated image (`⌘2`) or a text comparison (`⌘3`). Zoom with `⌘+`, `⌘−` and `⌘0`. `⇧⌘C` copies the finished translation image. `⌘S` saves a PNG. `⌘C` copies selected plain text. In text view, correcting an original paragraph only retranslates that paragraph. Editing a translation repaints it locally. The original bitmap stays immutable.
- Capture Text starts with Image (`⌘1`) and Text (`⌘2`). Single-click a word in the image, double-click adjacent Han characters, drag across lines, or extend with Shift-click. If recognition is still running, mark the last click or drag in image coordinates. Apply it once on success. Close, failure and cancellation discard it. Never defer a clipboard write. A hover outline indicates a precise word box. Ambiguous boxes fall back to native text layout. A switch between Image and Text preserves the same occurrence and the same multi-line range, including emoji and combining marks. Select compact times, ratios, email addresses and identifiers as a unit when word boxes permit.
- In Capture Text, `⌘C` copies the current selection or all text if nothing is selected. `⌘A` selects the document. Return copies an active selection and closes only on success. Escape dismisses the current translation, clears the selection, then closes. These commands must not intercept an editor or sheet.
- A failed screen capture retries the mode selected at the time of failure, including a mode switched with Tab. A failed clipboard command retries from the clipboard, without requesting a screen capture. A missing last screenshot or empty pointer lookup offers both modes by name.
- Automatic text copy is off by default. If enabled, a new Capture Text screen crop may copy the text once after successful recognition while the clipboard is unchanged. Cancellation, paste, the setup example, reopening and empty results leave the clipboard alone. Recognition failures offer retry or recapture. Slow recognition leaves the source image visible.
- Translate Selection submits only selected text. Short ambiguous names may use nearby English evidence locally. Explicit language choices take precedence. Changing the selection dismisses its previous result. Translate Image switches the current document to the translation layout and reuses its recognized paragraphs.
- The Reopen Shortcut defaults to `F7` when free. Without a saved capture the key goes to the foreground app. Existing assignments take priority. The key can be changed or removed. A capture can also be opened from the menu bar. Reopening a finished capture does not read or write the clipboard, run OCR again or contact an engine. Closing an unfinished document cancels work. Reopening offers Resume for unfinished paragraphs. A clipboard image never replaces the Last Screenshot.
- Settings → Screenshots controls the default view, automatic image copy, automatic text copy and in-memory retention independently. Turning retention off stops intercepting the Reopen Shortcut and forgets the stored capture. Forgetting leaves the active window, system clipboard, exported files and the separate translation cache intact. Closing the app discards all retained documents. There is no on-disk screenshot history.
- Local image processing combines repeated text, preserves numeric labels, standalone uppercase alphanumeric codes and timecodes, and uses English context only for ambiguous short labels. The selected Apple engine may batch same-language requests in groups of up to 48. Missing results use the individual path with at most three concurrent requests. Online providers use only the individual path. Retry Failed preserves successes. Partial copy skips missing translations.

- Publish the original paragraphs as soon as recognition and grouping finish. Sample the pixel colours and type weights off the main thread while translating. Accept only the latest paint generation. In the transcript, selections span rows in one column and preserve paragraph breaks even as rows scroll offscreen.
- For a screen capture use accurate Vision recognition with automatic language detection, Simplified Chinese and English. On crops up to 3 million pixels, a read still pending after 850 ms may start one accurate bilingual pass. A completed automatic read wins while the backup is pending, including an empty result. An empty backup cannot preempt an unfinished automatic read. Only a small bilingual backup with a suspect Latin heading or a repeated mixed-case glyph may request one English check. Accept corroborated word boxes only on the same line, preserving punctuation, existing spaces and spelling. Larger images only retry an actual model error. A nearby, independently recognised `AI` can disambiguate `an Al` before a lowercase noun. This correction preserves hit-test offsets. Corrections to the recognised source are always possible in text mode.

## Result Popover

- Appears next to the pointer without stealing focus during capture. Explicit manual entry focuses the input. `Esc` cancels an edit or closes the popover. Pinning keeps it open across outside clicks.
- The app prepares one hidden panel after starting shortcuts. No keyboard focus or click monitor is requested until the panel appears. A loading indicator waits up to 10 ms on first use or 30 ms on later fast lookups. Results never wait for this delay.
- The two-pane editor remembers its size separately from the lookup window. At 640 points or wider a lookup also uses two panes. Only short Apple Translation drafts (at most 4,096 UTF-8 bytes) translate automatically, after a 250 ms pause plus local detection. Discard intermediate input-method composition. Long text and remote drafts wait for explicit submission. A changed draft immediately invalidates the prior result. An unsubmitted pencil edit keeps a labelled previous translation until cancelled or submitted. Inside a screenshot, the editor fits the selection card. Changing a typed draft from Apple to a remote engine waits for submission even after an automatic result. See [input and shortcuts](architecture/2026-12-14-translation-input.md).
- The original and translation scroll separately. The focused word scrolls into view when necessary. Use a drag, double-click or `⌘A` to select. The active selection takes precedence for `⌘C` and the footer action. Use the original's copy icon for its full text. A focused result with no selection copies the whole finished translation or the labelled local preview. Keep selected text stable when more output arrives.
- Hover Translate keeps the sentence. Look up the highlighted word or another selected phrase and return with Show Sentence. Reverse a finished translation using the arrows between the languages. Changing the request cancels previous work and ignores late results.
- Top row: source language (default Auto-detect) and Target Language with recently used languages; clicking one re-translates.
- Engine row: switch engine and re-translate.
- AI results stream in token by token. For English ↔ Simplified Chinese input up to 256 UTF-8 bytes, if a non-Apple engine other than ChatGPT is silent after 80 ms and Apple is ready, a single local preview may appear. It never downloads a pack. A preview is labelled and is replaced on the first nonblank piece, fallback, cancellation or error.
- Auto-detect weighs short Latin tokens, English vocabulary and word forms alongside local language probabilities. An explicitly chosen source takes priority. A failed ambiguous Latin lookup offers Try English when appropriate. Apple Translation never substitutes an unrelated installed language for a high-confidence detection.
- Target Language: Chinese Source Text goes to English, everything else to Chinese.

## Translation Engines (ADR 0002)

1. Sign in with ChatGPT through the browser.
2. API key for any OpenAI-compatible endpoint (Anthropic, Gemini, xAI, DeepSeek, local Ollama). Settings warn that Gemini free-tier data is used to improve Google's products.
3. Claude Code uses a local `claude` process with the configured model.
4. Apple Translation (on-device).
5. Google Cloud Translation with the user's own key.

Users can choose the model for each AI Engine. New installations use Apple Translation. Discovering an engine, signing in, saving credentials and refreshing offline language status preserve the default. Upgrade restores Apple only for an earlier automatic choice recorded as a ready AI engine with no explicit default. A one-time switch affects the current translation. Choose a default explicitly in General, Engines or the popover to change future requests.

Settings → Engines → Apple Translation checks English ↔ Simplified Chinese. If either direction needs setup, offer the download guide. Manage Languages opens the system list of shared translation languages. Keep manual directions visible if opening the system pane fails. Recheck on return and on manual refresh. macOS controls downloads and removal.

For ChatGPT, wait up to 30 s for the first nonblank piece. Never show a local preview or switch automatically, including for screenshot paragraphs. After 1.5 s of waiting or on failure the popover can offer an explicit switch to Apple when ready. Use the term prompt only for single-term popover requests. Keep the literal translation prompt for screenshot paragraphs. Other non-Apple engines can fall back to Apple on failure or after 5 s without output. Label the fallback in the popover.

Apple Translation reuses sessions by source, target and strategy. Individual English tokens up to 64 UTF-8 bytes use the low-latency strategy when installed and available. Short single-line English hover sentences up to 128 UTF-8 bytes use it for Simplified Chinese when available. Other sentences keep the default strategy.

Settings → Privacy controls short-lived reuse. Up to 128 complete results share a two-minute in-memory window. Keys include exact text, automatic vs. explicit source, target, engine and term lookup mode. Inputs over 2,048 UTF-8 bytes and outputs over 4,096 bytes bypass result storage. Configuration and account changes or disabling reuse retire the old cache. Failed, partial and fallback results never replace a primary answer.

For a hover sentence with a focused term, the selected Apple engine may attach position markers to one attributed translation on macOS 26.4 or later with a compatible compiler. Keep at most 96 positions per eligible input. Use the marker range to distinguish repeated words. A missing, disjoint or implausible result leaves manual word lookup available. The source and target may have different word orders. Other engines receive no new requests for matches. See [hover architecture](architecture/2026-12-13-hover.md).

With both reuse and screenshot retention enabled, nearby OCR lookups can reuse one region of at most 4 MiB for up to two seconds in memory. Sample fresh pixels on every press. Require an exact region and image match, including colour space and row layout. Invalidate in-flight inserts when clearing or disabling reuse.

## Interface and development

The language menu in onboarding and Settings → General switches between the system language, English and Simplified Chinese. This is independent of the source and target languages. Settings shows the build number. Its other sections cover shortcuts, screenshots, engines, privacy and software updates.

### First run and updates

The guide starts with a practice ticket. Opening it requires neither permissions nor language packs. It never replaces the last capture or triggers automatic copy. Manual input stays available. Request each permission only on a relevant user action. Recheck pending grants while the guide is active, at most once per second for one minute. Opening a mounted or translocated copy directs the user to Applications before asking for permissions.

Only a release with a valid public key, a canonical repository feed and both signature checks enabled may start Sparkle. Manual checks are available from Settings and the menu. The user controls scheduled checks and downloads. When a background check finds an update, a menu-bar indicator can wait for user attention. A local build shows manual installation guidance. See [the architecture snapshot](architecture/2026-12-14-text-capture-and-updates.md).

Choose Mist Indigo (the default), Teal or Sky Blue in Settings → General. Persist the choice independently of language and engine. Update open windows without restarting translation or losing a selection. Use `Theme` for primary actions, selection and focus in both appearances. Success uses the success palette. Shared copy and language controls should have the same meaning in every window.

Glossa requires a macOS app bundle. Start previews with `scripts/preview.sh`. `scripts/screenshots.sh --before HEAD` renders both appearances of fixture windows through Launch Services. The separate signed preview app requires stubs and an independent parent. Its automatic captures render its own views. They do not read the desktop. A missing signing identity or failed launch stops the script. The local installer checks for other running copies before and after staging. It verifies that the new app stays up for two seconds and reports missing or mismatched grants without resetting them.

## Acceptance scenarios

1. Hover over a sentence in Safari, Notes, Chrome, VS Code (Electron), and a screenshot in Preview, then press `F5`: the popover shows the translation of that sentence. Apple Translation should answer in under 1 s and a warm AI Engine should show its first token in under 1.5 s.
2. With plain `T` chosen as the Trigger Key, typing `t` in a text field, a browser address bar, a Slack/Electron input, and a terminal still types the letter.
3. Select text in any of the apps above and press `F5`: the selection is translated and the user's clipboard is unchanged afterwards.
4. Press the Image Shortcut (even with an image on the clipboard): the screen freezes and dims, dragging a region shows its size in pixels, and on release the image window opens with all the region's text translated; text can be selected and copied in both panes. `Esc` or right-click cancels and leaves any open image window as it was; without Screen Recording, onboarding opens instead and the next press captures.
5. Copy an image and choose "Translate Clipboard Image" in the menu-bar menu (greyed out while the clipboard holds no image), or press `⌘V` in the image window: that image is loaded and translated.
6. Open the setup ticket before granting permissions, copy its booking code, and return to setup. A missing language pack should only affect actual translation. Opening the disk image copy shows installation guidance.
7. With a failing fallback-enabled engine, the popover starts Apple Translation within 5 s and labels the switch. With ChatGPT, verify that no automatic switch occurs on errors or after 5 s, including in images.
8. Missing permissions: each feature that needs a permission explains which one and opens the right System Settings pane.
9. After installing an update, Accessibility and Screen Recording permissions are still granted.
10. Look up `hover`, `e-mail` and `AI` with the English–Chinese packs installed. Verify the detected language, nonempty output, manual source override and reuse after a second lookup.
11. Drag-select a phrase while results stream. Copy the selection, then copy the whole original and the finished translation using their separate buttons. Check emoji and line breaks.
12. With a slow preview-enabled engine, switch words while an Apple preview is visible. The old result must never appear under the new word. Verify no preview with unavailable packs.
13. Check that a successful `F6` selection pastes the original pixels even if recognition fails. Cancel a second crop and verify no clipboard write. Race a newer copy against a slow image encoding.
14. Copy unrelated content, paste another image and press `F7`. Verify the same captured document returns with edits, no new request and no clipboard read or write. Also test a paused capture, an empty session, forgetting and disabling retention.
15. Compare all three views. Select bilingual text, correct one source paragraph and edit its translation. Confirm that only the corrected source invokes the selected engine, and the exported image contains the updated translation.
16. Use a legacy shortcut configuration with `F7` already assigned. Its existing action must still fire. Unassign the reopen key and verify the menu action still works while retention is enabled.
17. No translation history or automatic screenshot file is written to disk. Settings, account configuration and explicit exports are separate. Only the selected provider and update feed receive network requests.
18. Test an independent preview in both appearances. Code must reject a raw build before starting AppKit. Check this through the launch-policy tests, without attempting to run the raw executable.
19. Clear each shortcut and all four at once. Verify menu actions, no keyboard listener and persistent empty bindings after reopening. Undo Clear, record a duplicate, cancel with Esc and restore defaults.
20. Hover over each `duck` in “The duck will duck when I say duck.” Select the second occurrence inside the popover. Check position-based matches, no extra engine requests on a cache hit and the return to the original sentence. Verify unmarked output and mixed-language text too.
21. In the image transcript, drag forwards and backwards across rows, Shift-click to extend, switch columns and copy after scrolling. Verify selection clears for editing and command keys remain local to the editor.
22. Check both colour schemes and Reduce Motion. While changing image mode, the active indicator must stay vertically centred inside one outline. The three labels must stay in place.
23. Capture Text using `⇧F6`. Switch twice with Tab during the drag. Verify that copying a word, using both views and reopening with `F7` produce no translation traffic. Translate just that word, then the entire crop. Recognition runs once.
24. Check repeated words, a connected Han phrase and a compact code. Copy a newer value while recognition is running. A delayed automatic copy must not replace it.
25. Verify the mounted DMG, the ZIP signature against the bundled public key, and the signed feed. In an isolated installation, check one upgrade and reject a modified feed or modified archive before replacement.
26. Select each theme with the keyboard, relaunch and check the saved choice. Verify legibility in both appearances and with Increase Contrast. Changing the theme must preserve text selection.
27. Check Apple pack status with installed, missing and unavailable languages. Return from the system sheet and confirm that the current engine stays selected. Verify the manual route if the link is unavailable.
28. On a new install with a working AI engine, confirm Apple stays the default. Switch one lookup to ChatGPT, wait through the manual Apple option and verify the next lookup still uses Apple. Then set a different default and relaunch.
