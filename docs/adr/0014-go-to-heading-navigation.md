# Go to Heading is selection-only Editor navigation

Amends ADR-0012's Editing Commands boundary. People writing a long Markdown draft need to regain structural context without leaving their keyboard (#88, #89). A native **Go to Heading…** command (`⌘⇧O`) or the Editor Card's labeled button opens a small `NSPopover` attached to that document's native Editor.

The outline is extracted from `swift-markdown`'s actual AST, including ATX and Setext headings. Heading-like literals in fenced or indented code, raw HTML, and escaped text do not become outline entries. `MarkdownCore.DocumentOutline` retains each actual heading's source location and complete Markdown range as UTF-16 offsets. It never derives a destination from a textual pattern such as `:`, and navigation clamps through the UTF-16 helpers already used by the native editor.

`MarkdownCore.HeadingPickerState` owns hierarchy-qualified filtering and the selected row. It selects the first heading at or below the visible Editor's first line, or the nearest preceding heading, and clamps arrow-key movement at the ends. Duplicate titles retain source-order identity; a native `NSTableView` exposes level, path, and one-based source line to VoiceOver. An empty document or unmatched filter shows an explicit empty state. Return accepts the selection and Escape cancels it, with the filtering field handling these keys through its native field-editor delegate.

Choosing a heading places a zero-length caret at that AST heading's exact source start and scrolls the native Editor only enough to reveal it. Existing Multi-Selection carets collapse, Editor focus returns, and Markdown Source and undo history do not change. This is **not** an Editing Command: it performs no `NSAttributedString` replacement and registers no undo step. The popover's lifetime runs from its Editor back to the same Editor, so another document never receives the jump.

The action has no Preview or WebView dependency. Ordinary document selection and Editor viewport updates retain existing Scroll Sync behavior when enabled. With Scroll Sync off—or the Preview closed—navigation does not force a Preview jump.

We considered and rejected:
- A full-document regular expression: it mistakes literals for headings and does not reliably locate duplicate or Unicode headings.
- A Sidebar, global command palette, or cross-document outline manager: outside this focused Editor workflow.
- Selecting or rewriting the heading text: a visible zero-length caret locates the requested start without implying an edit or changing a user's selection to a text payload.
- Independent navigation scrolling of the Preview: it would violate the Scroll Sync switch and obscure the relationship between a navigation action and the existing viewport link.

## Consequences

Core tests cover AST source positions, layout-independent hierarchy, duplicate identity, false positives, filtering and keyboard selection. Native tests exercise the real `NSTextView`, its UndoManager, Multi-Selection, native popover and explicit focused-window routing. Built-app steps cover the Editor Card, `⌘⇧O`, filtering, keys, hidden Preview and Scroll Sync off. Physical VoiceOver speech audition is not implied by semantic accessibility tests.

The detailed evidence rationale and deliberately optional later candidates are in `docs/research/usability-feature-roadmap.md`. This decision does not authorize the optional clipboard-diagnostics or Insert Table work described there.
