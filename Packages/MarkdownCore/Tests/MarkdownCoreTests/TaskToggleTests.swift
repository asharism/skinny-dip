import Foundation
import MarkdownCore
import Testing

/// Format ▸ Toggle Task, ⌘Return (#135): a plain line becomes a Task, a list
/// item gains a box, and a Task flips between open and done.
struct TaskToggleTests {
    let toggle = MarkdownEditing.toggleTask

    // MARK: One line

    @Test func plainLineBecomesATask() {
        expectEdit(toggle, from: "buy milk|", to: "- [ ] buy milk|")
        expectEdit(toggle, from: "|buy milk", to: "- [ ] |buy milk")
        expectEdit(toggle, from: "bu|y", to: "- [ ] bu|y")
        expectEdit(toggle, from: "|", to: "- [ ] |")
        expectEdit(toggle, from: "  indented|", to: "  - [ ] indented|")
    }

    @Test func listItemGainsABox() {
        expectEdit(toggle, from: "- a|", to: "- [ ] a|")
        expectEdit(toggle, from: "* a|", to: "* [ ] a|")
        expectEdit(toggle, from: "1. a|", to: "1. [ ] a|")
        expectEdit(toggle, from: "12) a|", to: "12) [ ] a|")
        expectEdit(toggle, from: "- |", to: "- [ ] |")
        // A bare marker with nothing after it.
        expectEdit(toggle, from: "-|", to: "- [ ] |")
    }

    @Test func taskFlips() {
        expectEdit(toggle, from: "- [ ] a|", to: "- [x] a|")
        expectEdit(toggle, from: "- [x] a|", to: "- [ ] a|")
        expectEdit(toggle, from: "- [X] a|", to: "- [ ] a|")
        expectEdit(toggle, from: "|- [ ] a", to: "|- [x] a")
        expectEdit(toggle, from: "1. [ ] a|", to: "1. [x] a|")
        // A box with nothing after it yet.
        expectEdit(toggle, from: "- [ ]|", to: "- [x]|")
        expectEdit(toggle, from: "- [x]|", to: "- [ ]|")
    }

    @Test func insideBlockquotesAndNestedLists() {
        expectEdit(toggle, from: "> quoted|", to: "> - [ ] quoted|")
        expectEdit(toggle, from: "> - a|", to: "> - [ ] a|")
        expectEdit(toggle, from: "> - [ ] a|", to: "> - [x] a|")
        expectEdit(toggle, from: "> > - [x] a|", to: "> > - [ ] a|")
        expectEdit(toggle, from: "- a\n  - b|", to: "- a\n  - [ ] b|")
        expectEdit(toggle, from: "- a\n    - [ ] b|", to: "- a\n    - [x] b|")
    }

    @Test func otherLinesAreUntouched() {
        expectEdit(toggle, from: "a\nb|\nc", to: "a\n- [ ] b|\nc")
        expectEdit(toggle, from: "a\r\n- [ ] b|\r\nc", to: "a\r\n- [x] b|\r\nc")
    }

    @Test func insideFencedCodeDeclines() {
        expectEdit(toggle, from: "```\ncode|\n```", to: nil)
        expectEdit(toggle, from: "```\n- [ ] code|\n```", to: nil)
    }

    // MARK: Several lines

    @Test func everyTouchedLineTogglesOnItsOwn() {
        expectEdit(toggle, from: "«a\n- b\n- [ ] c\n- [x] d»", to: "«- [ ] a\n- [ ] b\n- [x] c\n- [ ] d»")
    }

    @Test func blankLinesInASelectionStayBlank() {
        expectEdit(toggle, from: "«a\n\nb»", to: "«- [ ] a\n\n- [ ] b»")
    }

    @Test func aSelectionInOneLineKeepsItsRange() {
        expectEdit(toggle, from: "a «word» b", to: "- [ ] a «word» b")
        expectEdit(toggle, from: "- [ ] a «word»", to: "- [x] a «word»")
    }

    // MARK: Multi-Selection

    @Test func multiSelectionTogglesEveryTouchedLineOnce() {
        let state = EditFixture.state("‖a\n- [ ] b|\n- c\n- [x] d|")
        let edit = try! #require(MarkdownEditing.combineLines(MarkdownEditing.toggleTask, in: state))
        #expect(edit.applied(to: state).text == "- [ ] a\n- [x] b\n- c\n- [ ] d")
        let after = edit.applied(to: state)
        #expect(edit.inverse(from: state).applied(to: after) == state)
    }

    @Test func multiSelectionTwoCaretsOnOneLineToggleItOnce() {
        let state = EditFixture.state("- [ ] a|b‖")
        let edit = try! #require(MarkdownEditing.combineLines(MarkdownEditing.toggleTask, in: state))
        #expect(edit.applied(to: state).text == "- [x] ab")
    }

    @Test func multiSelectionDeclinesWhenOneCaretIsInFencedCode() {
        let state = EditFixture.state("a‖\n```\ncode|\n```")
        #expect(MarkdownEditing.combineLines(MarkdownEditing.toggleTask, in: state) == nil)
    }

    // MARK: Preview click (source mapping)

    @Test func previewClickFlipsTheTaskOnThatLine() {
        let text = "# List\n\n- [ ] a\n- [x] b\n"
        let open = try! #require(MarkdownEditing.toggleTaskBox(line: 3, checked: false, in: text))
        #expect(open.range == 11..<12)
        #expect(open.replacement == "x")
        let done = try! #require(MarkdownEditing.toggleTaskBox(line: 4, checked: true, in: text))
        #expect(done.range == 19..<20)
        #expect(done.replacement == " ")
    }

    @Test func previewClickWorksInQuotesNestedListsAndCRLF() {
        let quoted = "> - [ ] a\n>   - [X] b"
        #expect(MarkdownEditing.toggleTaskBox(line: 1, checked: false, in: quoted)?.range == 5..<6)
        let nested = try! #require(MarkdownEditing.toggleTaskBox(line: 2, checked: true, in: quoted))
        #expect(nested.range == 17..<18)
        #expect(nested.replacement == " ")
        let crlf = "a\r\n- [ ] b"
        #expect(MarkdownEditing.toggleTaskBox(line: 2, checked: false, in: crlf)?.range == 6..<7)
    }

    @Test func previewClickIsIgnoredWhenTheSourceMovedOn() {
        let text = "- [ ] a\nplain\n- [x] c"
        // The Editor already flipped it: the Preview still showed the old state.
        #expect(MarkdownEditing.toggleTaskBox(line: 1, checked: true, in: text) == nil)
        #expect(MarkdownEditing.toggleTaskBox(line: 3, checked: false, in: text) == nil)
        // No box on that line any more.
        #expect(MarkdownEditing.toggleTaskBox(line: 2, checked: false, in: text) == nil)
        // Past the end.
        #expect(MarkdownEditing.toggleTaskBox(line: 9, checked: false, in: text) == nil)
        #expect(MarkdownEditing.toggleTaskBox(line: 0, checked: false, in: text) == nil)
        // A box inside fenced code isn't a Task.
        #expect(MarkdownEditing.toggleTaskBox(line: 2, checked: false, in: "```\n- [ ] a\n```") == nil)
    }
}
