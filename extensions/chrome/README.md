# Glossa Chrome / Edge Right-Click Extension

Adds right-click translation actions to Chrome, Edge, Chromium, and Brave that forward selected text or images directly to the desktop Glossa app over official Chrome Native Messaging (no open local ports, no per-site prompts, no duplicate API keys).

## Features

- **Select text → Right-click → `Translate "..." with Glossa`** (`用 Glossa 翻译「...」`): opens Glossa's Result Popover right next to the cursor using your configured engine.
- **Right-click an image → `Translate image with Glossa`** (`用 Glossa 翻译图片`): opens Glossa's Image Translate workspace (with engine/model switcher and AI Vision OCR correction).

## Install (macOS)

1. Install and open `Glossa.app` at least once. Glossa automatically registers the `io.github.adonis0123.glossa` Native Messaging host manifest under your user `NativeMessagingHosts/` folders for installed Chromium-based browsers (Chrome, Edge, Chromium, Brave, Vivaldi, Arc) pointing to the bundled `GlossaBrowserHost` helper — no administrator privileges or open local ports required.
2. Open `chrome://extensions` (or `edge://extensions`) and enable **Developer mode**.
3. Click **Load unpacked** and select this `extensions/chrome` folder.
4. Click the Glossa toolbar icon to verify it shows **Connected to desktop Glossa** (or **Ready** when Glossa is closed; right-clicking text or an image will wake Glossa automatically).

## Install (Windows)

1. Start Glossa for Windows at least once. Glossa automatically registers the `io.github.adonis0123.glossa` Native Messaging host under `HKCU` (no administrator privileges required).
2. Open `chrome://extensions` (or `edge://extensions`) and enable **Developer mode**.
3. Click **Load unpacked** and select this `extensions/chrome` folder.
4. Click the Glossa toolbar icon to verify it shows **Connected to desktop Glossa**.
