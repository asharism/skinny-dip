import Foundation
import MarkdownCore
import Testing

/// Split Selection into Lines: logical Markdown Source lines, never soft-wrapped
/// layout rows. The operation changes selections only and never rewrites text.
struct SplitSelectionTests {
    @Test func splitsEveryTouchedLineWithoutSelectingTerminators() {
        expectEdit(
            MarkdownEditing.splitSelectionIntoLines,
            from: "zero ‹one\ntwo\nthree› four",
            to: "zero «one»\n«two»\n‹three› four"
        )
    }

    @Test(arguments: [
        ("‹a\r\nb\rc\nd›", "«a»\r\n«b»\r«c»\n‹d›"),
        ("‹a\r\nb\r\n›c", "«a»\r\n‹b›\r\nc"),
        ("a\r\n‹b\r›c", "a\r\n«b»\rc"),
    ])
    func terminatorsBelongToThePrecedingLineButAreNeverSelected(_ fixture: String, expected: String) {
        expectEdit(MarkdownEditing.splitSelectionIntoLines, from: fixture, to: expected)
    }

    @Test func endingAtAnotherLinesStartDoesNotSplitThatLine() {
        expectEdit(MarkdownEditing.splitSelectionIntoLines, from: "a\n«b\n»c", to: "a\n«b»\nc")
        expectEdit(MarkdownEditing.splitSelectionIntoLines, from: "«a\n»b", to: "«a»\nb")
    }

    @Test func blankIntersectionsBecomeCaretsAndEmptySourceIsUnchanged() {
        expectEdit(MarkdownEditing.splitSelectionIntoLines, from: "a\n\n‹b\n\n\nc\n›d", to: "a\n\n«b»\n|\n|\n‹c›\nd")
        expectEdit(MarkdownEditing.splitSelectionIntoLines, from: "|", to: nil)
        expectEdit(MarkdownEditing.splitSelectionIntoLines, from: "a\n|", to: nil)
    }

    @Test func singleLineRangeIsAlreadySplitAndAddsNoUndoStep() throws {
        let fixture = "one ‹two› three"
        #expect(apply(MarkdownEditing.splitSelectionIntoLines, fixture) == nil)
        let edit = try #require(MarkdownEditing.splitSelectionIntoLines(EditFixture.state("«one\ntwo»")))
        #expect(edit.isSelectionOnly)
        #expect(edit.spans.allSatisfy { $0.range.isEmpty && $0.replacement.isEmpty })
    }

    @Test func emptyCaretsAndPrimarySurviveTouchingDuplicateFragments() throws {
        let before = EditorState(text: "one\ntwo\nthree\nend", selections: [0..<9, 4..<7], primaryIndex: 0)
        let after = try #require(MarkdownEditing.splitSelectionIntoLines(before)).applied(to: before)
        #expect(after.text == before.text)
        #expect(after.selections == [0..<3, 4..<7, 8..<9])
        #expect(after.primaryIndex == 2)

        expectEdit(MarkdownEditing.splitSelectionIntoLines, from: "zero| ‹one\ntwo›", to: "zero| «one»\n‹two›")
    }

    @Test func oneHundredSelectionsAndRepeatedSplittingAreDeterministic() throws {
        let text = (0..<101).map(String.init).joined(separator: "\n")
        var state = EditorState(text: text, selection: 0..<text.utf16.count)
        for _ in 0..<25 {
            guard let edit = MarkdownEditing.splitSelectionIntoLines(state) else { break }
            state = edit.applied(to: state)
        }
        #expect(state.text == text)
        #expect(state.selections.count == 101)
        #expect(state.primaryIndex == 100)
        #expect(state.selections == MarkdownEditing.allLines(in: text).map(\.content))
        #expect(MarkdownEditing.splitSelectionIntoLines(state) == nil)
    }

    @Test func combiningNFDAndNonBMPSourceStayByteExactAtGraphemeBoundaries() throws {
        let text = "e\u{301}\n👨\u{200D}👩\u{200D}👧\u{200D}👦\nb"
        let state = EditorState(text: text, selections: [0..<16, 1..<1], primaryIndex: 0)
        let after = try #require(MarkdownEditing.splitSelectionIntoLines(state)).applied(to: state)
        #expect(after.text == text)
        #expect(after.text.utf16.count == 16)
        #expect(after.selections == [0..<2, 3..<14, 15..<16])
        #expect(after.primaryIndex == 2)
    }

    @Test func arbitraryUTF16BoundsAreClampedWithoutNormalizingOrSplittingSource() throws {
        let text = "e\u{301}\n🙂"
        let state = EditorState(text: text, selections: [20..<20, 1..<1], primaryIndex: 1)
        let after = try #require(MarkdownEditing.splitSelectionIntoLines(state)).applied(to: state)
        #expect(after.text == text)
        #expect(after.selections == [0..<0, 5..<5])
        #expect(after.primaryIndex == 0)
        let outOfBounds = EditorState(text: "", selections: [20..<20, -10..<(-9)], primaryIndex: 0)
        let clamped = try #require(MarkdownEditing.splitSelectionIntoLines(outOfBounds))
        #expect(clamped.applied(to: outOfBounds).selections == [0..<0])
        #expect(MarkdownEditing.splitSelectionIntoLines(EditorState(text: "", caret: 0)) == nil)
    }
}
