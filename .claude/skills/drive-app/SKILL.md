---
name: drive-app
description: Check a change in the running Skinny app, screenshot the app, run the app and exercise menus, shortcuts or editor commands. Use before handing back any editor, menu or keyboard-shortcut change.
---

# Drive the running app

Run a JSON step script inside the Debug agent build and read back what happened. The app runs the steps itself on its front document's editor, so menus and key equivalents genuinely reach it (outside keyboard events and osascript menu clicks do not).

```sh
scripts/drive.sh steps.json
```

The script builds `.build/agent` under `com.hitesh.SkinnyDipAgent` (never the real bundle ID; set `SKINNY_AGENT_BUNDLE_ID` to run beside another agent build), launches it with empty Scratch Documents, prints the result JSON, quits the app, and exits non-zero if any step failed. `--no-build` reuses the last build; `--keep-open` leaves the app running. The result also lands beside your steps file as `<name>.result.json`.

## Steps

`{"steps": [...], "quit": true}` (or a bare array). Steps run in order.

| step | fields | does |
|---|---|---|
| `setText` | `text` | replaces the document through `insertText`, caret at the end |
| `select` | `location`, `length` | sets the selection (UTF-16 offsets) |
| `menu` | `menu`, `item` | performs the real main-menu item with the editor focused; fails if missing or disabled |
| `key` | `key`, `modifiers` | key down via window key equivalents, then main menu, then the first responder. `key` is a character or `up down left right return tab escape delete space`; modifiers `command shift option control` |
| `selector` | `selector` | `NSApp.sendAction` down the responder chain, e.g. `"selectLine:"` |
| `setPasteboard` | `text` | writes the general pasteboard; the previous string returns when the script ends |
| `focusEditor`, `focusPreview` | | moves first responder (Preview must be visible) |
| `headingShortcut` | | checks the real View ▸ Go to Heading… item is `⌘⇧O`; also records its enabled state |
| `headingCommand` | | invokes Go to Heading for the drive's explicit focused-document window; this is not a claim that an inactive OS window accepted a foreground keystroke |
| `headingState` | | records whether the native picker is open, its filter/selection, and the accessible rows and empty-state label |
| `headingFilter` | `text` | types filters through the native search field while the picker is open |
| `clickEditorAction` | `item` | presses the Editor Card button through its native accessibility node; `item` is `Go to Heading` or `Maximise Editor` |
| `togglePreviewZoom` | | maximises or restores the Preview Card, as its header button does |
| `clickTask` | `line` | clicks the Task box for that 1-based source line in the Preview page; the page's click handler posts `toggleTask` as a real click would |
| `previewHTML` | | records the Preview's rendered `#content` HTML in `note` |
| `wait` | `ms` | sleeps |
| `snapshot` | `path` | PNG of the window; the path must sit inside `~/Library/Containers/com.hitesh.SkinnyDipAgent/Data/tmp/` |
| `dumpText` | | records state only |

Every step's result carries `ok`, `error`, `note` (which dispatch path ran), and the editor `text`, `selection` `[location, length]`, `keyWindow` and `firstResponder` after it.

## Example

```json
{"quit": true, "steps": [
  {"step": "setText", "text": "a word b"},
  {"step": "select", "location": 2, "length": 4},
  {"step": "menu", "menu": "Format", "item": "Bold"},
  {"step": "key", "key": "i", "modifiers": ["command"]},
  {"step": "snapshot", "path": "/Users/<you>/Library/Containers/com.hitesh.SkinnyDipAgent/Data/tmp/bold.png"}
]}
```

Read the `text` of the `menu` step: `"a **word** b"` means the menu path worked. Compare it to the text you expect, and read the snapshot PNG with the Read tool to check rendering.

## Verify like this

- Assert on the result's `text` and `selection`, not on `ok` alone: `ok` means the step ran, not that the feature behaved.
- Exercise both paths of a shortcut: the `menu` step and the `key` step. `headingShortcut` additionally checks the real SwiftUI menu registration.
- `keyWindow: false` or a `firstResponder` other than `NativeEditorTextView` means the command cannot be claimed as a successful foreground-keyboard test. For native picker behavior only, `headingCommand` explicitly resolves the driver window; keep the foreground failure separate in the evidence. AppKit's `NSRunningApplication` and Apple Events `activate` were both tried in a shell-launched agent build on macOS 26 and left `NSApp.isActive == false`; that environment is not evidence that the foreground shortcut worked.

## Limits

- No real keyboard: `key` builds an `NSEvent` and dispatches it in-process; text-input paths like dead keys, IME and key repeat are not covered.
- No Writing Tools UI, no live dictation, no system dialogs.
- The Preview takes focus but gets no mouse clicks or drags (`clickTask` clicks a box through the page); use CGEvent mouse drags from outside for those.
- Undo groups never close between steps (they close at the end of a real event), so all of a script's edits form one group: Edit ▸ Undo shows as disabled and `undo:` reverts the whole script. Check undo in `NativeEditorTests`, not here.
- Debug builds only: the hook is `#if DEBUG` (`SkinnyDip/Platform/DebugDrive+Mac.swift`).
