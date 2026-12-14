# Input and lookup shortcuts

The lookup shortcut reads the active selection or the text under the pointer. The input shortcut opens the editor directly. A second lookup binding remains optional, and all three shortcuts can be cleared.

## Before

Both the primary and alternate lookup keys previously triggered the same action. Manual input required opening a menu or clicking an edit button, and submitting replaced the editor with a vertically stacked lookup view that stood out at larger saved window sizes.

## Current flow

```mermaid
flowchart LR
  Key["Shift + F5 or Translate Text"] --> Editor["Editable source"]
  Lookup["F5"] --> Popup["Selection or pointer lookup"]
  Popup -->|Edit| Editor
  Editor -->|Short new on-device draft| Wait["Wait for typing to pause"]
  Editor -->|Return or Translate| Request["Selected engine"]
  Wait -->|No marked text| Apple["Installed Apple language packs"]
  Apple --> Answer["Latest translation in the right pane"]
  Request --> Answer
  Editor -->|Replace or clear| Cancel["Discard stale work"]
```

## Boundaries

- `TriggerKeys` separates missing bindings from explicit null values. An existing F5 lookup gets Shift-F5 only if that key is unused. `TriggerDecision` resolves a single action, and `TriggerMonitor` forwards the event position to the app.
- `TranslationController` stores the in-memory draft separately from answer generation. Reopening an already visible editor requests focus without overwriting the draft. Editing cancels any pending task, and closing the editor or starting a new lookup clears the draft.
- `DraftEditor` uses a native plain-text editor with an independent undo stack, and marked input stays local. The app waits at least 250 ms before translating up to 4,096 UTF-8 bytes on device. Pencil edits, longer text, and newly typed remote drafts require explicit submission. An automatic local result does not authorize uploading when switching providers.
- `TextComposer` shares result rendering, language selection, text selection, and error recovery with a wide lookup, while keeping the editor intact during streaming and retries. `PopoverSize` saves separate dimensions for typing and reading. A selection card inside a screenshot controls its own width and has no resize handles.
- The source and result panes share a selection group, so copying a selection on one side clears any stale selection on the other. Opening the editor with the input shortcut does not read the clipboard.

## Verification

Use the `input`, `inputResult`, `inputSlow`, `inputError`, and `wideHover` preview scenes. Test a Chinese input method, a multiline paste, a rapid replacement, a language swap, an explicit remote retry, and clearing all keys. Remote preview scenes rely on fixtures.
