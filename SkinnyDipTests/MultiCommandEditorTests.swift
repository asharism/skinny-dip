#if os(macOS)
import AppKit
import MarkdownCore
import Testing
@testable import SkinnyDip

/// Editing Commands across a Multi-Selection through real keys (#120).
@MainActor
struct MultiCommandEditorTests {
    @Test func enterContinuesTheListAtEveryCaret() throws {
        let harness = NativeEditorHarness(text: "- a\n- b\n- c")
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.setSelectedRange(NSRange(location: 3, length: 0))
        textView.multiExtras = [NSRange(location: 7, length: 0), NSRange(location: 11, length: 0)]
        harness.event { harness.press("\r", [], keyCode: 36) }
        #expect(textView.string == "- a\n- \n- b\n- \n- c\n- ")
        textView.undoManager?.undo()
        #expect(textView.string == "- a\n- b\n- c")
        #expect(textView.multiSelections.count == 3)
    }

    @Test func boldTogglesEveryRange() throws {
        let harness = NativeEditorHarness(text: "aa bb cc")
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.setSelectedRanges([
            NSValue(range: NSRange(location: 0, length: 2)),
            NSValue(range: NSRange(location: 3, length: 2)),
            NSValue(range: NSRange(location: 6, length: 2)),
        ], affinity: .downstream, stillSelecting: false)
        // The Format menu cannot route without a key window headless;
        // invoke the selector the menu sends.
        harness.event { textView.skinnyDipToggleBold(nil) }
        #expect(textView.string == "**aa** **bb** **cc**")
        textView.undoManager?.undo()
        #expect(textView.string == "aa bb cc")
    }

    @Test func moveDownMovesTheUnionBlockOnce() throws {
        let harness = NativeEditorHarness(text: "a\nb\nc")
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        textView.multiExtras = [NSRange(location: 2, length: 0)]
        let down = String(UnicodeScalar(NSDownArrowFunctionKey)!)
        harness.event { harness.press(down, .option, keyCode: 125) }
        #expect(textView.string == "c\na\nb")
        textView.undoManager?.undo()
        #expect(textView.string == "a\nb\nc")
    }

    @Test func aDeclinedEnterFallsThroughToPlainNewlines() throws {
        let harness = NativeEditorHarness(text: "- a\nplain")
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.setSelectedRange(NSRange(location: 3, length: 0))
        textView.multiExtras = [NSRange(location: 9, length: 0)]
        harness.event { harness.press("\r", [], keyCode: 36) }
        // No list continuation at the plain caret: plain newline at both.
        #expect(textView.string == "- a\n\nplain\n")
    }

    @Test func tabIndentsEveryTouchedLineOnce() throws {
        let harness = NativeEditorHarness(text: "a\nb\nc")
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        textView.multiExtras = [NSRange(location: 2, length: 0), NSRange(location: 4, length: 0)]
        harness.event { harness.press("\t", [], keyCode: 48) }
        #expect(textView.string == "    a\n    b\n    c")
    }
}
#endif