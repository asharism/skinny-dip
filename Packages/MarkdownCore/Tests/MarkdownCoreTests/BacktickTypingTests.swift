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
        // ADR-0012 minimal edit: the unchanged inner Source is not a replacement span.
        // The upper bound 26 includes 6 UTF-16 units for _word_, 11 for the family,
        // and 2 for the decomposed e, after the 7-unit "before " prefix.
        #expect(edit.spans == [
            TextEdit.Span(range: 7..<7, replacement: "`"),
            TextEdit.Span(range: 26..<26, replacement: "`"),
        ])
        #expect(edit.selection == 8..<27)
        let after = edit.applied(to: state)
        #expect(after.text == "before `_word_👨‍👩‍👧‍👦e\u{301}` after")
        #expect(edit.inverse(from: state).applied(to: after) == state)
    }

    @Test func multiCaretWrapUsesBoundarySpansAndRestoresPrimary() throws {
        let state = EditFixture.state("«one» / x‹e\u{301}👨‍👩‍👧‍👦›")
        let edit = try #require(MarkdownEditing.combine(MarkdownEditing.typeBacktick, in: state))

        // 7 is the second selection's start; 20 adds 2 UTF-16 units for decomposed
        // e and 11 for the family. Combining must not reintroduce unchanged Source.
        #expect(edit.spans == [
            TextEdit.Span(range: 0..<0, replacement: "`"),
            TextEdit.Span(range: 3..<3, replacement: "`"),
            TextEdit.Span(range: 7..<7, replacement: "`"),
            TextEdit.Span(range: 20..<20, replacement: "`"),
        ])
        #expect(edit.primaryIndex == 1)
        let after = edit.applied(to: state)
        #expect(EditFixture.render(after) == "`«one»` / x`‹e\u{301}👨‍👩‍👧‍👦›`")
        #expect(edit.inverse(from: state).applied(to: after) == state)

        let exact = try #require(MarkdownEditing.typeBacktick(in: EditorState(
            text: "one two three", selections: [8..<13, 0..<3], primaryIndex: 0
        )))
        #expect(exact.selections[exact.primaryIndex] == 11..<16)

        // A native physical-first three-way wrap preserves whole-word ranges.
        // The earlier deltas move cats to 1/11/17, never opening delimiters.
        let physical = EditorState(
            text: "cat one cat cat", selections: [0..<3, 8..<11, 12..<15], primaryIndex: 0
        )
        let physicalEdit = try #require(MarkdownEditing.typeBacktick(in: physical))
        let physicalAfter = physicalEdit.applied(to: physical)
        #expect(physicalAfter == EditorState(
            text: "`cat` one `cat` `cat`",
            selections: [1..<4, 11..<14, 17..<20], primaryIndex: 0
        ))
        #expect(physicalEdit.inverse(from: physical).applied(to: physicalAfter) == physical)
    }

    @Test(arguments: [0, 1]) func adjacentCaretSkipAndLiteralCollideOnce(_ primaryIndex: Int) throws {
        let state = EditorState(text: "x ``y", selections: [3..<3, 4..<4], primaryIndex: primaryIndex)
        let skip = try #require(MarkdownEditing.typeBacktick(EditorState(text: state.text, selection: 3..<3)))
        #expect(skip.spans == [TextEdit.Span(range: 4..<4, replacement: "")])
        let edit = try #require(MarkdownEditing.typeBacktick(in: state))
        // One real insertion lands at 4. The skip retains its own destination.
        #expect(edit.spans == [TextEdit.Span(range: 4..<4, replacement: "`")])
        #expect(edit.selections == [4..<4, 5..<5])
        #expect(edit.primaryIndex == primaryIndex)
        let after = edit.applied(to: state)
        #expect(after == EditorState(
            text: "x ```y", selections: [4..<4, 5..<5], primaryIndex: primaryIndex
        ))
        #expect(edit.inverse(from: state).applied(to: after) == state)
    }

    @Test(arguments: [0, 1]) func skipAndNonemptySelectionWrapRetainCasePreservation(_ primaryIndex: Int) throws {
        let state = EditorState(text: "x ``y", selections: [3..<3, 4..<5], primaryIndex: primaryIndex)
        let edit = try #require(MarkdownEditing.typeBacktick(in: state))
        // This is still an ordinary wrap, not a replacement of the selected y.
        #expect(edit.spans == [
            TextEdit.Span(range: 4..<4, replacement: "`"),
            TextEdit.Span(range: 5..<5, replacement: "`"),
        ])
        #expect(edit.selections == [4..<4, 5..<6])
        #expect(edit.primaryIndex == primaryIndex)
        let after = edit.applied(to: state)
        #expect(after == EditorState(
            text: "x ```y`", selections: [4..<4, 5..<6], primaryIndex: primaryIndex
        ))
        #expect(edit.inverse(from: state).applied(to: after) == state)
        #expect(MarkdownEditing.combine(MarkdownEditing.typeBacktick, in: state) == nil)
    }

    @Test(arguments: [0, 1, 2]) func precedingInsertionRebasesCollidedDestinationsAndInverse(_ primaryIndex: Int) throws {
        let state = EditorState(
            text: "a , x ``y", selections: [1..<1, 7..<7, 8..<8], primaryIndex: primaryIndex
        )
        let edit = try #require(MarkdownEditing.typeBacktick(in: state))
        #expect(edit.spans == [
            TextEdit.Span(range: 1..<1, replacement: "`"),
            TextEdit.Span(range: 8..<8, replacement: "`"),
        ])
        let after = edit.applied(to: state)
        #expect(after == EditorState(
            text: "a` , x ```y", selections: [2..<2, 9..<9, 10..<10], primaryIndex: primaryIndex
        ))
        #expect(edit.inverse(from: state).applied(to: after) == state)
    }

    @Test func skipAndUnchangedRawLiteralKeepAllDisjointEdits() throws {
        let source = "``a``"
        #expect(MarkdownRawCode(source).inline == [0..<5])
        for primaryIndex in 0..<2 {
            let two = EditorState(text: source, selections: [3..<3, 4..<5], primaryIndex: primaryIndex)
            let literal = try #require(MarkdownEditing.typeBacktick(in: two))
            #expect(literal.spans == [TextEdit.Span(range: 4..<5, replacement: "`")])
            #expect(literal.applied(to: two) == EditorState(
                text: source, selections: [4..<4, 5..<5], primaryIndex: primaryIndex
            ))
            #expect(literal.inverse(from: two).applied(to: literal.applied(to: two)) == two)
        }
        for primaryIndex in 0..<3 {
            let source = "``a`b`` y"
            let state = EditorState(
                text: source, selections: [3..<3, 4..<5, 8..<9], primaryIndex: primaryIndex
            )
            #expect(MarkdownRawCode(source).inline.contains { $0.contains(3) && $0.contains(4) })
            let edit = try #require(MarkdownEditing.typeBacktick(in: state))
            #expect(edit.spans == [
                TextEdit.Span(range: 4..<5, replacement: "`"),
                TextEdit.Span(range: 8..<8, replacement: "`"),
                TextEdit.Span(range: 9..<9, replacement: "`"),
            ])
            #expect(edit.selections == [4..<4, 5..<5, 9..<10])
            #expect(edit.primaryIndex == primaryIndex)
            let after = edit.applied(to: state)
            #expect(after == EditorState(
                text: "``a```` `y`", selections: [4..<4, 5..<5, 9..<10], primaryIndex: primaryIndex
            ))
            #expect(edit.inverse(from: state).applied(to: after) == state)
        }
        let two = EditorState(text: source, selections: [3..<3, 4..<5], primaryIndex: 1)

        // The native mixed regressions acquire two cats, not the third. The
        // unselected third cat remains Source, and both raw delimiters survive
        // a literal replacement of only the enclosed word.
        let mixedCases = [
            ("cat one `cat` cat", [0..<3, 9..<12], "`cat` one ``` cat", [1..<4, 12..<12]),
            ("`cat` one cat cat", [1..<4, 10..<13], "``` one `cat` cat", [2..<2, 9..<12]),
            ("cat `one` cat cat", [0..<3, 10..<13], "`cat` `one` `cat` cat", [1..<4, 13..<16]),
        ]
        for (text, selections, forward, destinations) in mixedCases {
            let state = EditorState(text: text, selections: selections, primaryIndex: 1)
            let edit = try #require(MarkdownEditing.typeBacktick(in: state))
            let after = edit.applied(to: state)
            #expect(after == EditorState(text: forward, selections: destinations, primaryIndex: 1))
            #expect(edit.inverse(from: state).applied(to: after) == state)
        }

        let wrapSource = "`` `` y"
        for primaryIndex in 0..<3 {
            let state = EditorState(
                text: wrapSource, selections: [3..<3, 4..<5, 6..<7], primaryIndex: primaryIndex
            )
            let edit = try #require(MarkdownEditing.typeBacktick(in: state))
            // Keep the unchanged raw literal replacement; remove only the
            // actual closer cursor marker, never unrelated selected text.
            #expect(edit.spans == [
                TextEdit.Span(range: 4..<5, replacement: "`"),
                TextEdit.Span(range: 6..<6, replacement: "`"),
                TextEdit.Span(range: 7..<7, replacement: "`"),
            ])
            #expect(edit.selections == [4..<4, 5..<5, 7..<8])
            #expect(edit.primaryIndex == primaryIndex)
            let after = edit.applied(to: state)
            #expect(after == EditorState(
                text: "`` `` `y`", selections: [4..<4, 5..<5, 7..<8], primaryIndex: primaryIndex
            ))
            #expect(edit.inverse(from: state).applied(to: after) == state)
        }
        #expect(MarkdownEditing.combineBacktick({ selection in
            selection.selection.isEmpty ? .select(4..<4) : TextEdit(
                range: 4..<5, replacement: "x", selection: 5..<5
            )
        }, in: two, rawCode: MarkdownRawCode(source)) == nil)
    }

    @Test func nonemptySkipAndSameByteReplacementRemainOverlappingWrites() {
        let state = EditorState(text: "x ``y", selections: [3..<3, 4..<5], primaryIndex: 1)
        let command = { (selection: EditorState) in
            selection.selection == 3..<3
                ? TextEdit(range: 4..<5, replacement: "", selection: 4..<5)
                : TextEdit(range: 4..<5, replacement: "y", selection: 5..<6)
        }
        #expect(MarkdownEditing.combine(command, in: state) == nil)
        #expect(MarkdownEditing.combineBacktick(command, in: state, rawCode: MarkdownRawCode(state.text)) == nil)
    }

    @Test func ordinaryCombineRetainsAllRealOverlapDeclines() {
        let state = EditorState(text: "x ``y", selections: [3..<3, 4..<4], primaryIndex: 0)
        #expect(MarkdownEditing.combine({ selection in
            selection.selection == 3..<3 ? TextEdit.select(4..<4) :
                TextEdit(range: 4..<4, replacement: "x", selection: 5..<5)
        }, in: state) == nil)
        #expect(MarkdownEditing.combineBacktick({ selection in
            selection.selection == 3..<3 ? TextEdit.select(4..<4) :
                TextEdit(range: 4..<4, replacement: "x", selection: 5..<5)
        }, in: state, rawCode: MarkdownRawCode(state.text)) == nil)
        #expect(MarkdownEditing.combineBacktick({ selection in
            selection.selection == 3..<3 ? TextEdit.select(4..<4) :
                TextEdit(range: 4..<4, replacement: "`", selection: 5..<5)
        }, in: state, rawCode: MarkdownRawCode(state.text)) != nil) // The actual Backtick skip and literal may combine.
        #expect(MarkdownEditing.combineBacktick({ selection in
            selection.selection == 3..<3 ? TextEdit(range: 4..<5, replacement: "`", selection: 5..<5) :
                TextEdit(range: 4..<4, replacement: "`", selection: 5..<5)
        }, in: state, rawCode: MarkdownRawCode(state.text)) == nil)
        #expect(MarkdownEditing.combineBacktick({ selection in
            selection.selection == 3..<3 ? TextEdit(range: 3..<5, replacement: "`", selection: 4..<4) :
                TextEdit(range: 4..<4, replacement: "`", selection: 5..<5)
        }, in: state, rawCode: MarkdownRawCode(state.text)) == nil)
        #expect(MarkdownEditing.combine({ _ in .select(4..<4) }, in: state) == nil)
        #expect(MarkdownEditing.combineBacktick({ _ in
            TextEdit(range: 4..<4, replacement: "`", selection: 5..<5)
        }, in: state, rawCode: MarkdownRawCode(state.text)) == nil)
        #expect(MarkdownEditing.typeBacktick(EditorState(
            text: "x a", selections: [2..<2, 3..<3], primaryIndex: 0
        )) == nil)
    }

    @Test func duplicateCloserCaretsCannotCoalesceAroundOneLiteral() {
        let state = EditorState(text: "x ``y", selections: [3..<3, 3..<3, 4..<4], primaryIndex: 2)
        let command = { (selection: EditorState) in
            selection.selection == 3..<3
                ? TextEdit.select(4..<4)
                : TextEdit(range: 4..<4, replacement: "`", selection: 5..<5)
        }
        #expect(MarkdownEditing.combineBacktick(command, in: state, rawCode: MarkdownRawCode(state.text)) == nil)
        #expect(MarkdownEditing.typeBacktick(in: state) == nil)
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
        "|{", "|\n", "|é", "|e\u{301}", "a| ",
    ])
    func ordinaryBacktickInsertionIsLeftToNative(_ marked: String) {
        declines(marked)
    }

    @Test func emptyCaretInsideRawCodeDoesNotPair() {
        declines("`co|de`")
        declines("``co|de``")
        // The exact closer is asserted here and in acquiredInlineClosing....
        // A caret before its body-space content is a separate literal case.
        declines("``\na|b\n``")
        declines("# ``co|de``")
        declines("```\nco|de\n```")
        declines("~~~\nco|de\n~~~")
        declines("    co|de")
    }

    @Test func rawBodyNextBacktickSkipsWithoutAnInlineRawEnd() {
        // This is a body or an opening-delimiter run, not an acquired raw.end:
        // Build 4215 moves for ANY next backtick in inline markup.raw.
        for marked in ["`a|`b`", "``a|`b``"] {
            skipsOneWithoutChangingText(marked)
        }
    }

    @Test func outsideRawAdjacentBacktickSkipsWithoutPairBoundary() {
        // A non-space paragraph prefix keeps this cmark-unmatched three-tick
        // run OUTSIDE a fence. It has no InlineCode or CodeBlock AST node.
        let unmatched = EditFixture.state("x ``|`")
        #expect(MarkdownRawCode(unmatched.text).inline.isEmpty)
        #expect(MarkdownRawCode(unmatched.text).blocks.isEmpty)
        skipsOneWithoutChangingText("x ``|`")
        skipsOneWithoutChangingText("`|`")
        skipsOneWithoutChangingText("`code`|`")

        // Without a parsed span, a previous backtick, and a next backtick,
        // this unmatched run is not an approximation of Sublime's raw scope.
        let literal = EditFixture.state("before `code|`` after")
        #expect(MarkdownRawCode(literal.text).inline.isEmpty)
        #expect(MarkdownRawCode(literal.text).blocks.isEmpty)
        declines("before `code|`` after")
    }

    @Test func nonBareOrShortFencesDoNotCloseTheLiteralBlock() {
        // Core and AppKit both use this predicate. A closer must have the
        // opener's character, at least its length, and only trailing spaces
        // or tabs. A longer differently-indented closer is still accepted.
        for marked in [
            "```\n|code\n``",
            "````\n|code\n```",
            "```\n|code\n```swift",
            "```\n|code\n~~~",
            "~~~\n|code\n~~",
            "~~~~\n|code\n~~~",
            "~~~\n|code\n~~~info",
            "~~~\n|code\n```",
        ] {
            // Exercise the native predicate as well as typeBacktick: this
            // pattern must remain an ordinary single backtick insertion.
            let state = EditFixture.state(marked)
            #expect(MarkdownEditing.isInsideFencedCode(line: state.selection.lowerBound, in: state.text))
            declines(marked)
        }
        for (opener, closer) in [("```", "```"), ("````", "````  \t"), ("~~~", "~~~"), ("~~~~", "  ~~~~\t ")] {
            let inside = (opener + "\ncode after\n" + closer).utf16.count
            #expect(MarkdownEditing.isInsideFencedCode(line: inside, in: opener + "\ncode after\n" + closer))
            #expect(!MarkdownEditing.isInsideFencedCode(line: inside + 1, in: opener + "\ncode after\n" + closer + "\n"))
            fixture("\(opener)\ncode after\n\(closer)\n| ", "\(opener)\ncode after\n\(closer)\n`|` ")
        }
        declines("````\ncode‹literal›\n```")
        declines("```\ncode‹literal›\n```swift")
        declines("```\ncode‹literal›\n~~~")
        declines("~~~~\ncode‹literal›\n~~~")
        declines("~~~\ncode‹literal›\n~~~info")
        declines("~~~\ncode‹literal›\n```")
        fixture("```\ncode\n```\n‹outside›", "```\ncode\n```\n`‹outside›`")
    }

    @Test(arguments: [
        "```\n| \n```", "~~~\n| \n~~~", "    | code", "    co|de",
    ])
    func emptyCaretInsideCodeBlockDoesNotPair(_ marked: String) {
        declines(marked)
    }

    @Test func unterminatedFenceStillExcludesPairingAtEOF() {
        declines("```\ncode\n|")
        declines("~~~\ncode\n|")
        declines("```\n👨‍👩‍👧‍👦e\u{301}\n|")
        declines("```\ncode|\n")
        declines("```\n|")
        declines("```\n\n|")
        declines("~~~\n|")
        declines("~~~\n\n|")
    }

    @Test(arguments: [
        "```\n‹x›\n```", "~~~\n‹x›\n~~~", "```\n‹x›", "    ‹x›", "`‹x›`",
        "```\ncode\n‹\n›", "~~~\ncode\n‹\n›",
    ])
    func nonemptySelectionInsideCodeDoesNotWrap(_ marked: String) {
        declines(marked)
    }

    @Test func rawCodeCoordinatesStayUTF16AfterUnicodeSource() throws {
        let fenced = EditFixture.state("👨‍👩‍👧‍👦e\u{301}\n```\ncode\n```\n|")
        let fenceStart = (fenced.text as NSString).range(of: "```").location
        #expect(MarkdownRawCode(fenced.text).blocks == [fenceStart..<(fenceStart + 12)])
        #expect(MarkdownEditing.typeBacktick(fenced)?.replacement == "``")

        // An indented block must include its own indentation, not an earlier
        // Unicode line. cmark reports byte columns; this caret is UTF-16.
        let indented = EditFixture.state("👨‍👩‍👧‍👦e\u{301}| \n\n    code")
        let lineStart = (indented.text as NSString).range(of: "    code").location
        #expect(MarkdownRawCode(indented.text).blocks == [lineStart..<indented.text.utf16.count])
        #expect(MarkdownEditing.typeBacktick(indented)?.replacement == "``")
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
        declines("``|`")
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

    /// Fences never acquire a raw-body skip. After a parsed span, the official
    /// outside-raw binding still moves across adjacent backticks.
    @Test func closingSkipKeepsFenceExclusionAndAppliesAfterInlineCode() {
        declines("```\ncode\n``|`")
        skipsOneWithoutChangingText("`code`|`")
        declines("`code`|.")
        declines("before ``| after")
        declines("`` |```")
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

    @Test func rawBeginRunNextBacktickSkips() throws {
        for count in 2..<5 {
            let delimiter = String(repeating: "`", count: count)
            let caret = count - 1
            let state = EditorState(text: "\(delimiter) \(delimiter)", selection: caret..<caret)
            #expect(MarkdownRawCode(state.text).inline == [0..<(count * 2 + 1)])
            let edit = try #require(MarkdownEditing.typeBacktick(state))

            #expect(edit.isSelectionOnly)
            #expect(edit.applied(to: state) == EditorState(text: state.text, selection: (caret + 1)..<(caret + 1)))
        }
    }

    @Test func rawBeginRunDeletionIsNotLimitedToItsFirstScalar() throws {
        // Sublime's code-span opener is (`+), with the whole run scoped as
        // punctuation.definition.raw.begin. Its macro deletes one scalar on
        // each side, not the run: there is no pair-history special case here.
        for count in 2..<5 {
            let delimiter = String(repeating: "`", count: count)
            let state = EditorState(text: "\(delimiter) \(delimiter)", selection: (count - 1)..<(count - 1))
            let raw = MarkdownRawCode(state.text)
            #expect(raw.inline == [0..<(count * 2 + 1)])
            let edit = try #require(MarkdownEditing.deleteBackwardBacktick(state))

            #expect(edit.range == (count - 2)..<count)
            #expect(edit.replacement.isEmpty)
            #expect(edit.selection == (count - 2)..<(count - 2))
            #expect(edit.inverse(from: state).applied(to: edit.applied(to: state)) == state)
        }
    }

    @Test func backspaceDoesNotDeleteArbitraryCodeDelimiters() {
        deletesLiterally("``|`")
        deletesLiterally("`code`|`")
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

    @Test func nativeHundredLinesUseOneTerminalPairAndNinetyNineLiterals() throws {
        // Exactly the final caret can create a pair: a trailing space
        // separates it from ASCII word text and EOF is a valid successor.
        var lines = (0..<100).map { "item \($0)" }
        lines[99] += " "
        let source = lines.joined(separator: "\n")
        var offset = 0
        var carets: [Range<Int>] = []
        for line in lines {
            let caret = offset + line.utf16.count
            carets.append(caret..<caret)
            offset += line.utf16.count + 1
        }
        let state = EditorState(text: source, selections: carets, primaryIndex: 0)
        #expect(state.selections.count == 100)
        let edit = try #require(MarkdownEditing.typeBacktick(in: state))
        let after = edit.applied(to: state)
        #expect(after.text == (lines.dropLast().map { $0 + "`" } + [lines[99] + "``"]).joined(separator: "\n"))
        #expect(after.selections.count == 100)
        #expect(edit.inverse(from: state).applied(to: after) == state)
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

    @Test(arguments: ["x", "e\u{301}", "👨‍👩‍👧‍👦"])
    func mixedCaretSpecialAndLiteralBackspaceCommitTogether(_ literal: String) throws {
        let state = EditFixture.state("pair `|`, literal \(literal)‖")
        let edit = try #require(MarkdownEditing.deleteBackwardBacktick(in: state))
        #expect(edit.applied(to: state) == EditFixture.state("pair |, literal ‖"))
        #expect(edit.inverse(from: state).applied(to: edit.applied(to: state)) == state)
    }

    @Test func allLiteralBackspaceStillDeclinesToNative() {
        #expect(MarkdownEditing.deleteBackwardBacktick(in: EditFixture.state("a| caféx‖")) == nil)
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

    private func skipsOneWithoutChangingText(_ marked: String) {
        let state = EditFixture.state(marked)
        let caret = state.selection.lowerBound
        guard let edit = MarkdownEditing.typeBacktick(state) else {
            Issue.record("Expected a selection-only backtick skip for \(marked)")
            return
        }
        #expect(edit == .select((caret + 1)..<(caret + 1)))
        #expect(edit.applied(to: state) == EditorState(text: state.text, selection: (caret + 1)..<(caret + 1)))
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
            MarkdownEditing.typeBacktick(in: EditFixture.state(marked)) == nil,
            "Expected backtick to decline for \(marked.debugDescription)"
        )
    }
}
