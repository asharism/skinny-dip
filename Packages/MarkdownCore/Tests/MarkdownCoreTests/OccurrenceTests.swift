import Foundation
import MarkdownCore
import Testing

/// Occurrence matching (#117): whole word from a caret, substring from a
/// selection, case-sensitive, wrap, fenced code counts.
struct OccurrenceTests {
    @Test func termFromCaretIsTheWholeWord() {
        let state = EditFixture.state("one tw|o three")
        let term = try! #require(MarkdownEditing.occurrenceTerm(in: state))
        #expect(term.term == "two")
        #expect(term.wholeWord)
        #expect(term.range == 4..<7)
    }

    @Test func termFromSelectionIsSubstring() {
        let state = EditFixture.state("one «tw»o three")
        let term = try! #require(MarkdownEditing.occurrenceTerm(in: state))
        #expect(term.term == "tw")
        #expect(!term.wholeWord)
    }

    @Test func termDeclinesBetweenWords() {
        let state = EditFixture.state("one | two")
        #expect(MarkdownEditing.occurrenceTerm(in: state) == nil)
    }

    @Test func wholeWordMatchesSkipSubstrings() {
        let matches = MarkdownEditing.occurrences(of: "cat", wholeWord: true, in: "cat category cat concatenate cat")
        #expect(matches == [0..<3, 13..<16, 29..<32])
    }

    @Test func substringMatchesIncludeSubstrings() {
        let matches = MarkdownEditing.occurrences(of: "cat", wholeWord: false, in: "cat category cat")
        #expect(matches == [0..<3, 4..<7, 13..<16])
    }

    @Test func matchingIsCaseSensitive() {
        let matches = MarkdownEditing.occurrences(of: "cat", wholeWord: true, in: "cat Cat CAT cat")
        #expect(matches == [0..<3, 12..<15])
    }

    @Test func matchesInsideFencedCodeCount() {
        let text = "cat\n```\ncat code cat\n```\ncat"
        let matches = MarkdownEditing.occurrences(of: "cat", wholeWord: true, in: text)
        #expect(matches.count == 4)
    }

    @Test func nextOccurrenceWrapsAtTheEnd() {
        let text = "cat one cat two cat"
        let next = MarkdownEditing.nextOccurrence(
            of: "cat", wholeWord: true, after: 16..<19, existing: [16..<19], in: text)
        #expect(next == 0..<3)
    }

    @Test func nextOccurrenceSkipsSelectedAndStopsWhenAllSelected() {
        let text = "cat cat cat"
        let existing = [0..<3, 4..<7]
        let next = MarkdownEditing.nextOccurrence(
            of: "cat", wholeWord: true, after: 4..<7, existing: existing, in: text)
        #expect(next == 8..<11)
        let none = MarkdownEditing.nextOccurrence(
            of: "cat", wholeWord: true, after: 8..<11, existing: [0..<3, 4..<7, 8..<11], in: text)
        #expect(none == nil)
    }

    @Test func nextOccurrenceAfterCaretWordSelectsTheFollowingMatch() {
        let text = "cat one cat"
        let next = MarkdownEditing.nextOccurrence(
            of: "cat", wholeWord: true, after: 0..<3, existing: [0..<3], in: text)
        #expect(next == 8..<11)
    }

    @Test func substringModeFindsOverlappingMatches() {
        let matches = MarkdownEditing.occurrences(of: "aa", wholeWord: false, in: "aaa")
        #expect(matches == [0..<2, 1..<3])
    }

    @Test func wholeWordBoundaryUsesWholeGraphemes() {
        // A non-BMP letter next to the match is still a word character.
        let matches = MarkdownEditing.occurrences(of: "x", wholeWord: true, in: "x𝐀 x")
        #expect(matches == [4..<5])
    }

    @Test func unicodeMatchesUseUTF16Offsets() {
        let text = "a👋🏽 cat b👋🏽 cat"
        let matches = MarkdownEditing.occurrences(of: "cat", wholeWord: true, in: text)
        #expect(matches == [6..<9, 16..<19])
    }
}