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

    private func coreState(_ textView: NativeEditorTextView) -> EditorState {
        let snapshot = textView.multiSelectionSnapshot
        return EditorState(
            text: textView.string,
            selections: snapshot.selections.map { $0.range.location..<NSMaxRange($0.range) },
            primaryIndex: snapshot.selections.firstIndex(where: \.isPrimary) ?? 0
        )
    }

    private func carets(_ textView: NativeEditorTextView) -> [Int] {
        textView.multiSelections.map { $0.range.location }.sorted()
    }

    private func makeHarness(text: String) -> NativeEditorHarness {
        NativeEditorHarness(text: text, debugManagedInputHistory: true)
    }

    @Test func selectionWrapPreservesSourceSelectionAffinityAndUndo() async throws {
        let harness = makeHarness(text: "before _word_ after")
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
        textView.undoManager?.undo()
        #expect(textView.string == "before _word_ after")
        #expect(textView.selectedRange() == original)
        #expect(textView.selectionAffinity == affinity)
        textView.undoManager?.redo()
        #expect(textView.string == "before `_word_` after")
        #expect(textView.selectedRange() == NSRange(location: 8, length: 6))
        #expect(textView.selectionAffinity == affinity)
        try await harness.waitForBinding { $0.text == textView.string }
    }

    @Test func pairedInsertThenDeleteEachUseOneUndo() async throws {
        let harness = makeHarness(text: " ")
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.setSelectedRange(NSRange(location: 1, length: 0))
        let affinity = textView.selectionAffinity

        try type("`", harness)
        #expect(textView.string == " ``")
        #expect(textView.selectedRange() == NSRange(location: 2, length: 0))
        #expect(textView.undoManager?.canUndo == true)
        try type("`", harness) // Outside-raw closer: selection only, no new undo step.
        #expect(textView.undoManager?.canUndo == true)
        #expect(textView.string == " ``")
        #expect(textView.selectedRange() == NSRange(location: 3, length: 0))
        textView.undoManager?.undo()
        #expect(textView.undoManager?.canUndo == false)
        #expect(textView.string == " ")
        #expect(textView.selectedRange() == NSRange(location: 1, length: 0))
        #expect(textView.selectionAffinity == affinity)
        textView.undoManager?.redo()
        #expect(textView.undoManager?.canUndo == true)
        #expect(textView.string == " ``")
        #expect(textView.selectedRange() == NSRange(location: 2, length: 0))

        #expect(textView.selectionAffinity == affinity)
        #expect(textView.selectedRanges.map(\.rangeValue) == [NSRange(location: 2, length: 0)])
        textView.undoManager?.undo()
        #expect(textView.string == " ")
        #expect(textView.selectedRange() == NSRange(location: 1, length: 0))
        #expect(textView.selectionAffinity == affinity)
        #expect(textView.selectedRanges.map(\.rangeValue) == [NSRange(location: 1, length: 0)])
        #expect(textView.undoManager?.canUndo == false)

        // Return to the paired caret before exercising paired Backspace.
        textView.undoManager?.redo()
        #expect(textView.string == " ``")
        #expect(textView.selectedRange() == NSRange(location: 2, length: 0))
        #expect(textView.selectionAffinity == affinity)
        #expect(textView.selectedRanges.map(\.rangeValue) == [NSRange(location: 2, length: 0)])
        #expect(textView.undoManager?.canUndo == true)

        harness.event { textView.deleteBackward(nil) }
        #expect(textView.string == " ")
        #expect(textView.undoManager?.canUndo == true)
        #expect(textView.selectedRange() == NSRange(location: 1, length: 0))
        textView.undoManager?.undo()
        // Deletion and insertion have distinct undo registrations. The first
        // Undo restores the pair while leaving the original insertion undoable.
        #expect(textView.undoManager?.canUndo == true)
        #expect(textView.string == " ``")
        #expect(textView.selectedRange() == NSRange(location: 2, length: 0))
        #expect(textView.selectionAffinity == affinity)
        #expect(textView.selectedRanges.map(\.rangeValue) == [NSRange(location: 2, length: 0)])
        textView.undoManager?.undo()
        #expect(textView.undoManager?.canUndo == false)
        #expect(textView.string == " ")
        #expect(textView.selectedRange() == NSRange(location: 1, length: 0))
        #expect(textView.selectionAffinity == affinity)
        #expect(textView.selectedRanges.map(\.rangeValue) == [NSRange(location: 1, length: 0)])
    }

    @Test func codeBlockBoundariesStayLiteralThroughNativeInputAndUndo() async throws {
        for (original, range) in [
            ("```\n \n```", 4..<4), ("    code", 4..<4), ("~~~\ncode\n", 9..<9),
            // The trailing newline is part of an unclosed fence's raw scope.
            ("```\ncode\n\n", 9..<10),
        ] {
            let harness = makeHarness(text: original)
            let textView = try harness.focus()
            textView.setSelectedRange(
                NSRange(location: range.lowerBound, length: range.count),
                affinity: .upstream,
                stillSelecting: false
            )

            try type("`", harness)
            let expected = (original as NSString).replacingCharacters(
                in: NSRange(location: range.lowerBound, length: range.count), with: "`"
            )
            #expect(textView.string == expected, "Input: \(original.debugDescription)")
            #expect(textView.selectedRange() == NSRange(location: range.lowerBound + 1, length: 0), "Input: \(original.debugDescription)")
            #expect(textView.undoManager?.canUndo == true)
            textView.undoManager?.undo()
            #expect(textView.undoManager?.canUndo == false)
            #expect(textView.string == original, "Input: \(original.debugDescription)")
            #expect(textView.selectedRange() == NSRange(location: range.lowerBound, length: range.count), "Input: \(original.debugDescription)")
            #expect(textView.selectionAffinity == .upstream)
            textView.undoManager?.redo()
            #expect(textView.string == expected, "Input: \(original.debugDescription)")
            #expect(textView.selectedRange() == NSRange(location: range.lowerBound + 1, length: 0), "Input: \(original.debugDescription)")
            #expect(textView.selectionAffinity == .upstream, "Input: \(original.debugDescription)")
            harness.teardown()
        }

        let original = "```\ncode\n``"
        let harness = makeHarness(text: original)
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.setSelectedRange(NSRange(location: original.utf16.count, length: 0))
        harness.event { textView.deleteBackward(nil) }
        #expect(textView.string == "```\ncode\n`")
        #expect(textView.selectedRange() == NSRange(location: original.utf16.count - 1, length: 0))
        #expect(textView.undoManager?.canUndo == true)
        textView.undoManager?.undo()
        #expect(textView.undoManager?.canUndo == false)
        #expect(textView.string == original)
        #expect(textView.selectedRange() == NSRange(location: original.utf16.count, length: 0))
    }

    @Test func allNonemptyNativeRangesStayNativeThroughOneUndo() throws {
        let original = "foo bar foo"
        let harness = makeHarness(text: original)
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
        #expect(textView.string == "`foo` bar `foo`")
        #expect(textView.selectedRanges.map(\.rangeValue) == expectedRanges)
        #expect(textView.multiSelections.map(\.isPrimary) == [true, false])
        #expect(textView.multiExtras.isEmpty)
        textView.undoManager?.undo()
        #expect(textView.string == original)
        #expect(textView.selectedRanges.map(\.rangeValue) == ranges)
        #expect(textView.multiSelections.map(\.isPrimary) == [true, false])
        #expect(textView.multiSelectionSnapshot.usesNativeRanges)
        #expect(textView.selectionAffinity == .downstream)
        textView.undoManager?.redo()
        #expect(textView.string == "`foo` bar `foo`")
        #expect(textView.selectedRanges.map(\.rangeValue) == expectedRanges)
        #expect(textView.multiSelections.map(\.isPrimary) == [true, false])
        #expect(textView.multiSelectionSnapshot.usesNativeRanges)
        #expect(textView.selectionAffinity == .downstream)
    }

    @Test func acquiredCloserSkipAndRawBeginDeleteUseCurrentSource() async throws {
        let original = "before ``code`` after"
        let harness = makeHarness(text: original)
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.setSelectedRange(NSRange(location: 14, length: 0))

        try type("`", harness)
        #expect(textView.string == original)
        #expect(textView.selectedRange() == NSRange(location: 15, length: 0))
        #expect(textView.undoManager?.canUndo == false)

        // Reconstruct the decision independently between the two raw-begin
        // scalars; no paired-caret history connects this to the closing skip.
        textView.setSelectedRange(NSRange(location: 8, length: 0))
        harness.event { textView.deleteBackward(nil) }
        #expect(textView.string == "before code`` after")
        #expect(textView.selectedRange() == NSRange(location: 7, length: 0))
        #expect(textView.undoManager?.canUndo == true)
        textView.undoManager?.undo()
        #expect(textView.undoManager?.canUndo == false)
        #expect(textView.string == original)
        #expect(textView.selectedRange() == NSRange(location: 8, length: 0))
    }

    @Test func twoAcquiredClosersSkipTogetherWithoutAnUndoEntry() async throws {
        let original = " `` ``\n `` ``"
        let harness = makeHarness(text: original)
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.setSelectedRange(NSRange(location: 2, length: 0), affinity: .upstream, stillSelecting: false)
        textView.multiExtras = [NSRange(location: 8, length: 0)]
        let affinity = textView.selectionAffinity
        let before = textView.undoManager?.canUndo

        try type("`", harness)
        #expect(textView.string == original)
        #expect(textView.selectedRange() == NSRange(location: 3, length: 0))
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
        let harness = makeHarness(text: original)
        defer { harness.teardown() }
        let textView = try harness.focus()
        let outsideRun = (original as NSString).length - 1
        textView.setSelectedRange(NSRange(location: 3, length: 0))
        textView.multiExtras = [NSRange(location: outsideRun, length: 0)]

        try type("`", harness)
        #expect(textView.string == original)
        #expect(textView.selectedRange() == NSRange(location: 4, length: 0))
        #expect(carets(textView) == [4, outsideRun + 1])
        #expect(textView.undoManager?.canUndo == false)
    }

    @Test func allNonemptyWrapsRetainHistoricalPrimaryAndAffinityThroughUndo() throws {
        let original = "one two three"
        let harness = makeHarness(text: original)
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
        #expect(!textView.multiSelectionSnapshot.usesNativeRanges)
        #expect(textView.selectionAffinity == .upstream)

        textView.undoManager?.undo()
        #expect(textView.string == original)
        #expect(textView.selectedRange() == originalPrimary)
        #expect(textView.multiSelections.map { $0.isPrimary } == [false, true])
        #expect(!textView.multiSelectionSnapshot.usesNativeRanges)
        #expect(textView.selectionAffinity == .upstream)
        textView.undoManager?.redo()
        #expect(textView.string == "`one` two `three`")
        #expect(textView.selectedRange() == wrappedPrimary)
        #expect(textView.multiSelections.map { $0.isPrimary } == [false, true])
        #expect(!textView.multiSelectionSnapshot.usesNativeRanges)
        #expect(textView.selectionAffinity == .upstream)
    }

    @Test func mixedPairAndUnicodeLiteralBackspaceUsesOneUndo() throws {
        let original = "pair `` and 👨‍👩‍👧‍👦e\u{301}"
        let expected = "pair  and 👨‍👩‍👧‍👦"
        let harness = makeHarness(text: original)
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
        let harness = makeHarness(text: original)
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
        let harness = makeHarness(text: original)
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.setSelectedRange(selection, affinity: .upstream, stillSelecting: false)

        try type("`", harness)
        #expect(textView.string == (original as NSString).replacingCharacters(in: selection, with: "`"))
        #expect(textView.selectedRange() == NSRange(location: 9, length: 0))
        #expect(textView.undoManager?.canUndo == true)
        textView.undoManager?.undo()
        #expect(textView.undoManager?.canUndo == false)
        #expect(textView.string == original)
        #expect(textView.selectedRange() == selection)
        #expect(textView.selectionAffinity == .upstream)
        textView.undoManager?.redo()
        #expect(textView.string == (original as NSString).replacingCharacters(in: selection, with: "`"))
        #expect(textView.selectedRange() == NSRange(location: 9, length: 0))
        #expect(textView.selectionAffinity == .upstream)
    }

    @Test func emptyStarAndUnderscoreRemainLiteral() throws {
        let harness = makeHarness(text: "")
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
        let harness = makeHarness(text: "hello")
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.setSelectedRange(NSRange(location: 1, length: 3), affinity: .upstream, stillSelecting: false)
        let affinity = textView.selectionAffinity
        #expect(affinity == .upstream)
        harness.event {
            textView.insertText("`", replacementRange: NSRange(location: 1, length: 3))
        }
        #expect(textView.selectedRange() == NSRange(location: 2, length: 0))
        #expect(textView.undoManager?.canUndo == true)
        #expect(textView.string == "h`o")
        #expect(textView.selectedRange() == NSRange(location: 2, length: 0))
        #expect(textView.selectionAffinity == affinity)
        textView.undoManager?.undo()
        #expect(textView.undoManager?.canUndo == false)
        #expect(textView.string == "hello")
        #expect(textView.selectedRange() == NSRange(location: 1, length: 3))
        #expect(textView.selectionAffinity == affinity)
        textView.undoManager?.redo()
        #expect(textView.undoManager?.canRedo == false)
        #expect(textView.string == "h`o")
        #expect(textView.selectedRange() == NSRange(location: 2, length: 0))
        #expect(textView.selectionAffinity == affinity)
    }

    @Test func refusedNativeLiteralKeepsExactSnapshotAndHistory() async throws {
        let harness = makeHarness(text: "`x`")
        defer { harness.teardown() }
        let textView = try harness.focus()
        harness.coordinator.acceptsNativeBacktickForTesting = false
        for affinity in [NSSelectionAffinity.downstream, .upstream] {
            textView.setSelectedRange(NSRange(location: 1, length: 1), affinity: affinity, stillSelecting: false)
            let before = try #require(harness.undoRegistrationCount)
            try type("`", harness)
            #expect(textView.string == "`x`")
            #expect(textView.selectedRange() == NSRange(location: 1, length: 1))
            #expect(textView.selectionAffinity == affinity)
            #expect(harness.undoRegistrationCount == before)
            #expect(textView.undoManager?.canUndo == false)
        }
        #expect(harness.coordinator.nativeLiteralDelegateCallCount == 2)
    }

    @Test func acceptedSameSourceLiteralKeepsNativeSelectionUndo() async throws {
        let harness = makeHarness(text: "`x`")
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.setSelectedRange(NSRange(location: 0, length: 1), affinity: .upstream, stillSelecting: false)
        let before = try #require(harness.undoRegistrationCount)

        try type("`", harness)

        #expect(textView.string == "`x`")
        #expect(textView.selectedRange() == NSRange(location: 1, length: 0))
        #expect(textView.selectionAffinity == .upstream)
        #expect(harness.coordinator.nativeLiteralDelegateCallCount == 1)
        let accepted = try #require(harness.undoRegistrationCount)
        #expect(accepted > before)
        #expect(textView.undoManager?.canUndo == true)

        textView.undoManager?.undo()
        #expect(textView.string == "`x`")
        #expect(textView.selectedRange() == NSRange(location: 0, length: 1))
        #expect(textView.selectionAffinity == .upstream)

        textView.undoManager?.redo()
        #expect(textView.string == "`x`")
        #expect(textView.selectedRange() == NSRange(location: 1, length: 0))
        #expect(textView.selectionAffinity == .upstream)
    }

    @Test func multiMarkedTextGuardPreservesLiteralPolicy() async throws {
        let harness = makeHarness(text: "one\ntwo")
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.setSelectedRange(NSRange(location: 3, length: 0))
        textView.multiExtras = [NSRange(location: 7, length: 0)]
        harness.event { textView.setMarkedText("あ", selectedRange: NSRange(location: 1, length: 0), replacementRange: textView.selectedRange()) }
        let before = textView.string
        try #require(textView.hasMarkedText())
        // Native marked-text composition may own an Undo entry. The declined
        // policy call must neither remove that entry nor add another history.
        let canUndoBeforeDeclinedKey = textView.undoManager?.canUndo
        let registrationCountBeforeDeclinedKey = try #require(harness.undoRegistrationCount)
        harness.event {
            #expect(!textView.performBacktick { _ in
                Issue.record("Must dispatch a marked text composition to AppKit")
                return nil
            })
        }
        #expect(textView.string == before)
        #expect(textView.hasMarkedText())
        #expect(harness.undoRegistrationCount == registrationCountBeforeDeclinedKey)
        #expect(textView.undoManager?.canUndo == canUndoBeforeDeclinedKey)
    }

    @Test func markedPrimaryAndSemanticExtraUseOneCompleteBacktickSnapshot() async throws {
        let harness = makeHarness(text: "one two ")
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.setSelectedRange(NSRange(location: 8, length: 0), affinity: .upstream, stillSelecting: false)
        harness.event {
            textView.setMarkedText(
                "👋🏽",
                selectedRange: NSRange(location: 4, length: 0),
                replacementRange: NSRange(location: 8, length: 0)
            )
        }
        try #require(textView.hasMarkedText())
        // setMarkedText deliberately collapses extras in its generic path.
        // Reintroduce this disjoint semantic co-selection to exercise the
        // bounded ordinary-key route, not a general marked-text redesign.
        let extra = NSRange(location: 0, length: 3)
        textView.multiExtras = [extra]
        let before = textView.multiSelectionSnapshot
        let original = textView.string
        let registrations = try #require(harness.undoRegistrationCount)
        #expect(original == "one two 👋🏽")
        #expect(textView.selectedRange() == NSRange(location: 12, length: 0))
        #expect(before.selections.map { [$0.range.location, $0.range.length, $0.isPrimary ? 1 : 0] } == [
            [0, 3, 0], [12, 0, 1],
        ])
        #expect(!before.usesNativeRanges)

        try type("`", harness)
        let expected = "`one` two 👋🏽``"
        let wrappedExtra = NSRange(location: 1, length: 3)
        let pairedPrimary = NSRange(location: 15, length: 0)
        #expect(textView.string == expected)
        #expect(!textView.hasMarkedText())
        #expect(textView.selectedRange() == pairedPrimary)
        #expect(textView.multiSelections.map { [$0.range.location, $0.range.length, $0.isPrimary ? 1 : 0] } == [
            [1, 3, 0], [15, 0, 1],
        ])
        #expect(textView.multiExtras == [wrappedExtra])
        #expect(textView.selectionAffinity == before.affinity)
        #expect(!textView.multiSelectionSnapshot.usesNativeRanges)
        let afterType = try #require(harness.undoRegistrationCount)
        #expect(afterType == registrations + 1)

        textView.undoManager?.undo()
        #expect(textView.string == original)
        #expect(textView.selectedRange() == NSRange(location: 12, length: 0))
        #expect(textView.multiSelections.map { [$0.range.location, $0.range.length, $0.isPrimary ? 1 : 0] } == [
            [0, 3, 0], [12, 0, 1],
        ])
        #expect(textView.multiExtras == [extra])
        #expect(textView.selectionAffinity == before.affinity)
        #expect(!textView.multiSelectionSnapshot.usesNativeRanges)
        #expect(harness.undoRegistrationCount == afterType + 1)

        textView.undoManager?.redo()
        #expect(textView.string == expected)
        #expect(textView.selectedRange() == pairedPrimary)
        #expect(textView.multiSelections.map { [$0.range.location, $0.range.length, $0.isPrimary ? 1 : 0] } == [
            [1, 3, 0], [15, 0, 1],
        ])
        #expect(textView.multiExtras == [wrappedExtra])
        #expect(textView.selectionAffinity == before.affinity)
        #expect(!textView.multiSelectionSnapshot.usesNativeRanges)
        #expect(harness.undoRegistrationCount == afterType + 2)
    }

    @Test func declinedMarkedBacktickIsConsumedWithoutCompositionOrHistoryMutation() async throws {
        let harness = makeHarness(text: "one two ")
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.setSelectedRange(NSRange(location: 8, length: 0))
        harness.event {
            textView.setMarkedText("あ", selectedRange: NSRange(location: 1, length: 0), replacementRange: textView.selectedRange())
        }
        textView.multiExtras = [NSRange(location: 0, length: 3)]
        harness.coordinator.acceptsNativeBacktickForTesting = false
        let registrations = try #require(harness.undoRegistrationCount)
        let before = textView.multiSelectionSnapshot
        let source = textView.string
        let markedRange = textView.markedRange()
        let proposals = harness.coordinator.nativeLiteralDelegateCallCount

        try type("`", harness)

        #expect(textView.string == source, "A veto consumes its owned event without unmarking, writing, or falling through")
        #expect(textView.hasMarkedText())
        #expect(textView.markedRange() == markedRange)
        #expect(textView.multiSelectionSnapshotsEqual(textView.multiSelectionSnapshot, before))
        #expect(harness.undoRegistrationCount == registrations)
        #expect(harness.coordinator.nativeLiteralDelegateCallCount > proposals)
        #expect(!textView.multiApplying)
        #expect(textView.markedKeyboardBacktickEvent == nil)
    }

    @Test func markedVectorBacktickMovesAllMarkersWithoutDoingNativeTextWork() async throws {
        let harness = makeHarness(text: "`a``b`")
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.setSelectedRange(NSRange(location: 4, length: 0))
        harness.event {
            textView.setMarkedText(
                "`", selectedRange: NSRange(location: 1, length: 0),
                replacementRange: NSRange(location: 3, length: 0)
            )
        }
        try #require(textView.hasMarkedText())
        try #require(textView.selectedRange() == NSRange(location: 4, length: 0))
        textView.multiExtras = [NSRange(location: 2, length: 0)]
        let coreInput = coreState(textView)
        let edit = try #require(MarkdownEditing.typeBacktick(in: coreInput))
        let expected = edit.applied(to: coreInput)
        #expect(coreInput.text == "`a```b`")
        #expect(coreInput.selections == [2..<2, 4..<4])
        #expect(coreInput.primaryIndex == 1)
        #expect(edit.spans.count == 2)
        #expect(edit.spans.allSatisfy { $0.range.isEmpty && $0.replacement.isEmpty })
        #expect(expected.text == "`a```b`")
        #expect(expected.selections == [3..<3, 5..<5])
        #expect(expected.primaryIndex == 1)
        let registrations = try #require(harness.undoRegistrationCount)
        let proposals = harness.coordinator.nativeLiteralDelegateCallCount
        let markers = textView.debugBacktickOneTickNoOpMarkerCount
        let real = textView.debugBacktickOneTickLiteralProposalCount

        try type("`", harness)

        #expect(textView.string == expected.text)
        #expect(textView.selectedRange() == NSRange(location: 5, length: 0))
        #expect(textView.multiExtras == [NSRange(location: 3, length: 0)])
        #expect(!textView.hasMarkedText())
        #expect(harness.undoRegistrationCount == registrations)
        #expect(harness.coordinator.nativeLiteralDelegateCallCount == proposals)
        #expect(textView.debugBacktickOneTickNoOpMarkerCount == markers + 2)
        #expect(textView.debugBacktickOneTickLiteralProposalCount == real)
    }

    @Test func mixedMarkedSpansUseRealDelegateProposalsAndPreserveMarkerDestinations() async throws {
        let harness = makeHarness(text: "`one` x")
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.setSelectedRange(NSRange(location: 4, length: 0))
        harness.event {
            textView.setMarkedText(
                "`", selectedRange: NSRange(location: 1, length: 0),
                replacementRange: NSRange(location: 4, length: 0)
            )
        }
        try #require(textView.hasMarkedText())
        try #require(textView.selectedRange() == NSRange(location: 5, length: 0))
        textView.multiExtras = [NSRange(location: 7, length: 1)]
        let before = textView.multiSelectionSnapshot
        let source = textView.string
        let coreInput = coreState(textView)
        let edit = try #require(MarkdownEditing.typeBacktick(in: coreInput))
        let expected = edit.applied(to: coreInput)
        #expect(textView.string == "`one`` x")
        #expect(coreInput.selections == [5..<5, 7..<8])
        #expect(coreInput.primaryIndex == 0)
        #expect(edit.spans.count == 3)
        #expect(edit.spans.contains { $0.range == 6..<6 && $0.replacement.isEmpty })
        #expect(edit.spans.contains { $0.range == 7..<7 && $0.replacement == "`" })
        #expect(edit.spans.contains { $0.range == 8..<8 && $0.replacement == "`" })
        #expect(expected.text == "`one`` `x`")
        #expect(expected.selections == [6..<6, 8..<9])
        #expect(expected.primaryIndex == 0)
        let registrations = try #require(harness.undoRegistrationCount)
        let proposals = harness.coordinator.nativeLiteralDelegateCallCount
        let markers = textView.debugBacktickOneTickNoOpMarkerCount
        let real = textView.debugBacktickOneTickLiteralProposalCount

        try type("`", harness)

        #expect(textView.string == expected.text)
        #expect(textView.selectedRange() == NSRange(location: 6, length: 0))
        #expect(textView.multiExtras == [NSRange(location: 8, length: 1)])
        #expect(!textView.hasMarkedText())
        #expect(!textView.multiApplying)
        #expect(textView.multiSelectionSnapshot.affinity == before.affinity)
        #expect(textView.debugBacktickOneTickNoOpMarkerCount == markers + 1)
        #expect(textView.debugBacktickOneTickLiteralProposalCount == real + 2)
        #expect(harness.coordinator.nativeLiteralDelegateCallCount == proposals + 2)
        #expect(harness.undoRegistrationCount == registrations + 1)
        let typed = textView.string
        textView.undoManager?.undo()
        #expect(textView.string == source)
        #expect(typed == expected.text)
        textView.undoManager?.redo()
        #expect(textView.string == typed)
        #expect(textView.selectedRange() == NSRange(location: 6, length: 0))
        #expect(textView.multiExtras == [NSRange(location: 8, length: 1)])
        #expect(textView.markedKeyboardBacktickEvent == nil)
        #expect(!textView.multiApplying)
    }

    @Test(arguments: [0, 1]) func adjacentCaretSkipAndLiteralCollisionUsesOneNativeProposal(_ primaryIndex: Int) async throws {
        let harness = makeHarness(text: "x ``y")
        defer { harness.teardown() }
        let textView = try harness.focus()
        let primary = primaryIndex == 0 ? 3 : 4
        textView.setSelectedRange(NSRange(location: primary, length: 0))
        textView.multiExtras = [NSRange(location: primaryIndex == 0 ? 4 : 3, length: 0)]
        let before = textView.multiSelectionSnapshot
        let core = coreState(textView)
        #expect(core.selections == [3..<3, 4..<4])
        #expect(core.primaryIndex == primaryIndex)
        let edit = try #require(MarkdownEditing.typeBacktick(in: core))
        #expect(edit.spans == [TextEdit.Span(range: 4..<4, replacement: "`")])
        #expect(edit.selections == [4..<4, 5..<5])
        #expect(edit.primaryIndex == primaryIndex)
        let proposals = harness.coordinator.nativeLiteralDelegateCallCount
        let registrations = try #require(harness.undoRegistrationCount)
        let expectedPrimary = NSRange(location: primaryIndex == 0 ? 4 : 5, length: 0)
        let expectedExtra = NSRange(location: primaryIndex == 0 ? 5 : 4, length: 0)
        let assertForward = {
            #expect(textView.string == "x ```y")
            #expect(carets(textView) == [4, 5])
            #expect(textView.selectedRange() == expectedPrimary)
            #expect(textView.multiExtras == [expectedExtra])
            #expect(textView.multiSelections.filter(\.isPrimary).map(\.range) == [expectedPrimary])
        }

        try type("`", harness)
        assertForward()
        #expect(harness.coordinator.nativeLiteralDelegateCallCount == proposals + 1)
        #expect(textView.debugBacktickOneTickLiteralProposalCount == 0)
        #expect(harness.undoRegistrationCount == registrations + 1)

        textView.undoManager?.undo()
        #expect(textView.string == "x ``y")
        #expect(textView.multiSelectionSnapshotsEqual(textView.multiSelectionSnapshot, before))
        textView.undoManager?.redo()
        assertForward()

        // Keep both original primary cases and add the three real-input
        // collision (including a third ordinary wrap) under one selector.
        for primary in 0..<2 {
            try await unchangedRawLiteralRetainsItsRealProposalAndInverse(primary)
        }
        for primary in 0..<3 {
            try await rawSkipAndOrdinaryWrapRetainEveryProposalAndInverse(primary)
        }
    }

    @Test(arguments: [0, 1]) func skipBesideNonemptyRangeRetainsBothWrapProposals(_ primaryIndex: Int) async throws {
        let harness = makeHarness(text: "x ``y")
        defer { harness.teardown() }
        let textView = try harness.focus()
        let selected = NSRange(location: 4, length: 1)
        let caret = NSRange(location: 3, length: 0)
        textView.setSelectedRange(primaryIndex == 0 ? caret : selected)
        textView.multiExtras = [primaryIndex == 0 ? selected : caret]
        let before = textView.multiSelectionSnapshot
        let core = coreState(textView)
        #expect(core.selections == [3..<3, 4..<5])
        #expect(core.primaryIndex == primaryIndex)
        let edit = try #require(MarkdownEditing.typeBacktick(in: core))
        #expect(edit.spans == [
            TextEdit.Span(range: 4..<4, replacement: "`"),
            TextEdit.Span(range: 5..<5, replacement: "`"),
        ])
        #expect(edit.selections == [4..<4, 5..<6])
        #expect(edit.primaryIndex == primaryIndex)
        let proposals = harness.coordinator.nativeLiteralDelegateCallCount
        let registrations = try #require(harness.undoRegistrationCount)
        let expectedPrimary = primaryIndex == 0
            ? NSRange(location: 4, length: 0) : NSRange(location: 5, length: 1)
        let expectedExtra = primaryIndex == 0
            ? NSRange(location: 5, length: 1) : NSRange(location: 4, length: 0)
        let assertForward = {
            #expect(textView.string == "x ```y`")
            #expect(textView.selectedRange() == expectedPrimary)
            #expect(textView.multiExtras == [expectedExtra])
            #expect(textView.multiSelections.map {
                [$0.range.location, $0.range.length, $0.isPrimary ? 1 : 0]
            } == (primaryIndex == 0 ? [[4, 0, 1], [5, 1, 0]] : [[4, 0, 0], [5, 1, 1]]))
        }

        try type("`", harness)
        assertForward()
        #expect(harness.coordinator.nativeLiteralDelegateCallCount == proposals + 2)
        #expect(harness.undoRegistrationCount == registrations + 1)

        textView.undoManager?.undo()
        #expect(textView.string == "x ``y")
        #expect(textView.multiSelectionSnapshotsEqual(textView.multiSelectionSnapshot, before))
        textView.undoManager?.redo()
        assertForward()
    }

    private func unchangedRawLiteralRetainsItsRealProposalAndInverse(_ primaryIndex: Int) async throws {
        let original = "``a``"
        let harness = makeHarness(text: original)
        defer { harness.teardown() }
        let textView = try harness.focus()
        let caret = NSRange(location: 3, length: 0)
        let rawLiteral = NSRange(location: 4, length: 1)
        let ranges = [caret, rawLiteral]
        textView.setSelectedRange(ranges[primaryIndex])
        textView.multiExtras = [ranges[1 - primaryIndex]]
        let before = textView.multiSelectionSnapshot
        let core = coreState(textView)
        #expect(core == EditorState(text: original, selections: [3..<3, 4..<5], primaryIndex: primaryIndex))
        let edit = try #require(MarkdownEditing.typeBacktick(in: core))
        #expect(edit.spans == [TextEdit.Span(range: 4..<5, replacement: "`")])
        let expected = [NSRange(location: 4, length: 0), NSRange(location: 5, length: 0)]
        let forward = EditorState(
            text: original, selections: [4..<4, 5..<5], primaryIndex: primaryIndex
        )
        #expect(edit.applied(to: core) == forward)
        #expect(edit.inverse(from: core).applied(to: forward) == core)
        let proposals = harness.coordinator.nativeLiteralDelegateCallCount
        let registrations = try #require(harness.undoRegistrationCount)
        try type("`", harness)
        let assertForward = {
            #expect(textView.string == original)
            #expect(textView.selectedRanges.map(\.rangeValue) == [expected[primaryIndex]])
            #expect(textView.selectedRange() == expected[primaryIndex])
            #expect(textView.multiSelections.map(\.range) == expected)
            #expect(textView.multiSelections.map(\.isPrimary) == [primaryIndex == 0, primaryIndex == 1])
        }
        assertForward()
        // The unchanged replacement is real text work, while the skip is not.
        #expect(harness.coordinator.nativeLiteralDelegateCallCount == proposals + 1)
        #expect(harness.undoRegistrationCount == registrations + 1)
        textView.undoManager?.undo()
        #expect(textView.string == original)
        #expect(textView.multiSelectionSnapshotsEqual(textView.multiSelectionSnapshot, before))
        textView.undoManager?.redo()
        assertForward()
    }

    private func rawSkipAndOrdinaryWrapRetainEveryProposalAndInverse(_ primaryIndex: Int) async throws {
        // The raw replacement may be an identical delimiter or genuinely
        // different Source. Both are real proposals beside the zero-delta skip.
        let fixtures = [
            (original: "`` `` y", wordOffset: 6, forward: "`` `` `y`", wrappedWord: NSRange(location: 7, length: 1)),
            (original: "``a`b`` y", wordOffset: 8, forward: "``a```` `y`", wrappedWord: NSRange(location: 9, length: 1)),
        ]
        for accepted in [false, true] {
        for fixture in fixtures {
            let original = fixture.original
            let harness = makeHarness(text: original)
            defer { harness.teardown() }
            let textView = try harness.focus()
            let caret = NSRange(location: 3, length: 0)
            let rawLiteral = NSRange(location: 4, length: 1)
            let word = NSRange(location: fixture.wordOffset, length: 1)
            let ranges = [caret, rawLiteral, word]
            textView.setSelectedRange(ranges[primaryIndex])
            textView.multiExtras = ranges.indices.filter { $0 != primaryIndex }.map { ranges[$0] }
            let before = textView.multiSelectionSnapshot
            let core = coreState(textView)
            #expect(core.selections == [3..<3, 4..<5, fixture.wordOffset..<(fixture.wordOffset + 1)])
            #expect(core.primaryIndex == primaryIndex)
            let edit = try #require(MarkdownEditing.typeBacktick(in: core))
            #expect(edit.spans == [
                TextEdit.Span(range: 4..<5, replacement: "`"),
                TextEdit.Span(range: fixture.wordOffset..<fixture.wordOffset, replacement: "`"),
                TextEdit.Span(range: (fixture.wordOffset + 1)..<(fixture.wordOffset + 1), replacement: "`"),
            ])
            let expected = [NSRange(location: 4, length: 0), NSRange(location: 5, length: 0), fixture.wrappedWord]
            #expect(edit.applied(to: core) == EditorState(
                text: fixture.forward,
                selections: expected.map { $0.location..<NSMaxRange($0) }, primaryIndex: primaryIndex
            ))
            #expect(edit.inverse(from: core).applied(to: edit.applied(to: core)) == core)
            let assertForward = {
                #expect(textView.string == fixture.forward)
                #expect(textView.selectedRange() == expected[primaryIndex])
                #expect(textView.multiSelections.map(\.range) == expected)
                #expect(textView.multiSelections.map(\.isPrimary) == (0..<3).map { $0 == primaryIndex })
            }
            // Independent baselines keep both refused and accepted preflights
            // observable, including the two Undo registrations that follow.
            let registrations = try #require(harness.undoRegistrationCount)
            let forwardProposals = [
                NativeEditorView.Coordinator.DebugTextProposal(
                    range: NSRange(location: fixture.wordOffset + 1, length: 0), replacement: "`"
                ),
                NativeEditorView.Coordinator.DebugTextProposal(
                    range: NSRange(location: fixture.wordOffset, length: 0), replacement: "`"
                ),
                NativeEditorView.Coordinator.DebugTextProposal(
                    range: NSRange(location: 4, length: 1), replacement: "`"
                ),
            ]

            // Use a fresh predecessor for each primary's refusal and for its
            // fresh accepted forward. Every callback is actually admitted or
            // vetoed; neither path shares the other's test harness or history.
            harness.coordinator.acceptsNativeBacktickForTesting = accepted
            let beforeProposals = harness.coordinator.debugTextProposalHistory.count
            let beforeTicks = harness.coordinator.nativeLiteralDelegateCallCount
            let beforeRegistrations = try #require(harness.undoRegistrationCount)
            try type("`", harness)
            #expect(harness.coordinator.debugTextProposalHistory.last == forwardProposals)
            #expect(harness.coordinator.debugTextProposalHistory.count == beforeProposals + 1)
            #expect(harness.coordinator.nativeLiteralDelegateCallCount == beforeTicks + 3)
            #expect(harness.undoRegistrationCount == beforeRegistrations + (accepted ? 1 : 0))
            guard accepted else {
                #expect(textView.string == original)
                #expect(textView.multiSelectionSnapshotsEqual(textView.multiSelectionSnapshot, before))
                #expect(textView.textStorage?.string == original)
                #expect(textView.undoManager?.canUndo == false)
                continue
            }
            assertForward()

            let undoProposals = harness.coordinator.debugTextProposalHistory.count
            let undoTicks = harness.coordinator.nativeLiteralDelegateCallCount
            textView.undoManager?.undo()
            #expect(textView.string == original)
            #expect(textView.multiSelectionSnapshotsEqual(textView.multiSelectionSnapshot, before))
            #expect(harness.coordinator.debugTextProposalHistory.last == [
                NativeEditorView.Coordinator.DebugTextProposal(
                    range: NSRange(location: fixture.wordOffset + 2, length: 1), replacement: ""
                ),
                NativeEditorView.Coordinator.DebugTextProposal(
                    range: NSRange(location: fixture.wordOffset, length: 1), replacement: ""
                ),
                NativeEditorView.Coordinator.DebugTextProposal(
                    range: NSRange(location: 4, length: 1),
                    replacement: (original as NSString).substring(with: NSRange(location: 4, length: 1))
                ),
            ])
            let inverseTicks = (original as NSString).substring(with: NSRange(location: 4, length: 1)) == "`" ? 1 : 0
            #expect(harness.coordinator.nativeLiteralDelegateCallCount == undoTicks + inverseTicks)
            #expect(harness.coordinator.debugTextProposalHistory.count == undoProposals + 1)
            #expect(harness.undoRegistrationCount == registrations + 2)
            let redoProposals = harness.coordinator.debugTextProposalHistory.count
            let redoTicks = harness.coordinator.nativeLiteralDelegateCallCount
            textView.undoManager?.redo()
            assertForward()
            #expect(harness.coordinator.debugTextProposalHistory.last == forwardProposals)
            #expect(harness.coordinator.debugTextProposalHistory.count == redoProposals + 1)
            #expect(harness.coordinator.nativeLiteralDelegateCallCount == redoTicks + 3)
            #expect(harness.undoRegistrationCount == registrations + 3)
        }
        }
    }

    @Test func oneHundredMixedNativeLinesRoundTripEveryRangeInOneUndo() throws {
        var originals = (0..<100).map { "item \($0)" }
        // The terminal pair caret is after this space, at EOF. Every other
        // caret follows ASCII word text and therefore stays literal by the
        // exact pair-boundary guard.
        originals[99] += " "
        let original = originals.joined(separator: "\n")
        let harness = makeHarness(text: original)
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
        let harness = makeHarness(text: original)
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
        let harness = makeHarness(text: original)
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

    @Test func mixedRawLiteralAndPairVetoKeepsExactSnapshotAndUndo() async throws {
        let original = "raw `code` and plain "
        let harness = makeHarness(text: original)
        defer { harness.teardown() }
        let textView = try harness.focus()
        let primary = NSRange(location: 5, length: 4)
        let extra = NSRange(location: original.utf16.count, length: 0)
        textView.setSelectedRange(primary, affinity: .upstream, stillSelecting: false)
        textView.multiExtras = [extra]
        harness.coordinator.acceptsNativeBacktickForTesting = false
        let before = textView.multiSelectionSnapshot
        let registrations = try #require(harness.undoRegistrationCount)
        #expect(before.selections.map { [$0.range.location, $0.range.length, $0.isPrimary ? 1 : 0] } == [
            [5, 4, 1], [21, 0, 0],
        ])
        #expect(before.affinity == .upstream)
        #expect(!before.usesNativeRanges)

        try type("`", harness)

        // The EOF pair accepts two ticks; the raw range's literal refuses one.
        // All decisions precede any mutation, and a veto owns the whole edit.
        #expect(harness.coordinator.nativeLiteralDelegateCallCount == 1)
        #expect(textView.string == original)
        #expect(textView.textStorage?.string == original)
        #expect(textView.multiSelections.map { [$0.range.location, $0.range.length, $0.isPrimary ? 1 : 0] } == [
            [5, 4, 1], [21, 0, 0],
        ])
        #expect(textView.selectedRange() == primary)
        #expect(textView.multiExtras == [extra])
        #expect(textView.selectedRanges.map(\.rangeValue) == [primary])
        #expect(textView.selectionAffinity == .upstream)
        #expect(!textView.multiSelectionSnapshot.usesNativeRanges)
        #expect(harness.undoRegistrationCount == registrations)
        #expect(textView.undoManager?.canUndo == false)
        try await harness.waitForBinding { $0.text == original }
        #expect(harness.model.text == original)
    }

    @Test func refusedFreshMultiCaretLiteralKeepsSnapshotAndCreatesNoTypingHistory() async throws {
        let original = "a b"
        let harness = makeHarness(text: original)
        defer { harness.teardown() }
        let textView = try harness.focus()
        let primary = NSRange(location: 1, length: 0)
        let extra = NSRange(location: 3, length: 0)
        textView.setSelectedRange(primary, affinity: .upstream, stillSelecting: false)
        textView.multiExtras = [extra]
        harness.coordinator.acceptsNativeBacktickForTesting = false
        let before = textView.multiSelectionSnapshot
        let registrations = try #require(harness.undoRegistrationCount)
        let canUndo = textView.undoManager?.canUndo
        #expect(before.selections.map { [$0.range.location, $0.range.length, $0.isPrimary ? 1 : 0] } == [
            [1, 0, 1], [3, 0, 0],
        ])
        #expect(before.affinity == .upstream)
        #expect(!before.usesNativeRanges)
        #expect(canUndo == false)
        #expect(textView.multiTypingSession == nil)

        try type("`", harness)

        // Neither caret can start a pair: both literal decisions are refused.
        #expect(harness.coordinator.nativeLiteralDelegateCallCount == 2)
        #expect(textView.string == original)
        #expect(textView.textStorage?.string == original)
        #expect(textView.selectedRange() == primary)
        #expect(textView.selectedRanges.map(\.rangeValue) == [primary])
        #expect(textView.multiExtras == [extra])
        #expect(textView.multiSelectionSnapshot.affinity == .upstream)
        #expect(!textView.multiSelectionSnapshot.usesNativeRanges)
        #expect(textView.multiSelections.map { [$0.range.location, $0.range.length, $0.isPrimary ? 1 : 0] } == [
            [1, 0, 1], [3, 0, 0],
        ])
        #expect(harness.undoRegistrationCount == registrations)
        #expect(textView.undoManager?.canUndo == canUndo)
        #expect(textView.multiTypingSession == nil)
        try await harness.waitForBinding { $0.text == original }
        #expect(harness.model.text == original)

        // Enabling the same delegate permits the exact same two literal edits.
        // Fresh successful typing creates one coalesced session, not per-caret Undos.
        harness.coordinator.acceptsNativeBacktickForTesting = true
        try type("`", harness)
        #expect(harness.coordinator.nativeLiteralDelegateCallCount == 4)
        #expect(textView.string == "a` b`")
        #expect(carets(textView) == [2, 5])
        #expect(textView.multiSelections.map(\.isPrimary) == [true, false])
        #expect(textView.selectionAffinity == .upstream)
        #expect(!textView.multiSelectionSnapshot.usesNativeRanges)
        let acceptedRegistrations = try #require(harness.undoRegistrationCount)
        #expect(acceptedRegistrations == registrations + 1)
        #expect(textView.undoManager?.canUndo == true)
        let session = try #require(textView.multiTypingSession)
        #expect(session.inserted == ["`", "`"])

        try type("`", harness)
        #expect(textView.string == "a`` b``")
        #expect(carets(textView) == [3, 7])
        #expect(session.inserted == ["``", "``"])
        #expect(harness.undoRegistrationCount == acceptedRegistrations)
        textView.undoManager?.undo()
        #expect(textView.string == original)
        #expect(textView.selectedRange() == primary)
        #expect(textView.multiExtras == [extra])
        #expect(textView.multiSelections.map(\.isPrimary) == [true, false])
        #expect(textView.selectionAffinity == .upstream)
        #expect(!textView.multiSelectionSnapshot.usesNativeRanges)
        #expect(textView.undoManager?.canUndo == false)
        try await harness.waitForBinding { $0.text == original }
        #expect(harness.model.text == original)
    }

    @Test func refusedMultiCaretLiteralPreservesActiveTypingSessionAndUndo() async throws {
        let original = "a b"
        let harness = makeHarness(text: original)
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.setSelectedRange(NSRange(location: 1, length: 0), affinity: .upstream, stillSelecting: false)
        textView.multiExtras = [NSRange(location: 3, length: 0)]
        let registrations = try #require(harness.undoRegistrationCount)

        // Start a literal multi-caret session directly, then veto a literal key
        // on that identical session. No session content or history may change.
        harness.event { textView.insertText("`", replacementRange: NSRange(location: 1, length: 0)) }
        let accepted = "a` b`"
        #expect(textView.string == accepted)
        let session = try #require(textView.multiTypingSession)
        #expect(session.inserted == ["`", "`"])
        let acceptedRegistrations = try #require(harness.undoRegistrationCount)
        #expect(acceptedRegistrations == registrations + 1)
        #expect(textView.undoManager?.canUndo == true)
        harness.coordinator.acceptsNativeBacktickForTesting = false
        let before = textView.multiSelectionSnapshot
        let selectedRanges = textView.selectedRanges
        #expect(before.selections.map { [$0.range.location, $0.range.length, $0.isPrimary ? 1 : 0] } == [
            [2, 0, 1], [5, 0, 0],
        ])
        #expect(before.affinity == .upstream)
        #expect(!before.usesNativeRanges)

        try type("`", harness)

        #expect(harness.coordinator.nativeLiteralDelegateCallCount == 4)
        #expect(textView.string == accepted)
        #expect(textView.textStorage?.string == accepted)
        #expect(textView.selectedRanges == selectedRanges)
        #expect(textView.multiSelections.map { [$0.range.location, $0.range.length, $0.isPrimary ? 1 : 0] } == [
            [2, 0, 1], [5, 0, 0],
        ])
        #expect(textView.multiSelectionSnapshot.selections.map(\.range) == before.selections.map(\.range))
        #expect(textView.multiSelectionSnapshot.selections.map(\.isPrimary) == before.selections.map(\.isPrimary))
        #expect(textView.multiSelectionSnapshot.affinity == before.affinity)
        #expect(textView.multiSelectionSnapshot.usesNativeRanges == before.usesNativeRanges)
        #expect(textView.selectionAffinity == .upstream)
        #expect(textView.multiTypingSession === session)
        #expect(session.inserted == ["`", "`"])
        #expect(harness.undoRegistrationCount == acceptedRegistrations)
        #expect(textView.undoManager?.canUndo == true)
        try await harness.waitForBinding { $0.text == accepted }
        #expect(harness.model.text == accepted)

        // The veto must not leak into the previously accepted session.
        harness.coordinator.acceptsNativeBacktickForTesting = true
        try type("`", harness)
        #expect(textView.string == "a`` b``")
        #expect(carets(textView) == [3, 7])
        #expect(textView.multiSelections.map(\.isPrimary) == [true, false])
        #expect(session.inserted == ["``", "``"])
        #expect(harness.undoRegistrationCount == acceptedRegistrations)
        #expect(textView.undoManager?.canUndo == true)
        textView.undoManager?.undo()
        #expect(textView.string == original)
        #expect(textView.selectedRange() == NSRange(location: 1, length: 0))
        #expect(textView.multiExtras == [NSRange(location: 3, length: 0)])
        #expect(textView.multiSelections.map(\.isPrimary) == [true, false])
        #expect(textView.selectionAffinity == .upstream)
        #expect(!textView.multiSelectionSnapshot.usesNativeRanges)
        #expect(textView.undoManager?.canUndo == false)
        try await harness.waitForBinding { $0.text == original }
        #expect(harness.model.text == original)
    }
}
#endif
