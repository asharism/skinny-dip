#if os(macOS)
import AppKit
import MarkdownCore
import Testing
@testable import SkinnyDip

/// Spike #115: extra carets and typing interception on the native editor.
/// Each test answers one of the spike's questions; the write-up on the issue
/// maps them back.
@MainActor
@Suite(.serialized)
struct Spike115Tests {
    private func makeHarness(_ text: String) -> NativeEditorHarness {
        let harness = NativeEditorHarness(text: text)
        NSApp.activate(ignoringOtherApps: true)
        harness.textView.window?.makeKeyAndOrderFront(nil)
        harness.textView.window?.makeFirstResponder(harness.textView)
        harness.textView.spikeRefreshCarets()
        return harness
    }

    private func indicators(_ textView: NativeEditorTextView) -> [NSTextInsertionIndicator] {
        textView.subviews.compactMap { $0 as? NSTextInsertionIndicator }
    }

    // MARK: Q1 — drawing, zoom, wrap, scroll

    @Test func extraCaretsDrawAtLayoutPositions() throws {
        let harness = makeHarness("alpha\nbeta\ngamma")
        defer { harness.teardown() }
        harness.textView.setSelectedRange(NSRange(location: 0, length: 0))
        harness.textView.spikeExtras = [NSRange(location: 6, length: 0), NSRange(location: 11, length: 0)]
        harness.display()

        let views = indicators(harness.textView)
        #expect(views.count == 2)
        for (view, offset) in zip(views, [6, 11]) {
            let rect = try #require(harness.textView.spikeCaretRect(at: offset))
            #expect(abs(view.frame.minX - rect.minX) < 0.5)
            #expect(abs(view.frame.minY - rect.minY) < 0.5)
            #expect(rect.height > 0)
        }
        // The three carets sit on three different rows.
        let ys = [0, 6, 11].compactMap { harness.textView.spikeCaretRect(at: $0)?.minY }
        #expect(Set(ys).count == 3)
        // Focus wiring: hidden without focus; automatic when the editor is
        // focused in the key window. System insertion indicators blink in sync
        // with the system caret. (The hosted runner cannot always make a window
        // key, so the automatic branch is checked only when it is — the running
        // app check covers the rest.)
        harness.textView.window?.makeFirstResponder(nil)
        harness.textView.spikeRefreshCarets()
        #expect(views.allSatisfy { $0.displayMode == .hidden })
        harness.textView.window?.makeKeyAndOrderFront(nil)
        harness.textView.window?.makeFirstResponder(harness.textView)
        harness.textView.spikeRefreshCarets()
        if harness.textView.window?.isKeyWindow == true {
            #expect(views.allSatisfy { $0.displayMode == .automatic })
        }
        #expect(views.allSatisfy { $0.color == harness.textView.insertionPointColor })
    }

    @Test func caretsTrackZoomAndSoftWrapAndScroll() throws {
        let long = String(repeating: "wrap ", count: 60)
        let harness = makeHarness(long + "\nshort")
        defer { harness.teardown() }
        harness.textView.setSelectedRange(NSRange(location: 0, length: 0))
        harness.textView.spikeExtras = [NSRange(location: 200, length: 0)]
        harness.display()

        // Soft wrap: offset 200 sits on a continuation row, below offset 0.
        let top = try #require(harness.textView.spikeCaretRect(at: 0))
        let wrapped = try #require(harness.textView.spikeCaretRect(at: 200))
        #expect(wrapped.minY > top.minY)

        // Zoom: the caret grows with the font (the app scales --editor-font-size).
        let heightBefore = try #require(indicators(harness.textView).first?.frame.height)
        harness.themeVars["--zoom"] = "1.5"
        harness.themeVars["--editor-font-size"] = "19.5px"
        harness.update()
        harness.display()
        let heightAfter = try #require(indicators(harness.textView).first?.frame.height)
        #expect(heightAfter > heightBefore * 1.4)

        // Scroll: indicators are subviews, so they ride the content; their
        // frames in text view coordinates do not move.
        let many = makeHarness((0..<200).map { "line \($0)" }.joined(separator: "\n"))
        defer { many.teardown() }
        many.textView.setSelectedRange(NSRange(location: 0, length: 0))
        many.textView.spikeExtras = [NSRange(location: 7 * 50, length: 0)]
        many.display()
        let before = try #require(indicators(many.textView).first?.frame)
        many.coordinator.scrollToLine(80)
        many.display()
        let after = try #require(indicators(many.textView).first?.frame)
        #expect(before == after)
    }

