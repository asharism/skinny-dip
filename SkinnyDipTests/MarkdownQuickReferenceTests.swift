#if os(macOS) && DEBUG
import AppKit
import MarkdownCore
import Testing
@testable import SkinnyDip

/// A concise, usable document—not a modal Help window, formatter or special Scratch mode.
@MainActor
@Suite(.serialized)
struct MarkdownQuickReferenceTests {
    @Test func guideSourceIsTheVerbatimBuiltInReference() {
        let expected = #"""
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

        #expect(MarkdownQuickReferenceCommand.source == expected)
        #expect(expected.hasSuffix("\n"))
        #expect((50...80).contains(expected.split(separator: "\n", omittingEmptySubsequences: false).dropLast().count))
        #expect(DocumentTitle.suggested(from: expected) == "Markdown Quick Reference")
    }
}

/// The guide stays inside the renderer's supported semantics, including its
/// language-labelled Preview fence and the Copy renderer's deliberately bare fence.
@MainActor
struct MarkdownQuickReferenceRenderTests {
    @Test func parserAndBothConsumersRenderTheWholeGuideWithoutOmissions() async throws {
        let source = MarkdownQuickReferenceCommand.source
        let options = RenderOptions.default
        let preview = PreviewHTML.render(source, options: options)
        let copy = CopyAsHTML.output(for: source, options: options)

        let parser = MarkdownParser(debounceNanoseconds: 0)
        let parsed = await withCheckedContinuation { continuation in
            Task {
                await parser.render(source: source, options: options) { render in
                    continuation.resume(returning: render)
                }
            }
        }
        #expect(parsed.blocks.ranges.first == 1...1)
        #expect(parsed.html == preview)
        #expect(preview.contains("<h2 data-source-line=\"1\">Markdown Quick Reference</h2>"))
        for html in [copy.html] {
            #expect(html.contains("<h2>Markdown Quick Reference</h2>"))
            #expect(html.contains("<h2>Heading 1</h2>"))
            #expect(html.contains("<strong>Strong</strong>"))
            #expect(html.contains("<em>Emphasis</em>"))
            #expect(html.contains("<del>Strikethrough</del>"))
            #expect(html.contains("<blockquote style="))
            #expect(html.contains("<a href=\"https://example.com\">https://example.com</a>"))
            #expect(html.contains("<a href=\"https://github.com/asharism/skinny-dip\">Skinny on GitHub</a>"))
            #expect(html.contains("<code>`Markdown Source`</code>"))
            #expect(html.contains("&lt;tag&gt;"))
            #expect(html.contains("<ol>"))
            #expect(html.contains("<ul>"))
            #expect(html.contains("☐"))
            #expect(html.contains("☑"))
            #expect(html.contains("<th align=\"left\" style="))
            #expect(html.contains("<th align=\"center\" style="))
            #expect(html.contains("<th align=\"right\" style="))
            #expect(html.contains("<hr"))
            #expect(!html.contains("<!--"))
            #expect(!html.contains("<script"))
            #expect(!html.contains("<img"))
        }
        #expect(preview.contains("<pre data-source-line=\"27\"><code data-lang=\"markdown\">Use `single backticks` for inline code.\n</code></pre>"))
        #expect(copy.html.contains("<pre><code>Use `single backticks` for inline code.\n</code></pre>"))
        #expect(copy.omissions == [])
        #expect(CopyAsRichText.payload(for: source).plainText == source)
    }

    @Test func helpItemHasNoShortcutAndSurvivesNormalWindowUpdates() throws {
        NSApp.updateWindows()
        let help = try #require(NSApp.mainMenu?.items.first { $0.title == "Help" }?.submenu)
        let item = try #require(help.items.first { $0.title == MarkdownQuickReferenceCommand.title })
        #expect(help.items.filter { $0.title == MarkdownQuickReferenceCommand.title }.count == 1)
        #expect(item.keyEquivalent.isEmpty)
        #expect(item.isEnabled)
        #expect(item.action != nil, "This is the real SwiftUI Help command, not an installed substitute")
    }

    @Test func noHostDoesNotQueueOrOpenAnything() throws {
        let windows = NSApp.windows
        #expect(!MarkdownQuickReferenceCommand.perform(in: nil))
        let document = ScratchSession.shared.makeNewDocument()
        #expect(document.source.isEmpty)
        #expect(document.pinnedTitle == nil)
        #expect(NSApp.windows == windows)
    }

    @Test func realHelpCommandOpensTwoIndependentAdjacentDocuments() async throws {
        let original = try await makeQuickReferenceHost(text: "Original *document*\n", selected: NSRange(location: 2, length: 7))
        let group = try #require(original.window.tabGroup)
        defer { original.window.closeDocumentWindow() }
        group.selectedWindow = original.window
        original.window.makeKeyAndOrderFront(nil)
        original.window.makeMain()
        NSApp.activate()
        NSApp.updateWindows()
        #expect(DocumentTabs.frontDocumentTab() === original.window)
        let help = try #require(NSApp.mainMenu?.items.first { $0.title == "Help" }?.submenu)
        let item = try #require(help.items.first { $0.title == MarkdownQuickReferenceCommand.title })
        #expect(item.isEnabled)

        var guides: [QuickReferenceHost] = []
        var originalIndex = try #require(group.windows.firstIndex { $0 === original.window })
        for _ in 1...2 {
            let before = Set(NSDocumentController.shared.documents.map(ObjectIdentifier.init))
            let action = try #require(item.action)
            #expect(NSApp.sendAction(action, to: item.target, from: item))
            let guide = try await waitForQuickReference(group: group, existingDocuments: before)
            guides.append(guide)
            #expect(guide.editor.string == MarkdownQuickReferenceCommand.source)
            #expect(guide.document !== original.document)
            #expect(group.selectedWindow === guide.window)
            #expect(group.windows.firstIndex { $0 === guide.window } == originalIndex + 1)
            originalIndex = try #require(group.windows.firstIndex { $0 === guide.window })
            #expect(original.editor.string == "Original *document*\n")
            #expect(original.editor.selectedRange() == NSRange(location: 2, length: 7))
            #expect(guide.editor.undoManager?.canUndo == false)
            #expect(guide.editor.undoManager?.canRedo == false)
        }
        #expect(guides[0].document !== guides[1].document)
        #expect(guides[0].window !== guides[1].window)
    }

