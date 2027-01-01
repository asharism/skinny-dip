# New Tab from Clipboard

**File ▸ New Tab from Clipboard** opens the clipboard's text as a new, ordinary Scratch Document. This is an explicit user action, not an implicit rewrite of existing Markdown Source (ADR-0002). The new Tab is inserted immediately after the current Tab and selected; without a document host, the existing front-window/new-window behavior applies.

The command takes one immutable `PasteboardContents` snapshot from `NSPasteboard.general` and passes it to the existing `PasteAsMarkdown.text(for:)` (ADR-0008): Skinny Markdown first, then HTML/web archive conversion with its styled-plain-text exception, then plain or RTF-derived text. There is no second converter, source-pasteboard write, network or asset import. The old document's Source, selection, file/scratch identity and in-memory undo history are untouched; the new Scratch Document has no inherited undo history or forced title. Its title comes from `DocumentTitle`, and its Source renders normally through the existing Preview machinery.

The menu has no new keyboard shortcut. `availableType(from:)` through the existing `canPasteFromPasteboard` cheaply controls its disabled state, but advertised flavors do not prove conversion succeeds. The action always converts before enqueueing a Scratch Document. Empty, whitespace-only or unusable content creates no Tab and does not disturb the current document.

## Consequences

- Tab creation reuses `DocumentTabs` and `ScratchSession`'s queue lifecycle. Duplicate shares only the adjacent insertion and selection mechanics, retaining its Source and pinned "copy" title unchanged.
- A no-document-host invocation preserves the ordinary `DocumentTabs.newDocument` behavior.
- Private named pasteboards test real flavor decoding and HTML/RTF conversion without mutating the user's clipboard.
- Native menu validation refreshes availability on app/window activation, menu validation and Skinny copy notifications. There is no keyboard-routing or new paste-failure notification policy.
- New Scratch Documents follow the existing no-save-prompt lifecycle (ADR-0007).