    @Test func caretAtEndOfDocumentAndEmptyTrailingLine() throws {
        let harness = makeHarness("a\nb\n")
        defer { harness.teardown() }
        let end = (harness.textView.string as NSString).length
        harness.textView.setSelectedRange(NSRange(location: 0, length: 0))
        harness.textView.spikeExtras = [NSRange(location: end, length: 0)]
        harness.display()
        let rect = try #require(harness.textView.spikeCaretRect(at: end))
        let lastLine = try #require(harness.textView.spikeCaretRect(at: 2))
        #expect(rect.height > 0)
        // The empty line after the trailing break sits one row below "b".
        #expect(abs(rect.minY - lastLine.maxY) < 1)
        #expect(abs(rect.height - lastLine.height) < 1)
        #expect(indicators(harness.textView).count == 1)
    }

    // MARK: Q2 — typing, one undo step, coalescing

    @Test func typingAtThreeCaretsIsOneUndoStepAndUndoRestoresCarets() throws {
        let harness = makeHarness("alpha\nbeta\ngamma")
        defer { harness.teardown() }
        harness.textView.setSelectedRange(NSRange(location: 0, length: 0))
        harness.textView.spikeExtras = [NSRange(location: 6, length: 0), NSRange(location: 11, length: 0)]

        harness.event { harness.textView.insertText("X", replacementRange: harness.textView.selectedRange()) }
        #expect(harness.textView.string == "Xalpha\nXbeta\nXgamma")
        #expect(harness.textView.selectedRange() == NSRange(location: 1, length: 0))
        #expect(harness.textView.spikeExtras == [NSRange(location: 8, length: 0), NSRange(location: 14, length: 0)])

        harness.textView.undoManager?.undo()
        #expect(harness.textView.string == "alpha\nbeta\ngamma")
        #expect(harness.textView.selectedRange() == NSRange(location: 0, length: 0))
        #expect(harness.textView.spikeExtras == [NSRange(location: 6, length: 0), NSRange(location: 11, length: 0)])

        harness.textView.undoManager?.redo()
        #expect(harness.textView.string == "Xalpha\nXbeta\nXgamma")
        #expect(harness.textView.spikeExtras.count == 2)
    }

    /// Typing coalescing: a run of keystrokes at unchanged carets is one undo
    /// registration, and a caret move breaks the run. The hosted runner's
    /// explicit undo groups turn an empty event into a no-op step (the app's
    /// real per-event grouping discards it — verified with run-loop passes),
    /// so the run shares one event here and the move shares the next one.
    @Test func typingCoalescesUntilTheCaretMoves() throws {
        let harness = makeHarness("one\ntwo")
        defer { harness.teardown() }
        harness.textView.setSelectedRange(NSRange(location: 0, length: 0))
        harness.textView.spikeExtras = [NSRange(location: 4, length: 0)]

        harness.event {
            harness.textView.insertText("a", replacementRange: harness.textView.selectedRange())
            harness.textView.insertText("b", replacementRange: harness.textView.selectedRange())
        }
        #expect(harness.textView.string == "abone\nabtwo")
        // One undo step for the whole run, restoring both carets.
        harness.textView.undoManager?.undo()
        #expect(harness.textView.string == "one\ntwo")
        #expect(harness.textView.selectedRange() == NSRange(location: 0, length: 0))
        #expect(harness.textView.spikeExtras == [NSRange(location: 4, length: 0)])
        #expect(harness.textView.undoManager?.canUndo == false)

        // A caret move breaks the run: the next keystroke is its own step.
        harness.event { harness.textView.insertText("a", replacementRange: harness.textView.selectedRange()) }
        harness.event {
            harness.textView.moveLeft(nil)
            harness.textView.insertText("c", replacementRange: harness.textView.selectedRange())
        }
        #expect(harness.textView.string == "caone\ncatwo")
        harness.textView.undoManager?.undo()
        #expect(harness.textView.string == "aone\natwo")
        harness.textView.undoManager?.undo()
        #expect(harness.textView.string == "one\ntwo")
    }

    @Test func typingOverThreeRangesReplacesEach() throws {
        let harness = makeHarness("cat dog\nfox hen\nowl bat")
        defer { harness.teardown() }
        harness.textView.setSelectedRange(NSRange(location: 0, length: 3))
        harness.textView.spikeExtras = [NSRange(location: 8, length: 3), NSRange(location: 16, length: 3)]
        harness.event { harness.textView.insertText("X", replacementRange: harness.textView.selectedRange()) }
        #expect(harness.textView.string == "X dog\nX hen\nX bat")
        harness.textView.undoManager?.undo()
        #expect(harness.textView.string == "cat dog\nfox hen\nowl bat")
        #expect(harness.textView.selectedRange() == NSRange(location: 0, length: 3))
        #expect(harness.textView.spikeExtras == [NSRange(location: 8, length: 3), NSRange(location: 16, length: 3)])
    }

    // MARK: Deleting and merging

