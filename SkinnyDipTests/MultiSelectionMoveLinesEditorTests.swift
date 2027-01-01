#if os(macOS)
import AppKit
import MarkdownCore
import Testing
@testable import SkinnyDip

/// Exercise the native adapter for Move Down: a genuine AppKit primary,
/// empty extras, backward-selection affinity, disjoint ranges and one-step undo.
extension NativeEditorTests {
    @Test func multiMovePreservesCRLFPrimaryEmptyExtraAndUndoRedo() throws {
        let harness = NativeEditorHarness(text: "aa\r\nb\r\nc\r\nd")
        defer { harness.teardown() }
        let textView = try harness.focus()
        let initial = MultiSelectionScript(
            primary: NSRange(location: 0, length: 2),
            extras: [NSRange(location: 6, length: 0)],
            affinity: .downstream
        )
        initial.apply(to: textView)
        harness.event { harness.press(.downArrow, .option) }
        #expect(textView.string == "c\r\naa\r\nb\r\nd")
        let after = MultiSelectionScript(
            primary: NSRange(location: 3, length: 2),
            extras: [NSRange(location: 9, length: 0)],
            affinity: .downstream
        )
        after.assert(on: textView)
        try assertMultiMoveUndoRedo(textView, initial: initial, after: after)
    }

    @Test func multiMoveKeepsBackwardPrimaryAndDisjointCaret() throws {
        let harness = NativeEditorHarness(text: "zero\nalpha\ntail")
        defer { harness.teardown() }
        let textView = try harness.focus()
        let initial = MultiSelectionScript(
            primary: NSRange(location: 5, length: 5),
            extras: [NSRange(location: 0, length: 0)],
            affinity: .upstream
        )
        initial.apply(to: textView)
        harness.event { textView.moveLinesUp(nil) }
        #expect(textView.string == "alpha\nzero\ntail")
        let after = MultiSelectionScript(
            primary: NSRange(location: 0, length: 5),
            extras: [NSRange(location: 6, length: 0)],
            affinity: .upstream
        )
        after.assert(on: textView)
        try assertMultiMoveUndoRedo(textView, initial: initial, after: after)
    }

    @Test func multiMoveWithGenuineAppKitRangesRetainsTheLaterRange() throws {
        let harness = NativeEditorHarness(text: "aa\nuntouched\ncc\nd")
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.setSelectedRanges([
            NSValue(range: NSRange(location: 0, length: 2)),
            NSValue(range: NSRange(location: 13, length: 2)),
        ], affinity: .downstream, stillSelecting: false)
        // AppKit's selectedRange is its document-last range; this lookup cannot
        // be satisfied by carrying an arbitrary empty historical primary.
        #expect(textView.selectedRange() == NSRange(location: 13, length: 2))
        harness.event { textView.moveLinesDown(nil) }
        #expect(textView.string == "untouched\naa\nd\ncc")
        #expect(textView.selectedRange() == NSRange(location: 15, length: 2))
        #expect(textView.selectedRanges.map(\.rangeValue) == [
            NSRange(location: 11, length: 2), NSRange(location: 15, length: 2),
        ])
        textView.undoManager?.undo()
        #expect(textView.string == "aa\nuntouched\ncc\nd")
        #expect(textView.selectedRange() == NSRange(location: 13, length: 2))
        #expect(textView.selectedRanges.map(\.rangeValue) == [
            NSRange(location: 0, length: 2), NSRange(location: 13, length: 2),
        ])
    }

    @Test func blockedMultiMoveIsHandledWithoutAppKitParagraphMovement() throws {
        let harness = NativeEditorHarness(text: "a|aa\nb|bb\nccc")
        defer { harness.teardown() }
        let textView = try harness.focus()
        let before = textView.string
        textView.multiExtras = [NSRange(location: 6, length: 0)]
        #expect(textView.multiActive)
        #expect(textView.undoManager?.canUndo == false)
        harness.event { harness.press(.downArrow, .option) }
        #expect(textView.string == before)
        #expect(textView.multiSelections.map(\.range) == [
            NSRange(location: 5, length: 0), NSRange(location: 6, length: 0),
        ])
        #expect(textView.undoManager?.canUndo == false)
    }
}

private struct MultiSelectionScript {
    var primary: NSRange
    var extras: [NSRange]
    var affinity: NSSelectionAffinity

    func apply(to textView: NativeEditorTextView) {
        textView.setSelectedRange(primary, affinity: affinity, stillSelecting: false)
        textView.multiExtras = extras
        assert(on: textView)
    }

    func assert(on textView: NativeEditorTextView) {
        #expect(textView.selectedRange() == primary)
        #expect(textView.selectionAffinity == affinity)
        #expect(textView.multiExtras == extras)
        #expect(textView.multiSelections.sorted { $0.range.location < $1.range.location }.map(\.range) ==
            (extras + [primary]).sorted { $0.location < $1.location })
    }
}

@MainActor
private func assertMultiMoveUndoRedo(
    _ textView: NativeEditorTextView,
    initial: MultiSelectionScript,
    after: MultiSelectionScript
) throws {
    let undo = try #require(textView.undoManager)
    #expect(undo.canUndo)
    undo.undo()
    initial.assert(on: textView)
    undo.redo()
    after.assert(on: textView)
}
#endif
