# UI Shell — design spec

Status: agreed Nov 1, 2026 (design session). Decisions: ADR-0005 (tabbed card shell with themes), ADR-0006 (scroll sync) and ADR-0007 (scratch documents, no save prompts). Mockup: open `docs/design/ui-shell-mockup.html` in a browser; the canvas source it was drawn from is in `docs/design/ui-shell-canvas/`. Work is tracked as phase **P5b — UI Shell** in the build plan (`docs/build-plan.md`).

Inspiration: Rex by Superlogical, for its tab strip, floating panes and themes. We take the *structure* and the *token shape*, not its assets or themes.

## 1. Window anatomy

```
┌──────────────────────────────────────────────────────────────────────────────┐
│ ● ● ●  ╭───────────────────────────────────────────────────────────╮ [+]  [⊟]│  title bar, 38 pt
│        │ ▣ status-update.md  ✕ │ ▣ reply-to-priya.md • │ ▣ Untitled│          │  Tab strip
│        ╰───────────────────────────────────────────────────────────╯          │
│ ╭─ Editor Card ───────────────────────╮ ╭─ Preview Card ───────────────────╮ │
│ │ ✎ status-update.md  Markdown  ⊟ ⤢   │ │ 👁 Preview [Copy as Rich Text ⇧⌘C|▾] 🔗 ⤢ ✕│
│ │                                     │ │                                  │ │
│ │ # Weekly status — Payments          │ │ Weekly status — Payments         │ │
│ │ …                                   │ │ …                                │ │
│ │─────────────────────────────────────│ │──────────────────────────────────│ │
│ │ 64 words  Ln 7, Col 41        Saved │ │ Copies with [Headings −1] [Table │ │
│ ╰─────────────────────────────────────╯ ╰──────────────────────────────────╯ │
└──────────────────────────────────────────────────────────────────────────────┘
```

| Part | Size and spacing (pt) |
| --- | --- |
| Title bar | 38 tall. An empty compact unified `NSToolbar` (`.unifiedCompact`) makes AppKit's title bar 38 pt too, so the traffic lights sit vertically centred on the strip. The strip starts 78 pt from the left edge. The bare bar drags the window, and a double-click follows the system setting (zoom by default) |
| Tab strip | One rounded container, 32 tall (a Tab plus inset 3 above and below), radius 10, background `strip`, centred in the title bar. It **hugs its Tabs**: as wide as the Tabs at their maximum width, with **New Tab (+)** right after it; once they don't fit it fills the bar, they shrink evenly, then scroll |
| Tab | 26 tall, radius 8, max 210 wide and min 120; shrinks evenly when crowded, and scrolls horizontally after the minimum; 12.5 pt text; icon 14 |
| Title bar buttons | 26 × 26, radius 8: **New Tab (+)** after the strip, and **Show Preview** at the right edge (only while the Preview is hidden) |
| Card area | Padding 12 (top 2); gap 10 between Cards; this gap is the drag handle for the split |
| Card | Radius 12; background `card`; 1 pt `border` ring; `shadow` |
| Chrome | Behind-window blur (`NSVisualEffectView`, `.behindWindow`) under the window gradient at 62% opacity; Cards are opaque on top. With Reduce Transparency, no blur and the gradient at 100%. Mockup: `chrome-mockup.html` |
| Card header | 40 tall; 14 leading, 8 trailing; icon 16 tinted `accent`; title 13 pt semibold; icon buttons 28 × 28, radius 7, `muted` |
| Card footer | 28 tall; 11.5 pt `muted`; 1 pt `border` top rule |
| Editor text | SF Mono, 13 pt at 100% Zoom, **line height 1.65**; horizontal padding 22 |
| Preview text | System font, the current `theme.css` sizes, **line height 1.6**; padding 6/30/20 |

Every size in this spec is fixed; **Zoom** (§6a) scales only the Editor and Preview text.

The window is **opaque**: no vibrancy and no desktop showing through. The background is the theme's `windowGradient`, a 140° linear gradient from the first color to the second.

## 2. Tabs

