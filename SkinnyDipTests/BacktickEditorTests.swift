#if os(macOS)
import AppKit
import Testing
import MarkdownCore
@testable import SkinnyDip

/// Markdown-specific backtick typing through the native editor's actual input
/// selectors. These are synthetic AppKit events, not physical keyboard/IME evidence.
@MainActor
struct BacktickEditorTests {
    private func key(_ character: String, keyCode: UInt16 = 50, in window: NSWindow) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: character,
            charactersIgnoringModifiers: character, isARepeat: false, keyCode: keyCode
        ))
    }

    private func type(_ character: String, keyCode: UInt16 = 50, _ harness: NativeEditorHarness) throws {
        let textView = try #require(harness.textView)
        let window = try #require(textView.window)
        harness.event { window.sendEvent(try! key(character, keyCode: keyCode, in: window)) }
    }

    private func settle(
        _ textView: NativeEditorTextView,
        selection: NSRange? = nil,
        canUndo: Bool? = nil
    ) async throws {
        let deadline = Date().addingTimeInterval(2)
        while Date() < deadline {
            if (selection == nil || textView.selectedRange() == selection)
                && (canUndo == nil || textView.undoManager?.canUndo == canUndo) {
                return
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        if let selection {
            #expect(textView.selectedRange() == selection,
                    "Native selection did not settle after the balanced input")
        }
        if let canUndo {
            #expect(textView.undoManager?.canUndo == canUndo,
                    "Native Undo state did not settle after the balanced input")
        }
    }

    private func carets(_ textView: NativeEditorTextView) -> [Int] {
        textView.multiSelections.map { $0.range.location }.sorted()
    }

    @Test func selectionWrapPreservesSourceSelectionAffinityAndUndo() async throws {
        let harness = NativeEditorHarness(text: "before _word_ after")
        defer { harness.teardown() }
        let textView = try harness.focus()
        let original = NSRange(location: 7, length: 6)
        textView.setSelectedRange(original, affinity: .upstream, stillSelecting: false)
        let affinity = textView.selectionAffinity

        try type("`", harness)
        #expect(textView.string == "before `_word_` after")
        #expect(textView.selectedRange() == NSRange(location: 8, length: 6))
        #expect(textView.selectionAffinity == affinity)

        textView.undoManager?.undo()
        #expect(textView.string == "before _word_ after")
        #expect(textView.selectedRange() == original)
        #expect(textView.selectionAffinity == affinity)
        textView.undoManager?.redo()
        #expect(textView.string == "before `_word_` after")
        #expect(textView.selectedRange() == NSRange(location: 8, length: 6))
        try await harness.waitForBinding { $0.text == textView.string }
    }

    @Test func pairedInsertThenDeleteEachUseOneUndo() async throws {
        let harness = NativeEditorHarness(text: " ")
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.setSelectedRange(NSRange(location: 1, length: 0))
        let affinity = textView.selectionAffinity

        try type("`", harness)
        try await settle(textView, selection: NSRange(location: 2, length: 0), canUndo: true)
        #expect(textView.string == " ``")
        #expect(textView.selectedRange() == NSRange(location: 2, length: 0))
        try type("`", harness) // Outside-raw closer: selection only, no new undo step.
        try await harness.waitForBinding { _ in textView.selectedRange() == NSRange(location: 3, length: 0) }
        try await settle(textView, selection: NSRange(location: 3, length: 0), canUndo: true)
        #expect(textView.string == " ``")
        #expect(textView.selectedRange() == NSRange(location: 3, length: 0))
        textView.undoManager?.undo()
        try await settle(textView, selection: NSRange(location: 1, length: 0), canUndo: false)
        #expect(textView.string == " ")
        #expect(textView.selectedRange() == NSRange(location: 1, length: 0))
        #expect(textView.selectionAffinity == affinity)
        textView.undoManager?.redo()
        try await settle(textView, selection: NSRange(location: 2, length: 0), canUndo: true)
        #expect(textView.string == " ``")
        #expect(textView.selectedRange() == NSRange(location: 2, length: 0))

        harness.event { textView.deleteBackward(nil) }
        #expect(textView.string == " ")
        try await settle(textView, selection: NSRange(location: 1, length: 0), canUndo: true)
        #expect(textView.selectedRange() == NSRange(location: 1, length: 0))
        textView.undoManager?.undo()
        try await settle(textView, selection: NSRange(location: 2, length: 0), canUndo: false)
        #expect(textView.string == " ``")
        #expect(textView.selectedRange() == NSRange(location: 2, length: 0))
    }

    @Test func codeBlockBoundariesStayLiteralThroughNativeInputAndUndo() async throws {
        for (original, range) in [
            ("```\n \n```", 4..<4), ("    code", 4..<4), ("~~~\ncode\n", 9..<9),
            // The trailing newline is part of an unclosed fence's raw scope.
            ("```\ncode\n\n", 9..<10),
        ] {
            let harness = NativeEditorHarness(text: original)
            let textView = try harness.focus()
            textView.setSelectedRange(NSRange(location: range.lowerBound, length: range.count))

            try type("`", harness)
            let expected = (original as NSString).replacingCharacters(
                in: NSRange(location: range.lowerBound, length: range.count), with: "`"
            )
            #expect(textView.string == expected, "Input: \(original.debugDescription)")
            #expect(textView.selectedRange() == NSRange(location: range.lowerBound + 1, length: 0), "Input: \(original.debugDescription)")
            try await settle(
                textView,
                selection: NSRange(location: range.lowerBound + 1, length: 0),
                canUndo: true
            )
            textView.undoManager?.undo()
            try await settle(
                textView,
                selection: NSRange(location: range.lowerBound, length: range.count),
                canUndo: false
            )
            #expect(textView.string == original, "Input: \(original.debugDescription)")
            #expect(textView.selectedRange() == NSRange(location: range.lowerBound, length: range.count), "Input: \(original.debugDescription)")
            harness.teardown()
        }

        let original = "```\ncode\n``"
        let harness = NativeEditorHarness(text: original)
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.setSelectedRange(NSRange(location: original.utf16.count, length: 0))
        harness.event { textView.deleteBackward(nil) }
        #expect(textView.string == "```\ncode\n`")
        try await settle(textView, selection: NSRange(location: original.utf16.count - 1, length: 0), canUndo: true)
        #expect(textView.selectedRange() == NSRange(location: original.utf16.count - 1, length: 0))
        textView.undoManager?.undo()
        try await settle(textView, selection: NSRange(location: original.utf16.count, length: 0), canUndo: false)
        #expect(textView.string == original)
        #expect(textView.selectedRange() == NSRange(location: original.utf16.count, length: 0))
    }

    @Test func allNonemptyNativeRangesStayNativeThroughOneUndo() throws {
        let original = "foo bar foo"
        let harness = NativeEditorHarness(text: original)
        defer { harness.teardown() }
        let textView = try harness.focus()
        let ranges = [NSRange(location: 0, length: 3), NSRange(location: 8, length: 3)]
        textView.setSelectedRanges(ranges.map { NSValue(range: $0) }, affinity: .downstream, stillSelecting: false)
        let expectedRanges = [NSRange(location: 1, length: 3), NSRange(location: 11, length: 3)]

        try type("`", harness)
        #expect(textView.string == "`foo` bar `foo`")
        #expect(textView.selectedRanges.map(\.rangeValue) == expectedRanges)
        #expect(textView.multiSelections.map(\.isPrimary) == [true, false])
        #expect(textView.multiExtras.isEmpty)
        textView.undoManager?.undo()
        #expect(textView.string == original)
        #expect(textView.selectedRanges.map(\.rangeValue) == ranges)
        #expect(textView.multiSelections.map(\.isPrimary) == [true, false])
        textView.undoManager?.redo()
        #expect(textView.selectedRanges.map(\.rangeValue) == expectedRanges)
    }

    @Test func acquiredCloserSkipAndRawBeginDeleteUseCurrentSource() async throws {
        let original = "before ``code`` after"
        let harness = NativeEditorHarness(text: original)
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.setSelectedRange(NSRange(location: 14, length: 0))

        try type("`", harness)
        #expect(textView.string == original)
        try await settle(textView, selection: NSRange(location: 15, length: 0), canUndo: false)
        #expect(textView.selectedRange() == NSRange(location: 15, length: 0))
        #expect(textView.undoManager?.canUndo == false)

        // Reconstruct the decision independently between the two raw-begin
        // scalars; no paired-caret history connects this to the closing skip.
        textView.setSelectedRange(NSRange(location: 8, length: 0))
        harness.event { textView.deleteBackward(nil) }
        #expect(textView.string == "before code`` after")
        try await settle(textView, selection: NSRange(location: 7, length: 0), canUndo: true)
        #expect(textView.selectedRange() == NSRange(location: 7, length: 0))
        textView.undoManager?.undo()
        try await settle(textView, selection: NSRange(location: 8, length: 0), canUndo: false)
        #expect(textView.string == original)
        #expect(textView.selectedRange() == NSRange(location: 8, length: 0))
    }

    @Test func twoAcquiredClosersSkipTogetherWithoutAnUndoEntry() async throws {
        let original = " `` ``\n `` ``"
        let harness = NativeEditorHarness(text: original)
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.setSelectedRange(NSRange(location: 2, length: 0), affinity: .upstream, stillSelecting: false)
        textView.multiExtras = [NSRange(location: 8, length: 0)]
        let affinity = textView.selectionAffinity
        let before = textView.undoManager?.canUndo

        try type("`", harness)
        #expect(textView.string == original)
        try await settle(textView, selection: NSRange(location: 3, length: 0), canUndo: before)
        #expect(carets(textView) == [3, 9])
        #expect(textView.multiSelections.count == 2)
        #expect(textView.selectionAffinity == affinity)
        #expect(textView.undoManager?.canUndo == before)
    }

    @Test func rawBodyAndOutsideAdjacentBackticksSkipWithoutUndo() async throws {
        // At 3, the single tick is body content between two-tick delimiters.
        // The final unmatched run has no raw AST span; both adjacent characters
        // around its last caret are ticks, so the outside-raw binding applies.
        let original = "``a`b``\n\nx ```"
        let harness = NativeEditorHarness(text: original)
        defer { harness.teardown() }
        let textView = try harness.focus()
        let outsideRun = (original as NSString).length - 1
        textView.setSelectedRange(NSRange(location: 3, length: 0))
        textView.multiExtras = [NSRange(location: outsideRun, length: 0)]

        try type("`", harness)
        #expect(textView.string == original)
        try await settle(textView, selection: NSRange(location: 4, length: 0), canUndo: false)
        #expect(carets(textView) == [4, outsideRun + 1])
        #expect(textView.undoManager?.canUndo == false)
    }

    @Test func allNonemptyWrapsRetainHistoricalPrimaryAndAffinityThroughUndo() throws {
        let original = "one two three"
        let harness = NativeEditorHarness(text: original)
        defer { harness.teardown() }
        let textView = try harness.focus()
        let originalPrimary = NSRange(location: 8, length: 5)
        textView.setSelectedRange(originalPrimary, affinity: .upstream, stillSelecting: false)
        textView.multiExtras = [NSRange(location: 0, length: 3)]
        // The earlier one-wrap contributes +2; this wrap's opening tick +1.
        let wrappedPrimary = NSRange(location: 11, length: 5)

        try type("`", harness)
        #expect(textView.string == "`one` two `three`")
        #expect(textView.selectedRange() == wrappedPrimary)
        #expect(textView.multiSelections.map { $0.isPrimary } == [false, true])
        #expect(textView.selectionAffinity == .upstream)

        textView.undoManager?.undo()
        #expect(textView.string == original)
        #expect(textView.selectedRange() == originalPrimary)
        #expect(textView.multiSelections.map { $0.isPrimary } == [false, true])
        #expect(textView.selectionAffinity == .upstream)
        textView.undoManager?.redo()
        #expect(textView.string == "`one` two `three`")
        #expect(textView.selectedRange() == wrappedPrimary)
        #expect(textView.multiSelections.map { $0.isPrimary } == [false, true])
        #expect(textView.selectionAffinity == .upstream)
    }

    @Test func mixedPairAndUnicodeLiteralBackspaceUsesOneUndo() throws {
        let original = "pair `` and 👨‍👩‍👧‍👦e\u{301}"
        let expected = "pair  and 👨‍👩‍👧‍👦"
        let harness = NativeEditorHarness(text: original)
        defer { harness.teardown() }
        let textView = try harness.focus()
        let pair = (original as NSString).range(of: "``").location + 1
        let originalPrimary = NSRange(location: original.utf16.count, length: 0)
        textView.setSelectedRange(originalPrimary, affinity: .upstream, stillSelecting: false)
        textView.multiExtras = [NSRange(location: pair, length: 0)]

        harness.event { textView.deleteBackward(nil) }
        #expect(textView.string == expected)
        #expect(carets(textView) == [pair - 1, expected.utf16.count])
        #expect(textView.multiSelections.map { $0.isPrimary } == [false, true])
        #expect(textView.selectionAffinity == .upstream)
        textView.undoManager?.undo()
        #expect(textView.string == original)
        #expect(carets(textView) == [pair, originalPrimary.location])
        #expect(textView.multiSelections.map { $0.isPrimary } == [false, true])
    }

    @Test func rawBeginRunDeletionRestoresTextAndExactSelection() throws {
        let original = "``` ```"
        let harness = NativeEditorHarness(text: original)
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.setSelectedRange(NSRange(location: 2, length: 0))
        harness.event { textView.deleteBackward(nil) }

        #expect(textView.string == (original as NSString).replacingCharacters(in: NSRange(location: 1, length: 2), with: ""))
        #expect(textView.selectedRange() == NSRange(location: 1, length: 0))
        textView.undoManager?.undo()
        #expect(textView.string == original)
        #expect(textView.selectedRange() == NSRange(location: 2, length: 0))
    }

    @Test func declinedRawSelectionFallsBackToLiteralNotLegacyWrap() async throws {
        let original = "before `code` after"
        let selection = NSRange(location: 8, length: 4)
        let harness = NativeEditorHarness(text: original)
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.setSelectedRange(selection)

        try type("`", harness)
        #expect(textView.string == (original as NSString).replacingCharacters(in: selection, with: "`"))
        try await settle(textView, selection: NSRange(location: 9, length: 0), canUndo: true)
        #expect(textView.selectedRange() == NSRange(location: 9, length: 0))
        textView.undoManager?.undo()
        try await settle(textView, selection: selection, canUndo: false)
        #expect(textView.string == original)
        #expect(textView.selectedRange() == selection)
    }

    @Test func emptyStarAndUnderscoreRemainLiteral() throws {
        let harness = NativeEditorHarness(text: "")
        defer { harness.teardown() }
        let textView = try harness.focus()
        try type("*", keyCode: 28, harness)
        #expect(textView.string == "*")
        #expect(textView.selectedRange() == NSRange(location: 1, length: 0))
        try type("_", keyCode: 36, harness)
        #expect(textView.string == "*_")
        #expect(textView.selectedRange() == NSRange(location: 2, length: 0))
    }

    @Test func literalBacktickOutsideKeyboardContextStillUsesNativeInsertion() async throws {
        let harness = NativeEditorHarness(text: "hello")
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.setSelectedRange(NSRange(location: 1, length: 3))
        harness.event {
            textView.insertText("`", replacementRange: NSRange(location: 1, length: 3))
        }
        try await settle(textView, selection: NSRange(location: 2, length: 0), canUndo: true)
        #expect(textView.string == "h`o")
        #expect(textView.selectedRange() == NSRange(location: 2, length: 0))
        textView.undoManager?.undo()
        try await settle(textView, selection: NSRange(location: 1, length: 3), canUndo: false)
        #expect(textView.string == "hello")
        #expect(textView.selectedRange() == NSRange(location: 1, length: 3))
    }

    @Test func multiMarkedTextGuardPreservesLiteralPolicy() async throws {
        let harness = NativeEditorHarness(text: "one\ntwo")
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.setSelectedRange(NSRange(location: 3, length: 0))
        textView.multiExtras = [NSRange(location: 7, length: 0)]
        harness.event {
            textView.setMarkedText("あ", selectedRange: NSRange(location: 1, length: 0), replacementRange: textView.selectedRange())
        }
        let before = textView.string
        try #require(textView.hasMarkedText())
        #expect(!textView.performBacktick { _ in
            Issue.record("Must dispatch a marked text composition to AppKit")
            return nil
        })
        #expect(textView.string == before)
        #expect(textView.hasMarkedText())
        try await settle(textView, canUndo: false)
        #expect(textView.undoManager?.canUndo == false)
    }

    @Test func oneHundredMixedNativeLinesRoundTripEveryRangeInOneUndo() throws {
        var originals = (0..<100).map { "item \($0)" }
        // The terminal pair caret is after this space, at EOF. Every other
        // caret follows ASCII word text and therefore stays literal by the
        // exact pair-boundary guard.
        originals[99] += " "
        let original = originals.joined(separator: "\n")
        let harness = NativeEditorHarness(text: original)
        defer { harness.teardown() }
        let textView = try harness.focus()
        var offset = 0
        var originalCarets: [Int] = []
        for line in originals {
            originalCarets.append(offset + line.utf16.count)
            offset += line.utf16.count + 1
        }
        let state = EditorState(text: original, selections: originalCarets.map { $0..<$0 }, primaryIndex: 0)
        let expected = try #require(MarkdownEditing.typeBacktick(in: state)).applied(to: state)
        #expect(expected.text == (originals.dropLast().map { $0 + "`" } + [originals[99] + "``"]).joined(separator: "\n"))
        let expectedCarets = expected.selections.map(\.lowerBound).sorted()
        textView.setSelectedRange(NSRange(location: originalCarets[0], length: 0), affinity: .downstream, stillSelecting: false)
        textView.multiExtras = originalCarets.dropFirst().map { NSRange(location: $0, length: 0) }
        let affinity = textView.selectionAffinity

        try type("`", harness)
        #expect(textView.string == expected.text)
        #expect(carets(textView) == expectedCarets)
        #expect(textView.multiSelections.count == 100)
        #expect(textView.selectionAffinity == affinity)

        textView.undoManager?.undo()
        #expect(textView.string == original)
        #expect(carets(textView) == originalCarets)
        #expect(textView.multiSelections.count == 100)
        #expect(textView.selectionAffinity == affinity)
        textView.undoManager?.redo()
        #expect(textView.string == expected.text)
        #expect(carets(textView) == expectedCarets)
        #expect(textView.multiSelections.count == 100)
    }

    @Test func oneHundredCurrentRawBeginningsDeleteInOneUndo() throws {
        let original = (0..<100).map { "pair \($0) ``," }.joined(separator: "\n\n")
        let expected = (0..<100).map { "pair \($0) ," }.joined(separator: "\n\n")
        let harness = NativeEditorHarness(text: original)
        defer { harness.teardown() }
        let textView = try harness.focus()
        let ns = original as NSString
        var originalCarets: [Int] = []
        for line in original.components(separatedBy: "\n") where line.hasSuffix("``,") {
            originalCarets.append(ns.range(of: line).location + (line as NSString).length - 2)
        }
        textView.setSelectedRange(NSRange(location: originalCarets[0], length: 0))
        textView.multiExtras = originalCarets.dropFirst().map { NSRange(location: $0, length: 0) }
        let expectedCarets = originalCarets.enumerated().map { $0.element - 1 - $0.offset * 2 }

        harness.event { textView.deleteBackward(nil) }
        #expect(textView.string == expected)
        #expect(carets(textView) == expectedCarets)
        #expect(textView.multiSelections.count == 100)
        textView.undoManager?.undo()
        #expect(textView.string == original)
        #expect(carets(textView) == originalCarets)
        #expect(textView.multiSelections.count == 100)
    }

    @Test func mixedRawLiteralAndPairIsOneNativeUndo() throws {
        let original = "raw `code` and plain "
        let harness = NativeEditorHarness(text: original)
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.setSelectedRange(NSRange(location: 5, length: 4))
        textView.multiExtras = [NSRange(location: (original as NSString).length, length: 0)]

        try type("`", harness)
        #expect(textView.string == "raw ``` and plain ``")
        #expect(carets(textView) == [6, 19])
        textView.undoManager?.undo()
        #expect(textView.string == original)
        #expect(textView.multiSelections.map(\.range) == [
            NSRange(location: 5, length: 4),
            NSRange(location: (original as NSString).length, length: 0),
        ])
    }
}
#endif
