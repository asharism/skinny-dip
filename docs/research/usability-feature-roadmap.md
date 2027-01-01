# Usability evidence roadmap

## Completed evidence

This feature is the first item in the usability review accepted by the principal. The review considered [#88 (Editing Commands parent, which deferred Go to Heading)](https://github.com/asharism/skinny-dip/issues/88), [#89 (Editing Commands foundation)](https://github.com/asharism/skinny-dip/issues/89), and [#119 (Multi-Selection empty carets)](https://github.com/asharism/skinny-dip/issues/119).

The evidence favored navigation over more formatting: Markdown headings are already a strong structural signal, long Scratch drafts need a way to regain context, and movement must coexist with Multi-Selection selection/caret behavior. This builds on #89's Editing Command model, while deliberately remaining navigation: no text edits or new undo step.

## 1. Go to Heading

`⌘⇧O` or the Editor Card's **Go to Heading** control opens a native popover over the focused document's Editor. It derives ATX and Setext headings from swift-markdown's actual AST, not Preview WebKit or a second Markdown parser. Typed hierarchy filtering, duplicate source lines, arrow keys, Return, Escape, and a viewport-relative initial row make navigating a long draft inexpensive. Navigation returns focus to the native Editor and places the caret at the exact heading's Markdown start without modifying text or creating undo.

This remains a small Editor-local tool, not a Sidebar or global command palette. [ADR-0014](../adr/0014-go-to-heading-navigation.md) defines the navigation contract.

## 2. Optional: clipboard omission diagnostics

Candidate only. A future narrowly scoped investigation could expose why supported copy/print/paste content is omitted, using local editor/preview instrumentation. It is not permission to redesign clipboard conversion, external-app behavior, or Print lifecycle. Any external destination verification stays outside this usability review's scope.

## 3. Optional: Insert Table

Candidate only, if the next evidence review independently establishes a need to create large Markdown tables faster. A bounded Insert Table editor command, not a table-editing subsystem, would be evaluated separately with normal Multi-Selection and undo behavior. It is not part of Go to Heading or approved as a scope expansion here.

## Boundaries

No full Sidebar, editor command palette, app-wide Tab overhaul, Preview parsing, unsolicited Markdown edits, or forced Preview jump when Scroll Sync is off. Do not treat navigation as content formatting, and do not introduce a Markdown document manager. This is one document at a time, in its focused native Editor. Physical VoiceOver audition has not been available during automated development; semantic tests and in-app keyboard/accessibility checks do not substitute for that calibration. No external destination paste verification belongs to this work.
