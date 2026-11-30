import Foundation
import MarkdownCore
import Testing

/// Editing Commands across a Multi-Selection (#120): once per selection, or
/// once on the union of lines, one edit, all or nothing.
struct CombineTests {
    @Test func enterContinuesTheListAtEveryCaret() {
        expectEdit({ MarkdownEditing.combine(MarkdownEditing.newline, in: $0) },
                   from: "- a‖\n- b|\n- c|",
                   to: "- a\n- ‖\n- b\n- |\n- c\n- |")
    }

    @Test func boldWrapsEveryRange() {
        expectEdit({ MarkdownEditing.combine({ MarkdownEditing.toggleEmphasis($0, marker: "**") }, in: $0) },
                   from: "‹aa› «bb» «cc»",
                   to: "**‹aa›** **«bb»** **«cc»**")
    }

    @Test func tabIndentsTheUnionOfLinesOnceEach() {
        let state = EditFixture.state("‖a\nb|\nc|")
        let edit = try! #require(MarkdownEditing.combineLines(MarkdownEditing.indent, in: state))
        #expect(edit.applied(to: state).text == "    a\n    b\n    c")
    }

    @Test func moveDownWithTwoCaretsOnAdjacentLinesMovesTheBlockOnce() {
        let state = EditFixture.state("‖a\nb|\nc")
        let edit = try! #require(MarkdownEditing.combineLines({ MarkdownEditing.moveLines($0, up: false) }, in: state))
        #expect(edit.applied(to: state).text == "c\na\nb")
    }

    @Test func tabLeavesUntouchedLinesBetweenRunsAlone() {
        let state = EditFixture.state("‖a\nb\nc|")
        let edit = try! #require(MarkdownEditing.combineLines(MarkdownEditing.indent, in: state))
        #expect(edit.applied(to: state).text == "    a\nb\n    c")
    }

    @Test func aDeclineAtOneSelectionDeclinesEverywhere() {
        expectEdit({ MarkdownEditing.combine(MarkdownEditing.newline, in: $0) },
                   from: "‖- a\nplain|",
                   to: nil)
    }

    @Test func singleSelectionBehavesAsBefore() {
        expectEdit({ MarkdownEditing.combine(MarkdownEditing.newline, in: $0) },
                   from: "- a|",
                   to: "- a\n- |")
    }

    @Test func undoRestoresEverySelection() {
        let state = EditFixture.state("- a‖\n- b|")
        let edit = try! #require(MarkdownEditing.combine(MarkdownEditing.newline, in: state))
        let after = edit.applied(to: state)
        let back = edit.inverse(from: state).applied(to: after)
        #expect(back == state)
    }
}
