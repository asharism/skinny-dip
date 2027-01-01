#if os(macOS)
import AppKit
import MarkdownCore
import Testing
@testable import SkinnyDip

/// Split Selection into Lines through the real native editor and Selection menu.
/// This is in-process UI coverage, not a claim of physical keyboard fidelity.
@MainActor
struct SplitSelectionEditorTests {
    @Test func menuExposesMenuOnlySplitAndItsResponderPreservesSourceAndTextUndo() throws {
        let menu = try #require(NSApp.mainMenu?.items.first { $0.title == SelectionCommands.menuTitle }?.submenu)
        let item = try #require(menu.items.first { $0.title == NativeEditorTextView.splitSelectionMenuTitle })
        #expect(item.keyEquivalent.isEmpty)
        #expect(item.isEnabled)
        #expect(item.toolTip?.contains("Markdown Source") == true)
        let allOccurrences = try #require(menu.items.first { $0.title == "Select All Occurrences" })
        #expect(allOccurrences.keyEquivalent.lowercased() == "l")
        #expect(allOccurrences.keyEquivalentModifierMask == [.command, .shift])
        let selectLine = try #require(menu.items.first { $0.title == "Select Line" })
        #expect(selectLine.keyEquivalent.lowercased() == "l")
        #expect(selectLine.keyEquivalentModifierMask == .command)

        let harness = NativeEditorHarness(text: "zero one\ntwo\nthree four")
        defer { harness.teardown() }
        _ = try harness.focus()
        harness.textView.setSelectedRange(NSRange(location: 5, length: 14))
        harness.textView.setSelectedRanges(
            harness.textView.selectedRanges, affinity: .upstream, stillSelecting: false
        )
        #expect(harness.textView.selectionAffinity == .upstream)

        // Invoke the same helper as the menu Button through the native responder.
        // The materialized item above proves its menu label/help/bindings; window
        // injection avoids the inactive hosted runner's unavailable key window.
        SelectionCommands.splitSelection(in: harness.hostWindow)
        #expect(harness.textView.string == "zero one\ntwo\nthree four")
        // UTF-16 5..<19 includes the first line's `one`, complete `two`, and
        // `three ` on the last intersected logical line; the space belongs to it.
        #expect(selections(harness.textView) == [[5, 3, 0], [9, 3, 0], [13, 6, 1]])
        #expect(harness.controller.selectionCount == 3)
        #expect(harness.textView.selectionAffinity == .upstream)
        #expect(harness.textView.undoManager?.canUndo == false)
    }

    @Test func splitIncludesBlankIntersectionsAndUnicodeWithoutRewritingBytes() {
        let text = "e\u{301}\r\n\n👨\u{200D}👩\u{200D}👧\u{200D}👦\r\nend"
        let harness = NativeEditorHarness(text: text)
        defer { harness.teardown() }
        harness.textView.setSelectedRange(NSRange(location: 0, length: (text as NSString).length))

        harness.textView.skinnyDipSplitSelectionIntoLines(nil)

        #expect(harness.textView.string == text)
        #expect(Array(harness.textView.string.utf8) == Array(text.utf8))
        #expect(selections(harness.textView) == [[0, 2, 0], [4, 0, 0], [5, 11, 0], [18, 3, 1]])
    }

