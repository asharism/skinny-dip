#if os(macOS)
import AppKit
import MarkdownCore
import Testing
@testable import SkinnyDip

/// Copy and paste with a Multi-Selection through the real selectors (#121).
@MainActor
struct MultiCopyEditorTests {
    private func makePasteboard() -> NSPasteboard {
        NSPasteboard(name: .init("SkinnyDipTests.multicopy.\(UUID().uuidString)"))
    }

    @Test func copyJoinsTheRangesAsPlainText() throws {
        let pasteboard = makePasteboard()
        defer { pasteboard.releaseGlobally() }
        let harness = NativeEditorHarness(text: "cat one cat two")
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.pasteboard = pasteboard
        textView.setSelectedRanges([
            NSValue(range: NSRange(location: 0, length: 3)),
            NSValue(range: NSRange(location: 8, length: 3)),
        ], affinity: .downstream, stillSelecting: false)
        harness.event { textView.copy(nil) }
        #expect(pasteboard.string(forType: .string) == "cat\ncat")
        #expect(pasteboard.string(forType: .html) == nil)
    }

    @Test func copyWithOnlyEmptyCaretsDoesNothing() throws {
        let pasteboard = makePasteboard()
        defer { pasteboard.releaseGlobally() }
        let harness = NativeEditorHarness(text: "cat one")
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.pasteboard = pasteboard
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        textView.multiExtras = [NSRange(location: 4, length: 0)]
        harness.event { textView.copy(nil) }
        #expect(pasteboard.string(forType: .string) == nil)
    }

    @Test func richCopyRendersTheJoinedTextWithDefinitions() throws {
        let pasteboard = makePasteboard()
        defer { pasteboard.releaseGlobally() }
        let harness = NativeEditorHarness(text: "see [docs] here\n\n[docs]: https://example.com")
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.pasteboard = pasteboard
        textView.setSelectedRanges([
            NSValue(range: NSRange(location: 0, length: 10)),
            NSValue(range: NSRange(location: 11, length: 4)),
        ], affinity: .downstream, stillSelecting: false)
        harness.event { textView.skinnyDipCopyRichText(nil) }
        let html = try #require(pasteboard.string(forType: .html))
        #expect(html.contains("https://example.com"))
        #expect(pasteboard.string(forType: .string) == "see [docs]\nhere")
    }

    @Test func pasteDistributesLinesAcrossSelections() throws {
        let pasteboard = makePasteboard()
        defer { pasteboard.releaseGlobally() }
        let harness = NativeEditorHarness(text: "one two three")
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.pasteboard = pasteboard
        textView.setSelectedRanges([
            NSValue(range: NSRange(location: 0, length: 3)),
            NSValue(range: NSRange(location: 4, length: 3)),
            NSValue(range: NSRange(location: 8, length: 5)),
        ], affinity: .downstream, stillSelecting: false)
        pasteboard.clearContents()
        pasteboard.setString("A\nB\nC", forType: .string)
        harness.event { textView.insertMarkdownFromPasteboard(plain: true) }
        #expect(textView.string == "A B C")
        textView.undoManager?.undo()
        #expect(textView.string == "one two three")
    }

    @Test func pasteWithMismatchedCountGivesEveryoneTheWhole() throws {
        let pasteboard = makePasteboard()
        defer { pasteboard.releaseGlobally() }
        let harness = NativeEditorHarness(text: "one two")
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.pasteboard = pasteboard
        textView.setSelectedRanges([
            NSValue(range: NSRange(location: 0, length: 3)),
            NSValue(range: NSRange(location: 4, length: 3)),
        ], affinity: .downstream, stillSelecting: false)
        pasteboard.clearContents()
        pasteboard.setString("X\nY\nZ", forType: .string)
        harness.event { textView.insertMarkdownFromPasteboard(plain: true) }
        #expect(textView.string == "X\nY\nZ X\nY\nZ")
    }

    @Test func cutRemovesEveryRangeAsOneUndoStep() throws {
        let pasteboard = makePasteboard()
        defer { pasteboard.releaseGlobally() }
        let harness = NativeEditorHarness(text: "cat one cat")
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.pasteboard = pasteboard
        textView.setSelectedRanges([
            NSValue(range: NSRange(location: 0, length: 3)),
            NSValue(range: NSRange(location: 8, length: 3)),
        ], affinity: .downstream, stillSelecting: false)
        harness.event { textView.cut(nil) }
        #expect(pasteboard.string(forType: .string) == "cat\ncat")
        #expect(textView.string == " one ")
        textView.undoManager?.undo()
        #expect(textView.string == "cat one cat")
    }

    @Test func ownCopyPastedBackIntoMatchingCaretsRoundTrips() throws {
        let pasteboard = makePasteboard()
        defer { pasteboard.releaseGlobally() }
        let harness = NativeEditorHarness(text: "cat one cat")
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.pasteboard = pasteboard
        textView.setSelectedRanges([
            NSValue(range: NSRange(location: 0, length: 3)),
            NSValue(range: NSRange(location: 8, length: 3)),
        ], affinity: .downstream, stillSelecting: false)
        harness.event { textView.cut(nil) }
        // The cut left a caret where each piece was: the copy's two lines land
        // one per caret, giving back the original pieces.
        #expect(textView.string == " one ")
        harness.event { textView.insertMarkdownFromPasteboard(plain: false) }
        #expect(textView.string == "cat one cat")
    }
}
#endif