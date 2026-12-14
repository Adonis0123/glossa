# Input and lookup shortcuts

The lookup shortcut reads a selection or the text under the pointer. The input shortcut opens the editor directly. A second lookup binding stays optional. All three keys can be cleared.

## Before

The primary and alternate lookup keys both dispatched the same action. Manual entry started from a menu or an edit button. Submitting replaced the editor with a vertically stacked lookup, which was especially noticeable at a larger saved window size.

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

- `TriggerKeys` distinguishes missing bindings from explicit null values. A pre-existing F5 lookup receives Shift-F5 only when free. `TriggerDecision` resolves a single action. `TriggerMonitor` passes the event position to the app.
- `TranslationController` keeps an in-memory draft separate from the answer generation. Reopening a visible editor requests focus without replacing the draft. An edit cancels the previous pending task. Closing or starting a new lookup releases the draft.
- `DraftEditor` uses a native, plain-text editor with its own undo stack. Marked input stays local. The app waits at least 250 ms before translating up to 4,096 UTF-8 bytes on device. Pencil edits, longer text and newly typed remote drafts require explicit submission. An automatic local result does not authorize upload when changing providers.
- `TextComposer` shares result rendering, language choices, selection and error recovery with a wide lookup. It preserves the editor during streaming and retry. `PopoverSize` stores separate dimensions for typing and reading. A selection card inside a screenshot owns its width and has no resize handles.
- The source and result share a selection group. Copying a selection on one side clears a stale selection on the other. No clipboard read occurs when the input shortcut opens the editor.

## Verification

Use the `input`, `inputResult`, `inputSlow`, `inputError` and `wideHover` preview scenes. Test a Chinese input method, a multiline paste, a rapid replacement, a language swap, an explicit remote retry, and clearing all keys. The remote preview scenes use fixtures.