One Tab is one Markdown document (a `DocumentGroup` document window inside the window's native tab group). See ADR-0005.

**Tab contents.** A document icon, the title, an **edited dot** (7 pt, `muted`) when the document has unsaved changes, and a close ✕ that shows on the active Tab and on hover.

- Active tab: background `tab`, `border` ring plus a small shadow, semibold, `foreground` text.
- Inactive tab: transparent, medium weight, `muted` text.

**Title.** For a saved document, the file name with its extension (`status-update.md`). For a document that has never been saved, the **suggested title** from its first non-blank line; "Untitled" when the document is empty. The rules are `DocumentTitle.suggested(from:)` in MarkdownCore:

1. Take the first line that isn't blank.
2. Strip leading block markers: `#`s, `>`, list bullets `- * +`, ordered markers `1.` `1)`, task boxes `[ ]` `[x]`, and the whitespace around them.
3. Remove inline emphasis and code markers (`*`, `_`, `~~`, backticks). Replace links `[text](url)` with `text`.
4. Collapse whitespace, then trim.
5. Truncate to 40 characters at a word boundary and add `…`.
6. If the result is empty, "Untitled".

The same title goes into `NSWindow.title`, so the Window menu and Mission Control match the strip. Saving switches the Tab to the file name.

**Keys and gestures**

| Action | Key or gesture |
| --- | --- |
| New Tab (an untitled document in this window) | ⌘T and ⌘N |
| New Tab from Clipboard | File ▸ New Tab from Clipboard, menu only; converts the clipboard once through Paste as Markdown and opens the selected, ordinary Scratch Document next to the current Tab (§8). No Tab is created for empty or unusable conversion |
| Close Tab | ⌘W, or the ✕. **Never prompts** (§8): saved files are autosaved first; a non-empty untitled Tab goes to Recently Closed |
| Reopen Closed Tab | ⇧⌘T (the latest); File ▸ Recently Closed lists the rest |
| Duplicate | ⇧⌘S (File ▸ Duplicate), the Editor header button, or the Tab's right-click menu |
| Pin Tab / Unpin Tab | File ▸ Pin Tab, or the Tab's right-click menu. Saved files only (disabled for Scratch Documents). A Pinned Document's Tab sits at the left of the strip with a pin icon and reopens in the first Window on every launch (app-scoped security-scoped bookmarks, in order, in UserDefaults). Closing it unpins it; quitting doesn't. A moved or renamed file stays pinned; a deleted one is dropped |
| Tab right-click menu | New Tab, Duplicate, Pin Tab, Move Tab to New Window, Close Tab, Close Other Tabs, Close Tabs to the Right |
| Select tab 1–9 | ⌘1 … ⌘9 (⌘9 = last tab) |
| Next / previous tab | ⌃Tab / ⌃⇧Tab (the native "Show Next/Previous Tab") |
| Reorder | Drag a Tab within the strip |
| Move to another Window | Drag a Tab onto another Window's strip; it lands in the gap under the pointer |
| Move to a new Window | Drag a Tab out of every strip and let go, or Window ▸ Move Tab to New Window, or the right-click menu |
| Merge Windows | Window ▸ Merge All Windows |
| Open a file | Finder, File ▸ Open, Open Recent, the Dock icon, `open`: a new Tab in the front Window |
| Drop a file on a strip | Opens it as a Tab of that Window, in the gap under the pointer |

**Opening files.** Every way of opening a file opens it as a Tab in the front Window; a new Window opens only when there is none. Several files at once become several Tabs, the last one selected. A file that is already open selects its Tab (in whichever Window it is) instead of opening twice. If the selected Tab is an empty Scratch Document, the opened file takes its place, so launching Skinny by opening a file never leaves a useless "Untitled" beside it. A Scratch Document with any text in it is never replaced. Windows that macOS restores at launch keep their own Windows.

**Moving Tabs between Windows.** A Tab dragged out of its strip lifts and follows the pointer; outside its own Window a ghost of the Tab follows instead. Over another Window's strip, an accent bar shows the gap it will land in. Where it is let go decides what happens:

- Back on its own strip (or within a short distance of it): it reorders.
- On another Window's strip: it moves into that Window, in that gap, and is selected. If it was its Window's only Tab, that Window goes away.
- Anywhere else: it becomes a new Window, placed with its Tab under the pointer. A Window's only Tab let go there stays where it is.

The whole title bar moves the Window except the Tabs themselves, which drag as Tabs.

## 3. Cards

There are always two Cards: **Editor** and **Preview**.

**Editor header:** a Markdown icon, the document title, a "Markdown" caption (`muted`), then the buttons:
- **Duplicate** (`plus.square.on.square`): opens an untitled copy of this document as a new Tab right after this one (§8).
- **Orientation**: side by side ↔ stacked. The icon shows the layout you'll switch *to*.
- **Maximize/Restore**.

**Preview header:** an eye icon and "Preview", then:
- **Copy split button** (§4).
- **Scroll sync toggle** (link icon; `accent` on a `strip` fill when on, `muted` when off).
- **Maximize/Restore**.
- **Hide Preview** (✕, ⇧⌘P).

**Behavior**
- **Orientation** is app-wide and remembered (`paneOrientation`: `sideBySide` | `stacked`, default `sideBySide`). Stacked puts the Editor above the Preview.
- **Split ratio** is app-wide and remembered (the existing `previewLeadingFraction`, clamped 0.2–0.8). Drag the gap between the Cards to change it. The cursor is resize left-right when side by side and resize up-down when stacked.
- **Maximize** shows one Card filling the Card area. It is temporary: not remembered, and reset when a window opens. Maximizing the Editor while the Preview is hidden is a no-op.
- **Hide Preview** removes the Preview Card, and the Editor fills the area. A **Show Preview** button appears in the title bar. ⇧⌘P toggles. This is remembered app-wide (the existing `showPreview`). The Editor can't be hidden.

**Editor footer:** `{words} words` · `Ln {line}, Col {column}` (the primary cursor, 1-based, columns counted in characters) · right-aligned save state: `Saved` / `Edited` / `Not saved` (never saved). Word count is `WordCount.count(in:)` in MarkdownCore. It counts whitespace-separated runs that contain at least one letter or digit, so Markdown markers alone don't count.

**Preview footer:** "Copies with" followed by three chips for the render options: **Headings −1** (Heading Demotion), **Table borders**, **Line breaks**. Each chip is a toggle bound to the same `UserDefaults` keys as Settings (`RenderSettings`):
- On: `strip` fill and `foreground` text.
- Off: no fill, `muted` text, and the label struck through.
- Changing a chip re-renders the Preview at once and changes what the next copy produces.

The right side of the footer shows "Scroll sync" or "Scroll sync off".

**Empty document**
- Editor: a `muted` hint, "Start typing Markdown. ⌘V turns rich text into Markdown."
- Preview: a centered `muted` line, "Your formatted text appears here."
- The Copy button is disabled.

## 4. Copy split button

The main action of the app, so it's the most visible control.

- **Main part:** a copy icon, **Copy as Rich Text**, and `⇧⌘C` at 70% opacity. When the editor has a non-empty selection, the label reads **Copy Selection** and it copies the selection, exactly like ⇧⌘C (ADR-0011).
- **▾ part** (a 1 pt divider before it): opens a menu with Copy as Rich Text ⇧⌘C, Copy as Markdown (no shortcut shown: ⌘C copies only a selection) and Copy as HTML ⌥⌘C.
- **Colors:** `accent` fill, `onAccent` text (white on light themes, near-black on dark), height 28, radius 8.
- **Confirmation:** after *any* copy command for this document (button, menu or keyboard), the label changes for 1.4 s to a check and "Copied rich text" / "Copied Markdown" / "Copied HTML". The fill switches to the theme's `code` color, then reverts.
- The button calls the existing `CopyWriter` functions with the document's `CopySource`. No new copy logic.

## 5. Scroll sync

One-way, Editor → Preview, matched block by block. See ADR-0006 for the decision and the anchor format.

- `PreviewHTML` emits `data-source-line` on top-level blocks; `BareHTML` never does.
- `editor.js` posts `{type: "viewport", topLine}` (1-based) when the first visible line changes, at most once per animation frame.
- Swift forwards it to the Preview as `syncToLine(topLine)`. The Preview interpolates between the anchor at or above the line and the next anchor below it.
- After each `render(html)`, if sync is on, the Preview re-applies the last line.
- Off (the toggle) means the Preview keeps its own scroll position (today's behavior). App-wide, remembered (`scrollSync`, default on).

## 6. Themes

Each theme is a JSON file in `SkinnyDip/Resources/themes/`, in Rex's terminal token shape plus a `skinnyDip` block:

```json
{
  "id": "paper", "name": "Paper", "appearance": "light", "pair": "ink",
  "background": "#efe9df", "foreground": "#2b2b2b",
  "cursor": "#a84d26", "cursorText": "#efe9df",
  "selectionBackground": "#f0ddd2", "selectionForeground": "#2b2b2b",
  "ansi": ["… 16 colors …"],
  "skinnyDip": { "windowGradient": ["#efe9df", "#e4ecee"], "muted": "#67625c", "accent": "#a84d26" }
}
```

**Shipped set (four pairs):**

| Light | Dark |
| --- | --- |
| Paper | Ink |
| Sea Glass | Pine |
| Apricot | Ember |
| Lilac | Plum |

The default is **Match System** using Paper and Ink.

**Semantic roles.** `Theme.resolve()` in MarkdownCore maps each file to these roles. Anything the `skinnyDip` block leaves out is derived, so an imported terminal palette also works.

| Role | Source | Fallback when `skinnyDip` is absent |
| --- | --- | --- |
| `windowGradient` | `skinnyDip.windowGradient` | `[background, background]` |
| `foreground` | `foreground` | — |
| `muted` | `skinnyDip.muted` | a 62% foreground / 38% background mix |
| `accent` | `skinnyDip.accent` | `cursor` |
| `selection` | `selectionBackground` | — |
| `heading` | `ansi[4]` | — |
| `marker` (list and table punctuation, `#`, `>`, fences) | `ansi[8]` | — |
| `emphasis` (italic) | `ansi[5]` | — |
| `strong` | `foreground`, bold | — |
| `link` | `ansi[6]` | — |
| `code` (inline and fenced) | `ansi[2]` | — |
| `quote` | `muted`, italic | — |
| `onAccent` | `#ffffff` for light, `#121212` for dark | — |

**Surfaces depend only on appearance.** `Theme.resolve()` returns them too:

| Token | Light | Dark |
| --- | --- | --- |
| `card` | white 80% over the gradient | white 4.5% |
| `border` | black 8% | white 9% |
| `border2` (table rules, quote bar) | black 16% | white 22% |
| `strip` | black 5.5% | white 6% |
| `tab` (active) | white 95% | white 11% |
| `menu` | `#ffffff` | `#262a31` |
| `shadow` | `0 1 2 black 5%`, `0 8 24 black 6%` | `0 1 2 black 30%` |
| `codeBg` | black 5% | white 7% |

**Contrast.** The shipped themes were checked against `card`: every text role is at least 4.5:1 and `marker` at least 3:1. A unit test keeps it that way (MarkdownCore computes WCAG contrast).

**Where themes apply**

- Window gradient, Tab strip, Cards and menus: SwiftUI, from the resolved tokens.
- **Editor:** the native editor (ADR-0010) reads the same theme variables as the Preview (`NativeEditorTheme`). The editor background is transparent, so the Card shows through.
- **Preview:** `theme.css` reads CSS variables (`--fg`, `--muted`, `--link`, `--border`, `--code-bg`, `--quote`), set with `window.setTheme(tokens)` in `preview.html`. The background is transparent. highlight.js colors in fenced code come from the same role colors.
- **Never the clipboard** (ADR-0001). Bare HTML has no colors.

**Picking a theme**
- **View ▸ Theme**: Match System, a separator, the four light themes, a separator, the four dark themes. A checkmark marks the current choice. Choosing a theme pins it (`themeMode = fixed`, `themeFixed = <id>`); choosing Match System sets `themeMode = system`.
- **Settings ▸ Appearance**:
  - "Light theme" and "Dark theme" pickers (`themeLight`, `themeDark`), used by Match System. Picking a light theme doesn't change the dark one, even though each light theme has a suggested partner.
  - Zoom, a picker showing the current level, with a Reset button.
- Settings ▸ General keeps today's three render toggles.

## 6a. Zoom

**⌘+ / ⌘− / ⌘0** (View ▸ Zoom In / Zoom Out / Actual Size) zoom the **text of the Editor and the Preview** (code blocks and tables included), like a browser's text-only zoom. The Chrome stays at 100%: title bar, traffic lights, Tab strip, Card headers and footers, buttons and icons. (Until v0.7 Zoom scaled the whole window.)

- Levels: 50%–200% in 10% steps; ⌘0 resets to 100%. ⌘= also zooms in (the unshifted key).
- App-wide and remembered (`uiZoom`, a Double, default 1.0). Every open window follows at once.
- Implementation: one `zoom` value in the environment. Chrome metrics in `Metrics` are fixed at their 100% values; only the Editor font (`editorFont`) and the Preview's font-size CSS variables (through `setTheme`/`setZoom`, not WebKit page zoom) follow `zoom`.
- There is no separate editor font-size setting.

## 7. Settings keys

| Key | Type | Default |
| --- | --- | --- |
| `showPreview` | Bool | true (exists) |
| `previewLeadingFraction` | Double | 0.5 (exists) |
| `paneOrientation` | String | `sideBySide` |
| `scrollSync` | Bool | true |
| `themeMode` | String | `system` |
| `themeFixed` | String | `paper` |
| `themeLight` | String | `paper` |
| `themeDark` | String | `ink` |
| `uiZoom` | Double | 1.0 |
| `scratchOrder` | [String] (scratch ids in Tab order) | [] |
| `demotesHeadings`, `bordersTables`, `newlinesAsBreaks` | Bool | `RenderOptions.default` (exist) |

## 8. Documents: autosave, scratch, Recently Closed, undo, Duplicate, clipboard Tabs

See ADR-0007. **Skinny never asks "Do you want to save?".**

- **Saved files** (a file URL exists): autosaved in place as you type. This is `DocumentGroup`'s default; keep it and never show a save prompt for them. ⌘S still works and is harmless.
- **Scratch documents** (never saved to a location the user picked):
  - Stored by Skinny at `~/Library/Application Support/Skinny Dip/Scratch/<uuid>.md`, with a sidecar `<uuid>.json` holding `{createdAt, updatedAt, tabIndex, windowIndex, undoHistory?}`. In the sandbox, that's under the app container.
  - Written 1 s after the last edit, on Tab switch, on window close and on quit. Writes are atomic (write to a temp file, then rename).
  - On launch, every scratch document reopens as a Tab in its old window and order, before the untitled-on-launch logic runs. That logic only adds an empty Tab when nothing was restored. This is independent of the macOS "Close windows when quitting an application" setting.
  - ⌘S on a scratch document shows the save panel. After a successful save it becomes a saved file in the same Tab, and its scratch files are deleted.
  - An empty scratch document is never stored.
- **Close and quit never prompt.**
  - Quit: saved files are already autosaved and scratch documents are flushed. No dialog.
  - Close a saved file's Tab: autosave if edited, then close.
  - Close a non-empty scratch Tab: move it to **Recently Closed** (`…/Scratch/Closed/`), then close.
  - Close an empty scratch Tab: just close.
- **Recently Closed:**
  - File ▸ Reopen Closed Tab (⇧⌘T) reopens the most recently closed scratch document as a scratch Tab.
  - File ▸ Recently Closed ▸ lists up to 20, newest first, titled with `DocumentTitle.suggested` and the relative close time ("Weekly status — Payments · 2 h ago").
  - Entries older than 30 days are deleted on launch.
- **Undo:** the native editor's `NSUndoManager` keeps undo in memory only, for scratch documents and saved files alike. `NSUndoManager` can't be serialized, so a reopened scratch document comes back with its text but an empty undo stack (ADR-0010).
- **Duplicate:** creates a new scratch document with the same text, titled "<title> copy" until edited (a saved `notes.md` gives "notes copy"; a scratch document gives "<suggested title> copy"), inserted as the Tab right after the current one, with the cursor at the start. Its undo history starts empty.
- **New Tab from Clipboard:** File ▸ New Tab from Clipboard reads the pasteboard once and applies the existing Paste as Markdown conversion (ADR-0016). Useful non-whitespace text opens a new Scratch Document next to the current Tab, selected with its ordinary suggested title and an independent undo history; the current document and clipboard are untouched. With no document host, the usual front/new-window behavior applies. The menu item is disabled when no recognized flavor is available, but conversion still guards the action: empty, whitespace-only or unusable input creates no Tab. There is no shortcut, save prompt or second conversion policy.

## 9. Out of scope here

- Two-way scroll sync.
- Window translucency.
- Theme import and editing.
- Font-family settings.
- More than two Cards.
- iPad and iPhone Tabs (P6).
- Changing the editor gutter. Settled later: the native editor gets line numbers and a current-line highlight (ADR-0010 outcome).

## 10. Issues

Parent: **#37 P5b — UI Shell**. Children, in order:

1. #38 Themes and floating Cards.
2. #39 Tab strip (a spike, then the build).
3. #40 Scratch Documents, no-prompt close and quit, Recently Closed.
4. #41 Undo depth, persisted scratch history, Duplicate.
5. #42 Copy split button and Card footers.
6. #43 Scroll Sync.
7. #44 Theme menu, Settings ▸ Appearance, Zoom.

The P2 paste-matrix gate (#7) comes before P5b.
