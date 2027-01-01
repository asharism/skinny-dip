import Foundation
import Testing
@testable import MarkdownCore

@Suite("Sublime Markdown backtick typing")
struct BacktickTypingTests {
    @Test func nonEmptySelectionWrapsWithoutNormalizing() throws {
        let state = EditFixture.state("before ‹_word_👨‍👩‍👧‍👦e\u{301}› after")
        let edit = try #require(MarkdownEditing.typeBacktick(state))
        let selected = (state.text as NSString).substring(with: NSRange(state.selection))

        #expect(selected == "_word_👨‍👩‍👧‍👦e\u{301}")
        #expect(edit.replacement == "`\(selected)`")
        #expect(edit.selection == (state.selection.lowerBound + 1)..<(state.selection.upperBound + 1))
        #expect(edit.applied(to: state).text == "before `_word_👨‍👩‍👧‍👦e\u{301}` after")
        #expect(edit.inverse(from: state).applied(to: edit.applied(to: state)) == state)
    }

    @Test func multiLineSelectionWrapsLiterally() {
        fixture("one ‹two\nthree› four", "one `‹two\nthree›` four")
        fixture("‹café›", "`‹café›`")
        fixture("‹e\u{301}›", "`‹e\u{301}›`")
        fixture("‹can\'t [stop]›", "`‹can\'t [stop]›`")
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
        "café| ", "e\u{301}|\t", "|)", "|]", "|}", "|.", "|,", "| ", "|\t",
    ])
    func emptyCaretPairsAtASCIIBoundary(_ marked: String) throws {
        let state = EditFixture.state(marked)
        let edit = try #require(MarkdownEditing.typeBacktick(state))
        let caret = state.selection.lowerBound
        let after = edit.applied(to: state)

        #expect(edit.spans == [TextEdit.Span(range: caret..<caret, replacement: "``")])
        #expect(after.text == marked.replacingOccurrences(of: "|", with: "``"))
        #expect(after.selection == (caret + 1)..<(caret + 1))
        #expect(edit.inverse(from: state).applied(to: after) == state)
    }

    @Test(arguments: [
        "a|", "Z|", "0|", "_|", "`|", "|a", "|_", "|;", "|!", "|(", "|[",
        "|{", "|\n", "|é", "|e\u{301}", "|`", "a| ",
    ])
    func ordinaryBacktickInsertionIsLeftToNative(_ marked: String) {
        declines(marked)
    }

    @Test func emptyCaretInsideRawCodeDoesNotPair() {
        declines("`co|de`")
        declines("``co|de``")
        // The exact closer is asserted here and in acquiredInlineClosing....
        // A caret before its body-space content is a separate literal case.
        declines("``| ``")
        declines("``\na|b\n``")
        declines("# ``co|de``")
        declines("```\nco|de\n```")
        declines("~~~\nco|de\n~~~")
        declines("    co|de")
    }

    @Test func cmarkRawEmptySpanInsideBodyDoesNotPair() {
        declines("``| ``")
    }

    @Test(arguments: [
        "``|`", "before ``| after", "``|`code``",
        "```|`code``", "`` `|``", "`` |```",
    ])
    func missingRawCloserDoesNotPair(_ marked: String) {
        declines(marked)
    }

    @Test func caretAfterFencedCodeBlockCanPairAtTheKeymapBoundary() throws {
        let state = EditFixture.state("```\ncode\n```\n|")
        #expect(MarkdownRawCode(state.text).blocks == [0..<12])
        #expect(MarkdownEditing.typeBacktick(state) == TextEdit(
            range: 13..<13, replacement: "``", selection: 14..<14
        ))
    }

    @Test func pairedCloseAndDeleteUseReconstructedCurrentSource() throws {
        let initial = EditorState(text: "before  after", selection: 7..<7)
        let insertion = try #require(MarkdownEditing.typeBacktick(in: initial))
        let paired = insertion.applied(to: initial)
        #expect(paired.text == "before `` after")
        #expect(paired.selection == 8..<8)
        #expect(insertion.replacement == "``")

        let closing = try #require(MarkdownEditing.typeBacktick(in: paired))
        #expect(closing.isSelectionOnly)
        #expect(closing.applied(to: paired).selection == 9..<9)

        // Backspace reconstructs its state from current source+selection, as
        // NativeEditorTextView does after every previous command and reparse.
        let beforeDelete = EditorState(text: paired.text, selection: paired.selection)
        let deletion = try #require(MarkdownEditing.deleteBackwardBacktick(in: beforeDelete))
        let deleted = deletion.applied(to: beforeDelete)
        #expect(deleted == initial)
        #expect(deletion.inverse(from: beforeDelete).applied(to: deleted) == beforeDelete)
        #expect(deletion.replacement.isEmpty)
        #expect(deletion.range == 7..<9)
    }

    @Test func outsideRawPairClosesByMovingWithoutChangingSource() throws {
        for marked in ["`|`", "before `|`, after"] {
            let state = EditFixture.state(marked)
            let edit = try #require(MarkdownEditing.typeBacktick(state))
            #expect(edit.isSelectionOnly)
            #expect(edit.applied(to: state) == EditorState(text: state.text, selection: (state.selection.lowerBound + 1)..<(state.selection.lowerBound + 1)))
        }
        declines("```\n``|`\ncode\n```")
        declines("    ``|``")
    }

    @Test func acquiredInlineClosingBacktickSkipsForward() throws {
        // Exact regression for an earlier mistaken literal-body expectation:
        // "`` |``" has InlineCode 0..<5, two-tick delimiters, and caret 3.
        // The caret is immediately before the matching raw.end; Sublime syntax
        // code-span-body consumes that run with \1(?!`), so the acquired-
        // closing binding moves one UTF-16 without replacing or pairing.
        let exactCloser = EditFixture.state("`` |``")
        #expect(exactCloser.text == "`` ``")
        #expect(exactCloser.selection == 3..<3)
        #expect(MarkdownRawCode(exactCloser.text).inline == [0..<5])

        for marked in ["`code|` after", "``code|`` after", "`` |``", "before `co👨‍👩‍👧‍👦e\u{301}de|` after"] {
            let state = EditFixture.state(marked)
            let before = marked.replacingOccurrences(of: "|", with: "")
            let caret = state.selection.lowerBound
            let edit = try #require(MarkdownEditing.typeBacktick(state))

            #expect(edit.isSelectionOnly)
            #expect(edit.applied(to: state).text == before)
            #expect(edit.selection == (caret + 1)..<(caret + 1))
        }
    }

    /// Fences, an already closed span and unmatched raw scopes never acquire
    /// a new closer from an adjacent backtick in this bounded implementation.
    @Test func closingSkipDoesNotApplyToFencesOrAfterInlineCode() {
        declines("```\ncode\n``|`")
        declines("`code`|.")
    }

    @Test func rawBeginEmptyPairDeletesBothDelimitersWithoutHistory() throws {
        for marked in ["`|`", "before `|` after", "café `|`.", "👨‍👩‍👧‍👦e\u{301} `|`, café\u{301}"] {
            let state = EditFixture.state(marked)
            let caret = state.selection.lowerBound
            let edit = try #require(MarkdownEditing.deleteBackwardBacktick(state))

            #expect(edit.spans == [TextEdit.Span(range: (caret - 1)..<(caret + 1), replacement: "")])
            #expect(edit.applied(to: state).selection == (caret - 1)..<(caret - 1))
            #expect(edit.inverse(from: state).applied(to: edit.applied(to: state)) == state)
        }
    }

    @Test func backspaceDoesNotDeleteArbitraryCodeDelimiters() {
        deletesLiterally("word `|")
        deletesLiterally("``|word``")
        deletesLiterally("```\n`|`\n```")
        deletesLiterally("~~~\n`|`\n~~~")
        deletesLiterally("    `|`")
        deletesLiterally("``a`|`b``")
        deletesLiterally("`co|de`")
        deletesLiterally("`| |`")
        deletesLiterally("‹`›|")
    }

    @Test func oneHundredCaretsUseOneSnapshotAndRoundTrip() throws {
        let marked = (0..<100).map { index in
            "item\(index) \(index == 0 ? "‖" : "|"),"
        }.joined(separator: "\n")
        let state = EditFixture.state(marked)
        #expect(state.selections.count == 100)
        let typed = try #require(MarkdownEditing.typeBacktick(in: state))
        let after = typed.applied(to: state)

        #expect(after.selections.count == 100)
        #expect(after.text.components(separatedBy: "``,").count == 101)
        #expect(typed.inverse(from: state).applied(to: after) == state)

        // A subsequent command re-parses the CURRENT copy, rather than trusting
        // historical pair bookkeeping. Blank lines keep these raw beginnings
        // from becoming delimiters/content of a larger multiline code span.
        let pairs = (0..<100).map { index in
            "pair \(index) `|`,"
        }.joined(separator: "\n\n")
        let paired = EditFixture.state(pairs)
        let deleted = try #require(MarkdownEditing.deleteBackwardBacktick(in: paired))
        #expect(deleted.applied(to: paired).text == paired.text.replacingOccurrences(of: "``", with: ""))
        #expect(deleted.applied(to: paired).selections == paired.selections.map { selection in
            let caret = MarkdownEditing.offset(selection.lowerBound - 1, after: deleted.spans)
            return caret..<caret
        })
        #expect(deleted.inverse(from: paired).applied(to: deleted.applied(to: paired)) == paired)
    }

    @Test func mixedCaretSpecialAndLiteralEditsCommitTogether() throws {
        let state = EditFixture.state("pair |, literal a‖")
        let edit = try #require(MarkdownEditing.typeBacktick(in: state))
        #expect(edit.applied(to: state) == EditorState(text: "pair ``, literal a`", selections: [6..<6, 19..<19], primaryIndex: 1))
    }

    @Test func literalInputAtRawSelectionJoinsAnotherSpecialEdit() throws {
        let state = EditFixture.state("raw `‹code›` and plain ‖")
        let edit = try #require(MarkdownEditing.typeBacktick(in: state))
        #expect(edit.applied(to: state) == EditorState(text: "raw ``` and plain ``", selections: [6..<6, 19..<19], primaryIndex: 0))
    }

    @Test func overlappingCaretsAndSpansDeclineBeforeWriting() throws {
        let state = EditFixture.state("‖ |")
        #expect(state.selections.count == 2)
        #expect(MarkdownEditing.typeBacktick(in: EditFixture.state("‖| ")) == nil)
        #expect(MarkdownEditing.typeBacktick(in: EditFixture.state("a‖ b|")) == nil)
        #expect(MarkdownEditing.deleteBackwardBacktick(in: EditFixture.state("`||`")) == nil)
    }

    @Test func asteriskAndUnderscoreTypingStaysLiteralAtAnEmptyCaret() {
        // The official Markdown keymap binds * and _ only for non-empty text.
        for replacement in ["*", "_"] {
            let state = EditFixture.state("|")
            #expect(MarkdownEditing.type(replacement, in: state).applied(to: state).text == replacement)
        }
    }

    private func deletesLiterally(_ marked: String) {
        #expect(MarkdownEditing.deleteBackwardBacktick(EditFixture.state(marked)) == nil)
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
        #expect(
            MarkdownEditing.typeBacktick(EditFixture.state(marked)) == nil,
            "Expected literal insertion for \(marked.debugDescription)"
        )
    }
}
