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

    @Test func failedMultiSelectionCutReturnsBeforeAnyDeletion() {
        let original = "cat one cat"
        let draft = " draft"
        let source = original + draft
        let id = UUID()
        let harness = NativeEditorHarness(text: original, documentID: id)
        defer { harness.teardown() }
        let textView = harness.textView!
        textView.setSelectedRange(NSRange(location: (original as NSString).length, length: 0))
        harness.event { textView.insertText(draft, replacementRange: textView.selectedRange()) }
        harness.coordinator.flushPendingEdit()
        textView.setSelectedRanges([
            NSValue(range: NSRange(location: 0, length: 3)),
            NSValue(range: NSRange(location: 8, length: 3)),
        ], affinity: .downstream, stillSelecting: false)
        // A range-selection cut does not own a typing session. Its selections and
        // any pre-existing session must nevertheless survive a refused write.
        let selectionsBefore = textView.multiSelections.map { (range: $0.range, isPrimary: $0.isPrimary) }
        let appKitSelectionsBefore = textView.selectedRanges.map(\.rangeValue)
        let sessionBefore = textView.multiTypingSession
        let affinityBefore = textView.selectionAffinity
        let clipboard = RecordingClipboard()
        clipboard.writeResult = false
        textView.copyClipboardOverride = clipboard
        let recorder = CopyFeedbackRecorder(documentID: id)

        // A no-op command stays outside harness.event's explicit Undo group.
        // groupsByEvent == false makes an unintended registration detectable.
        textView.cut(nil)

        #expect(clipboard.attempts == 1)
        #expect(clipboard.plainText == "cat\ncat")
        #expect(recorder.successKinds.isEmpty)
        #expect(recorder.failureMessages == [CopyFailureStatus.message])
        #expect(recorder.failureDocuments == [id])
        #expect(textView.string == source)
        #expect(harness.model.text == source)
        #expect(textView.multiSelections.map(\.range) == selectionsBefore.map(\.range))
        #expect(textView.multiSelections.map(\.isPrimary) == selectionsBefore.map(\.isPrimary))
        #expect(textView.selectedRanges.map(\.rangeValue) == appKitSelectionsBefore)
        #expect(textView.multiTypingSession === sessionBefore)
        #expect(textView.selectionAffinity == affinityBefore)
        #expect(textView.undoManager?.canUndo == true)
        #expect(textView.undoManager?.canRedo == false)

        // As with a single selection, the earlier typing is still the only Undo step.
        textView.undoManager?.undo()
        #expect(textView.undoManager?.canUndo == false)
        #expect(textView.string == original)
        harness.coordinator.flushPendingEdit()
        #expect(harness.model.text == original)
        textView.undoManager?.redo()
        #expect(textView.string == source)
        harness.coordinator.flushPendingEdit()
        #expect(harness.model.text == source)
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
    @Test func multiRichCopyReportsOriginalLinesWithExactClipboardBytes() throws {
        let source = "plain\nplain\n![First](one.png) and [link](ftp://example.com)"
        let pasteboard = makePasteboard()
        defer { pasteboard.releaseGlobally() }
        let id = UUID()
        let harness = NativeEditorHarness(text: source, documentID: id)
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.pasteboard = pasteboard
        let ns = source as NSString
        let first = ns.range(of: "![First](one.png)")
        let second = ns.range(of: "[link](ftp://example.com)")
        textView.setSelectedRanges([NSValue(range: first), NSValue(range: second)], affinity: .downstream, stillSelecting: false)
        var event: CopyFeedbackEvent?
        let observer = NotificationCenter.default.addObserver(forName: .skinnyDipDidCopy, object: nil, queue: nil) {
            event = $0.userInfo?["documentID"] as? String == id.uuidString
                ? CopyFeedbackEvent(
                    kind: .richText,
                    confirmation: "Copied rich text",
                    omissions: $0.userInfo?["omissions"] as? [CopyOmission] ?? []
                )
                : nil
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        harness.event { textView.skinnyDipCopyRichText(nil) }
        #expect(event?.omissions == [
            CopyOmission(kind: .localImage, sourceLine: 3),
            CopyOmission(kind: .unsupportedLink, sourceLine: 3),
        ])
        let joined = "![First](one.png)\n[link](ftp://example.com)"
        #expect(pasteboard.string(forType: .string) == joined)
        #expect(pasteboard.string(forType: .html) == CopyAsRichText.payload(forJoined: joined, in: source).html)
    }

    @Test func multiHTMLCopyCarriesTheSameOriginalLineReport() throws {
        let source = "plain\nplain\n![First](one.png) and [link](ftp://example.com)"
        let id = UUID()
        let harness = NativeEditorHarness(text: source, documentID: id)
        defer { harness.teardown() }
        let textView = try harness.focus()
        let ns = source as NSString
        textView.setSelectedRanges([
            NSValue(range: ns.range(of: "![First](one.png)")),
            NSValue(range: ns.range(of: "[link](ftp://example.com)")),
        ], affinity: .downstream, stillSelecting: false)
        var omissions: [CopyOmission]?
        let observer = NotificationCenter.default.addObserver(forName: .skinnyDipDidCopy, object: nil, queue: nil) { note in
            guard note.userInfo?["documentID"] as? String == id.uuidString,
                  note.userInfo?["kind"] as? String == "html" else { return }
            omissions = note.userInfo?["omissions"] as? [CopyOmission]
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        let pasteboard = makePasteboard()
        defer { pasteboard.releaseGlobally() }
        textView.pasteboard = pasteboard
        harness.event { textView.skinnyDipCopyHTML(nil) }
        #expect(omissions == [CopyOmission(kind: .localImage, sourceLine: 3), CopyOmission(kind: .unsupportedLink, sourceLine: 3)])
        #expect(pasteboard.string(forType: .html) == nil)
        #expect(pasteboard.string(forType: .string) == CopyAsHTML.text(
            forJoined: "![First](one.png)\n[link](ftp://example.com)", in: source
        ))
    }
}
#endif
