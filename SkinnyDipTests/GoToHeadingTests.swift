#if os(macOS)
import AppKit
import MarkdownCore
import SwiftUI
import Testing
@testable import SkinnyDip

@MainActor
struct GoToHeadingTests {
    @Test func everyNavigationJumpsWithoutEditingOrUndo() throws {
        let text = "# First\n" + String(repeating: "one two three four five\n", count: 55) + "## 🔤 Second\nlast"
        let harness = NativeEditorHarness(text: text)
        defer { harness.teardown() }
        let view = try #require(harness.textView)
        let scroll = try #require(view.enclosingScrollView)
        let heading = try #require(DocumentOutline.outline(of: text).headings.last)
        let firstHeading = try #require(DocumentOutline.outline(of: text).headings.first)
        view.goToHeading(firstHeading)
        #expect(view.selectedRange == NSRange(location: 0, length: 0))
        scrollEditorToTop(view)
        let source = view.string
        view.presentHeadingPicker(nil)
        view.headingPickerDown(nil)
        view.headingPickerAccept(nil)
        #expect(view.selectedRange == NSRange(location: heading.utf16Offset, length: 0))
        #expect(view.undoManager?.canUndo == false)
        #expect(scroll.contentView.bounds.origin.y > 0)
        #expect(harness.model.textWrites == 0)

        scrollEditorToTop(view)
        view.goToHeading(heading)
        #expect(view.selectedRange == NSRange(location: heading.utf16Offset, length: 0))
        #expect(view.textStorage?.length == source.utf16.count)
        #expect(view.string == source)
        #expect(view.undoManager?.canUndo == false)
        view.undoManager?.undo()
        #expect(view.string == source)
    }

    @Test func colonOffsetUsesHeadingNotColon() throws {
        let text = "## Actual heading\n\nHeading two: watch this\n-----------\n"
        let harness = NativeEditorHarness(text: text)
        defer { harness.teardown() }
        let outline = DocumentOutline.outline(of: text)
        let wanted = try #require(outline.headings.last)
        harness.textView.goToHeading(wanted)
        // UTF-16 AST source location, not a guessed regex match to the colon.
        #expect(wanted.headingRange.location == "## Actual heading\n\n".utf16.count)
        #expect(harness.textView.selectedRange == NSRange(location: wanted.utf16Offset, length: 0))
        #expect((text as NSString).substring(with: wanted.headingRange).hasPrefix("Heading two:"))
    }

    @Test func popoverFiltersDuplicatesAndRoutesKeys() throws {
        let text = "# Same\n\n## Same\n\ntext\n\n### Another\n"
        let harness = NativeEditorHarness(text: text)
        defer { harness.teardown() }
        let view = try #require(harness.textView)
        view.presentHeadingPicker(nil)
        let picker = try #require(view.headingPicker)
        let labels = picker.rows.compactMap { $0.accessibilityLabel() }
        // The child contains "Same" in its ancestor path too; match its own title.
        #expect(labels.filter { $0.hasPrefix("Same,") }.count == 2, "row labels: \(labels)")
        let tableRows = try (0..<3).map {
            try #require(picker.tableView.rowView(atRow: $0, makeIfNecessary: true))
        }
        #expect(tableRows.allSatisfy { $0.accessibilityRole() == .row && $0.isAccessibilityElement() })
        #expect(tableRows.compactMap { $0.accessibilityLabel() }.filter { $0.hasPrefix("Same,") }.count == 2)
        #expect(labels.allSatisfy { $0.contains("line") })
        #expect(picker.searchField.accessibilityLabel() == "Filter document headings")
        #expect(picker.emptyLabel.isHidden)

        view.headingPickerSearch(NSSearchField()) // A wrong sender must not alter the picker.
        #expect(picker.state.filteredHeadings.count == 3)
        let search = picker.searchField
        search.stringValue = "not a real heading"
        view.headingPickerSearch(search)
        #expect(picker.tableView.numberOfRows == 0)
        #expect(!picker.emptyLabel.isHidden)
        view.headingPickerAccept(nil)
        #expect(view.headingPicker != nil)
        search.stringValue = ""
        view.headingPickerSearch(search)
        view.headingPickerDown(nil)
        view.headingPickerDown(nil)
        let before = view.string
        view.headingPickerAccept(nil)
        #expect(view.selectedRange.location == DocumentOutline.outline(of: text).headings[2].utf16Offset)
        #expect(view.string == before)
        view.presentHeadingPicker(nil)
        #expect(view.headingPicker != nil)
        view.headingPickerCancel(nil)
        #expect(view.headingPicker == nil)
        #expect(view.string == before)
        #expect(view.undoManager?.canUndo == false)
        #expect(harness.hostWindow.firstResponder === view)
    }

