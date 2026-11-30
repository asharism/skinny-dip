import Foundation
import MarkdownCore
import Testing

/// Copy/paste with a Multi-Selection (#121).
struct MultiCopyTests {
    @Test func copyJoinsRangesInDocumentOrder() {
        let joined = MarkdownEditing.joinedCopy(selections: [8..<11, 0..<3, 4..<4], in: "cat one cat two")
        #expect(joined == "cat\ncat")
    }

    @Test func emptyCaretsContributeNothing() {
        let joined = MarkdownEditing.joinedCopy(selections: [0..<0, 4..<4], in: "cat one")
        #expect(joined == "")
    }

    @Test func pasteDistributesLinesWhenCountsMatch() {
        #expect(MarkdownEditing.pasteParts("a\nb", count: 2) == ["a", "b"])
        #expect(MarkdownEditing.pasteParts("a\nb\n", count: 2) == ["a", "b"])
        #expect(MarkdownEditing.pasteParts("a\r\nb\r\n", count: 2) == ["a", "b"])
    }

    @Test func pasteFallsBackToWholeClipboardWhenCountsDiffer() {
        #expect(MarkdownEditing.pasteParts("a\nb\nc", count: 2) == ["a\nb\nc", "a\nb\nc"])
        #expect(MarkdownEditing.pasteParts("a", count: 3) == ["a", "a", "a"])
        #expect(MarkdownEditing.pasteParts("", count: 2) == ["", ""])
    }

    @Test func richCopyOfJoinedTextKeepsLinkDefinitions() {
        let source = "see [docs] and [site]\n\n[docs]: https://example.com\n[site]: https://example.org"
        let payload = CopyAsRichText.payload(forJoined: "see [docs]", in: source)
        #expect(payload.plainText == "see [docs]")
        #expect(payload.html.contains("https://example.com"))
        #expect(!payload.html.contains("https://example.org"))
    }
}