    @Test func openingARealEditorBindsExactSourceAndFreshScratchIdentity() async throws {
        let original = try await makeQuickReferenceHost(text: "Original *document*\n", selected: NSRange(location: 1, length: 4))
        let group = try #require(original.window.tabGroup)
        defer { original.window.closeDocumentWindow() }
        group.selectedWindow = original.window
        original.window.makeKeyAndOrderFront(nil)
        original.window.makeMain()
        NSApp.activate()
        let originalScratchID = ScratchSession.shared.scratchID(for: original.document)
        let originalFileURL = original.document.fileURL
        let before = Set(NSDocumentController.shared.documents.map(ObjectIdentifier.init))
        #expect(MarkdownQuickReferenceCommand.perform(in: original.window))
        let guide = try await waitForQuickReference(group: group, existingDocuments: before)

        #expect(guide.document !== original.document)
        #expect(guide.editor.string == MarkdownQuickReferenceCommand.source)
        #expect(guide.editor.isEditable)
        #expect(guide.editor.isSelectable)
        #expect(guide.editor.undoManager?.canUndo == false)
        #expect(guide.editor.undoManager?.canRedo == false)
        #expect(ScratchSession.shared.scratchID(for: guide.document) != nil)
        #expect(ScratchSession.shared.scratchID(for: guide.document) != ScratchSession.shared.scratchID(for: original.document))
        #expect(guide.document.fileURL == nil)
        #expect(DocumentTitle.suggested(from: guide.editor.string) == "Markdown Quick Reference")
        #expect(original.editor.string == "Original *document*\n")
        #expect(original.editor.selectedRange() == NSRange(location: 1, length: 4))
        #expect(original.editor.undoManager?.canUndo == true)
        #expect(original.editor.undoManager?.canRedo == false)
        #expect(ScratchSession.shared.scratchID(for: original.document) == originalScratchID)
        #expect(original.document.fileURL == originalFileURL)
        #expect(group.selectedWindow === guide.window)
    }
}

private struct QuickReferenceHost {
    let document: NSDocument
    let window: NSWindow
    let editor: NativeEditorTextView
}

@MainActor
private func makeQuickReferenceHost(text: String, selected: NSRange) async throws -> QuickReferenceHost {
    let existing = Set(NSDocumentController.shared.documents.map(ObjectIdentifier.init))
    DocumentTabs.newDocument(in: DocumentTabs.frontDocumentWindow())
    for _ in 0..<60 {
        try await Task.sleep(for: .milliseconds(20))
        if let document = NSDocumentController.shared.documents.first(where: { !existing.contains(ObjectIdentifier($0)) }),
           let window = document.windowControllers.compactMap(\.window).first,
           let editor = firstQuickReferenceView(in: window), editor.editorCoordinator != nil {
            editor.insertText(text, replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
            editor.setSelectedRange(selected)
            editor.editorCoordinator?.flushPendingEdit()
            try await Task.sleep(for: .milliseconds(30))
            return QuickReferenceHost(document: document, window: window, editor: editor)
        }
    }
    Issue.record("the real document host did not publish its native Editor")
    throw CancellationError()
}

@MainActor
private func waitForQuickReference(
    group: NSWindowTabGroup,
    existingDocuments: Set<ObjectIdentifier>
) async throws -> QuickReferenceHost {
    for _ in 0..<60 {
        try await Task.sleep(for: .milliseconds(20))
        guard let document = NSDocumentController.shared.documents.first(where: { !existingDocuments.contains(ObjectIdentifier($0)) }),
              let window = document.windowControllers.compactMap(\.window).first,
              let editor = firstQuickReferenceView(in: window),
              editor.editorCoordinator != nil else { continue }
        editor.editorCoordinator?.flushPendingEdit()
        try await Task.sleep(for: .milliseconds(30))
        if editor.string == MarkdownQuickReferenceCommand.source,
           ScratchSession.shared.scratchID(for: document) != nil {
            return QuickReferenceHost(document: document, window: window, editor: editor)
        }
    }
    Issue.record("the command did not bind the exact Source in the real document host")
    throw CancellationError()
}

@MainActor
private func firstQuickReferenceView(in window: NSWindow) -> NativeEditorTextView? {
    func find(_ view: NSView) -> NativeEditorTextView? {
        if let editor = view as? NativeEditorTextView { return editor }
        for child in view.subviews { if let editor = find(child) { return editor } }
        return nil
    }
    guard let content = window.contentView else { return nil }
    return find(content)
}
#endif