    @Test func oneHundredSelectionsAndRepeatedInvocationsRemainDeterministic() {
        let text = (0..<100).map(String.init).joined(separator: "\n")
        let harness = NativeEditorHarness(text: text)
        defer { harness.teardown() }
        harness.textView.setSelectedRange(NSRange(location: 0, length: (text as NSString).length))

        for _ in 0..<10 {
            harness.textView.skinnyDipSplitSelectionIntoLines(nil)
        }
        #expect(harness.textView.string == text)
        #expect(harness.textView.multiSelections.count == 100)
        #expect(harness.textView.multiSelections.last?.range == NSRange(location: (text as NSString).length - 2, length: 2))
        #expect(harness.textView.multiSelections.last?.isPrimary == true)
        #expect(harness.textView.validateUserInterfaceItem(NSMenuItem(
            title: "x", action: #selector(NativeEditorTextView.skinnyDipSplitSelectionIntoLines(_:)), keyEquivalent: ""
        )) == false)
        #expect(harness.textView.undoManager?.canUndo == false)

        harness.textView.skinnyDipUndoSelection(nil)
        #expect(selections(harness.textView) == [[0, (text as NSString).length, 1]])
        #expect(harness.textView.undoManager?.canUndo == false)
        harness.textView.skinnyDipUndoSelection(nil)
        #expect(selections(harness.textView) == [[0, (text as NSString).length, 1]])
    }

    @Test func oneUndoRestoresExactRangesHistoricalPrimaryAndAffinity() throws {
        let text = "one\ntwo\nthree\nend"
        let harness = NativeEditorHarness(text: text)
        defer { harness.teardown() }
        let editor = try harness.focus()
        let before = [
            (range: NSRange(location: 0, length: 3), isPrimary: false),
            (range: NSRange(location: 4, length: 9), isPrimary: true),
        ]
        editor.multiSetSelections(before)
        editor.multiRestoreAfterExternalReplacement(NativeEditorTextView.MultiSelectionSnapshot(
            selections: before, affinity: .upstream
        ))
        #expect(editor.multiSelections.map { $0.range } == before.map(\.range))
        #expect(editor.multiSelections.map { $0.isPrimary } == before.map(\.isPrimary))
        let sourceWrites = harness.model.textWrites

        editor.skinnyDipSplitSelectionIntoLines(nil)
        #expect(selections(editor) == [[0, 3, 0], [4, 3, 0], [8, 5, 1]])
        #expect(editor.selectionAffinity == .upstream)

        harness.press("u", [.command], keyCode: 32)
        #expect(editor.string == text)
        #expect(editor.multiSelectionSnapshot.affinity == .upstream)
        #expect(editor.multiSelections.map { $0.range } == before.map(\.range))
        #expect(editor.multiSelections.map { $0.isPrimary } == before.map(\.isPrimary))
        #expect(editor.selectedRange() == before[1].range)
        #expect(harness.model.textWrites == sourceWrites)
        #expect(editor.undoManager?.canUndo == false)
        #expect(editor.undoManager?.canRedo == false)
        harness.press("u", [.command], keyCode: 32)
        #expect(editor.multiSelections.map { $0.range } == before.map(\.range))
        #expect(editor.multiSelections.map { $0.isPrimary } == before.map(\.isPrimary))
        #expect(editor.selectionAffinity == .upstream)

        // A fresh, successful Split creates another one-shot history entry;
        // a no-op following it must leave that entry intact.
        editor.skinnyDipSplitSelectionIntoLines(nil)
        #expect(editor.splitSelectionHistory != nil)
        editor.skinnyDipSplitSelectionIntoLines(nil)
        #expect(editor.splitSelectionHistory != nil)
        editor.skinnyDipUndoSelection(nil)
        #expect(editor.multiSelections.map(\.range) == before.map(\.range))
        #expect(editor.multiSelections.map(\.isPrimary) == before.map(\.isPrimary))
        #expect(editor.selectionAffinity == .upstream)
    }

    @Test func extraNativeCaretSurvivesSplitAndItsUndo() {
        let editor = NativeEditorHarness(text: "one\ntwo\nthree")
        defer { editor.teardown() }
        let before = NativeEditorTextView.MultiSelectionSnapshot(
            selections: [
                (NSRange(location: 0, length: 7), true),
                (NSRange(location: 11, length: 0), false),
            ],
            affinity: .upstream
        )
        // The primary spans `one` and `two`; the extra caret is in `three`.
        // This existing native gateway supports an extra empty caret alongside
        // a nonempty primary. Compare its real AppKit/external state, not a model.
        editor.textView.multiRestoreAfterExternalReplacement(before)
        #expect(editor.textView.multiExtras == [NSRange(location: 11, length: 0)])
        editor.textView.skinnyDipSplitSelectionIntoLines(nil)
        #expect(selections(editor.textView) == [[0, 3, 0], [4, 3, 1], [11, 0, 0]])
        #expect(editor.textView.splitSelectionHistory != nil)
        #expect(editor.textView.selectionAffinity == .upstream)
        editor.textView.skinnyDipUndoSelection(nil)
        #expect(editor.textView.multiSelections.map(\.range) == before.selections.map(\.range))
        #expect(editor.textView.multiSelections.map(\.isPrimary) == before.selections.map(\.isPrimary))
        #expect(editor.textView.multiExtras == [NSRange(location: 11, length: 0)])
        #expect(editor.textView.selectionAffinity == .upstream)
        #expect(editor.textView.splitSelectionHistory == nil)

        editor.textView.skinnyDipUndoSelection(nil)
        #expect(editor.textView.multiSelections.map(\.range) == before.selections.map(\.range))
        #expect(editor.textView.multiExtras == [NSRange(location: 11, length: 0)])
    }

    @Test func coordinatorSelectionChangesAndAcceptedReplacementInvalidateSplit() {
        let moved = NativeEditorHarness(text: "one\ntwo\nend")
        defer { moved.teardown() }
        moved.textView.setSelectedRange(NSRange(location: 0, length: 9))
        moved.textView.skinnyDipSplitSelectionIntoLines(nil)
        // A restatement of the exact Split output is not an unrelated change.
        NotificationCenter.default.post(name: NSTextView.didChangeSelectionNotification, object: moved.textView)
        #expect(moved.textView.splitSelectionHistory != nil)
        moved.textView.setSelectedRange(NSRange(location: 8, length: 3))
        #expect(moved.textView.splitSelectionHistory == nil)
        moved.textView.skinnyDipUndoSelection(nil)
        #expect(moved.textView.selectedRange() == NSRange(location: 8, length: 3))

        let replaced = NativeEditorHarness(text: "one\ntwo")
        defer { replaced.teardown() }
        replaced.textView.setSelectedRange(NSRange(location: 0, length: 7))
        replaced.textView.skinnyDipSplitSelectionIntoLines(nil)
        replaced.model.text = "ω\nexternal"
        replaced.update()
        #expect(replaced.textView.string == "ω\nexternal")
        #expect(replaced.textView.splitSelectionHistory == nil)
        replaced.textView.skinnyDipUndoSelection(nil)
        #expect(replaced.textView.string == "ω\nexternal")
    }

    @Test func unrelatedSelectionOrTextChangePreventsStaleSplitUndo() {
        let moved = NativeEditorHarness(text: "one\ntwo\nend")
        defer { moved.teardown() }
        moved.textView.setSelectedRange(NSRange(location: 0, length: 7))
        moved.textView.skinnyDipSplitSelectionIntoLines(nil)
        moved.textView.setSelectedRange(NSRange(location: 8, length: 3))
        #expect(moved.textView.splitSelectionHistory == nil)
        moved.textView.skinnyDipUndoSelection(nil)
        #expect(moved.textView.selectedRange() == NSRange(location: 8, length: 3))
        #expect(moved.textView.string == "one\ntwo\nend")

        let edited = NativeEditorHarness(text: "one\ntwo")
        defer { edited.teardown() }
        edited.textView.setSelectedRange(NSRange(location: 0, length: 7))
        edited.textView.skinnyDipSplitSelectionIntoLines(nil)
        edited.event {
            edited.textView.insertText("X", replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        edited.textView.skinnyDipUndoSelection(nil)
        #expect(edited.textView.string == "X\nX")
        #expect(edited.textView.undoManager?.canUndo == true)
        edited.textView.undoManager?.undo()
        #expect(edited.textView.string == "one\ntwo")
    }

    @Test func externalAndAttributedTextMutationsPreventStaleSplitUndo() throws {
        let typed = NativeEditorHarness(text: "one\ntwo\nend")
        defer { typed.teardown() }
        let editor = try typed.focus()
        editor.setSelectedRange(NSRange(location: 0, length: 9))
        editor.skinnyDipSplitSelectionIntoLines(nil)
        typed.event { typed.press("z", [], keyCode: 6) }
        // Existing Multi-Selection typing replaces/inserts at every caret.
        #expect(editor.string == "z\nz\nznd")
        typed.press("u", [.command], keyCode: 32)
        #expect(editor.string == "z\nz\nznd")
        #expect(selections(editor) == [[1, 0, 0], [3, 0, 0], [5, 0, 1]])
        #expect(editor.undoManager?.canUndo == true)

        let viewed = NativeEditorHarness(text: "one\ntwo")
        defer { viewed.teardown() }
        viewed.textView.setSelectedRange(NSRange(location: 0, length: 7))
        viewed.textView.skinnyDipSplitSelectionIntoLines(nil)
        viewed.model.text = "ω\nexternal"
        viewed.update()
        #expect(viewed.textView.string == "ω\nexternal")
        #expect(viewed.textView.splitSelectionHistory == nil)
        viewed.textView.skinnyDipUndoSelection(nil)
        #expect(viewed.textView.string == "ω\nexternal")
    }
    @Test func noOpSplitPreservesOccurrenceUndoAndCarets() throws {
        let harness = NativeEditorHarness(text: "cat cat cat")
        defer { harness.teardown() }
        let editor = try harness.focus()
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        harness.press("l", [.command, .shift], keyCode: 37)
        #expect(editor.occurrenceAdded.count == 3)

        // Each occurrence stays inside one logical source line.
        // The no-op cannot erase the established occurrence history.
        editor.skinnyDipSplitSelectionIntoLines(nil)
        #expect(editor.splitSelectionHistory == nil)
        #expect(editor.occurrenceAdded.count == 3)
        let menu = try #require(NSApp.mainMenu?.items.first { $0.title == SelectionCommands.menuTitle }?.submenu)
        let undo = try #require(menu.items.first { $0.title == "Undo Selection" })
        #expect(editor.validateUserInterfaceItem(undo))
        #expect(editor.splitSelectionHistory == nil)
        SelectionCommands.undoSelection(in: harness.hostWindow)
        #expect(editor.occurrenceAdded.count == 2)
        #expect(editor.selectedRanges.count == 2)

        let caret = NativeEditorHarness(text: "one\ntwo")
        defer { caret.teardown() }
        caret.textView.setSelectedRange(NSRange(location: 2, length: 0))
        caret.textView.skinnyDipSplitSelectionIntoLines(nil)
        caret.textView.skinnyDipUndoSelection(nil)
        #expect(caret.textView.selectedRange() == NSRange(location: 2, length: 0))
        let menuItem = NSMenuItem(
            title: "x", action: #selector(NativeEditorTextView.skinnyDipSplitSelectionIntoLines(_:)), keyEquivalent: ""
        )
        #expect(!caret.textView.validateUserInterfaceItem(menuItem))
        caret.textView.setSelectedRange(NSRange(location: 0, length: 7))
        #expect(caret.textView.validateUserInterfaceItem(menuItem))
    }

    @Test func splitAfterOccurrencesRestoresTheSessionThenUsesOccurrenceUndo() throws {
        let text = "cat one\ncat two\ncat three\ncat four"
        let harness = NativeEditorHarness(text: text)
        defer { harness.teardown() }
        let editor = try harness.focus()
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        harness.press("l", [.command, .shift], keyCode: 37)
        #expect(editor.occurrenceAdded.count == 4)

        // Prime a multiline selection through the existing snapshot adapter.
        // That single-primary setter leaves the established occurrence history
        // intact; multiSetSelections would intentionally end the session.
        editor.multiRestoreAfterExternalReplacement(NativeEditorTextView.MultiSelectionSnapshot(
            selections: [
                (NSRange(location: 0, length: 3), false),
                (NSRange(location: 8, length: 16), true),
            ],
            affinity: .upstream
        ))
        let before = editor.multiSelectionSnapshot
        #expect(editor.occurrenceAdded.count == 4)
        #expect(before.selections.contains { $0.range == NSRange(location: 8, length: 16) })

        editor.skinnyDipSplitSelectionIntoLines(nil)
        #expect(editor.occurrenceAdded.isEmpty)
        #expect(editor.occurrenceTerm == nil)
        #expect(selections(editor) == [[0, 3, 0], [8, 7, 0], [16, 8, 1]])

        harness.press("u", [.command], keyCode: 32)
        #expect(editor.multiSelections.map(\.range) == before.selections.map(\.range))
        #expect(editor.multiSelections.map(\.isPrimary) == before.selections.map(\.isPrimary))
        #expect(editor.multiSelectionSnapshot.affinity == before.affinity)
        #expect(editor.occurrenceAdded.count == 4)
        #expect(editor.occurrenceTerm == "cat")
        harness.press("u", [.command], keyCode: 32)
        #expect(editor.occurrenceAdded.count == 3)
        #expect(selections(editor) == [[0, 3, 0], [8, 16, 1]])
        #expect(editor.string == text)
        #expect(editor.undoManager?.canUndo == false)
    }

    @Test func occurrenceSelectionInvalidatesSplitAndMenuUndoUsesOccurrenceHistory() throws {
        let text = "cat one\ncat two\ncat three"
        let harness = NativeEditorHarness(text: text)
        defer { harness.teardown() }
        let editor = try harness.focus()
        editor.setSelectedRange(NSRange(location: 0, length: text.utf16.count))
        editor.skinnyDipSplitSelectionIntoLines(nil)
        try #require(editor.splitSelectionHistory != nil)

        // Isolate the occurrence setter's real `occurrenceApplying` window from
        // Split's usual session teardown: seed an active term and use the real
        // Select All Occurrences operation at the current Split output.
        editor.occurrenceTerm = "cat"
        editor.occurrenceWholeWord = false
        editor.occurrenceAdded = [NSRange(location: 0, length: 3)]
        editor.skinnyDipSelectAllOccurrences(nil)
        #expect(editor.occurrenceAdded.count == 3)
        #expect(editor.selectedRanges.count == 3)
        #expect(editor.splitSelectionHistory == nil)
        #expect(editor.string == text)

        let menu = try #require(NSApp.mainMenu?.items.first { $0.title == SelectionCommands.menuTitle }?.submenu)
        let undo = try #require(menu.items.first { $0.title == "Undo Selection" })
        #expect(undo.keyEquivalent.lowercased() == "u")
        #expect(undo.keyEquivalentModifierMask == .command)
        #expect(editor.validateUserInterfaceItem(undo))
        SelectionCommands.undoSelection(in: harness.hostWindow)
        #expect(editor.occurrenceAdded.count == 2)
        #expect(editor.selectedRanges.count == 2)
        #expect(editor.string == text)
        #expect(editor.undoManager?.canUndo == false)
    }

    @Test func wrappingOneLongSourceLineAddsNoLayoutRowSelections() throws {
        let text = "one logical paragraph with enough words to wrap in a narrow editor window, without a newline"
        let harness = NativeEditorHarness(text: text)
        defer { harness.teardown() }
        let editor = try harness.focus()
        harness.hostWindow.setContentSize(NSSize(width: 180, height: 240))
        harness.hostWindow.layoutIfNeeded()
        let layout = try #require(editor.layoutManager)
        let container = try #require(editor.textContainer)
        layout.ensureLayout(for: container)
        var visualRows = 0
        layout.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: layout.numberOfGlyphs)) { _, _, _, _, _ in
            visualRows += 1
        }
        #expect(visualRows > 1)
        editor.setSelectedRange(NSRange(location: 0, length: text.utf16.count))
        editor.skinnyDipSplitSelectionIntoLines(nil)
        #expect(selections(editor) == [[0, text.utf16.count, 1]])
        #expect(editor.splitSelectionHistory == nil)
    }

    private func selections(_ editor: NativeEditorTextView) -> [[Int]] {
        editor.multiSanitizedSelections.map {
            [$0.range.location, $0.range.length, $0.isPrimary ? 1 : 0]
        }
    }
}
#endif
