#if os(macOS)

import SwiftUI

/// The built-in Help document is ordinary Markdown Source, opened only on an
/// explicit command. It is never launch seeding, a formatter or a special mode.
@MainActor
enum MarkdownQuickReferenceCommand {
    static let source = #"""
    # Markdown Quick Reference

    Write and edit Markdown in **Source**. **Preview** shows the formatted result.
    Use **Copy as Rich Text** (⌘⇧C) to copy the selection, or the whole document.

    ## Headings

    # Heading 1
    ## Heading 2
    ### Heading 3

    ## Emphasis

    *Emphasis* or _emphasis_
    **Strong** or __strong__
    ~~Strikethrough~~

    ## Links and inline code

    [Skinny on GitHub](https://github.com/asharism/skinny-dip)
    <https://example.com>
    Use `` `Markdown Source` `` for inline code, which preserves symbols such as `<tag>`.

    ## Fenced code

    Start a fence with three backticks; add an optional language.
    ```markdown
    Use `single backticks` for inline code.
    ```
    Use a longer fence when the code contains triple backticks:
    ````text
    ```
    ````

    ## Lists and Tasks

    - Unordered item
    - Another item

    1. Ordered item
    2. Another ordered item

    - [ ] Open Task
    - [x] Completed Task

    ## Quotes, breaks, and tables

    > Use `>` at the start of a line for a blockquote.

    ---
    Use three hyphens for a thematic break.

    | Left | Center | Right |
    | :--- | :----: | ----: |
    | Text | Text | Text |

    Alignment markers in the separator row control table alignment.

    Raw HTML is escaped in Preview and Copy, not rendered.

    This is an ordinary editable Scratch Document; Skinny restores it on launch.
    """# + "\n"

    static let title = "Markdown Quick Reference"

    /// Only the ordinary document lifecycle creates these docs. In particular,
    /// missing document host is a no-op, not an instruction to make a new Window.
    @discardableResult
    static func perform(in window: NSWindow? = DocumentTabs.frontDocumentTab()) -> Bool {
        guard let window else { return false }
        return ScratchSession.shared.newTabWithText(source, in: window)
    }
}

struct MarkdownQuickReferenceCommands: Commands {
    var body: some Commands {
        CommandGroup(after: .help) {
            Button(MarkdownQuickReferenceCommand.title) {
                MarkdownQuickReferenceCommand.perform()
            }
        }
    }
}
#endif
