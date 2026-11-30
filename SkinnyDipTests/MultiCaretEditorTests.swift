#if os(macOS)
import AppKit
import MarkdownCore
import Testing
@testable import SkinnyDip

/// Empty carets and column typing (#119), through real keys and mouse events.
@MainActor
struct MultiCaretEditorTests {
    private func carets(_ textView: NativeEditorTextView) -> [Int] {
        textView.multiSelections.filter { $0.range.length == 0 }.map { $0.range.location }
    }

    @Test func addCaretBelowTwiceThenTypeIsOneUndoStep() throws {
        let harness = NativeEditorHarness(text: "one\ntwo\nthree")
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        let down = String(UnicodeScalar(NSDownArrowFunctionKey)!)
        harness.press(down, [.command, .option], keyCode: 125)
        harness.press(down, [.command, .option], keyCode: 125)
        #expect(carets(textView) == [0, 4, 8])

        harness.event { textView.insertText("X", replacementRange: textView.selectedRange()) }
        #expect(textView.string == "Xone\nXtwo\nXthree")
        #expect(carets(textView) == [1, 6, 11])
        textView.undoManager?.undo()
        #expect(textView.string == "one\ntwo\nthree")
        #expect(carets(textView) == [0, 4, 8])
    }

    @Test func addCaretAboveClampsToLineLength() throws {
        let harness = NativeEditorHarness(text: "a\nlong line here")
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.setSelectedRange(NSRange(location: 14, length: 0))
        let up = String(UnicodeScalar(NSUpArrowFunctionKey)!)
        harness.press(up, [.command, .option], keyCode: 126)
        // Column 14 clamps to the first line's length (1).
        #expect(carets(textView).sorted() == [1, 14])
    }

    @Test func altClickAddsAndRemovesACaret() throws {
        let harness = NativeEditorHarness(text: "one\ntwo\nthree")
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        guard let rect = textView.multiCaretRect(at: 4) else {
            Issue.record("no caret rect"); return
        }
        // AppKit's mouseDown runs a modal tracking loop that never ends in a
        // hosted test, so drive the ⌥-click toggle the mouseUp path uses.
        let point = NSPoint(x: rect.minX, y: rect.midY)
        textView.multiToggleCaret(atViewPoint: point)
        #expect(carets(textView).sorted() == [0, 4])
        textView.multiToggleCaret(atViewPoint: point)
        #expect(carets(textView) == [0])
    }

    @Test func columnSelectionThenTypeActsOnEveryRow() throws {
        let harness = NativeEditorHarness(text: "one\ntwo\nthree")
        defer { harness.teardown() }
        let textView = try harness.focus()
        // An ⌥-drag column selection: AppKit holds the row ranges.
        textView.setSelectedRanges([
            NSValue(range: NSRange(location: 0, length: 0)),
            NSValue(range: NSRange(location: 4, length: 0)),
            NSValue(range: NSRange(location: 8, length: 0)),
        ], affinity: .downstream, stillSelecting: false)
        // AppKit drops empty ranges; simulate the column with 1-char ranges.
        textView.setSelectedRanges([
            NSValue(range: NSRange(location: 0, length: 1)),
            NSValue(range: NSRange(location: 4, length: 1)),
            NSValue(range: NSRange(location: 8, length: 1)),
        ], affinity: .downstream, stillSelecting: false)
        harness.event { textView.insertText("X", replacementRange: textView.selectedRange()) }
        #expect(textView.string == "Xne\nXwo\nXhree")
        textView.undoManager?.undo()
        #expect(textView.string == "one\ntwo\nthree")
    }

    @Test func escCollapsesToThePrimaryCaret() throws {
        let harness = NativeEditorHarness(text: "one\ntwo")
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        textView.multiExtras = [NSRange(location: 4, length: 0)]
        harness.press("\u{1B}", [], keyCode: 53)
        #expect(textView.multiExtras.isEmpty)
        #expect(textView.selectedRange() == NSRange(location: 0, length: 0))
    }

    @Test func caretMovesThatLandTogetherMerge() throws {
        let harness = NativeEditorHarness(text: "abc")
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        textView.multiExtras = [NSRange(location: 1, length: 0)]
        harness.event { textView.moveLeft(nil) }
        #expect(textView.multiSelections.count == 1)
        #expect(textView.selectedRange() == NSRange(location: 0, length: 0))
    }

    @Test func markedTextCollapsesExtrasFirst() throws {
        let harness = NativeEditorHarness(text: "one\ntwo")
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.setSelectedRange(NSRange(location: 3, length: 0))
        textView.multiExtras = [NSRange(location: 7, length: 0)]
        harness.event {
            textView.setMarkedText("あ", selectedRange: NSRange(location: 1, length: 0), replacementRange: textView.selectedRange())
        }
        #expect(textView.multiExtras.isEmpty)
        #expect(textView.hasMarkedText())
    }

    @Test func bandsAndGutterNumbersCoverEveryCaretLine() throws {
        let harness = NativeEditorHarness(text: "one\ntwo\nthree")
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        textView.multiExtras = [NSRange(location: 4, length: 0), NSRange(location: 8, length: 0)]
        let coordinator = try #require(textView.editorCoordinator)
        #expect(coordinator.currentLineRects().count == 3)
        #expect(coordinator.currentLineNumbers() == [1, 2, 3])
        // A range selection has no band of its own.
        textView.multiExtras = [NSRange(location: 4, length: 3)]
        #expect(coordinator.currentLineRects().count == 1)
    }

    @Test func typingCoalescesAcrossCaretsUntilAMove() throws {
        let harness = NativeEditorHarness(text: "one\ntwo")
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        textView.multiExtras = [NSRange(location: 4, length: 0)]
        harness.event {
            textView.insertText("a", replacementRange: textView.selectedRange())
            textView.insertText("b", replacementRange: textView.selectedRange())
        }
        #expect(textView.string == "abone\nabtwo")
        textView.undoManager?.undo()
        #expect(textView.string == "one\ntwo")
        #expect(carets(textView) == [0, 4])
    }
}
#endif