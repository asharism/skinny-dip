# Skinny

A Markdown scratchpad whose job is to turn Markdown into rich text that pastes cleanly into other apps.

## Writing

**Markdown Source**:
A document's text exactly as the user typed it; the source of truth that Skinny never rewrites on its own.
_Avoid_: raw text, plain text, model

**Preview**:
The live rendering of the Markdown Source in its own Card, showing the structure Copy as Rich Text will paste, in Skinny's own theme rather than the destination's.
_Avoid_: viewer, render pane

**Editing Command**:
An edit the user asked for with a key or menu item that inserts or removes Markdown syntax on the lines the selection touches; never automatic (ADR-0012).
_Avoid_: auto-format, smart edit

**Multi-Selection**:
Several places in the Editor that the user edits at once, each either a selected range or an empty caret; typing, deleting and Editing Commands act on every one of them as a single undoable change.
_Avoid_: multiple cursors, multi-caret, column mode

**Find**:
Searching and replacing text in the Markdown Source from the Editor's find bar; it never searches the Preview.
_Avoid_: search panel, find in preview

**Task**:
A list item with a checkbox (`- [ ]` open, `- [x]` done) that the user checks and unchecks in the Editor or by clicking it in the Preview; a list of Tasks is a checklist.
_Avoid_: todo, checkbox item, task list item

## Window

**Window**:
A group of Tabs sharing one Tab strip; every Tab belongs to exactly one Window and can be moved to another Window or out into a Window of its own.
_Avoid_: tear-off, detach, workspace

**Tab**:
One open Markdown document in a Window's Tab strip; each Tab has its own Editor and Preview Cards.
_Avoid_: pane, workspace

**Card**:
One of the two floating rounded panels in a Tab, the Editor Card or the Preview Card, each with a header and a footer.
_Avoid_: pane, panel, block

**Chrome**:
Everything in a Window that isn't a Card: the title bar, the Tab strip and the margins around the Cards. The Chrome is glass; Cards are always opaque.
_Avoid_: frame, background, non-reading area

**Theme**:
A named palette (window tint, text, accent, syntax colors) applied to the window, the Cards, the Editor and the Preview, never to the clipboard; themes come in light/dark pairs.
_Avoid_: skin, color scheme

**Zoom**:
The single scale factor (⌘+ / ⌘− / ⌘0) applied to the text of the Editor and the Preview; the Chrome, Tab strip and Card headers and footers keep their size.
_Avoid_: font size, text size, page zoom

**Scroll Sync**:
The Preview following the Editor's scroll position, block by block; one-way, Editor to Preview.
_Avoid_: linked scrolling

## Documents

**Scratch Document**:
A document the user has never saved to a location of their choosing; Skinny stores it itself and reopens it on launch.
_Avoid_: untitled file, temp file, draft

**Recently Closed**:
The list of Scratch Documents whose Tabs were closed in the last 30 days, reopened with ⇧⌘T.
_Avoid_: trash, history

**Pinned Document**:
A saved document the user pinned so its Tab reopens on every launch; Scratch Documents can't be pinned, and closing a pinned Tab unpins it.
_Avoid_: favorite, starred, sticky tab

**Duplicate**:
Opening an unsaved copy of the current document as a new Scratch Document in the next Tab.

## Copying and printing out

**Bare HTML**:
Semantic HTML carrying structure only (headings, paragraphs, lists, emphasis, links, quotes, tables, code), with no fonts, colors or styling of any kind.
_Avoid_: clean HTML, inlined HTML, styled HTML

**Copy as Rich Text**:
The command that puts a document or selection on the clipboard as Bare HTML plus its Markdown source, so it pastes as formatted text that takes on the destination's own styling.
_Avoid_: Copy for pasting, rich copy, Outlook copy

**Copy as HTML**:
The command that puts the Bare HTML on the clipboard as plain text, for pasting HTML source somewhere.
_Avoid_: Copy HTML source

**Copy**:
The standard ⌘C: puts the selected Markdown source on the clipboard as plain text only, and does nothing with no selection (ADR-0011).
_Avoid_: plain copy, copy as text

**Copy as Markdown**:
The Copy split button's menu entry that puts the Markdown source of the selection or the whole document on the clipboard as plain text. ⌘C covers it for a selection.
_Avoid_: plain copy

**Heading Demotion**:
Shifting every heading down one level on copy so a document's top heading doesn't dominate an email; the lowest level stays where it is.

**Print**:
Printing the Preview's rendering of the whole document in a paper style that ignores the Theme and Zoom; Save as PDF comes with it through the system print dialog.
_Avoid_: export, Print Preview

**Quick Look**:
Skinny's rendering of a Markdown file in the system's Quick Look (Space in Finder, Spotlight and elsewhere): read-only, in the default Theme, with nothing to copy.
_Avoid_: quick view, Finder preview

**Selection Copy**:
A copy of only the selected part of a document, rendered as if the selection were a document of its own. In the Preview, the selection widens to the whole blocks it touches.
_Avoid_: partial copy

## Destinations

**Paste Target**:
A destination app that Skinny output is pasted into and checked against by hand each release (Outlook, Word, Gmail, Teams and so on).
_Avoid_: client, destination app, target

**Tier 1 Paste Target**:
A Paste Target where a broken paste blocks a release: new Outlook, Outlook for Mac, Teams. Wins when targets disagree on a default.

**Tier 2 Paste Target**:
A Paste Target fixed when cheap, where a known defect can ship: Word, Gmail web, Apple Mail, Google Docs.

## Bringing text in

**Paste as Markdown**:
Pasting rich text from another app into the editor as its Markdown equivalent.
_Avoid_: import, HTML paste

**New Tab from Clipboard**:
The File menu's command for opening the clipboard's converted text as a new ordinary Scratch Document next to the current Tab; it has no shortcut and never changes the source pasteboard or the existing document.
_Avoid_: clipboard import, paste here
