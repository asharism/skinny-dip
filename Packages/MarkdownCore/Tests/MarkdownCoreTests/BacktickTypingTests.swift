import Foundation
import Testing
@testable import MarkdownCore

struct BacktickTypingTests {
    @Test func nonEmptySelectionWrapsWithoutNormalizing() throws {
        let state = EditFixture.state("before ‹_word_👨‍👩‍👧‍👦e\u{301}› after")
        let original = state.text
        let edit = try #require(MarkdownEditing.typeBacktick(state))

        let selection = state.selection
        #expect(edit.replacement == "`_word_👨‍👩‍👧‍👦e\u{301}`")
        #expect((original as NSString).substring(with: NSRange(selection)) == "_word_👨‍👩‍👧‍👦e\u{301}")
        #expect(edit.selection == (selection.lowerBound + 1)..<(selection.upperBound + 1))
        #expect(edit.applied(to: state).text == "before `_word_👨‍👩‍👧‍👦e\u{301}` after")
        #expect(edit.inverse(from: state).applied(to: edit.applied(to: state)) == state)
    }

    @Test func multiLineSelectionWrapsLiterally() throws {
        fixture("one ‹two\nthree› four", "one `‹two\nthree›` four")
    }

    @Test func selectionTouchingRawBoundaryWrapsButIntersectingRawDoesNot() {
        fixture("before ‹plain›`code`", "before `‹plain›``code`")
        fixture("`code`‹plain› after", "`code``‹plain›` after")
        declines("before ‹`code`› after")
        declines("before `‹code`› after")
        declines("‹before `code`› after")
        declines("```\n‹code›\n```")
        declines("    ‹indented code›")
    }

    @Test(arguments: [
        "|", " |", "\t|", "(| ", "[|]", "{|}", "a |,", "\u{1F600}|.",
        "café| ", "e\u{301}|\t", "|)", "|]", "|}", "|.", "|," , "| ", "|\t",
    ])
    func emptyCaretPairsAtASCIIBoundary(_ marked: String) throws {
        let state = EditFixture.state(marked)
        let edit = try #require(MarkdownEditing.typeBacktick(state))
        let caret = state.selection.lowerBound
        let after = edit.applied(to: state)

        #expect(edit.spans.count == 1)
        #expect(edit.spans[0].range == caret..<caret)
        #expect(edit.replacement == "``")
        #expect(after.text == marked.replacingOccurrences(of: "|", with: "``"))
        #expect(after.selections == [(caret + 1)..<(caret + 1)])
        #expect(edit.inverse(from: state).applied(to: after) == state)
    }

    @Test(arguments: [
        "a|", "Z|", "0|", "_|", "`|", "|a", "|_", "|;", "|!", "|(", "|[",
        "|{", "|\n", "|é", "|e\u{301}", "`|", "`code|", "`code`x|",
        "|`", "a| ",
    ])
    func ordinaryBacktickInsertionIsLeftToNative(_ marked: String) {
        #expect(MarkdownEditing.typeBacktick(EditFixture.state(marked)) == nil)
    }

    @Test func emptyCaretInsideRawCodeDoesNotPair() {
        declines("`co|de`")
        declines("``co|de``")
        declines("```\nco|de\n```")
        declines("~~~\nco|de\n~~~")
        declines("    co|de")
        declines("before `co|de` after")
    }

    @Test func typingOverInlineCodeBacktickMovesTheCaretWithoutTextEdit() throws {
        for marked in ["`code|` after", "before `co👨‍👩‍👧‍👦e\u{301}de|` after"] {
            let before = marked.replacingOccurrences(of: "|", with: "")
            let state = EditFixture.state(marked)
            let caret = state.selection.lowerBound
            let edit = try #require(MarkdownEditing.typeBacktick(state))

            #expect(edit.isSelectionOnly)
            #expect(edit.applied(to: state).text == before)
            #expect(edit.selection == (caret + 1)..<(caret + 1))
            #expect(state.text == before)
        }
    }

    @Test func closingSkipDoesNotApplyToFencesOrAfterInlineCode() {
        declines("```\ncode\n``|`")
        declines("`code``|`")
    }

