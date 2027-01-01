#if os(macOS)
import AppKit
import MarkdownCore
import Testing
@testable import SkinnyDip

@MainActor
struct InsertTableEditorTests {
    private let table = "| Header 1 | Header 2 |\n| --- | --- |\n|  |  |\n|  |  |"

    @Test func insertTableSelectorSelectsHeaderAndUsesOneUndoRedoStep() async throws {
        let harness = NativeEditorHarness(text: "")
        defer { harness.teardown() }
        let textView = try harness.focus()

        // This is the selector the Format menu sends. The harness groups it as
        // AppKit groups a real menu event; Undo/Redo follow their established
        // direct calls in MultiCommandEditorTests.boldTogglesEveryRange().
        harness.event { textView.skinnyDipInsertTable(nil) }
        #expect(textView.string == table)
        #expect(textView.selectedRange() == NSRange(location: 2, length: 8))
        #expect((textView.string as NSString).substring(with: textView.selectedRange()) == "Header 1")
        #expect(textView.undoManager?.canUndo == true)

        textView.undoManager?.undo()
        #expect(textView.string == "")
        #expect(textView.selectedRange() == NSRange(location: 0, length: 0))
        #expect(harness.model.text == "")
        #expect(textView.undoManager?.canUndo == false)
        #expect(textView.undoManager?.canRedo == true)

        textView.undoManager?.redo()
        #expect(textView.string == table)
        #expect(textView.selectedRange() == NSRange(location: 2, length: 8))
        try await harness.waitForBinding { $0.text == table }
        #expect(harness.model.text == table)
        harness.teardown()
    }

    @Test func insertTableMenuHasNoEllipsisOrShortcut() throws {
        let menu = try #require(NSApp.mainMenu?.items.first { $0.title == FormatCommands.menuTitle }?.submenu)
        menu.update()
        let item = try #require(menu.items.first { $0.title == "Insert Table" })
        #expect(item.title == "Insert Table")
        #expect(item.keyEquivalent == "")
    }

    @Test func selectorIsANoOpOnNonemptyAndWhitespaceLines() async throws {
        for (source, caret) in [("before\nparagraph\nafter", 9), (" \t", 1), ("before\n    \nafter", 8)] {
            let harness = NativeEditorHarness(text: source)
            defer { harness.teardown() }
            let textView = try harness.focus()
            try await harness.waitForBinding { $0.text == source }
            textView.undoManager?.removeAllActions()
            let range = NSRange(location: caret, length: 0)
            textView.setSelectedRange(range)

            // Direct selector invocation avoids the harness's empty event group,
            // which AppKit itself makes undoable even for an empty closure.
            textView.skinnyDipInsertTable(nil)
            #expect(textView.string == source)
            #expect(textView.selectedRange() == range)
            #expect(textView.undoManager?.canUndo == false)
            try await harness.waitForBinding { $0.text == source }
            #expect(harness.model.text == source)
            textView.undoManager?.undo()
            #expect(textView.string == source)
            #expect(textView.selectedRange() == range)
            harness.teardown()
        }
    }

    @Test func selectorIsANoOpForMultiSelection() async throws {
        let harness = NativeEditorHarness(text: "\n")
        defer { harness.teardown() }
        let textView = try harness.focus()
        try await harness.waitForBinding { $0.text == "\n" }
        textView.undoManager?.removeAllActions()
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        textView.multiExtras = [NSRange(location: 1, length: 0)]
        let before = textView.multiSelections.map(\.range)

        textView.skinnyDipInsertTable(nil)
        #expect(textView.string == "\n")
        #expect(textView.multiSelections.map(\.range) == before)
        #expect(textView.undoManager?.canUndo == false)
        textView.undoManager?.undo()
        #expect(textView.string == "\n")
        #expect(textView.multiSelections.map(\.range) == before)
    }

    @Test func selectorIsANoOpWithMarkedText() throws {
        let harness = NativeEditorHarness(text: "")
        defer { harness.teardown() }
        let textView = try harness.focus()
        harness.event { textView.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: 0, length: 0)) }
        try #require(textView.hasMarkedText())
        let before = textView.selectedRange()
        textView.undoManager?.removeAllActions()

        textView.skinnyDipInsertTable(nil)
        #expect(textView.hasMarkedText())
        #expect(textView.string == "か")
        #expect(textView.selectedRange() == before)
        #expect(harness.model.text == "")
        #expect(textView.undoManager?.canUndo == false)
    }

    @Test func delegateRefusalLeavesContentSelectionAndUndoAlone() async throws {
        let harness = NativeEditorHarness(text: "")
        defer { harness.teardown() }
        let textView = try harness.focus()
        try await harness.waitForBinding { $0.text == "" }
        textView.undoManager?.removeAllActions()
        let refusal = RefusingTableDelegate()
        textView.delegate = refusal
        let before = textView.selectedRange()

        textView.skinnyDipInsertTable(nil)
        #expect(refusal.calls == 1)
        #expect(textView.string == "")
        #expect(textView.selectedRange() == before)
        #expect(harness.model.text == "")
        #expect(textView.undoManager?.canUndo == false)
        textView.undoManager?.undo()
        #expect(textView.string == "")
        #expect(textView.selectedRange() == before)
    }
}

private final class RefusingTableDelegate: NSObject, NSTextViewDelegate {
    var calls = 0
    func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?) -> Bool {
        calls += 1
        return false
    }
}
#endif
