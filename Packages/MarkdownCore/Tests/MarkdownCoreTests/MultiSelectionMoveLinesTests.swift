@testable import MarkdownCore
import Testing

/// Each expected selection is written independently in the fixture. A single
/// literal range exercises the same parser as all of the selection fixtures.
struct MultiSelectionMoveLinesTests {
    @Test func moveDownPreservesCRLFCaretsPrimaryAndUndo() throws {
        try expectMove(up: false,
                       from: "a‖a\r\nb|b\r\nc\r\nd",
                       to: "c\r\na‖a\r\nb|b\r\nd")
    }

    @Test func adjacentRunsPreserveEveryCaretAndTheOriginalPrimary() throws {
        try expectMove(up: true, from: "a\nb|\nc‖\nd", to: "b|\nc‖\na\nd")
        try expectMove(up: true, from: "top\na|\nb|\nc‖\nbottom", to: "a|\nb|\nc‖\ntop\nbottom")
        try expectMove(up: false, from: "‖a\nb|\nc", to: "c\n‖a\nb|")
    }

    @Test func disjointRunsMapSelectionsAndKeepMinimalEdits() throws {
        try expectMove(up: false,
                       from: "a|a\nuntouched\nc‖c\nafter\nkeep",
                       to: "untouched\na|a\nafter\nc‖c\nkeep",
                       spans: 2)
        try expectMove(up: true, from: "a\nb|\nc\nd‖", to: "b|\na\nd‖\nc", spans: 2)
        try expectMove(up: false, from: "a\nb|\nc\nd\ne‖\nf", to: "a\nc\nb|\nd\nf\ne‖", spans: 2)
    }

    @Test(arguments: ["\n", "\r\n", "\r"])
    func threeCaretsPreserveEveryTerminator(_ terminator: String) throws {
        let text = ["top", "a|", "b‖", "c|", "bottom"].joined(separator: terminator)
        let after = ["a|", "b‖", "c|", "top", "bottom"].joined(separator: terminator)
        try expectMove(up: true, from: text, to: after)
        try expectMove(up: false, from: "fi|rst\r\n\nend", to: "\r\nfi|rst\nend")
    }

    @Test func mixedTerminatorsAreNeverNormalized() throws {
        try expectMove(up: false,
                       from: "a\r\nb|\nc\rd\r\ne‖\nf",
                       to: "a\r\nc\nb|\rd\r\nf\ne‖",
                       spans: 2)
        try expectMove(up: true,
                       from: "a\r\nb|\nc\rd\ne‖\r\nf",
                       to: "b|\r\na\nc\re‖\nd\r\nf",
                       spans: 2)
    }

    @Test func unicodeSurrogatePairsAndComposedCharactersKeepTheirColumns() throws {
        try expectMove(up: false,
                       from: "α😀|\rβe\u{301}‖γ\rδ",
                       to: "δ\rα😀|\rβe\u{301}‖γ")
        try expectMove(up: true,
                       from: "head\n😀e\u{301}|x\nend",
                       to: "😀e\u{301}|x\nhead\nend")
    }

    @Test func forwardAndPartialRangesRemainAttachedToTheirLines() throws {
        try expectMove(up: false, from: "«alpha»\n‹beta›\ngamma", to: "gamma\n«alpha»\n‹beta›")
        try expectMove(up: true, from: "before\n«alpha»\n‹beta›\nafter", to: "«alpha»\n‹beta›\nbefore\nafter")
        // Each selection moves its own line block; a mid-line caret does not
        // select an extra following line merely through the marker syntax.
        try expectMove(up: false, from: "alpha\nbe‹ta›\ngam|ma\ndelta", to: "alpha\ndelta\nbe‹ta›\ngam|ma")
    }

    @Test func eofFinalNewlineBlankLinesAndBlockedRuns() throws {
        try expectMove(up: true, from: "head\na‖a\nmake\nb|b\ncc", to: "a‖a\nhead\nb|b\nmake\ncc", spans: 2)
        try expectMove(up: true, from: "head\na‖a\nmake\nb|b\ncc\n", to: "a‖a\nhead\nb|b\nmake\ncc\n", spans: 2)
        try expectMove(up: false, from: "a|\nb\nc‖", to: nil)
        try expectMove(up: true, from: "a|\nb\nc‖", to: nil)
        try expectMove(up: false, from: "a‖\nb\nc|", to: nil)
        try expectMove(up: false, from: "one\nlast| line‖", to: nil)
        try expectMove(up: false, from: "head\na‖\n\nb|\ntail", to: "head\n\na‖\ntail\nb|", spans: 2)
        try expectMove(up: false, from: "a|\n\nend", to: "\na|\nend")
        try expectMove(up: false, from: "|\n", to: nil)
    }