    @Test func ownEmptyPairDeletesBothDelimitersAtomically() throws {
        let state = EditFixture.state("before `|` after")
        let caret = state.selection.lowerBound
        let edit = try #require(MarkdownEditing.deleteBackwardBacktick(
            state, pairedCaret: true
        ))

        #expect(edit.spans.count == 1)
        #expect(edit.spans[0].range == (caret - 1)..<(caret + 1))
        #expect(edit.replacement.isEmpty)
        #expect(edit.applied(to: state) == EditFixture.state("before | after"))
        #expect(edit.inverse(from: state).applied(to: edit.applied(to: state)) == state)
    }

    @Test func backspaceDoesNotTreatArbitraryBackticksAsAPair() {
        deletesLiterally("`|`", pairedCaret: false)
        deletesLiterally("``|word``", pairedCaret: false)
        deletesLiterally("```\n`|`\n```", pairedCaret: true)
        deletesLiterally("`co|de`", pairedCaret: true)
        deletesLiterally("``a`|`b``", pairedCaret: false)
        deletesLiterally("`| |`", pairedCaret: true)
        deletesLiterally("‹`›|", pairedCaret: true)
    }

    @Test func pairDeleteWithUnicodeUsesUTF16WithoutNormalizing() throws {
        let state = EditFixture.state("👨‍👩‍👧‍👦e\u{301} `|`, café\u{301}")
        let after = try #require(MarkdownEditing.deleteBackwardBacktick(state, pairedCaret: true))
        #expect(after.applied(to: state).text == "👨‍👩‍👧‍👦e\u{301} , café\u{301}")
        #expect(after.applied(to: state).selection == state.selection.lowerBound - 1..<state.selection.lowerBound - 1)
    }

    @Test func allSelectionsUseOneParsedContextAndRoundTrip() throws {
        let marked = (0..<100).map { index in
            "item\(index) \(index == 0 ? "‖" : "|"),"
        }.joined(separator: "\n")
        let state = EditFixture.state(marked)
        #expect(state.selections.count == 100)
        let context = MarkdownRawCode(state.text)
        let typed = try #require(MarkdownEditing.combine({
            MarkdownEditing.typeBacktick($0, rawCode: context)
        }, in: state))
        let after = typed.applied(to: state)

        #expect(after.selections.count == 100)
        #expect(after.text.components(separatedBy: "``,").count == 101)
        #expect(typed.inverse(from: state).applied(to: after) == state)

        let pairs = Set(after.selections.map(\.lowerBound))
        let deleted = try #require(MarkdownEditing.combine({
            MarkdownEditing.deleteBackwardBacktick(
                $0, rawCode: MarkdownRawCode(after.text), pairedCaret: pairs.contains($0.selection.lowerBound)
            )
        }, in: after))
        #expect(deleted.applied(to: after) == state)
        #expect(deleted.inverse(from: after).applied(to: deleted.applied(to: after)) == after)
    }

    @Test func overlappingCaretsAndSpansDeclineBeforeWriting() throws {
        #expect(MarkdownEditing.combine({
            MarkdownEditing.typeBacktick($0)
        }, in: EditFixture.state("‖| ")
        ) == nil)

        #expect(MarkdownEditing.combine({
            MarkdownEditing.typeBacktick($0)
        }, in: EditFixture.state("a‖ b|")
        ) == nil)
        #expect(MarkdownEditing.combine({
            MarkdownEditing.deleteBackwardBacktick($0, pairedCaret: true)
        }, in: EditFixture.state("`||`")) == nil)
    }

    @Test func asteriskAndUnderscoreStayLiteralAtAnEmptyCaret() {
        // The Markdown keymap has no empty-caret pair binding for these keys.
        // This guards the desired state against a new generalized pair command.
        let star = MarkdownEditing.type("*", in: EditFixture.state("|"))
        let underscore = MarkdownEditing.type("_", in: EditFixture.state("|"))
        #expect(star.applied(to: EditFixture.state("|")).text == "*")
        #expect(underscore.applied(to: EditFixture.state("|")).text == "_")
    }

    private func deletesLiterally(_ marked: String, pairedCaret: Bool) {
        #expect(MarkdownEditing.deleteBackwardBacktick(
            EditFixture.state(marked), pairedCaret: pairedCaret
        ) == nil)
    }

    private func fixture(_ before: String, _ after: String) {
        let state = EditFixture.state(before)
        guard let edit = MarkdownEditing.typeBacktick(state) else {
            Issue.record("Expected a backtick edit for \(before)")
            return
        }
        #expect(edit.applied(to: state) == EditFixture.state(after))
    }

    private func declines(_ marked: String) {
        #expect(MarkdownEditing.typeBacktick(EditFixture.state(marked)) == nil)
    }
}
