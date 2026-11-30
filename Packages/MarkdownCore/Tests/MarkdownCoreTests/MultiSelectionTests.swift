import Foundation
import MarkdownCore
import Testing

/// Multi-Selection model (#116): typing, deleting, moving and merging across
/// several selections, as one edit with one undo step. Caret notation extends
/// `EditFixture`: `|` extra caret, `‖` primary caret, `«…»` extra range,
/// `‹…›` primary range. With one selection the old notation still applies.
struct MultiSelectionTests {
    // MARK: Typing

    @Test func typingAtThreeCaretsOnDifferentLines() {
        expectEdit({ MarkdownEditing.type("X", in: $0) },
                   from: "‖one\ntwo|\nthree|",
                   to: "X‖one\ntwoX|\nthreeX|")
    }

    @Test func typingOverThreeRanges() {
        expectEdit({ MarkdownEditing.type("X", in: $0) },
                   from: "‹cat› dog\n«fox» hen\n«owl» bat",
                   to: "X‖ dog\nX| hen\nX| bat")
    }

    @Test func caretsOnTheSameLine() {
        expectEdit({ MarkdownEditing.type("X", in: $0) },
                   from: "‖a |b|c",
                   to: "X‖a X|bX|c")
    }

    @Test func typingKeepsPrimaryStatus() {
        let state = EditFixture.state("one|\ntwo‖\nthree|")
        let edit = MarkdownEditing.type("X", in: state)
        let after = edit.applied(to: state)
        #expect(after.selections[after.primaryIndex] == 9..<9)
    }

    // MARK: Deleting

    @Test func backspaceWhereTwoCaretsMerge() {
        // One selection survives the merge: the old notation renders it.
        expectEdit(MarkdownEditing.deleteBackward,
                   from: "a‖b|",
                   to: "|")
    }

    @Test func backspaceAtThreeCarets() {
        expectEdit(MarkdownEditing.deleteBackward,
                   from: "‖one\ntwo|\nthree|",
                   to: "‖one\ntw|\nthre|")
    }

    @Test func backspaceOverRanges() {
        expectEdit(MarkdownEditing.deleteBackward,
                   from: "‹cat› dog\n«fox» hen",
                   to: "‖ dog\n| hen")
    }

    @Test func backspaceDeclinesWhenNothingToDelete() {
        expectEdit(MarkdownEditing.deleteBackward, from: "‖", to: nil)
    }

    @Test func deleteForwardAtEveryCaret() {
        expectEdit(MarkdownEditing.deleteForward,
                   from: "‖abc\n|def",
                   to: "‖bc\n|ef")
    }

    // MARK: Moving and merging

    @Test func moveLeftAppliesToEveryCaret() {
        expectEdit({ MarkdownEditing.move(.left, extending: false, in: $0) },
                   from: "on‖e\ntw|o|",
                   to: "o‖ne\nt|w|o")
    }

    @Test func shiftExtendThatTouchesMerges() {
        expectEdit({ MarkdownEditing.move(.right, extending: true, in: $0) },
                   from: "a‖b|c",
                   to: "a«bc»")
    }

    @Test func shiftExtendOverlappingMergesKeepingPrimary() {
        expectEdit({ MarkdownEditing.move(.right, extending: true, in: $0) },
                   from: "a‖«b»c",
                   to: "a«bc»")
    }

    @Test func moveWordRight() {
        expectEdit({ MarkdownEditing.move(.wordRight, extending: false, in: $0) },
                   from: "‖one two\nthree| four",
                   to: "one‖ two\nthree four|")
    }

    @Test func moveLineStartAndEnd() {
        expectEdit({ MarkdownEditing.move(.lineEnd, extending: false, in: $0) },
                   from: "‖one\ntwo|",
                   to: "one‖\ntwo|")
        expectEdit({ MarkdownEditing.move(.lineStart, extending: false, in: $0) },
                   from: "- one‖\n- two|",
                   to: "- ‖one\n- |two")
    }

    @Test func moveDownKeepsColumn() {
        expectEdit({ MarkdownEditing.move(.down, extending: false, in: $0) },
                   from: "ab‖cd\nwxyz|",
                   to: "abcd\nwx‖yz|")
    }

    @Test func escCollapsesToPrimary() {
        expectEdit(MarkdownEditing.collapseToPrimary,
                   from: "one|\ntwo‖\nthree|",
                   to: "one\ntwo|\nthree")
    }

    // MARK: Undo round trips

    @Test func undoRestoresTextAndEverySelection() {
        let state = EditFixture.state("‖one\ntwo|\nthree|")
        let edit = MarkdownEditing.type("X", in: state)
        let after = edit.applied(to: state)
        let back = edit.inverse(from: state).applied(to: after)
        #expect(back == state)
    }

    @Test func undoRestoresAfterDeleteMerge() throws {
        let state = EditFixture.state("a‖b|")
        let edit = try #require(MarkdownEditing.deleteBackward(in: state))
        let after = edit.applied(to: state)
        let back = edit.inverse(from: state).applied(to: after)
        #expect(back == state)
    }

    // MARK: Safety net (adversarial review findings)

    @Test func coincidentCaretsMergeBeforeTyping() {
        // Two carets at the same spot (⌥-click on an existing caret): one X.
        let state = EditorState(text: "ab", selections: [1..<1, 1..<1], primaryIndex: 1)
        let edit = MarkdownEditing.type("X", in: state)
        let after = edit.applied(to: state)
        #expect(after.text == "aXb")
        #expect(after.selections == [2..<2])
    }

    @Test func caretInsideGraphemeSnapsToBoundary() {
        // A caret mid-emoji snaps to the grapheme start; no surrogate split.
        let state = EditorState(text: "a👋🏽b", selections: [2..<2], primaryIndex: 0)
        let edit = MarkdownEditing.type("X", in: state)
        #expect(edit.applied(to: state).text == "aX👋🏽b")
    }

    @Test func verticalMoveOntoTrailingEmptyLine() {
        expectEdit({ MarkdownEditing.move(.down, extending: false, in: $0) },
                   from: "a‖\n",
                   to: "a\n|")
    }

    @Test func lineEndCollapsesMultiLineSelectionToEnd() {
        expectEdit({ MarkdownEditing.move(.lineEnd, extending: false, in: $0) },
                   from: "«ab\ncd»",
                   to: "ab\ncd|")
    }

    // MARK: UTF-16 surrogate pairs

    @Test func typingNextToEmoji() {
        expectEdit({ MarkdownEditing.type("X", in: $0) },
                   from: "a👋🏽‖b\nc👋🏽|d",
                   to: "a👋🏽X‖b\nc👋🏽X|d")
    }

    @Test func backspaceDeletesWholeGraphemeAtEveryCaret() {
        expectEdit(MarkdownEditing.deleteBackward,
                   from: "a👋🏽‖b\nc👋🏽|d",
                   to: "a‖b\nc|d")
    }

    @Test func moveLeftStepsOverGrapheme() {
        expectEdit({ MarkdownEditing.move(.left, extending: false, in: $0) },
                   from: "a👋🏽‖b",
                   to: "a|👋🏽b")
    }
}