    @Test(arguments: ["\n", "\r\n"])
    func precedingLineAndEOFCaretsPreserveTheFinalTerminator(_ terminator: String) throws {
        let beforeText = ["head", "last", ""].joined(separator: terminator)
        let afterText = ["last", "head", ""].joined(separator: terminator)
        let precedingCaret = "head".utf16.count + terminator.utf16.count + 1
        let eofCaret = beforeText.utf16.count
        let before = EditorState(
            text: beforeText,
            selections: [precedingCaret..<precedingCaret, eofCaret..<eofCaret],
            primaryIndex: 0
        )
        let expected = EditorState(
            text: afterText,
            selections: [1..<1, afterText.utf16.count..<afterText.utf16.count],
            primaryIndex: 0
        )

        let edit = try #require(MarkdownEditing.combineMoveLines(up: true, in: before))
        #expect(edit.spans == [TextEdit.Span(range: 0..<beforeText.utf16.count, replacement: afterText)])
        let after = edit.applied(to: before)
        #expect(after == expected)
        #expect(edit.inverse(from: before).applied(to: after) == before)
        // Move Down is a complete no-op at this boundary, not a partial move of
        // the real line or a change to the empty pseudo-line's final break.
        #expect(MarkdownEditing.combineMoveLines(up: false, in: before) == nil)
        #expect(after.text.hasSuffix("head" + terminator)) // Never a lost terminator.
    }

    @Test func anIndependentlyTouchedEOFPseudoLineStillDeclines() throws {
        try expectMove(up: true, from: "move|\nhead\nkeep\nlast\n‖", to: nil)
        try expectMove(up: false, from: "move|\nhead\nkeep\nlast\n‖", to: nil)
    }

    @Test func movingKeepsDistinctColumnsAndNormalizedRangeBounds() throws {
        let before = EditorState(text: "top\nab\nend", selections: [5..<5, 6..<6], primaryIndex: 0)
        let edit = try #require(MarkdownEditing.combineMoveLines(up: true, in: before))
        let after = edit.applied(to: before)
        #expect(after == EditorState(text: "ab\ntop\nend", selections: [1..<1, 2..<2], primaryIndex: 0))
        #expect(edit.inverse(from: before).applied(to: after) == before)
        try expectMove(up: false,
                       from: "head\n«alpha\n›\ntail\n‹beta›\nend",
                       to: "head\n\n‹alpha\n›tail\nend\n«beta»", spans: 2)
    }

    @Test func mergePoliciesAndEmptyDocumentsRemainExplicit() throws {
        let before = EditorState(text: "top\naa\nend", selections: [5..<5, 5..<5, 5..<7], primaryIndex: 0)
        let edit = try #require(MarkdownEditing.combineMoveLines(up: true, in: before))
        let after = edit.applied(to: before)
        #expect(after == EditorState(text: "aa\ntop\nend", selection: 1..<3))
        #expect(edit.inverse(from: before).applied(to: after) == before)

        let fractional = EditorState(text: "before\nalphabet\nafter", selections: [7..<13, 9..<15], primaryIndex: 1)
        let merged = try #require(MarkdownEditing.combineMoveLines(up: true, in: fractional))
        #expect(merged.selection == 0..<8)
        #expect(merged.applied(to: fractional).selections == [0..<8])
        #expect(MarkdownEditing.combineMoveLines(up: false, in: EditorState(text: "", selection: 0..<0)) == nil)
    }
}

private func expectMove(
    up: Bool,
    from fixture: String,
    to expected: String?,
    spans: Int? = nil,
    sourceLocation: SourceLocation = #_sourceLocation
) throws {
    let before = moveLinesState(fixture)
    let result = MarkdownEditing.combineMoveLines(up: up, in: before)
    if expected == nil {
        #expect(result == nil, "from \(fixture.debugDescription)", sourceLocation: sourceLocation)
        return
    }
    let edit = try #require(result, sourceLocation: sourceLocation)
    let after = edit.applied(to: before)
    let expected = try #require(expected, sourceLocation: sourceLocation)
    #expect(EditFixture.render(after) == expected, "from \(fixture.debugDescription)", sourceLocation: sourceLocation)
    #expect(after.text == moveLinesState(expected).text, "source bytes must not be normalized", sourceLocation: sourceLocation)
    #expect(after.primaryIndex == before.primaryIndex, sourceLocation: sourceLocation)
    #expect(edit.spans.count == spans ?? 1, sourceLocation: sourceLocation)

    let undone = edit.inverse(from: before).applied(to: after)
    #expect(undone == before, sourceLocation: sourceLocation)
    #expect(edit.applied(to: undone) == after, sourceLocation: sourceLocation)
}

/// Decode UTF-16 directly so marker removal leaves every line-ending and
/// composed-character code unit untouched in the state supplied to Core.
private func moveLinesState(_ fixture: String) -> EditorState {
    var text: [UInt16] = []
    var selections: [(range: Range<Int>, primary: Bool)] = []
    var start: Int?
    for unit in fixture.utf16 {
        switch unit {
        case 0x7C: selections.append((text.count..<text.count, false)) // |
        case 0x2016: selections.append((text.count..<text.count, true)) // ‖
        case 0xAB, 0x2039: start = text.count // « or ‹
        case 0xBB, 0x203A: // » or ›
            guard let lower = start else {
                Issue.record("Unmatched range marker in \(fixture.debugDescription)")
                return EditorState(text: "", selection: 0..<0)
            }
            selections.append((lower..<text.count, unit == 0x203A))
            start = nil
        default: text.append(unit)
        }
    }
    let primary = selections.firstIndex(where: \.primary) ?? selections.count - 1
    return EditorState(text: String(decoding: text, as: UTF16.self),
                       selections: selections.map(\.range), primaryIndex: primary)
}