    @Test func goToHeadingCollapsesMultiSelectionAndPreservesSourceAndPreview() throws {
        let text = "# First\nBody\n## Second\nTail"
        let harness = NativeEditorHarness(text: text)
        defer { harness.teardown() }
        let view = try #require(harness.textView)
        view.setSelectedRange(NSRange(location: 3, length: 3))
        view.multiExtras = [NSRange(location: 20, length: 0)]
        // The Preview's Scroll Sync input is independent of this action. Keep it
        // off; navigation never receives or writes a Preview/WebView reference.
        let scrollSync = UserDefaults.standard.bool(forKey: "scrollSync")
        UserDefaults.standard.set(false, forKey: "scrollSync")
        defer { UserDefaults.standard.set(scrollSync, forKey: "scrollSync") }
        let expected = DocumentOutline.outline(of: text).headings[1]
        view.presentHeadingPicker(nil)
        view.headingPicker?.searchField.stringValue = "second"
        view.headingPickerSearch(view.headingPicker?.searchField)
        view.headingPickerAccept(nil)
        #expect(view.string == text)
        #expect(view.multiSelections.count == 1)
        #expect(view.multiSelections[0].range == NSRange(location: expected.utf16Offset, length: 0))
        #expect(view.headingPicker == nil)
        #expect(!UserDefaults.standard.bool(forKey: "scrollSync"))
        #expect(view.undoManager?.canUndo == false)
        #expect(harness.model.textWrites == 0)
    }

    @Test func noHeadingsShowsAnEmptyStateWithoutChangingDocument() throws {
        let harness = NativeEditorHarness(text: "plain text\n`# Not a heading`\n")
        defer { harness.teardown() }
        harness.textView.presentHeadingPicker(nil)
        let picker = try #require(harness.textView.headingPicker)
        #expect(picker.tableView.numberOfRows == 0)
        #expect(!picker.emptyLabel.isHidden)
        #expect(picker.emptyLabel.stringValue == "No headings in this document")
        harness.textView.headingPickerCancel(nil)
        #expect(harness.textView.undoManager?.canUndo == false)
        #expect(harness.textView.string == "plain text\n`# Not a heading`\n")
    }

    @Test func onlyTheExplicitKeyDocumentEditorReceivesTheCommand() throws {
        let first = NativeEditorHarness(text: "# Doc one\n\n## Target\n")
        let second = NativeEditorHarness(text: "# Other\n\n## No Touch\n")
        defer { first.teardown(); second.teardown() }
        first.hostWindow.tabbingIdentifier = "SkinnyDipDocument"
        second.hostWindow.tabbingIdentifier = "SkinnyDipDocument"
        let firstView = try #require(first.textView)
        let secondView = try #require(second.textView)
        let keyWindow = second.hostWindow
        keyWindow.makeFirstResponder(secondView)
        let responder = try #require(EditorResponders.active(in: keyWindow))
        #expect(responder === secondView)
        #expect(responder !== firstView)
        #expect(GoToHeadingCommands.isAvailable(in: keyWindow))
        #expect(NSApp.sendAction(EditorResponders.goToHeadingSelector, to: responder, from: nil))
        #expect(secondView.headingPicker != nil)
        #expect(firstView.headingPicker == nil)
        secondView.headingPickerCancel(nil)
        GoToHeadingCommands.open(in: keyWindow)
        #expect(secondView.headingPicker != nil)
        #expect(firstView.headingPicker == nil)
        secondView.headingPickerCancel(nil)
        first.hostWindow.tabbingIdentifier = ""
        #expect(DocumentCommands.focusedDocumentWindow(first.hostWindow) == nil)
        GoToHeadingCommands.open(in: first.hostWindow)
        #expect(firstView.headingPicker == nil, "An unnamed harness window is not a document target")

        let unrelated = NSTextView()
        keyWindow.contentView?.addSubview(unrelated)
        keyWindow.makeFirstResponder(unrelated)
        #expect(EditorResponders.active(in: keyWindow) == nil)
        #expect(!GoToHeadingCommands.isAvailable(in: keyWindow))
        unrelated.removeFromSuperviewWithoutNeedingDisplay()
    }

    @Test func editorCardButtonExposesAnAccessibleNativePress() throws {
        let harness = NativeEditorHarness(text: "# Heading\nBody\n## Target\n")
        defer { harness.teardown() }
        harness.hostWindow.tabbingIdentifier = "SkinnyDipDocument"
        let hosting = NSHostingView(rootView: GoToHeadingButton())
        hosting.frame = NSRect(x: 8, y: 8, width: 24, height: 24)
        harness.hostWindow.contentView?.addSubview(hosting)
        hosting.layoutSubtreeIfNeeded()
        func findButton(in view: NSView) -> NSButton? {
            if let button = view as? NSButton { return button }
            for subview in view.subviews {
                if let button = findButton(in: subview) { return button }
            }
            return nil
        }
        let button = try #require(findButton(in: hosting))
        #expect(button.accessibilityRole() == .button)
        #expect(button.accessibilityLabel() == "Go to Heading")
        #expect(button.accessibilityHelp()?.contains("Command Shift O") == true)
        #expect(button.acceptsFirstResponder)
        #expect(button.accessibilityPerformPress())
        #expect(harness.textView.headingPicker != nil)
        harness.textView.headingPickerCancel(nil)
        #expect(harness.textView.string == "# Heading\nBody\n## Target\n")
        #expect(harness.textView.undoManager?.canUndo == false)
    }
}

private func scrollEditorToTop(_ view: NSTextView) {
    view.layoutManager?.ensureLayout(for: view.textContainer!)
    view.enclosingScrollView?.contentView.scroll(to: .zero)
    view.enclosingScrollView?.reflectScrolledClipView(view.enclosingScrollView!.contentView)
}
#endif