    @Test func backspaceWhereTwoCaretsMerge() throws {
        let harness = makeHarness("ab")
        defer { harness.teardown() }
        harness.textView.setSelectedRange(NSRange(location: 1, length: 0))
        harness.textView.spikeExtras = [NSRange(location: 2, length: 0)]
        harness.event { harness.textView.deleteBackward(nil) }
        #expect(harness.textView.string == "")
        // The two carets landed on the same spot: one selection survives.
        #expect(harness.textView.spikeExtras.isEmpty)
        #expect(harness.textView.selectedRange() == NSRange(location: 0, length: 0))
        harness.textView.undoManager?.undo()
        #expect(harness.textView.string == "ab")
        #expect(harness.textView.spikeExtras == [NSRange(location: 2, length: 0)])
    }

    @Test func backspaceDeletesWholeGraphemeAtEveryCaret() throws {
        let harness = makeHarness("a👋🏽b\nc👋🏽d")
        defer { harness.teardown() }
        // Carets right after each emoji (👋🏽 is 4 UTF-16 units).
        harness.textView.setSelectedRange(NSRange(location: 5, length: 0))
        harness.textView.spikeExtras = [NSRange(location: 12, length: 0)]
        harness.event { harness.textView.deleteBackward(nil) }
        #expect(harness.textView.string == "ab\ncd")
        harness.textView.undoManager?.undo()
        #expect(harness.textView.string == "a👋🏽b\nc👋🏽d")
    }

    @Test func deleteForwardAtEveryCaret() throws {
        let harness = makeHarness("abc\ndef")
        defer { harness.teardown() }
        harness.textView.setSelectedRange(NSRange(location: 0, length: 0))
        harness.textView.spikeExtras = [NSRange(location: 4, length: 0)]
        harness.event { harness.textView.deleteForward(nil) }
        #expect(harness.textView.string == "bc\nef")
        #expect(harness.textView.selectedRange() == NSRange(location: 0, length: 0))
        #expect(harness.textView.spikeExtras == [NSRange(location: 3, length: 0)])
    }

    // MARK: Moving and extending

    @Test func moveLeftAppliesToEveryCaret() throws {
        let harness = makeHarness("alpha\nbeta\ngamma")
        defer { harness.teardown() }
        harness.textView.setSelectedRange(NSRange(location: 3, length: 0))
        harness.textView.spikeExtras = [NSRange(location: 8, length: 0), NSRange(location: 14, length: 0)]
        harness.event { harness.textView.moveLeft(nil) }
        #expect(harness.textView.selectedRange() == NSRange(location: 2, length: 0))
        #expect(harness.textView.spikeExtras == [NSRange(location: 7, length: 0), NSRange(location: 13, length: 0)])
    }

    @Test func shiftExtendThatTouchesMerges() throws {
        let harness = makeHarness("abc")
        defer { harness.teardown() }
        harness.textView.setSelectedRange(NSRange(location: 1, length: 0))
        harness.textView.spikeExtras = [NSRange(location: 2, length: 0)]
        harness.event { harness.textView.moveRightAndModifySelection(nil) }
        // (1,1) and (2,1) touch: one merged selection, still primary.
        #expect(harness.textView.spikeExtras.isEmpty)
        #expect(harness.textView.selectedRange() == NSRange(location: 1, length: 2))
    }

    @Test func smartLineStartAtEveryCaret() throws {
        let harness = makeHarness("- one\n- two\n> three")
        defer { harness.teardown() }
        harness.textView.setSelectedRange(NSRange(location: 4, length: 0))
        harness.textView.spikeExtras = [NSRange(location: 10, length: 0), NSRange(location: 17, length: 0)]
        harness.event { harness.textView.moveToLeftEndOfLine(nil) }
        // Smart start: after the list marker / quote marker.
        #expect(harness.textView.selectedRange() == NSRange(location: 2, length: 0))
        #expect(harness.textView.spikeExtras == [NSRange(location: 8, length: 0), NSRange(location: 14, length: 0)])
    }

    @Test func escCollapsesToPrimary() throws {
        let harness = makeHarness("one\ntwo")
        defer { harness.teardown() }
        harness.textView.setSelectedRange(NSRange(location: 2, length: 0))
        harness.textView.spikeExtras = [NSRange(location: 5, length: 0)]
        harness.event { harness.textView.cancelOperation(nil) }
        #expect(harness.textView.spikeExtras.isEmpty)
        #expect(harness.textView.selectedRange() == NSRange(location: 2, length: 0))
        #expect(indicators(harness.textView).isEmpty)
    }

    // MARK: Safety net (adversarial review findings)

    @Test func staleExtrasAreSanitizedBeforeEditing() throws {
        let harness = makeHarness("abc")
        defer { harness.teardown() }
        harness.textView.setSelectedRange(NSRange(location: 3, length: 0))
        // An un-hooked path left an extra past the end and one on the primary.
        harness.textView.spikeExtras = [NSRange(location: 100, length: 0), NSRange(location: 3, length: 0)]
        harness.event { harness.textView.insertText("X", replacementRange: harness.textView.selectedRange()) }
        // Clamped to the end, merged with the primary: one caret, no crash.
        #expect(harness.textView.string == "abcX")
        #expect(harness.textView.selectedRange() == NSRange(location: 4, length: 0))
        #expect(harness.textView.spikeExtras.isEmpty)
    }

    @Test func selectAllAndWordDeleteCollapseExtras() throws {
        let harness = makeHarness("one two\nthree four")
        defer { harness.teardown() }
        harness.textView.setSelectedRange(NSRange(location: 0, length: 0))
        harness.textView.spikeExtras = [NSRange(location: 8, length: 0)]
        harness.event { harness.textView.selectAll(nil) }
        #expect(harness.textView.spikeExtras.isEmpty)
        #expect(harness.textView.selectedRange() == NSRange(location: 0, length: 18))

        harness.textView.setSelectedRange(NSRange(location: 3, length: 0))
        harness.textView.spikeExtras = [NSRange(location: 12, length: 0)]
        harness.event { harness.textView.deleteWordBackward(nil) }
        #expect(harness.textView.spikeExtras.isEmpty)
        #expect(harness.textView.string == " two\nthree four")
    }

    // MARK: Q3 — highlighting, spell check, gutter, current line

    @Test func highlightSpellCheckAndGutterSurviveMultiEdits() async throws {
        let harness = makeHarness("# Title\n\nBody text")
        defer { harness.teardown() }
        harness.textView.setSelectedRange(NSRange(location: 2, length: 0))
        harness.textView.spikeExtras = [NSRange(location: 9, length: 0)]
        harness.event { harness.textView.insertText("X", replacementRange: harness.textView.selectedRange()) }
        #expect(harness.textView.string == "# XTitle\n\nXBody text")

        // Markdown highlighting still runs and colors the heading.
        harness.coordinator.highlightNow()
        let storage = try #require(harness.textView.textStorage)
        let heading = storage.attribute(.foregroundColor, at: 3, effectiveRange: nil) as? NSColor
        let body = storage.attribute(.foregroundColor, at: 12, effectiveRange: nil) as? NSColor
        #expect(heading != nil)
        #expect(heading != body)

        // Spell check stays on; the gutter counts the new lines.
        #expect(harness.textView.isContinuousSpellCheckingEnabled)
        harness.event { harness.textView.insertText("\n", replacementRange: harness.textView.selectedRange()) }
        #expect(harness.coordinator.lineNumbering(of: harness.textView.string).count == 5)
        harness.display()

        // The current-line band still draws for the primary caret.
        harness.textView.setSelectedRange(NSRange(location: 2, length: 0))
        #expect(harness.coordinator.currentLineRect() != nil)
    }

    // MARK: Q4 — marked text (IME, dictation)

    @Test func markedTextCollapsesToPrimaryFirst() throws {
        let harness = makeHarness("one\ntwo")
        defer { harness.teardown() }
        harness.textView.setSelectedRange(NSRange(location: 3, length: 0))
        harness.textView.spikeExtras = [NSRange(location: 7, length: 0)]
        harness.event {
            harness.textView.setMarkedText("あ", selectedRange: NSRange(location: 1, length: 0), replacementRange: harness.textView.selectedRange())
        }
        #expect(harness.textView.spikeExtras.isEmpty)
        #expect(harness.textView.hasMarkedText())
        // Confirming the marked text (the IME's own commit path) inserts at the
        // primary only.
        harness.event { harness.textView.insertText("日本", replacementRange: harness.textView.markedRange()) }
        #expect(harness.textView.string == "one日本\ntwo")
    }

    // MARK: Undo across a mixed session

    @Test func undoRestoresEverySelectionAfterMixedEdits() throws {
        let harness = makeHarness("one\ntwo\nthree")
        defer { harness.teardown() }
        harness.textView.setSelectedRange(NSRange(location: 0, length: 0))
        harness.textView.spikeExtras = [NSRange(location: 4, length: 0), NSRange(location: 8, length: 0)]
        harness.event { harness.textView.insertText("A", replacementRange: harness.textView.selectedRange()) }
        harness.event { harness.textView.deleteBackward(nil) }
        #expect(harness.textView.string == "one\ntwo\nthree")
        harness.textView.undoManager?.undo()
        #expect(harness.textView.string == "Aone\nAtwo\nAthree")
        harness.textView.undoManager?.undo()
        #expect(harness.textView.string == "one\ntwo\nthree")
        #expect(harness.textView.selectedRange() == NSRange(location: 0, length: 0))
        #expect(harness.textView.spikeExtras == [NSRange(location: 4, length: 0), NSRange(location: 8, length: 0)])
    }
}

#endif
