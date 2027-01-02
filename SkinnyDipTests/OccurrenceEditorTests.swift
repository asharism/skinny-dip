#if os(macOS)
import AppKit
import MarkdownCore
import Testing
@testable import SkinnyDip

/// Occurrence selection (#117) through the real key equivalents: ⌘D ×3,
/// ⇧⌘L, ⌘U, Esc, and the menu items' enabled state.
@MainActor
struct OccurrenceEditorTests {
    private func ranges(_ textView: NativeEditorTextView) -> [NSRange] {
        textView.selectedRanges.map(\.rangeValue)
    }

    @Test func cmdDFromCaretSelectsTheWordThenAddsNextMatches() throws {
        let harness = NativeEditorHarness(text: "cat one cat two cat")
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.setSelectedRange(NSRange(location: 0, length: 0))

        harness.press("d", .command, keyCode: 2)
        #expect(ranges(textView) == [NSRange(location: 0, length: 3)])
        harness.press("d", .command, keyCode: 2)
        #expect(ranges(textView) == [NSRange(location: 0, length: 3), NSRange(location: 8, length: 3)])
        harness.press("d", .command, keyCode: 2)
        #expect(ranges(textView) == [
            NSRange(location: 0, length: 3), NSRange(location: 8, length: 3), NSRange(location: 16, length: 3),
        ])
        // The newest match is primary.
        #expect(textView.occurrenceAdded.last == NSRange(location: 16, length: 3))
        // No text changed, no text undo step.
        #expect(textView.string == "cat one cat two cat")
        #expect(textView.undoManager?.canUndo == false)
    }

    @Test func cmdDAndSelectAllUseOccurrenceWordSeparators() throws {
        let quickAdd = NativeEditorHarness(text: "foo_bar foo_bar")
        defer { quickAdd.teardown() }
        let editor = try quickAdd.focus()
        editor.setSelectedRange(NSRange(location: 4, length: 0))
        quickAdd.press("d", .command, keyCode: 2)
        #expect(ranges(editor) == [NSRange(location: 0, length: 7)])
        quickAdd.press("d", .command, keyCode: 2)
        #expect(ranges(editor) == [NSRange(location: 0, length: 7), NSRange(location: 8, length: 7)])
        #expect(editor.string == "foo_bar foo_bar")

        let punctuation = NativeEditorHarness(text: "foo-bar")
        defer { punctuation.teardown() }
        let punctuated = try punctuation.focus()
        punctuated.setSelectedRange(NSRange(location: 4, length: 0))
        punctuation.press("d", .command, keyCode: 2)
        #expect(ranges(punctuated) == [NSRange(location: 4, length: 3)])

        let selectAll = NativeEditorHarness(text: "_cat_ cat")
        defer { selectAll.teardown() }
        let finder = try selectAll.focus()
        finder.setSelectedRange(NSRange(location: 6, length: 0))
        selectAll.press("l", [.command, .shift], keyCode: 37)
        #expect(ranges(finder) == [NSRange(location: 6, length: 3)])
        #expect(finder.string == "_cat_ cat")
    }

    @Test func cmdDFromSelectionMatchesSubstrings() throws {
        let harness = NativeEditorHarness(text: "cat category cat")
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.setSelectedRange(NSRange(location: 0, length: 2))
        harness.press("d", .command, keyCode: 2)
        #expect(ranges(textView) == [NSRange(location: 0, length: 2), NSRange(location: 4, length: 2)])
        harness.press("d", .command, keyCode: 2)
        #expect(ranges(textView).count == 3)
        #expect(ranges(textView).last == NSRange(location: 13, length: 2))
    }

    @Test func cmdDWrapsAtTheEnd() throws {
        let harness = NativeEditorHarness(text: "cat one cat")
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.setSelectedRange(NSRange(location: 8, length: 3))
        harness.press("d", .command, keyCode: 2)
        // AppKit keeps selectedRanges in document order; the wrapped match is
        // primary because it was added last.
        #expect(ranges(textView) == [NSRange(location: 0, length: 3), NSRange(location: 8, length: 3)])
        #expect(textView.occurrenceAdded.last == NSRange(location: 0, length: 3))
    }

    @Test func shiftCmdLSelectsEveryMatch() throws {
        let harness = NativeEditorHarness(text: "cat cat cat")
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        harness.press("l", [.command, .shift], keyCode: 37)
        #expect(ranges(textView) == [
            NSRange(location: 0, length: 3), NSRange(location: 4, length: 3), NSRange(location: 8, length: 3),
        ])
        #expect(textView.occurrenceSelectionHistory.isEmpty)
        harness.press("u", .command, keyCode: 32)
        #expect(textView.occurrenceAdded == [
            NSRange(location: 0, length: 3), NSRange(location: 4, length: 3),
        ])
        #expect(ranges(textView) == [
            NSRange(location: 0, length: 3), NSRange(location: 4, length: 3),
        ])
    }

    @Test func cmdURemovesTheLastAddedSelection() throws {
        let harness = NativeEditorHarness(text: "cat cat cat")
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        harness.press("d", .command, keyCode: 2)
        harness.press("d", .command, keyCode: 2)
        harness.press("d", .command, keyCode: 2)
        #expect(ranges(textView).count == 3)

        harness.press("u", .command, keyCode: 32)
        #expect(ranges(textView) == [NSRange(location: 0, length: 3), NSRange(location: 4, length: 3)])
        #expect(textView.occurrenceAdded.last == NSRange(location: 4, length: 3))
        harness.press("u", .command, keyCode: 32)
        #expect(ranges(textView) == [NSRange(location: 0, length: 3)])
        // One more: back to the caret the session started from.
        harness.press("u", .command, keyCode: 32)
        #expect(ranges(textView) == [NSRange(location: 0, length: 0)])
        #expect(textView.occurrenceTerm == nil)
    }

    @Test func escKeepsThePrimarySelection() throws {
        let harness = NativeEditorHarness(text: "cat cat cat")
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        harness.press("l", [.command, .shift], keyCode: 37)
        harness.press("\u{1B}", [], keyCode: 53)
        #expect(ranges(textView) == [NSRange(location: 8, length: 3)])

        // Acquire 4, Add 8, then wrap-add 0. Its actual last-added range is
        // 0, but the promoted logical primary is 8: never conflate them.
        let first = NSRange(location: 0, length: 3)
        let middle = NSRange(location: 4, length: 3)
        let last = NSRange(location: 8, length: 3)
        textView.setSelectedRange(NSRange(location: 4, length: 0))
        harness.press("d", .command, keyCode: 2)
        harness.press("d", .command, keyCode: 2)
        harness.press("d", .command, keyCode: 2)
        #expect(textView.occurrenceAdded == [middle, last, first])
        #expect(textView.selectedRange() == first)
        // Ordinary Add does not install an owner; AppKit's first native range
        // supplies the flag until an exact complete restatement promotes 8.
        #expect(textView.validatedOccurrenceLogicalPrimary(
            ranges: textView.selectedRanges.map(\.rangeValue)
        ) == nil)
        #expect(textView.multiSelections.filter(\.isPrimary).map(\.range) == [first])
        #expect(textView.multiSelections.map(\.range) == [first, middle, last])
        #expect(textView.occurrenceSelectionOwner == nil)
        textView.multiRestoreSelections(NativeEditorTextView.MultiSelectionSnapshot(
            selections: [(middle, false), (last, true), (first, false)], affinity: .upstream
        ))
        #expect(textView.multiSelections.map {
            [$0.range.location, $0.range.length, $0.isPrimary ? 1 : 0]
        } == [[0, 3, 0], [4, 3, 0], [8, 3, 1]])
        #expect(textView.selectedRange() == last)
        textView.setSelectedRanges(
            [last, middle, first].map { NSValue(range: $0) },
            affinity: .upstream, stillSelecting: false
        )
        #expect(textView.selectedRanges.map(\.rangeValue) == [first, middle, last])
        #expect(textView.multiSelections.map {
            [$0.range.location, $0.range.length, $0.isPrimary ? 1 : 0]
        } == [[0, 3, 0], [4, 3, 0], [8, 3, 1]])
        #expect(textView.occurrenceAdded == [middle, last, first])
        #expect(textView.validatedOccurrenceLogicalPrimary(
            ranges: textView.selectedRanges.map(\.rangeValue)
        ) == last)
        harness.press("\u{1B}", [], keyCode: 53)
        #expect(ranges(textView) == [last])
        #expect(textView.selectedRange() == last)
        #expect(textView.occurrenceTerm == nil)
    }

    @Test func anExternalSelectionEndsTheSession() throws {
        let harness = NativeEditorHarness(text: "cat cat")
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        harness.press("d", .command, keyCode: 2)
        #expect(textView.occurrenceTerm == "cat")
        textView.setSelectedRange(NSRange(location: 4, length: 3))
        #expect(textView.occurrenceTerm == nil)
        #expect(textView.occurrenceAdded.isEmpty)
    }

    @Test func identicalNativeSelectionRestatementPreservesOnlyIdenticalAffinity() throws {
        let harness = NativeEditorHarness(text: "cat cat")
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        harness.press("d", .command, keyCode: 2)
        harness.press("d", .command, keyCode: 2)
        let nativeRanges = textView.selectedRanges
        let originalAffinity = textView.selectionAffinity
        #expect(nativeRanges.map(\.rangeValue) == [NSRange(location: 0, length: 3), NSRange(location: 4, length: 3)])
        #expect(textView.occurrenceAdded == nativeRanges.map(\.rangeValue))

        textView.setSelectedRanges(nativeRanges, affinity: originalAffinity, stillSelecting: false)
        #expect(textView.occurrenceTerm == "cat")
        #expect(textView.occurrenceAdded == nativeRanges.map(\.rangeValue))

        let changedAffinity: NSSelectionAffinity = originalAffinity == .upstream ? .downstream : .upstream
        textView.setSelectedRanges(nativeRanges, affinity: changedAffinity, stillSelecting: false)
        #expect(textView.selectedRanges.map(\.rangeValue) == nativeRanges.map(\.rangeValue))
        #expect(textView.selectionAffinity == changedAffinity)
        #expect(textView.string == "cat cat")
        #expect(textView.occurrenceTerm == nil)
        #expect(textView.occurrenceAdded.isEmpty)
    }

    @Test func singleSetterRestatementRequiresTheFullSelectionAndAffinity() throws {
        let harness = NativeEditorHarness(text: "cat cat")
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        harness.press("d", .command, keyCode: 2)
        textView.multiRestoreSelections(NativeEditorTextView.MultiSelectionSnapshot(
            selections: [
                (NSRange(location: 0, length: 3), false),
                (NSRange(location: 4, length: 0), true),
            ],
            affinity: textView.selectionAffinity
        ))
        let primary = textView.selectedRange()
        let affinity = textView.selectionAffinity
        let flipped: NSSelectionAffinity = affinity == .upstream ? .downstream : .upstream
        #expect(textView.occurrenceTerm == "cat")

        // The plural setter can also carry only a primary-plus-extras primary.
        textView.setSelectedRanges([NSValue(range: primary)], affinity: affinity, stillSelecting: false)
        #expect(textView.occurrenceTerm == "cat")
        textView.setSelectedRanges([NSValue(range: primary)], affinity: flipped, stillSelecting: false)
        #expect(textView.occurrenceTerm == nil)
        #expect(textView.occurrenceAdded.isEmpty)

        // The single setter is unchanged only when the entire current
        // selection is the one primary, without custom extras to collapse.
        textView.multiSetSelections([(NSRange(location: 0, length: 0), true)])
        harness.press("d", .command, keyCode: 2)
        let singlePrimary = textView.selectedRange()
        let singleAffinity = textView.selectionAffinity
        let singleFlipped: NSSelectionAffinity = singleAffinity == .upstream ? .downstream : .upstream
        #expect(textView.multiSanitizedSelections.map { [$0.range.location, $0.range.length, $0.isPrimary ? 1 : 0] } == [
            [0, 3, 1],
        ])
        #expect(textView.occurrenceTerm == "cat")
        textView.setSelectedRange(singlePrimary, affinity: singleAffinity, stillSelecting: false)
        #expect(textView.occurrenceTerm == "cat")
        textView.setSelectedRange(singlePrimary, affinity: singleFlipped, stillSelecting: false)
        #expect(textView.occurrenceTerm == nil)
        #expect(textView.occurrenceAdded.isEmpty)
        #expect(textView.string == "cat cat")
        #expect(textView.undoManager?.canUndo == false)
    }

    @Test func mergedRangesDoNotAddTheSameLogicalOccurrenceAgain() throws {
        let harness = NativeEditorHarness(text: "catcat", debugManagedInputHistory: true)
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.setSelectedRange(NSRange(location: 0, length: 3))
        harness.press("d", .command, keyCode: 2)
        #expect(textView.selectedRanges.map(\.rangeValue) == [NSRange(location: 0, length: 6)])
        #expect(textView.occurrenceAdded == [
            NSRange(location: 0, length: 3), NSRange(location: 3, length: 3),
        ])
        #expect(textView.occurrenceAdded.last == NSRange(location: 3, length: 3))
        harness.press("d", .command, keyCode: 2)
        #expect(textView.occurrenceAdded == [
            NSRange(location: 0, length: 3), NSRange(location: 3, length: 3),
        ])
        #expect(textView.selectedRanges.map(\.rangeValue) == [NSRange(location: 0, length: 6)])
        #expect(textView.string == "catcat")
        #expect(textView.undoManager?.canUndo == false)
        let selectionRegistrationCount = try #require(harness.undoRegistrationCount)
        #expect(selectionRegistrationCount == 0)
        harness.press("u", .command, keyCode: 32)
        #expect(textView.string == "catcat")
        #expect(textView.occurrenceAdded == [NSRange(location: 0, length: 3)])
        #expect(textView.occurrenceAdded.last == NSRange(location: 0, length: 3))
        #expect(textView.selectedRanges.map(\.rangeValue) == [NSRange(location: 0, length: 3)])
        #expect(textView.occurrenceTerm == "cat")
        #expect(textView.occurrenceRestartSeed == nil)
        #expect(harness.undoRegistrationCount == selectionRegistrationCount)
        #expect(textView.undoManager?.canUndo == false)
        // Once the logical history is empty, retain its established caret and
        // ended-session semantics, not a native range that no longer exists.
        harness.press("u", .command, keyCode: 32)
        #expect(textView.string == "catcat")
        #expect(textView.occurrenceAdded.isEmpty)
        #expect(textView.occurrenceTerm == nil)
        #expect(textView.occurrenceRestartSeed == nil)
        #expect(textView.selectedRanges.map(\.rangeValue) == [NSRange(location: 0, length: 0)])
        #expect(harness.undoRegistrationCount == selectionRegistrationCount)
        #expect(textView.undoManager?.canUndo == false)
    }

    @Test func selectAllUndoSeparatesAdjacentMatchesOneAtATime() throws {
        let harness = NativeEditorHarness(text: "catcat", debugManagedInputHistory: true)
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.setSelectedRange(NSRange(location: 0, length: 3))
        harness.press("l", [.command, .shift], keyCode: 37)
        #expect(textView.selectedRanges.map(\.rangeValue) == [NSRange(location: 0, length: 6)])
        #expect(textView.occurrenceAdded == [
            NSRange(location: 0, length: 3), NSRange(location: 3, length: 3),
        ])
        #expect(textView.occurrenceSearchCursor == NSRange(location: 3, length: 3))
        #expect(textView.occurrenceSelectionHistory.isEmpty)
        #expect(textView.occurrenceSelectAllHistory?.matches == textView.occurrenceAdded)
        let count = try #require(harness.undoRegistrationCount)

        harness.press("u", .command, keyCode: 32)
        // Remove the second logical cat from the merged physical span. Do not
        // restore a whole Select All predecessor or resurrect custom extras.
        #expect(textView.selectedRanges.map(\.rangeValue) == [NSRange(location: 0, length: 3)])
        #expect(textView.selectedRange() == NSRange(location: 0, length: 3))
        #expect(textView.occurrenceAdded == [NSRange(location: 0, length: 3)])
        #expect(textView.occurrenceSearchCursor == NSRange(location: 0, length: 3))
        #expect(textView.occurrenceTerm == "cat")
        #expect(textView.occurrenceSelectionHistory.isEmpty)
        #expect(textView.occurrenceSelectAllHistory == nil)
        #expect(textView.multiSelectionSnapshot.selections.map(\.isPrimary) == [true])
        #expect(textView.multiSelectionSnapshot.affinity == .downstream)
        #expect(textView.multiSelectionSnapshot.usesNativeRanges == false)
        #expect(harness.undoRegistrationCount == count)

        // Repeating the command can add the second cat again, and Undo does
        // not get stuck in the merged physical range on the next cycle.
        harness.press("d", .command, keyCode: 2)
        #expect(textView.occurrenceAdded == [
            NSRange(location: 0, length: 3), NSRange(location: 3, length: 3),
        ])
        #expect(textView.selectedRanges.map(\.rangeValue) == [NSRange(location: 0, length: 6)])
        harness.press("u", .command, keyCode: 32)
        harness.press("u", .command, keyCode: 32)
        #expect(textView.selectedRanges.map(\.rangeValue) == [NSRange(location: 0, length: 0)])
        #expect(textView.occurrenceAdded.isEmpty)
        #expect(textView.occurrenceSearchCursor == nil)
        #expect(textView.occurrenceTerm == nil)
        #expect(textView.string == "catcat")
        #expect(textView.undoManager?.canUndo == false)
        #expect(harness.undoRegistrationCount == count)
    }

    @Test func selectAllUndoSeparatesMixedDisjointAndAdjacentMatches() throws {
        let harness = NativeEditorHarness(text: "cat catcat", debugManagedInputHistory: true)
        defer { harness.teardown() }
        let editor = try harness.focus()
        editor.setSelectedRange(NSRange(location: 0, length: 3))
        harness.press("l", [.command, .shift], keyCode: 37)
        #expect(editor.occurrenceAdded == [
            NSRange(location: 0, length: 3),
            NSRange(location: 4, length: 3),
            NSRange(location: 7, length: 3),
        ])
        #expect(ranges(editor) == [NSRange(location: 0, length: 3), NSRange(location: 4, length: 6)])
        #expect(editor.selectedRange() == NSRange(location: 0, length: 3))
        #expect(editor.multiSelectionSnapshot.selections.map(\.isPrimary) == [true, false])
        #expect(editor.selectionAffinity == .downstream)
        #expect(editor.occurrenceSearchCursor == NSRange(location: 7, length: 3))
        #expect(editor.occurrenceSelectionHistory.isEmpty)
        #expect(editor.occurrenceSelectAllHistory?.matches == editor.occurrenceAdded)
        let count = try #require(harness.undoRegistrationCount)

        harness.press("u", .command, keyCode: 32)
        #expect(editor.occurrenceAdded == [
            NSRange(location: 0, length: 3), NSRange(location: 4, length: 3),
        ])
        #expect(ranges(editor) == [NSRange(location: 0, length: 3), NSRange(location: 4, length: 3)])
        #expect(editor.selectedRange() == NSRange(location: 0, length: 3))
        #expect(editor.multiSelectionSnapshot.selections.map(\.isPrimary) == [true, false])
        #expect(editor.multiSelectionSnapshot.usesNativeRanges)
        #expect(editor.multiSelectionSnapshot.affinity == .downstream)
        #expect(editor.occurrenceSearchCursor == NSRange(location: 4, length: 3))

        harness.press("u", .command, keyCode: 32)
        #expect(editor.occurrenceAdded == [NSRange(location: 0, length: 3)])
        #expect(ranges(editor) == [NSRange(location: 0, length: 3)])
        #expect(editor.occurrenceSearchCursor == NSRange(location: 0, length: 3))
        harness.press("u", .command, keyCode: 32)
        #expect(ranges(editor) == [NSRange(location: 0, length: 0)])
        #expect(editor.occurrenceAdded.isEmpty)
        #expect(editor.occurrenceTerm == nil)
        #expect(editor.occurrenceSearchCursor == nil)
        #expect(editor.occurrenceSelectAllHistory == nil)
        #expect(editor.string == "cat catcat")
        #expect(harness.undoRegistrationCount == count)
    }

    @Test func selectAllRetainsOneMatchSequenceNotEveryPrefix() throws {
        let source = String(repeating: "a", count: 1_000)
        let harness = NativeEditorHarness(text: source, debugManagedInputHistory: true)
        defer { harness.teardown() }
        let editor = try harness.focus()
        editor.setSelectedRange(NSRange(location: 0, length: 1))
        harness.press("l", [.command, .shift], keyCode: 37)
        #expect(editor.occurrenceAdded.count == 1_000)
        #expect(ranges(editor) == [NSRange(location: 0, length: 1_000)])
        #expect(editor.occurrenceSelectionHistory.isEmpty)
        #expect(editor.occurrenceSelectAllHistory?.matches.count == 1_000)
        let count = try #require(harness.undoRegistrationCount)

        // Each Undo derives only its anchored prefix, never all prior prefixes
        // or a whole-command predecessor. This is structural, not a timing gate.
        harness.press("u", .command, keyCode: 32)
        #expect(editor.occurrenceAdded.count == 999)
        #expect(editor.occurrenceSelectionHistory.isEmpty)
        #expect(editor.occurrenceSelectAllHistory?.matches.count == 1_000)
        #expect(ranges(editor) == [NSRange(location: 0, length: 999)])
        #expect(editor.selectedRange() == NSRange(location: 0, length: 999))
        #expect(editor.occurrenceSearchCursor == NSRange(location: 998, length: 1))
        #expect(editor.string == source)
        #expect(harness.undoRegistrationCount == count)
    }

    @Test func lazyUndoRejectsCustomSplitSnapshotAndKeepsExistingFallback() throws {
        let harness = NativeEditorHarness(
            text: "catcat one\ncat two\ncat three\ncat four",
            debugManagedInputHistory: true
        )
        defer { harness.teardown() }
        let editor = try harness.focus()
        // Acquire the literal substring cat, not the containing word catcat.
        editor.setSelectedRange(NSRange(location: 0, length: 3))
        harness.press("l", [.command, .shift], keyCode: 37)
        #expect(editor.occurrenceAdded.map { [$0.location, $0.length] }
            == [[0, 3], [3, 3], [11, 3], [19, 3], [29, 3]])
        #expect(editor.occurrenceSelectAllHistory?.matches.count == 5)

        // Keep the session term/matches, but put an unrelated primary,
        // nonempty extra and upstream affinity in front of the lazy history.
        // This is the same snapshot adapter used by an exact Split handoff.
        editor.multiRestoreAfterExternalReplacement(NativeEditorTextView.MultiSelectionSnapshot(
            selections: [
                (NSRange(location: 0, length: 6), false),
                (NSRange(location: 11, length: 16), true),
            ],
            affinity: .upstream
        ))
        editor.skinnyDipSplitSelectionIntoLines(nil)
        #expect(editor.multiSanitizedSelections.map { [$0.range.location, $0.range.length, $0.isPrimary ? 1 : 0] }
            == [[0, 6, 0], [11, 7, 0], [19, 8, 1]])
        let registrationCount = try #require(harness.undoRegistrationCount)

        harness.press("u", .command, keyCode: 32)
        #expect(editor.occurrenceSelectAllHistory?.matches.count == 5)
        #expect(editor.occurrenceAdded.count == 5)
        #expect(editor.splitSelectionHistory == nil)

        // It must not mint normalized downstream native cat ranges merely
        // because the live logical additions still form the anchored prefix.
        // Invalidated lazy history falls back to removing only logical cat29;
        // that retained custom Split primary and extra contain cat11 and cat19.
        harness.press("u", .command, keyCode: 32)
        #expect(editor.occurrenceAdded.map { [$0.location, $0.length] }
            == [[0, 3], [3, 3], [11, 3], [19, 3]])
        #expect(editor.occurrenceSearchCursor == NSRange(location: 19, length: 3))
        #expect(editor.occurrenceSelectAllHistory == nil)
        #expect(editor.multiSanitizedSelections.map { [$0.range.location, $0.range.length, $0.isPrimary ? 1 : 0] }
            == [[0, 6, 0], [11, 16, 1]])
        #expect(editor.multiSelectionSnapshot.affinity == .upstream)
        #expect(editor.multiSelectionSnapshot.usesNativeRanges == false)
        #expect(editor.string == "catcat one\ncat two\ncat three\ncat four")
        #expect(harness.undoRegistrationCount == registrationCount)
    }

    @Test func exactSplitRestoreHandsBackMergedOccurrenceHistory() throws {
        let harness = NativeEditorHarness(text: "a\na\n", debugManagedInputHistory: true)
        // Two real LF terminators, not the literal backslash+n characters below.
        defer { harness.teardown() }
        let editor = try harness.focus()
        editor.setSelectedRange(NSRange(location: 0, length: 2))
        harness.press("d", .command, keyCode: 2)
        #expect(editor.occurrenceAdded == [
            NSRange(location: 0, length: 2), NSRange(location: 2, length: 2),
        ])
        #expect(editor.occurrenceSearchCursor == NSRange(location: 2, length: 2))
        #expect(ranges(editor) == [NSRange(location: 0, length: 4)])
        #expect(editor.occurrenceSelectionHistory.count == 1)
        let before = editor.multiSelectionSnapshot
        let count = try #require(harness.undoRegistrationCount)

        editor.skinnyDipSplitSelectionIntoLines(nil)
        #expect(editor.splitSelectionHistory != nil)
        #expect(editor.splitSelectionHistory?.occurrenceSelectionHistory.count == 1)
        #expect(editor.occurrenceSelectionHistory.isEmpty)
        #expect(editor.occurrenceTerm == nil)
        #expect(editor.multiSanitizedSelections.map { [$0.range.location, $0.range.length, $0.isPrimary ? 1 : 0] } == [
            [0, 1, 0], [2, 1, 1],
        ])

        harness.press("u", .command, keyCode: 32)
        #expect(editor.splitSelectionHistory == nil)
        #expect(ranges(editor) == [NSRange(location: 0, length: 4)])
        #expect(editor.occurrenceAdded.map { [$0.location, $0.length] } == [[0, 2], [2, 2]])
        #expect(editor.occurrenceSearchCursor == NSRange(location: 2, length: 2))
        #expect(editor.occurrenceSelectionHistory.count == 1)
        #expect(editor.multiSelectionSnapshot.selections.map { [$0.range.location, $0.range.length, $0.isPrimary ? 1 : 0] }
            == before.selections.map { [$0.range.location, $0.range.length, $0.isPrimary ? 1 : 0] })
        #expect(editor.multiSelectionSnapshot.affinity == before.affinity)

        harness.press("u", .command, keyCode: 32)
        #expect(editor.occurrenceAdded == [NSRange(location: 0, length: 2)])
        #expect(editor.occurrenceSearchCursor == NSRange(location: 0, length: 2))
        #expect(ranges(editor) == [NSRange(location: 0, length: 2)])
        #expect(editor.occurrenceSelectionHistory.isEmpty)
        harness.press("u", .command, keyCode: 32)
        #expect(ranges(editor) == [NSRange(location: 0, length: 0)])
        #expect(editor.occurrenceAdded.isEmpty)
        #expect(editor.occurrenceTerm == nil)
        #expect(editor.occurrenceSearchCursor == nil)
        #expect(editor.string == "a\na\n")
        #expect(harness.undoRegistrationCount == count)
        #expect(editor.undoManager?.canUndo == false)
    }

    @Test func secondMergedActualLFSourceRestoresItsExactOccurrencePredecessor() throws {
        let harness = NativeEditorHarness(text: "a\nba\nb", debugManagedInputHistory: true)
        defer { harness.teardown() }
        let editor = try harness.focus()
        editor.setSelectedRange(NSRange(location: 0, length: 3))
        harness.press("d", .command, keyCode: 2)
        #expect(editor.occurrenceAdded.map { [$0.location, $0.length] } == [[0, 3], [3, 3]])
        #expect(editor.occurrenceSearchCursor == NSRange(location: 3, length: 3))
        #expect(ranges(editor) == [NSRange(location: 0, length: 6)])
        let count = try #require(harness.undoRegistrationCount)

        editor.skinnyDipSplitSelectionIntoLines(nil)
        #expect(editor.splitSelectionHistory?.occurrenceSelectionHistory.count == 1)
        #expect(editor.splitSelectionHistory?.occurrenceSearchCursor == NSRange(location: 3, length: 3))
        #expect(editor.occurrenceSelectionHistory.isEmpty)
        #expect(editor.occurrenceSearchCursor == nil)
        #expect(editor.multiSanitizedSelections.map { [$0.range.location, $0.range.length, $0.isPrimary ? 1 : 0] } == [
            [0, 1, 0], [2, 2, 0], [5, 1, 1],
        ])
        harness.press("u", .command, keyCode: 32)
        #expect(ranges(editor) == [NSRange(location: 0, length: 6)])
        #expect(editor.occurrenceAdded.map { [$0.location, $0.length] } == [[0, 3], [3, 3]])
        #expect(editor.occurrenceSearchCursor == NSRange(location: 3, length: 3))
        #expect(editor.occurrenceSelectionHistory.count == 1)
        #expect(editor.occurrenceTerm == "a\nb")
        #expect(editor.splitSelectionHistory == nil)

        harness.press("u", .command, keyCode: 32)
        #expect(editor.occurrenceAdded == [NSRange(location: 0, length: 3)])
        #expect(editor.occurrenceSearchCursor == NSRange(location: 0, length: 3))
        #expect(ranges(editor) == [NSRange(location: 0, length: 3)])
        #expect(editor.occurrenceSelectionHistory.isEmpty)
        harness.press("u", .command, keyCode: 32)
        #expect(ranges(editor) == [NSRange(location: 0, length: 0)])
        #expect(editor.occurrenceAdded.isEmpty)
        #expect(editor.occurrenceTerm == nil)
        #expect(editor.occurrenceSearchCursor == nil)
        #expect(editor.string == "a\nba\nb")
        #expect(harness.undoRegistrationCount == count)
    }

    @Test func literalBackslashNSplitIsANoOpAndPreservesMergedOccurrenceUndo() throws {
        // Actual characters a, backslash, n, b, a, backslash, n, b. There are
        // no LF Source lines to split; these are not embedded-newline escapes.
        let harness = NativeEditorHarness(text: "a\\nba\\nb", debugManagedInputHistory: true)
        defer { harness.teardown() }
        let editor = try harness.focus()
        editor.setSelectedRange(NSRange(location: 0, length: 4))
        harness.press("d", .command, keyCode: 2)
        #expect(editor.occurrenceAdded == [
            NSRange(location: 0, length: 4), NSRange(location: 4, length: 4),
        ])
        #expect(ranges(editor) == [NSRange(location: 0, length: 8)])
        let count = try #require(harness.undoRegistrationCount)
        editor.skinnyDipSplitSelectionIntoLines(nil)
        #expect(editor.splitSelectionHistory == nil)
        #expect(editor.occurrenceSelectionHistory.count == 1)
        harness.press("u", .command, keyCode: 32)
        #expect(editor.occurrenceAdded == [NSRange(location: 0, length: 4)])
        #expect(ranges(editor) == [NSRange(location: 0, length: 4)])
        #expect(editor.occurrenceSearchCursor == NSRange(location: 0, length: 4))
        harness.press("u", .command, keyCode: 32)
        #expect(editor.occurrenceAdded.isEmpty)
        #expect(editor.occurrenceTerm == nil)
        #expect(ranges(editor) == [NSRange(location: 0, length: 0)])
        #expect(editor.string == "a\\nba\\nb")
        #expect(harness.undoRegistrationCount == count)
    }

    @Test func noncurrentOccurrenceSnapshotCannotBeRestoredAfterAffinityChange() throws {
        let harness = NativeEditorHarness(text: "catcat", debugManagedInputHistory: true)
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.setSelectedRange(NSRange(location: 0, length: 3))
        harness.press("d", .command, keyCode: 2)
        #expect(textView.occurrenceTerm == "cat")
        #expect(textView.occurrenceWholeWord == false)
        #expect(textView.occurrenceAdded == [
            NSRange(location: 0, length: 3), NSRange(location: 3, length: 3),
        ])
        #expect(textView.occurrenceSelectionHistory.count == 1)
        // Adjacent cats are two logical matches but one AppKit-selected span.
        #expect(textView.selectedRange() == NSRange(location: 0, length: 6))
        let staleCount = try #require(harness.undoRegistrationCount)
        // Affinity alone changes; this real restatement ends the entire
        // occurrence session and invalidates the exact step, not just history.
        textView.setSelectedRanges([NSValue(range: NSRange(location: 0, length: 6))], affinity: .upstream, stillSelecting: false)
        #expect(textView.selectedRanges.map(\.rangeValue) == [NSRange(location: 0, length: 6)])
        #expect(textView.multiSelectionSnapshot.affinity == .upstream)
        #expect(textView.multiSelectionSnapshot.usesNativeRanges == false)
        #expect(textView.occurrenceTerm == nil)
        #expect(textView.occurrenceAdded.isEmpty)
        #expect(textView.occurrenceRestartSeed == nil)
        #expect(textView.occurrenceSelectionHistory.isEmpty)
        harness.press("u", .command, keyCode: 32)
        #expect(textView.string == "catcat")
        #expect(textView.occurrenceTerm == nil)
        #expect(textView.occurrenceAdded.isEmpty)
        #expect(textView.occurrenceRestartSeed == nil)
        #expect(textView.selectedRanges.map(\.rangeValue) == [NSRange(location: 0, length: 6)])
        #expect(textView.multiSelectionSnapshot.affinity == .upstream)
        #expect(textView.occurrenceSelectionHistory.isEmpty)
        #expect(harness.undoRegistrationCount == staleCount)
        #expect(textView.undoManager?.canUndo == false)
    }

    @Test func occurrenceRestartSkipsMatchesCoveredByARetainedMergedRange() throws {
        let harness = NativeEditorHarness(text: "catcat dog cat", debugManagedInputHistory: true)
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.setSelectedRange(NSRange(location: 0, length: 3))
        harness.press("d", .command, keyCode: 2)
        harness.press("d", .command, keyCode: 2)
        #expect(textView.occurrenceAdded == [
            NSRange(location: 0, length: 3), NSRange(location: 3, length: 3),
            NSRange(location: 11, length: 3),
        ])
        #expect(textView.selectedRanges.map(\.rangeValue) == [
            NSRange(location: 0, length: 6), NSRange(location: 11, length: 3),
        ])

        // Only cat11 is an exact retained match. The merged native span 0..<6
        // still physically selects cats0/3, so wrapping from cat11 must add
        // cat7, never re-add either covered match as a new logical occurrence.
        harness.model.text = "catcat cat cat"
        harness.update()
        let count = try #require(harness.undoRegistrationCount)
        #expect(textView.occurrenceRestartSeed?.additionCursor == NSRange(location: 11, length: 3))
        #expect(textView.selectedRanges.map(\.rangeValue) == [
            NSRange(location: 0, length: 6), NSRange(location: 11, length: 3),
        ])
        harness.press("d", .command, keyCode: 2)
        #expect(textView.occurrenceAdded == [
            NSRange(location: 11, length: 3), NSRange(location: 7, length: 3),
        ])
        #expect(textView.selectedRanges.map(\.rangeValue) == [
            NSRange(location: 0, length: 6), NSRange(location: 7, length: 3),
            NSRange(location: 11, length: 3),
        ])
        harness.press("u", .command, keyCode: 32)
        #expect(textView.occurrenceAdded == [NSRange(location: 11, length: 3)])
        #expect(textView.selectedRanges.map(\.rangeValue) == [
            NSRange(location: 0, length: 6), NSRange(location: 11, length: 3),
        ])
        #expect(textView.selectedRange() == NSRange(location: 0, length: 6))
        #expect(textView.occurrenceSelectionHistory.isEmpty)
        harness.press("d", .command, keyCode: 2)
        #expect(textView.occurrenceAdded == [
            NSRange(location: 11, length: 3), NSRange(location: 7, length: 3),
        ])
        #expect(textView.string == "catcat cat cat")
        #expect(textView.occurrenceSelectionHistory.count == 1)
        #expect(harness.undoRegistrationCount == count)
    }

    @Test func mergedOccurrenceUndoRestoresDogAndASurvivingCat() throws {
        try assertMergedOccurrenceUndoRestoresDog(
            original: "cat   cat", replacement: "dogcatcat", survivingCat: 6
        )
    }

    @Test func mergedOccurrenceUndoRestoresDogWhenTheOnlySurvivingCatIsOutsideTheRange() throws {
        let harness = NativeEditorHarness(text: "cat123456789cat", debugManagedInputHistory: true)
        defer { harness.teardown() }
        let textView = try harness.focus()
        // A genuine nonempty substring session adds cat12, not a fabricated caret.
        textView.setSelectedRange(NSRange(location: 0, length: 3))
        harness.press("d", .command, keyCode: 2)
        #expect(textView.occurrenceWholeWord == false)
        #expect(textView.occurrenceAdded == [
            NSRange(location: 0, length: 3), NSRange(location: 12, length: 3),
        ])
        // Equal-width replacement preserves these exact ranges. The retained
        // cat12 survives outside the future merged cat0/dog/cat3 range.
        harness.model.text = "dogcatdogxxxcat"
        harness.update()
        let count = try #require(harness.undoRegistrationCount)
        #expect(textView.string == "dogcatdogxxxcat")
        #expect(textView.occurrenceTerm == nil)
        #expect(textView.occurrenceAdded.isEmpty)
        #expect(textView.occurrenceRestartSeed?.term == "cat")
        #expect(textView.occurrenceSelectionHistory.isEmpty)
        #expect(textView.selectedRanges.map(\.rangeValue) == [
            NSRange(location: 0, length: 3), NSRange(location: 12, length: 3),
        ])
        harness.press("d", .command, keyCode: 2)
        #expect(textView.occurrenceAdded == [
            NSRange(location: 12, length: 3), NSRange(location: 3, length: 3),
        ])
        #expect(textView.selectedRanges.map(\.rangeValue) == [
            NSRange(location: 0, length: 6), NSRange(location: 12, length: 3),
        ])
        #expect(harness.undoRegistrationCount == count)
        harness.press("u", .command, keyCode: 32)
        #expect(textView.string == "dogcatdogxxxcat")
        #expect(textView.occurrenceAdded == [NSRange(location: 12, length: 3)])
        #expect(textView.occurrenceAdded.last == NSRange(location: 12, length: 3))
        #expect(textView.occurrenceTerm == "cat")
        #expect(textView.occurrenceRestartSeed == nil)
        #expect(textView.occurrenceSelectionHistory.isEmpty)
        #expect(textView.selectedRanges.map(\.rangeValue) == [
            NSRange(location: 0, length: 3), NSRange(location: 12, length: 3),
        ])
        #expect(textView.selectedRange() == NSRange(location: 0, length: 3))
        #expect(textView.multiSelectionSnapshot.selections.map(\.range) == [
            NSRange(location: 0, length: 3), NSRange(location: 12, length: 3),
        ])
        #expect(textView.multiSelectionSnapshot.selections.map(\.isPrimary) == [true, false])
        #expect(textView.multiSelectionSnapshot.usesNativeRanges)
        #expect(textView.multiSelectionSnapshot.affinity == .downstream)
        #expect(textView.multiExtras.isEmpty)
        #expect(harness.undoRegistrationCount == count)
    }

    private func assertMergedOccurrenceUndoRestoresDog(
        original: String, replacement: String, survivingCat: Int
    ) throws {
        let harness = NativeEditorHarness(text: original, debugManagedInputHistory: true)
        defer { harness.teardown() }
        let textView = try harness.focus()
        // A nonempty selection establishes substring mode, then Add Next
        // genuinely acquires the next cat and records an occurrence session.
        textView.setSelectedRange(NSRange(location: 0, length: 3))
        harness.press("d", .command, keyCode: 2)
        harness.model.text = replacement
        harness.update()
        let count = try #require(harness.undoRegistrationCount)
        #expect(textView.occurrenceTerm == nil)
        #expect(textView.occurrenceAdded.isEmpty)
        #expect(textView.occurrenceRestartSeed?.term == "cat")
        #expect(textView.selectedRanges.map(\.rangeValue) == [
            NSRange(location: 0, length: 3), NSRange(location: survivingCat, length: 3),
        ])
        harness.press("d", .command, keyCode: 2)
        #expect(textView.occurrenceAdded == [
            NSRange(location: survivingCat, length: 3), NSRange(location: 3, length: 3),
        ])
        #expect(textView.selectedRanges.map(\.rangeValue) == [NSRange(location: 0, length: 9)])
        #expect(harness.undoRegistrationCount == count)
        harness.press("u", .command, keyCode: 32)
        #expect(textView.string == replacement)
        #expect(textView.occurrenceAdded == [NSRange(location: survivingCat, length: 3)])
        #expect(textView.occurrenceAdded.last == NSRange(location: survivingCat, length: 3))
        #expect(textView.selectedRanges.map(\.rangeValue) == [
            NSRange(location: 0, length: 3), NSRange(location: survivingCat, length: 3),
        ])
        #expect(textView.selectedRange() == NSRange(location: 0, length: 3))
        #expect(textView.multiSelectionSnapshot.selections.map(\.range) == [
            NSRange(location: 0, length: 3), NSRange(location: survivingCat, length: 3),
        ])
        #expect(textView.multiSelectionSnapshot.selections.map(\.isPrimary) == [true, false])
        #expect(textView.multiSelectionSnapshot.usesNativeRanges)
        #expect(textView.multiSelectionSnapshot.affinity == .downstream)
        #expect(textView.multiExtras.isEmpty)
        #expect(textView.occurrenceTerm == "cat")
        #expect(textView.occurrenceSelectionHistory.isEmpty)
        #expect(harness.undoRegistrationCount == count)
    }

    @Test func mergedOccurrenceUndoRestoresTheCustomEmptyExtra() throws {
        let harness = NativeEditorHarness(text: "x catcat", debugManagedInputHistory: true)
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.multiSetSelections([
            (range: NSRange(location: 0, length: 0), isPrimary: false),
            (range: NSRange(location: 2, length: 3), isPrimary: true),
        ])
        let before = textView.multiSelectionSnapshot
        #expect(!before.usesNativeRanges)
        #expect(before.affinity == .upstream)
        #expect(before.selections.map(\.isPrimary) == [false, true])
        harness.press("d", .command, keyCode: 2)
        #expect(textView.occurrenceAdded == [
            NSRange(location: 2, length: 3), NSRange(location: 5, length: 3),
        ])
        #expect(textView.selectedRanges.map(\.rangeValue) == [NSRange(location: 2, length: 6)])
        #expect(textView.multiExtras == [NSRange(location: 0, length: 0)])
        #expect(textView.multiSelectionSnapshot.selections.map(\.isPrimary) == [false, true])
        #expect(harness.undoRegistrationCount == 0)
        harness.press("u", .command, keyCode: 32)
        #expect(textView.string == "x catcat")
        #expect(textView.occurrenceAdded == [NSRange(location: 2, length: 3)])
        #expect(textView.occurrenceTerm == "cat")
        #expect(!textView.multiSelectionSnapshot.usesNativeRanges)
        #expect(textView.multiSelectionSnapshot.affinity == .upstream)
        #expect(textView.multiSelectionSnapshot.selections.map(\.range) == before.selections.map(\.range))
        #expect(textView.multiSelectionSnapshot.selections.map(\.isPrimary) == before.selections.map(\.isPrimary))
        #expect(textView.selectedRanges.map(\.rangeValue) == [NSRange(location: 2, length: 3)])
        #expect(textView.multiExtras == [NSRange(location: 0, length: 0)])
        #expect(textView.occurrenceSelectionHistory.isEmpty)
        #expect(harness.undoRegistrationCount == 0)
    }

    @Test func selectAllStartsAFreshSessionAndClearsTheRestartSeed() throws {
        let harness = NativeEditorHarness(text: "cat one cat", debugManagedInputHistory: true)
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        harness.press("d", .command, keyCode: 2)
        harness.press("d", .command, keyCode: 2)
        harness.model.text = "dog one cat"
        harness.update()
        #expect(textView.occurrenceTerm == nil)
        #expect(textView.occurrenceAdded.isEmpty)
        #expect(textView.occurrenceRestartSeed?.term == "cat")
        #expect(textView.undoManager?.canUndo == true)
        let replacementUndoCount = try #require(harness.undoRegistrationCount)
        // The actual native primary is dog, not a retained cat. Select All
        // starts that different dog session and consumes the pending cat seed.
        textView.skinnyDipSelectAllOccurrences(nil)
        #expect(textView.occurrenceRestartSeed == nil)
        #expect(textView.occurrenceTerm == "dog")
        #expect(textView.occurrenceAdded == [NSRange(location: 0, length: 3)])
        #expect(textView.selectedRanges.map(\.rangeValue) == [NSRange(location: 0, length: 3)])
        #expect(textView.string == "dog one cat")
        #expect(harness.undoRegistrationCount == replacementUndoCount)
    }

    @Test func singleMatchSelectAllReplacesCustomExtrasAndUsesOccurrenceUndo() throws {
        let harness = NativeEditorHarness(text: "x cat cat", debugManagedInputHistory: true)
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.multiSetSelections([
            (NSRange(location: 0, length: 0), false),
            (NSRange(location: 2, length: 3), true),
        ])
        harness.press("d", .command, keyCode: 2)
        #expect(textView.occurrenceAdded == [
            NSRange(location: 2, length: 3), NSRange(location: 6, length: 3),
        ])
        #expect(textView.multiExtras == [
            NSRange(location: 0, length: 0), NSRange(location: 2, length: 3),
        ])
        harness.model.text = "x cat dog"
        harness.update()
        let count = try #require(harness.undoRegistrationCount)
        #expect(textView.occurrenceRestartSeed?.term == "cat")
        #expect(textView.multiExtras == [
            NSRange(location: 0, length: 0), NSRange(location: 2, length: 3),
        ])
        #expect(textView.selectedRange() == NSRange(location: 6, length: 3))

        // Dog is the genuine new native primary, not the consumed cat seed.
        // Selecting its sole match must drop every unrelated custom selection.
        textView.skinnyDipSelectAllOccurrences(nil)
        #expect(textView.occurrenceTerm == "dog")
        #expect(textView.occurrenceRestartSeed == nil)
        #expect(textView.occurrenceAdded == [NSRange(location: 6, length: 3)])
        #expect(textView.multiExtras.isEmpty)
        #expect(textView.multiSanitizedSelections.map { [$0.range.location, $0.range.length, $0.isPrimary ? 1 : 0] } == [
            [6, 3, 1],
        ])
        #expect(textView.occurrenceSelectionHistory.isEmpty)
        #expect(textView.string == "x cat dog")
        #expect(harness.undoRegistrationCount == count)
        textView.skinnyDipUndoSelection(nil)
        #expect(textView.occurrenceTerm == nil)
        #expect(textView.occurrenceAdded.isEmpty)
        #expect(textView.multiExtras.isEmpty)
        #expect(textView.selectedRange() == NSRange(location: 6, length: 0))
        #expect(textView.string == "x cat dog")
        #expect(harness.undoRegistrationCount == count)
    }

    @Test func pluralRestatementComparesTheFullPrimaryAndExtrasSelection() throws {
        let harness = NativeEditorHarness(text: "cat one cat", debugManagedInputHistory: true)
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        harness.press("d", .command, keyCode: 2)
        textView.multiRestoreSelections(NativeEditorTextView.MultiSelectionSnapshot(
            selections: [
                (NSRange(location: 0, length: 3), false),
                (NSRange(location: 8, length: 3), true),
            ],
            affinity: textView.selectionAffinity
        ))
        let primary = textView.selectedRange()
        let extra = NSRange(location: 0, length: 3)
        let affinity = textView.selectionAffinity
        #expect(primary == NSRange(location: 8, length: 3))
        #expect(textView.selectedRanges.map(\.rangeValue) == [primary])
        #expect(textView.multiExtras == [extra])

        // AppKit accepts the primary first, then makes all nonempty ranges
        // native. That representation change does not change either selection
        // endpoint or the occurrence's current Source term.
        textView.setSelectedRanges([primary, extra].map { NSValue(range: $0) }, affinity: affinity, stillSelecting: false)
        #expect(textView.occurrenceTerm == "cat")
        #expect(textView.occurrenceAdded.isEmpty == false)
        #expect(textView.multiSanitizedSelections.map { [$0.range.location, $0.range.length, $0.isPrimary ? 1 : 0] } == [
            [0, 3, 0], [8, 3, 1],
        ])

        textView.setSelectedRanges([primary, NSRange(location: 0, length: 2)].map { NSValue(range: $0) }, affinity: affinity, stillSelecting: false)
        #expect(textView.occurrenceTerm == nil)
        #expect(textView.occurrenceAdded.isEmpty)

        // Reacquire a real session, then restore a nonempty cat primary plus a
        // genuinely disjoint empty extra. Restatement alone cannot create a term.
        textView.setSelectedRange(NSRange(location: 8, length: 3))
        harness.press("d", .command, keyCode: 2)
        #expect(textView.occurrenceTerm == "cat")
        textView.multiRestoreSelections(NativeEditorTextView.MultiSelectionSnapshot(
            selections: [
                (NSRange(location: 0, length: 0), false),
                (NSRange(location: 8, length: 3), true),
            ],
            affinity: textView.selectionAffinity
        ))
        let primaryWithEmptyExtra = textView.selectedRange()
        #expect(primaryWithEmptyExtra == NSRange(location: 8, length: 3))
        #expect(textView.multiExtras == [NSRange(location: 0, length: 0)])
        #expect(textView.occurrenceTerm == "cat")
        let restatementUndoCount = try #require(harness.undoRegistrationCount)
        // The incoming ranges and affinity are exactly the retained state, but
        // AppKit cannot keep the empty extra. This is an external collapse, not
        // an unchanged restatement; the complete selection and session must agree.
        textView.setSelectedRanges(
            [primaryWithEmptyExtra, NSRange(location: 0, length: 0)].map { NSValue(range: $0) },
            affinity: textView.selectionAffinity, stillSelecting: false
        )
        #expect(textView.occurrenceTerm == nil)
        #expect(textView.occurrenceAdded.isEmpty)
        #expect(textView.occurrenceRestartSeed == nil)
        #expect(textView.multiExtras.isEmpty)
        #expect(textView.selectedRanges.map(\.rangeValue) == [NSRange(location: 8, length: 3)])
        #expect(textView.multiSanitizedSelections.map { [$0.range.location, $0.range.length, $0.isPrimary ? 1 : 0] } == [
            [8, 3, 1],
        ])
        #expect(textView.string == "cat one cat")
        #expect(harness.undoRegistrationCount == restatementUndoCount)
        // The entire scenario is selection/session work: no Source or
        // attributed-string edit, hence no earlier hidden registration either.
        #expect(textView.undoManager?.canUndo == false)
    }

    @Test func nativeOccurrenceUndoRestoresRecordedPrimaryAndSession() throws {
        let harness = NativeEditorHarness(text: "cat one cat cat", debugManagedInputHistory: true)
        defer { harness.teardown() }
        let textView = try harness.focus()
        let caret0 = NSRange(location: 0, length: 0)
        let cat0 = NSRange(location: 0, length: 3)
        let cat8 = NSRange(location: 8, length: 3)
        let cat12 = NSRange(location: 12, length: 3)
        let undoCount = try #require(harness.undoRegistrationCount)

        // Acquire a genuine session before constructing the exact predecessor.
        textView.setSelectedRange(caret0)
        harness.press("d", .command, keyCode: 2)
        textView.multiRestoreSelections(NativeEditorTextView.MultiSelectionSnapshot(
            selections: [(cat0, false), (cat8, true)],
            affinity: .upstream
        ))
        textView.setSelectedRanges(
            [cat8, cat0].map { NSValue(range: $0) },
            affinity: .upstream, stillSelecting: false
        )

        let assertNativePredecessor = {
            // AppKit owns the physical document-first primary. The validated
            // semantic primary remains cat8, with the original flags intact.
            #expect(textView.selectedRange() == cat0)
            // The pinned acquisition step's predecessor remains the lone
            // caret. The semantic cat8 belongs to the current logical state.
            #expect(textView.occurrenceSelectionHistory.last?.before.selections.selections.map {
                [$0.range.location, $0.range.length, $0.isPrimary ? 1 : 0]
            } == [[0, 0, 1]])
            #expect(textView.validatedOccurrenceLogicalPrimary(
                ranges: textView.selectedRanges.map(\.rangeValue)
            ) == cat8)
            #expect(textView.selectedRanges.map(\.rangeValue) == [cat0, cat8])
            #expect(textView.multiSanitizedSelections.map { [$0.range.location, $0.range.length, $0.isPrimary ? 1 : 0] } == [
                [0, 3, 0], [8, 3, 1],
            ])
            #expect(textView.multiSelectionSnapshot.usesNativeRanges)
            #expect(textView.multiExtras.isEmpty)
            #expect(textView.selectionAffinity == .upstream)
            #expect(textView.occurrenceTerm == "cat")
            #expect(textView.occurrenceWholeWord)
            #expect(textView.occurrenceAdded == [cat0])
            #expect(textView.occurrenceSearchCursor == caret0)
            #expect(textView.string == "cat one cat cat")
            #expect(harness.undoRegistrationCount == undoCount)
        }
        assertNativePredecessor()

        let addCat12 = {
            harness.press("d", .command, keyCode: 2)
            #expect(textView.occurrenceAdded == [cat0, cat12])
            // Each Add predecessor retains the validated semantic cat8 even
            // though the newly written native addition has physical cat0.
            #expect(textView.occurrenceSelectionHistory.last?.before.selections.selections.map {
                [$0.range.location, $0.range.length, $0.isPrimary ? 1 : 0]
            } == [[0, 3, 0], [8, 3, 1]])
            #expect(textView.occurrenceSearchCursor == cat12)
            #expect(textView.selectedRanges.map(\.rangeValue) == [cat0, cat8, cat12])
            // New native additions keep their established document-first primary.
            #expect(textView.selectedRange() == cat0)
            #expect(textView.selectionAffinity == .downstream)
            #expect(textView.multiSelectionSnapshot.usesNativeRanges)
            #expect(textView.occurrenceTerm == "cat")
            #expect(textView.occurrenceWholeWord)
            #expect(textView.string == "cat one cat cat")
            #expect(harness.undoRegistrationCount == undoCount)
        }
        addCat12()

        // Exact Undo restores semantic cat8; native primary remains cat0.
        harness.press("u", .command, keyCode: 32)
        assertNativePredecessor()

        // The restored logical cursor, not native primary8, drives the next addition.
        addCat12()
        harness.press("u", .command, keyCode: 32)
        assertNativePredecessor()
        #expect(textView.undoManager?.canUndo == false)
    }

    @Test func ordinaryBacktickRetainsRestoredOccurrencePrimaryAcrossTextUndoRedo() throws {
        let harness = NativeEditorHarness(text: "cat one cat cat", debugManagedInputHistory: true)
        defer { harness.teardown() }
        let textView = try harness.focus()
        let cat0 = NSRange(location: 0, length: 3)
        let cat8 = NSRange(location: 8, length: 3)
        let cat12 = NSRange(location: 12, length: 3)
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        harness.press("d", .command, keyCode: 2)
        textView.multiRestoreSelections(NativeEditorTextView.MultiSelectionSnapshot(
            selections: [(cat0, false), (cat8, true)], affinity: .upstream
        ))
        textView.setSelectedRanges(
            [cat8, cat0].map { NSValue(range: $0) },
            affinity: .upstream, stillSelecting: false
        )
        harness.press("d", .command, keyCode: 2)
        #expect(textView.occurrenceAdded == [cat0, cat12])

        // Start from the actual restored predecessor, not a document-first
        // reconstruction: cat8 is semantic primary while native remains cat0.
        harness.press("u", .command, keyCode: 32)
        #expect(textView.occurrenceTerm == "cat")
        #expect(textView.occurrenceSearchCursor == NSRange(location: 0, length: 0))
        #expect(textView.occurrenceAdded == [cat0])
        #expect(!textView.occurrenceSelectionHistory.isEmpty)
        #expect(textView.multiSelections.first(where: \.isPrimary)?.range == cat8)
        #expect(textView.selectedRange() == cat0)
        #expect(textView.selectedRanges.map(\.rangeValue) == [cat0, cat8])

        // Core's salient primary cat8 must map forward to cat11, while the
        // physical native primary remains cat0. Press the real Backtick key.
        let state = EditorState(
            text: textView.string, selections: [0..<3, 8..<11], primaryIndex: 1
        )
        let coreAfter = try #require(MarkdownEditing.typeBacktick(in: state)).applied(to: state)
        #expect(coreAfter == EditorState(
            text: "`cat` one `cat` cat", selections: [1..<4, 11..<14], primaryIndex: 1
        ))
        let registrations = try #require(harness.undoRegistrationCount)
        harness.event { harness.press("`", [], keyCode: 50) }
        #expect(harness.undoRegistrationCount == registrations + 1)
        let wrapped0 = NSRange(location: 1, length: 3)
        let wrapped8 = NSRange(location: 11, length: 3)
        let assertForward = {
            // Wrapping preserves the three selected UTF-16 units, so the
            // delimiters are outside both ranges and the second cat moves to 11.
            #expect(textView.string == "`cat` one `cat` cat")
            #expect(textView.selectedRanges.map(\.rangeValue) == [wrapped0, wrapped8])
            #expect(textView.selectedRange() == wrapped0)
            #expect(textView.multiSelections.first(where: \.isPrimary)?.range == wrapped8)
            #expect(textView.validatedTextEditLogicalPrimary(
                ranges: textView.selectedRanges.map(\.rangeValue)
            ) == wrapped8)
            #expect(textView.occurrenceTerm == nil)
            #expect(textView.occurrenceSelectionOwner == nil)
            #expect(textView.occurrenceRestartSeed == nil)
            #expect(textView.occurrenceSearchCursor == nil)
            #expect(textView.occurrenceSelectionHistory.isEmpty)
            #expect(textView.occurrenceSelectAllHistory == nil)
            #expect(textView.occurrenceAdded.isEmpty)
        }
        assertForward()

        let undoManager = try #require(textView.undoManager)
        undoManager.undo()
        #expect(textView.string == "cat one cat cat")
        #expect(textView.selectedRanges.map(\.rangeValue) == [cat0, cat8])
        #expect(textView.selectedRange() == cat0)
        #expect(textView.multiSelections.first(where: \.isPrimary)?.range == cat8)
        #expect(textView.validatedTextEditLogicalPrimary(
            ranges: textView.selectedRanges.map(\.rangeValue)
        ) == cat8)
        #expect(textView.occurrenceTerm == nil)
        #expect(textView.occurrenceSelectionOwner == nil)
        #expect(textView.occurrenceRestartSeed == nil)
        #expect(textView.occurrenceSearchCursor == nil)
        #expect(textView.occurrenceSelectionHistory.isEmpty)
        #expect(textView.occurrenceSelectAllHistory == nil)
        #expect(textView.occurrenceAdded.isEmpty)

        undoManager.redo()
        assertForward()

        // With no live occurrence session, Esc retires the edit's semantic
        // declaration but first captures its current nonfirst destination.
        let forwardSnapshot = textView.multiSelectionSnapshot
        textView.cancelOperation(nil)
        #expect(textView.string == "`cat` one `cat` cat")
        #expect(textView.selectedRange() == wrapped8)
        #expect(textView.selectedRanges.map(\.rangeValue) == [wrapped8])
        #expect(textView.multiSelectionSnapshot.logicalPrimaryAfterTextEdit == nil)
        #expect(textView.multiSelectionSnapshot.textEditSource == nil)
        #expect(textView.occurrenceAdded.isEmpty)
        #expect(textView.occurrenceTerm == nil)
        #expect(harness.undoRegistrationCount == registrations + 3)
        #expect(textView.multiRestoreSelections(forwardSnapshot))
        assertForward()

        // Starting a fresh occurrence session retires the text declaration,
        // not the semantic primary. Its exact Add predecessor retains cat11.
        harness.press("d", .command, keyCode: 2)
        let wrapped16 = NSRange(location: 16, length: 3)
        #expect(textView.occurrenceTerm == "cat")
        #expect(textView.occurrenceSearchCursor == wrapped16)
        #expect(textView.occurrenceAdded == [wrapped0, wrapped8, wrapped16])
        #expect(textView.selectedRange() == wrapped0)
        #expect(textView.selectedRanges.map(\.rangeValue) == [wrapped0, wrapped8, wrapped16])
        #expect(textView.occurrenceSelectionHistory.last?.before.term == "cat")
        #expect(textView.occurrenceSelectionHistory.last?.before.added == [wrapped0, wrapped8])
        #expect(textView.occurrenceSelectionHistory.last?.before.searchCursor == wrapped8)
        #expect(textView.occurrenceSelectionHistory.last?.before.selections.selections.map {
            [$0.range.location, $0.range.length, $0.isPrimary ? 1 : 0]
        } == [[1, 3, 0], [11, 3, 1]])
        #expect(harness.undoRegistrationCount == registrations + 3)
        harness.press("u", .command, keyCode: 32)
        #expect(textView.selectedRange() == wrapped0)
        #expect(textView.selectedRanges.map(\.rangeValue) == [wrapped0, wrapped8])
        #expect(textView.multiSelections.map { [$0.range.location, $0.range.length, $0.isPrimary ? 1 : 0] } == [
            [1, 3, 0], [11, 3, 1],
        ])
        #expect(textView.occurrenceTerm == "cat")
        #expect(textView.occurrenceSelectionOwner != nil)
        #expect(textView.occurrenceSearchCursor == wrapped8)
        #expect(textView.occurrenceAdded == [wrapped0, wrapped8])
        #expect(textView.occurrenceSelectionHistory.isEmpty)
        #expect(textView.validatedTextEditLogicalPrimary(
            ranges: textView.selectedRanges.map(\.rangeValue)
        ) == nil)
        #expect(harness.undoRegistrationCount == registrations + 3)

        // The all-literal raw fallback is a separate real input on the exact
        // restored cat1/cat11 predecessor. Core correctly declines both raw
        // replacements; one native edit replaces them with two literal ticks.
        let literalSource = "`cat` one `cat` cat"
        let literalHarness = NativeEditorHarness(text: literalSource, debugManagedInputHistory: true)
        defer { literalHarness.teardown() }
        let literalEditor = try literalHarness.focus()
        let cat1 = NSRange(location: 1, length: 3)
        let cat11 = NSRange(location: 11, length: 3)
        let cat16 = NSRange(location: 16, length: 3)
        literalEditor.setSelectedRange(NSRange(location: 1, length: 0))
        literalHarness.press("d", .command, keyCode: 2)
        literalEditor.multiRestoreSelections(NativeEditorTextView.MultiSelectionSnapshot(
            selections: [(cat1, false), (cat11, true)], affinity: .upstream
        ))
        literalEditor.setSelectedRanges(
            [cat11, cat1].map { NSValue(range: $0) },
            affinity: .upstream, stillSelecting: false
        )
        literalHarness.press("d", .command, keyCode: 2)
        #expect(literalEditor.occurrenceAdded == [cat1, cat16])
        literalHarness.press("u", .command, keyCode: 32)
        #expect(literalEditor.occurrenceTerm == "cat")
        #expect(literalEditor.occurrenceAdded == [cat1])
        #expect(literalEditor.occurrenceSearchCursor == NSRange(location: 1, length: 0))
        #expect(literalEditor.validatedOccurrenceLogicalPrimary(
            ranges: literalEditor.selectedRanges.map(\.rangeValue)
        ) == cat11)
        let literalCore = EditorState(text: literalSource, selections: [1..<4, 11..<14], primaryIndex: 1)
        #expect(MarkdownEditing.typeBacktick(in: literalCore) == nil)
        let literalForward = "``` one ``` cat"
        let literalReplacement = TextEdit(
            spans: [TextEdit.Span(range: 1..<4, replacement: "`"),
                    TextEdit.Span(range: 11..<14, replacement: "`")],
            selections: [2..<2, 10..<10], primaryIndex: 1
        )
        #expect(literalReplacement.applied(to: literalCore).text == literalForward)
        let literalCoreInverse = literalReplacement.inverse(from: literalCore)
        // These are the two inserted ticks, not the untouched closing
        // delimiters at 2 and 10. The carets after the insertions are 2/10;
        // the inverse removals are 1..<2/9..<10, with the first delta -2.
        #expect(literalCoreInverse.spans == [
            TextEdit.Span(range: 1..<2, replacement: "cat"),
            TextEdit.Span(range: 9..<10, replacement: "cat"),
        ])
        #expect(literalCoreInverse.applied(to: literalReplacement.applied(to: literalCore)) == literalCore)
        let literalBefore = literalEditor.multiSelectionSnapshot
        // Live occurrence identity is not already an independent text proof.
        #expect(literalBefore.logicalPrimaryAfterTextEdit == nil)
        #expect(literalBefore.textEditSource == nil)
        #expect(literalEditor.selectedRange() == cat1)
        #expect(literalEditor.selectedRanges.map(\.rangeValue) == [cat1, cat11])
        let literalProposals = literalHarness.coordinator.nativeLiteralDelegateCallCount
        let literalRegistrations = try #require(literalHarness.undoRegistrationCount)
        literalHarness.event { literalHarness.press("`", [], keyCode: 50) }
        let literalCarets = [NSRange(location: 2, length: 0), NSRange(location: 10, length: 0)]
        let assertLiteralForward = {
            #expect(literalEditor.string == literalForward)
            #expect(literalEditor.selectedRanges.map(\.rangeValue) == [literalCarets[1]])
            #expect(literalEditor.selectedRange() == literalCarets[1])
            #expect(literalEditor.multiExtras == [literalCarets[0]])
            #expect(literalEditor.multiSelections.map(\.range) == literalCarets)
            #expect(literalEditor.multiSelections.map(\.isPrimary) == [false, true])
            #expect(literalEditor.validatedTextEditLogicalPrimary(
                ranges: literalEditor.selectedRanges.map(\.rangeValue)
            ) == literalCarets[1])
            #expect(literalEditor.multiSelectionSnapshot.logicalPrimaryAfterTextEdit == literalCarets[1])
            #expect(literalEditor.multiSelectionSnapshot.textEditSource == literalEditor.string)
            #expect(literalEditor.occurrenceTerm == nil)
            #expect(literalEditor.occurrenceSelectionOwner == nil)
            #expect(literalEditor.occurrenceRestartSeed == nil)
            #expect(literalEditor.occurrenceSearchCursor == nil)
            #expect(literalEditor.occurrenceSelectionHistory.isEmpty)
            #expect(literalEditor.occurrenceSelectAllHistory == nil)
            #expect(literalEditor.occurrenceAdded.isEmpty)
        }
        assertLiteralForward()
        #expect(literalHarness.coordinator.nativeLiteralDelegateCallCount == literalProposals + 2)
        #expect(literalHarness.undoRegistrationCount == literalRegistrations + 1)

        let literalUndoManager = try #require(literalEditor.undoManager)
        literalUndoManager.undo()
        var literalInverse = literalBefore
        literalInverse.logicalPrimaryAfterTextEdit = cat11
        literalInverse.textEditSource = literalSource
        #expect(literalEditor.string == literalSource)
        #expect(literalEditor.selectedRange() == cat1)
        #expect(literalEditor.selectedRanges.map(\.rangeValue) == [cat1, cat11])
        #expect(literalEditor.multiSelectionSnapshotsEqual(literalEditor.multiSelectionSnapshot, literalInverse))
        #expect(literalEditor.validatedTextEditLogicalPrimary(
            ranges: literalEditor.selectedRanges.map(\.rangeValue)
        ) == cat11)
        #expect(literalEditor.occurrenceTerm == nil)
        #expect(literalEditor.occurrenceSelectionOwner == nil)
        #expect(literalEditor.occurrenceRestartSeed == nil)
        #expect(literalEditor.occurrenceSearchCursor == nil)
        #expect(literalEditor.occurrenceSelectionHistory.isEmpty)
        #expect(literalEditor.occurrenceSelectAllHistory == nil)
        #expect(literalEditor.occurrenceAdded.isEmpty)
        literalUndoManager.redo()
        assertLiteralForward()
        #expect(literalHarness.undoRegistrationCount == literalRegistrations + 3)

        // Ordinary typing is not a Backtick-only exception. Start from a real
        // restored occurrence owner; q replaces both selected words, and Undo
        // restores their exact native ranges and semantic primary without a session.
        let qSource = "cat one cat cat"
        let qHarness = NativeEditorHarness(text: qSource, debugManagedInputHistory: true)
        defer { qHarness.teardown() }
        let qEditor = try qHarness.focus()
        let qCat0 = NSRange(location: 0, length: 3)
        let qCat8 = NSRange(location: 8, length: 3)
        qEditor.setSelectedRange(NSRange(location: 0, length: 0))
        qHarness.press("d", .command, keyCode: 2)
        qEditor.multiRestoreSelections(NativeEditorTextView.MultiSelectionSnapshot(
            selections: [(qCat0, false), (qCat8, true)], affinity: .upstream
        ))
        qEditor.setSelectedRanges(
            [qCat8, qCat0].map { NSValue(range: $0) },
            affinity: .upstream, stillSelecting: false
        )
        qHarness.press("d", .command, keyCode: 2)
        qHarness.press("u", .command, keyCode: 32)
        #expect(qEditor.occurrenceTerm == "cat")
        #expect(qEditor.validatedOccurrenceLogicalPrimary(
            ranges: qEditor.selectedRanges.map(\.rangeValue)
        ) == qCat8)
        #expect(qEditor.textEditLogicalPrimary == nil)
        let qBefore = qEditor.multiSelectionSnapshot
        var qInverse = qBefore
        qInverse.logicalPrimaryAfterTextEdit = qCat8
        qInverse.textEditSource = qSource
        #expect(qBefore.logicalPrimaryAfterTextEdit == nil)
        #expect(qBefore.textEditSource == nil)
        #expect(qEditor.selectedRange() == qCat0)
        let qState = EditorState(text: qSource, selections: [0..<3, 8..<11], primaryIndex: 1)
        let qEdit = TextEdit(
            spans: [TextEdit.Span(range: 0..<3, replacement: "q"),
                    TextEdit.Span(range: 8..<11, replacement: "q")],
            selections: [1..<1, 7..<7], primaryIndex: 1
        )
        #expect(qEdit.applied(to: qState) == EditorState(
            text: "q one q cat", selections: [1..<1, 7..<7], primaryIndex: 1
        ))
        #expect(qEdit.inverse(from: qState).applied(to: qEdit.applied(to: qState)) == qState)
        let qUndoManager = try #require(qEditor.undoManager)
        let qRegistrations = try #require(qHarness.undoRegistrationCount)
        let qProposals = qHarness.coordinator.debugTextProposalHistory.count
        let qForwardProposals = [
            NativeEditorView.Coordinator.DebugTextProposal(
                range: NSRange(location: 8, length: 3), replacement: "q"
            ),
            NativeEditorView.Coordinator.DebugTextProposal(
                range: NSRange(location: 0, length: 3), replacement: "q"
            ),
        ]
        qHarness.event { qHarness.press("q", [], keyCode: 12) }
        let assertQForward = {
            #expect(qEditor.string == "q one q cat")
            #expect(qEditor.selectedRange() == NSRange(location: 7, length: 0))
            #expect(qEditor.multiExtras == [NSRange(location: 1, length: 0)])
            #expect(qEditor.multiSelections.map(\.range) == [
                NSRange(location: 1, length: 0), NSRange(location: 7, length: 0),
            ])
            #expect(qEditor.multiSelections.map(\.isPrimary) == [false, true])
            #expect(qEditor.validatedTextEditLogicalPrimary(
                ranges: qEditor.selectedRanges.map(\.rangeValue)
            ) == NSRange(location: 7, length: 0))
            #expect(qEditor.occurrenceTerm == nil)
            #expect(qEditor.occurrenceSelectionOwner == nil)
            #expect(qEditor.selectionAffinity == .upstream)
            #expect(qEditor.multiSelectionSnapshot.textEditSource == "q one q cat")
        }
        assertQForward()
        #expect(qHarness.undoRegistrationCount == qRegistrations + 1)
        #expect(qHarness.coordinator.debugTextProposalHistory.last == qForwardProposals)
        #expect(qHarness.coordinator.debugTextProposalHistory.count == qProposals + 1)
        qUndoManager.undo()
        #expect(qEditor.string == qSource)
        #expect(qEditor.selectedRange() == qCat0)
        #expect(qEditor.selectedRanges.map(\.rangeValue) == [qCat0, qCat8])
        #expect(qEditor.validatedTextEditLogicalPrimary(
            ranges: qEditor.selectedRanges.map(\.rangeValue)
        ) == qCat8)
        #expect(qEditor.multiSelectionSnapshotsEqual(qEditor.multiSelectionSnapshot, qInverse))
        #expect(qEditor.occurrenceTerm == nil)
        #expect(qEditor.occurrenceSelectionOwner == nil)
        #expect(qEditor.selectionAffinity == .upstream)
        #expect(qHarness.undoRegistrationCount == qRegistrations + 2)
        #expect(qHarness.coordinator.debugTextProposalHistory.last == [
            NativeEditorView.Coordinator.DebugTextProposal(
                range: NSRange(location: 6, length: 1), replacement: "cat"
            ),
            NativeEditorView.Coordinator.DebugTextProposal(
                range: NSRange(location: 0, length: 1), replacement: "cat"
            ),
        ])
        #expect(qHarness.coordinator.debugTextProposalHistory.count == qProposals + 2)
        qUndoManager.redo()
        assertQForward()
        #expect(qHarness.undoRegistrationCount == qRegistrations + 3)
        #expect(qHarness.coordinator.debugTextProposalHistory.last == qForwardProposals)
        #expect(qHarness.coordinator.debugTextProposalHistory.count == qProposals + 3)

        // Each case acquires first+second, then adds and removes the third.
        // Its real restored predecessor therefore has exactly two native cats,
        // with the second as semantic primary; the third cat remains unselected.
        let mixedCases: [(source: String, cats: [NSRange], forward: String, ranges: [NSRange])] = [
            ("cat one `cat` cat", [NSRange(location: 0, length: 3),
                                  NSRange(location: 9, length: 3), NSRange(location: 14, length: 3)],
             "`cat` one ``` cat", [NSRange(location: 1, length: 3),
                                  NSRange(location: 12, length: 0)]),
            ("`cat` one cat cat", [NSRange(location: 1, length: 3),
                                  NSRange(location: 10, length: 3), NSRange(location: 14, length: 3)],
             "``` one `cat` cat", [NSRange(location: 2, length: 0),
                                  NSRange(location: 9, length: 3)]),
            ("cat `one` cat cat", [NSRange(location: 0, length: 3),
                                 NSRange(location: 10, length: 3), NSRange(location: 14, length: 3)],
             "`cat` `one` `cat` cat", [NSRange(location: 1, length: 3),
                                      NSRange(location: 13, length: 3)]),
        ]
        for mixed in mixedCases {
            let mixedHarness = NativeEditorHarness(
                text: mixed.source, debugManagedInputHistory: true
            )
            defer { mixedHarness.teardown() }
            let mixedEditor = try mixedHarness.focus()
            let first = mixed.cats[0]
            let second = mixed.cats[1]
            let third = mixed.cats[2]
            mixedEditor.setSelectedRange(first)
            mixedHarness.press("d", .command, keyCode: 2)
            mixedEditor.multiRestoreSelections(NativeEditorTextView.MultiSelectionSnapshot(
                selections: [(first, false), (second, true)], affinity: .upstream
            ))
            mixedEditor.setSelectedRanges(
                [second, first].map { NSValue(range: $0) },
                affinity: .upstream, stillSelecting: false
            )
            mixedHarness.press("d", .command, keyCode: 2)
            #expect(mixedEditor.occurrenceAdded == [first, second, third])
            mixedHarness.press("d", .command, keyCode: 2)
            #expect(mixedEditor.occurrenceAdded == [first, second, third])
            mixedHarness.press("u", .command, keyCode: 32)
            #expect(mixedEditor.multiSelections.first(where: \.isPrimary)?.range == second)
            #expect(mixedEditor.selectedRanges.map(\.rangeValue) == [first, second])
            #expect(mixedEditor.occurrenceAdded == [first, second])
            #expect(mixedEditor.occurrenceSearchCursor == second)
            #expect(mixedEditor.validatedOccurrenceLogicalPrimary(
                ranges: mixedEditor.selectedRanges.map(\.rangeValue)
            ) == second)
            // Verify this complete two-cat native predecessor against Core
            // before asking AppKit to project it. The third cat is not a Core
            // selection and must not be wrapped or removed by this expectation.
            let coreBefore = EditorState(
                text: mixed.source,
                selections: [first, second].map { $0.location..<NSMaxRange($0) },
                primaryIndex: 1
            )
            let coreEdit = try #require(MarkdownEditing.typeBacktick(in: coreBefore))
            let coreAfter = coreEdit.applied(to: coreBefore)
            #expect(coreAfter.text == mixed.forward)
            #expect(coreAfter.selections.map {
                NSRange(location: $0.lowerBound, length: $0.count)
            } == mixed.ranges)
            #expect(coreAfter.primaryIndex == 1)
            #expect(coreEdit.inverse(from: coreBefore).applied(to: coreAfter) == coreBefore)
            let mixedBefore = mixedEditor.multiSelectionSnapshot
            #expect(mixedBefore.selections.map { $0.range } == [first, second])
            #expect(mixedBefore.usesNativeRanges)
            #expect(mixedBefore.logicalPrimaryAfterTextEdit == nil)
            let mixedRegistrations = try #require(mixedHarness.undoRegistrationCount)
            mixedHarness.event { mixedHarness.press("`", [], keyCode: 50) }
            #expect(mixedEditor.string == mixed.forward)
            #expect(mixedEditor.multiSelections.map(\.range) == mixed.ranges)
            #expect(mixedEditor.multiSelections.map(\.isPrimary) == [false, true])
            let primary = mixed.ranges[1]
            let nativeOutput = mixed.ranges.allSatisfy { $0.length > 0 }
            #expect(mixedEditor.multiSelectionSnapshot.usesNativeRanges == nativeOutput)
            if nativeOutput {
                #expect(mixedEditor.selectedRange() == mixed.ranges[0])
                #expect(mixedEditor.multiExtras.isEmpty)
            } else {
                #expect(mixedEditor.selectedRange() == primary)
                #expect(mixedEditor.multiExtras == [mixed.ranges[0]])
            }
            #expect(mixedEditor.validatedTextEditLogicalPrimary(
                ranges: mixedEditor.selectedRanges.map(\.rangeValue)
            ) == primary)
            #expect(mixedEditor.occurrenceTerm == nil)
            #expect(mixedHarness.undoRegistrationCount == mixedRegistrations + 1)
            let forward = mixedEditor.multiSelectionSnapshot
            let mixedUndo = try #require(mixedEditor.undoManager)
            mixedUndo.undo()
            #expect(mixedEditor.string == mixed.source)
            #expect(mixedEditor.selectedRanges.map(\.rangeValue) == [first, second])
            var inverse = mixedBefore
            inverse.logicalPrimaryAfterTextEdit = second
            inverse.textEditSource = mixed.source
            #expect(mixedEditor.multiSelectionSnapshotsEqual(mixedEditor.multiSelectionSnapshot, inverse))
            #expect(mixedEditor.occurrenceTerm == nil)
            #expect(mixedHarness.undoRegistrationCount == mixedRegistrations + 2)
            mixedUndo.redo()
            #expect(mixedEditor.multiSelectionSnapshotsEqual(mixedEditor.multiSelectionSnapshot, forward))
            #expect(mixedHarness.undoRegistrationCount == mixedRegistrations + 3)
        }

        // A physical-first occurrence owner may have other session history,
        // but only a distinct semantic primary would need a Source proof.
        let physicalSource = "cat one cat cat"
        let physicalCats = [NSRange(location: 0, length: 3),
                            NSRange(location: 8, length: 3), NSRange(location: 12, length: 3)]
        let physicalHarness = NativeEditorHarness(
            text: physicalSource, debugManagedInputHistory: true
        )
        defer { physicalHarness.teardown() }
        let physicalEditor = try physicalHarness.focus()
        physicalEditor.setSelectedRange(physicalCats[0])
        physicalHarness.press("l", [.command, .shift], keyCode: 37)
        #expect(physicalEditor.selectedRange() == physicalCats[0])
        #expect(physicalEditor.selectedRanges.map(\.rangeValue) == physicalCats)
        // Select All has the native document-first primary, not a distinct
        // semantic identity. This is an ordinary three-way Core wrap, not the
        // raw-literal fallback: it makes six real delimiter proposals and
        // needs no Source-bound text-edit declaration.
        let physicalBefore = physicalEditor.multiSelectionSnapshot
        #expect(physicalBefore.logicalPrimaryAfterTextEdit == nil)
        #expect(physicalBefore.textEditSource == nil)
        let physicalCore = EditorState(
            text: physicalSource, selections: [0..<3, 8..<11, 12..<15], primaryIndex: 0
        )
        let physicalEdit = try #require(MarkdownEditing.typeBacktick(in: physicalCore))
        let physicalCoreAfter = physicalEdit.applied(to: physicalCore)
        let physicalForward = "`cat` one `cat` `cat`"
        #expect(physicalCoreAfter == EditorState(
            text: physicalForward, selections: [1..<4, 11..<14, 17..<20], primaryIndex: 0
        ))
        #expect(physicalEdit.inverse(from: physicalCore).applied(to: physicalCoreAfter) == physicalCore)
        let physicalProposals = physicalHarness.coordinator.nativeLiteralDelegateCallCount
        let physicalRegistrations = try #require(physicalHarness.undoRegistrationCount)
        let assertNoSemanticDeclaration = {
            #expect(physicalEditor.multiSelectionSnapshot.logicalPrimaryAfterTextEdit == nil)
            #expect(physicalEditor.multiSelectionSnapshot.textEditSource == nil)
        }
        physicalHarness.event { physicalHarness.press("`", [], keyCode: 50) }
        #expect(physicalHarness.coordinator.nativeLiteralDelegateCallCount == physicalProposals + 6)
        #expect(physicalHarness.undoRegistrationCount == physicalRegistrations + 1)
        #expect(physicalEditor.string == physicalForward)
        #expect(physicalEditor.selectedRanges.map(\.rangeValue) == [
            NSRange(location: 1, length: 3), NSRange(location: 11, length: 3),
            NSRange(location: 17, length: 3),
        ])
        #expect(physicalEditor.multiSelectionSnapshot.usesNativeRanges)
        #expect(physicalEditor.occurrenceTerm == nil)
        #expect(physicalEditor.occurrenceSelectionOwner == nil)
        assertNoSemanticDeclaration()
        let physicalUndo = try #require(physicalEditor.undoManager)
        physicalUndo.undo()
        #expect(physicalHarness.undoRegistrationCount == physicalRegistrations + 2)
        #expect(physicalEditor.string == physicalSource)
        #expect(physicalEditor.multiSelectionSnapshotsEqual(
            physicalEditor.multiSelectionSnapshot, physicalBefore
        ))
        #expect(physicalEditor.selectedRanges.map(\.rangeValue) == physicalCats)
        #expect(physicalEditor.occurrenceSelectionOwner == nil)
        assertNoSemanticDeclaration()
        physicalUndo.redo()
        #expect(physicalEditor.string == physicalForward)
        #expect(physicalHarness.undoRegistrationCount == physicalRegistrations + 3)
        assertNoSemanticDeclaration()

        // Keep the Select All control above. A genuine physical-first owner
        // from Add/Add/Undo must not be mistaken for a semantic text proof.
        let ownedSource = "cat cat cat"
        let ownedHarness = NativeEditorHarness(text: ownedSource, debugManagedInputHistory: true)
        defer { ownedHarness.teardown() }
        let ownedEditor = try ownedHarness.focus()
        let ownedCats = [NSRange(location: 0, length: 3), NSRange(location: 4, length: 3), NSRange(location: 8, length: 3)]
        ownedEditor.setSelectedRange(NSRange(location: 4, length: 0))
        ownedHarness.press("d", .command, keyCode: 2)
        ownedHarness.press("d", .command, keyCode: 2)
        ownedHarness.press("d", .command, keyCode: 2)
        ownedHarness.press("u", .command, keyCode: 32)
        #expect(ownedEditor.occurrenceAdded == Array(ownedCats[1...2]))
        #expect(ownedEditor.selectedRange() == ownedCats[1])
        #expect(ownedEditor.validatedOccurrenceLogicalPrimary(
            ranges: ownedEditor.selectedRanges.map(\.rangeValue)
        ) == ownedCats[1])
        #expect(ownedEditor.textEditLogicalPrimary == nil)
        #expect(ownedEditor.validatedTextEditLogicalPrimary(
            ranges: ownedEditor.selectedRanges.map(\.rangeValue)
        ) == nil)
        #expect(ownedEditor.multiSelectionSnapshot.logicalPrimaryAfterTextEdit == nil)
        #expect(ownedEditor.multiSelectionSnapshot.textEditSource == nil)
        let ownedBefore = ownedEditor.multiSelectionSnapshot
        let ownedRegistrations = try #require(ownedHarness.undoRegistrationCount)
        ownedHarness.event { ownedHarness.press("`", [], keyCode: 50) }
        #expect(ownedEditor.string == "cat `cat` `cat`")
        #expect(ownedEditor.selectedRanges.map(\.rangeValue) == [
            NSRange(location: 5, length: 3), NSRange(location: 11, length: 3),
        ])
        #expect(ownedEditor.multiSelections.map(\.isPrimary) == [true, false])
        #expect(ownedHarness.undoRegistrationCount == ownedRegistrations + 1)
        #expect(ownedEditor.multiSelectionSnapshot.logicalPrimaryAfterTextEdit == nil)
        #expect(ownedEditor.multiSelectionSnapshot.textEditSource == nil)
        ownedEditor.undoManager?.undo()
        #expect(ownedEditor.multiSelectionSnapshotsEqual(ownedEditor.multiSelectionSnapshot, ownedBefore))
        #expect(ownedHarness.undoRegistrationCount == ownedRegistrations + 2)
        ownedEditor.undoManager?.redo()
        #expect(ownedEditor.string == "cat `cat` `cat`")
        #expect(ownedEditor.multiSelections.map(\.isPrimary) == [true, false])
        #expect(ownedEditor.multiSelectionSnapshot.logicalPrimaryAfterTextEdit == nil)
        #expect(ownedHarness.undoRegistrationCount == ownedRegistrations + 3)

        // A changed external Source projects the semantic primary through the
        // physical primary-plus-extras representation. Each undoable direction
        // retains its own exact Source and never restores an occurrence session.
        let externalHarness = NativeEditorHarness(text: "cat one cat", debugManagedInputHistory: true)
        defer { externalHarness.teardown() }
        let externalEditor = try externalHarness.focus()
        let externalCats = [NSRange(location: 0, length: 3), NSRange(location: 8, length: 3)]
        externalEditor.setSelectedRange(NSRange(location: 0, length: 0))
        externalHarness.press("d", .command, keyCode: 2)
        externalEditor.multiRestoreSelections(NativeEditorTextView.MultiSelectionSnapshot(
            selections: [(externalCats[0], false), (externalCats[1], true)], affinity: .upstream
        ))
        externalEditor.setSelectedRanges(
            [externalCats[1], externalCats[0]].map { NSValue(range: $0) },
            affinity: .upstream, stillSelecting: false
        )
        externalHarness.event { externalHarness.press("`", [], keyCode: 50) }
        let externalWrapped0 = NSRange(location: 1, length: 3)
        let externalWrapped8 = NSRange(location: 11, length: 3)
        #expect(externalEditor.validatedTextEditLogicalPrimary(
            ranges: externalEditor.selectedRanges.map(\.rangeValue)
        ) == externalWrapped8)
        let originalExternal = externalEditor.multiSelectionSnapshot
        _ = externalHarness.coordinator.flushPendingEdit()
        let externalRegistrations = try #require(externalHarness.undoRegistrationCount)
        externalHarness.model.text += "!"
        externalHarness.update()
        let assertExternalForward = { (restartExpected: Bool) in
            #expect(externalEditor.string == "`cat` one `cat`!")
            #expect(externalHarness.model.text == "`cat` one `cat`!")
            #expect(externalEditor.selectedRange() == externalWrapped8)
            #expect(externalEditor.multiExtras == [externalWrapped0])
            #expect(externalEditor.multiSelections.map(\.range) == [externalWrapped0, externalWrapped8])
            #expect(externalEditor.multiSelections.map(\.isPrimary) == [false, true])
            #expect(!externalEditor.multiSelectionSnapshot.usesNativeRanges)
            #expect(externalEditor.validatedTextEditLogicalPrimary(
                ranges: externalEditor.selectedRanges.map(\.rangeValue)
            ) == externalWrapped8)
            #expect(externalEditor.occurrenceTerm == nil)
            #expect(externalEditor.occurrenceSelectionOwner == nil)
            #expect(externalEditor.occurrenceAdded.isEmpty)
            #expect(externalEditor.occurrenceSearchCursor == nil)
            #expect(externalEditor.occurrenceSelectionHistory.isEmpty)
            #expect((externalEditor.occurrenceRestartSeed != nil) == restartExpected)
        }
        assertExternalForward(false)
        #expect(externalHarness.undoRegistrationCount == externalRegistrations + 1)
        // An intervening selection-only Add acquires a term/cursor but adds no
        // text history. External Undo must restore identity, not its search seed.
        externalHarness.press("d", .command, keyCode: 2)
        #expect(externalEditor.occurrenceTerm == "cat")
        #expect(externalEditor.occurrenceSearchCursor == externalWrapped8)
        #expect(externalHarness.undoRegistrationCount == externalRegistrations + 1)
        externalEditor.undoManager?.undo()
        #expect(externalHarness.undoRegistrationCount == externalRegistrations + 2)
        #expect(externalEditor.string == "`cat` one `cat`")
        #expect(externalHarness.model.text == "`cat` one `cat`")
        #expect(externalEditor.multiSelectionSnapshotsEqual(externalEditor.multiSelectionSnapshot, originalExternal))
        #expect(externalEditor.selectedRange() == externalWrapped0)
        #expect(externalEditor.selectedRanges.map(\.rangeValue) == [externalWrapped0, externalWrapped8])
        #expect(externalEditor.validatedTextEditLogicalPrimary(
            ranges: externalEditor.selectedRanges.map(\.rangeValue)
        ) == externalWrapped8)
        // The one-shot seed is search-only and must not invalidate this exact
        // historical declaration when an unchanged Add intervenes.
        #expect(externalEditor.occurrenceRestartSeed != nil)
        #expect(externalEditor.occurrenceTerm == nil)
        #expect(externalEditor.occurrenceSelectionOwner == nil)
        #expect(externalEditor.occurrenceAdded.isEmpty)
        #expect(externalEditor.occurrenceSearchCursor == nil)
        #expect(externalEditor.occurrenceSelectionHistory.isEmpty)
        externalHarness.press("d", .command, keyCode: 2)
        #expect(externalEditor.occurrenceTerm == "cat")
        #expect(externalEditor.occurrenceSearchCursor == externalWrapped8)
        #expect(externalHarness.undoRegistrationCount == externalRegistrations + 2)
        externalEditor.undoManager?.redo()
        assertExternalForward(true)
        #expect(externalHarness.undoRegistrationCount == externalRegistrations + 3)
        #expect(externalEditor.occurrenceTerm == nil)
        let redoForEscape = externalEditor.multiSelectionSnapshot
        externalEditor.cancelOperation(nil)
        #expect(externalEditor.selectedRange() == externalWrapped8)
        #expect(externalEditor.multiExtras.isEmpty)
        #expect(externalEditor.occurrenceRestartSeed == nil)
        #expect(externalEditor.occurrenceTerm == nil)
        #expect(externalEditor.multiRestoreSelections(redoForEscape))
        assertExternalForward(false)
        // A second reload starts already custom, with its physical native range
        // being the semantic primary too. Preserve that declaration explicitly.
        let repeatedBefore = externalEditor.multiSelectionSnapshot
        #expect(repeatedBefore.logicalPrimaryAfterTextEdit == externalWrapped8)
        externalHarness.model.text += "?"
        externalHarness.update()
        let repeatedAfter = externalEditor.multiSelectionSnapshot
        #expect(repeatedAfter.logicalPrimaryAfterTextEdit == externalWrapped8)
        #expect(repeatedAfter.textEditSource == "`cat` one `cat`!?")
        #expect(externalEditor.validatedTextEditLogicalPrimary(
            ranges: externalEditor.selectedRanges.map(\.rangeValue)
        ) == externalWrapped8)
        #expect(externalEditor.selectedRange() == externalWrapped8)
        #expect(externalEditor.multiExtras == [externalWrapped0])
        #expect(externalHarness.undoRegistrationCount == externalRegistrations + 4)
        externalEditor.undoManager?.undo()
        #expect(externalEditor.multiSelectionSnapshotsEqual(
            externalEditor.multiSelectionSnapshot, repeatedBefore
        ))
        #expect(externalHarness.undoRegistrationCount == externalRegistrations + 5)
        externalEditor.undoManager?.redo()
        #expect(externalEditor.multiSelectionSnapshotsEqual(
            externalEditor.multiSelectionSnapshot, repeatedAfter
        ))
        #expect(externalHarness.undoRegistrationCount == externalRegistrations + 6)

        // Keep the initial successful fixture and cover a genuinely exhausted
        // fresh Add with no extra third match. Term initialization must not
        // erase its verified text primary or mint a selection step.
        let exhaustedHarness = NativeEditorHarness(text: "cat one cat", debugManagedInputHistory: true)
        defer { exhaustedHarness.teardown() }
        let exhaustedEditor = try exhaustedHarness.focus()
        let exhaustedCats = [NSRange(location: 0, length: 3), NSRange(location: 8, length: 3)]
        exhaustedEditor.setSelectedRange(NSRange(location: 0, length: 0))
        exhaustedHarness.press("d", .command, keyCode: 2)
        exhaustedEditor.multiRestoreSelections(NativeEditorTextView.MultiSelectionSnapshot(
            selections: [(exhaustedCats[0], false), (exhaustedCats[1], true)], affinity: .upstream
        ))
        exhaustedEditor.setSelectedRanges(
            [exhaustedCats[1], exhaustedCats[0]].map { NSValue(range: $0) },
            affinity: .upstream, stillSelecting: false
        )
        exhaustedHarness.event { exhaustedHarness.press("`", [], keyCode: 50) }
        #expect(exhaustedEditor.string == "`cat` one `cat`")
        #expect(exhaustedEditor.validatedTextEditLogicalPrimary(
            ranges: exhaustedEditor.selectedRanges.map(\.rangeValue)
        ) == NSRange(location: 11, length: 3))
        let exhaustedRegistrations = try #require(exhaustedHarness.undoRegistrationCount)
        exhaustedHarness.press("d", .command, keyCode: 2)
        #expect(exhaustedEditor.occurrenceTerm == "cat")
        #expect(exhaustedEditor.occurrenceAdded == [
            NSRange(location: 1, length: 3), NSRange(location: 11, length: 3),
        ])
        #expect(exhaustedEditor.occurrenceSearchCursor == NSRange(location: 11, length: 3))
        #expect(exhaustedEditor.occurrenceSelectionHistory.isEmpty)
        #expect(exhaustedEditor.validatedOccurrenceLogicalPrimary(
            ranges: exhaustedEditor.selectedRanges.map(\.rangeValue)
        ) == NSRange(location: 11, length: 3))
        #expect(exhaustedEditor.selectedRange() == NSRange(location: 1, length: 3))
        #expect(exhaustedHarness.undoRegistrationCount == exhaustedRegistrations)
        exhaustedHarness.event { exhaustedHarness.press("`", [], keyCode: 50) }
        #expect(exhaustedEditor.string == "``` one ```")
        #expect(exhaustedEditor.selectedRange() == NSRange(location: 10, length: 0))
        #expect(exhaustedEditor.multiExtras == [NSRange(location: 2, length: 0)])
        #expect(exhaustedHarness.undoRegistrationCount == exhaustedRegistrations + 1)
        exhaustedEditor.undoManager?.undo()
        #expect(exhaustedEditor.string == "`cat` one `cat`")
        #expect(exhaustedEditor.selectedRange() == NSRange(location: 1, length: 3))
        #expect(exhaustedEditor.selectedRanges.map(\.rangeValue) == [
            NSRange(location: 1, length: 3), NSRange(location: 11, length: 3),
        ])
        #expect(exhaustedEditor.validatedTextEditLogicalPrimary(
            ranges: exhaustedEditor.selectedRanges.map(\.rangeValue)
        ) == NSRange(location: 11, length: 3))
        #expect(exhaustedEditor.occurrenceTerm == nil)
        #expect(exhaustedEditor.occurrenceAdded.isEmpty)
        #expect(exhaustedHarness.undoRegistrationCount == exhaustedRegistrations + 2)
        exhaustedEditor.undoManager?.redo()
        #expect(exhaustedEditor.string == "``` one ```")
        #expect(exhaustedEditor.selectedRange() == NSRange(location: 10, length: 0))
        #expect(exhaustedEditor.multiExtras == [NSRange(location: 2, length: 0)])
        #expect(exhaustedHarness.undoRegistrationCount == exhaustedRegistrations + 3)
    }

    @Test func splitUndoRestoresOrdinaryNativeRangesWithoutOccurrenceTerm() throws {
        let harness = NativeEditorHarness(text: "a\nb c", debugManagedInputHistory: true)
        defer { harness.teardown() }
        let editor = try harness.focus()
        let ranges = [NSRange(location: 0, length: 3), NSRange(location: 4, length: 1)]
        editor.setSelectedRanges(
            ranges.map { NSValue(range: $0) },
            affinity: .downstream, stillSelecting: false
        )
        let before = editor.multiSelectionSnapshot
        #expect(editor.occurrenceTerm == nil)
        #expect(before.usesNativeRanges)

        editor.skinnyDipSplitSelectionIntoLines(nil)
        #expect(editor.multiSelectionSnapshot.selections.count > before.selections.count)
        #expect(editor.splitSelectionHistory != nil)
        let registrations = try #require(harness.undoRegistrationCount)

        harness.press("u", .command, keyCode: 32)
        #expect(editor.multiSelectionSnapshotsEqual(editor.multiSelectionSnapshot, before))
        #expect(editor.selectedRanges.map(\.rangeValue) == ranges)
        #expect(editor.occurrenceTerm == nil)
        #expect(editor.occurrenceAdded.isEmpty)
        #expect(editor.occurrenceSearchCursor == nil)
        #expect(editor.occurrenceSelectionOwner == nil)
        #expect(editor.splitSelectionHistory == nil)
        #expect(editor.string == "a\nb c")
        #expect(harness.undoRegistrationCount == registrations)
    }

    @Test func retainedOccurrenceStepRejectsSubstitutedSource() throws {
        let harness = NativeEditorHarness(text: "catcat", debugManagedInputHistory: true)
        defer { harness.teardown() }
        let editor = try harness.focus()
        editor.setSelectedRange(NSRange(location: 0, length: 3))
        harness.press("d", .command, keyCode: 2)
        #expect(editor.occurrenceAdded == [
            NSRange(location: 0, length: 3), NSRange(location: 3, length: 3),
        ])
        #expect(ranges(editor) == [NSRange(location: 0, length: 6)])
        #expect(editor.selectedRange() == NSRange(location: 0, length: 6))
        #expect(editor.occurrenceSelectionHistory.last?.before.added == [
            NSRange(location: 0, length: 3),
        ])
        let history = editor.occurrenceSelectionHistory
        let after = try #require(history.last?.after)
        let owner = editor.occurrenceSelectionOwner
        let physical = try #require(history.last?.after.selections)
        #expect(history.last?.source.utf16.elementsEqual("catcat".utf16) == true)

        // Deliberately retain the real step across same-length substituted
        // Source before normal edit invalidation is allowed to authorize Undo.
        editor.string = "dogdog"
        editor.setSelectedRange(NSRange(location: 0, length: 6))
        editor.occurrenceTerm = after.term
        editor.occurrenceWholeWord = after.wholeWord
        editor.occurrenceAdded = after.added
        editor.occurrenceSearchCursor = after.searchCursor
        editor.occurrenceSelectionOwner = owner
        editor.occurrenceSelectionHistory = history
        let registrations = try #require(harness.undoRegistrationCount)
        #expect(ranges(editor) == physical.selections.map(\.range))

        harness.press("u", .command, keyCode: 32)
        #expect(editor.string == "dogdog")
        #expect(ranges(editor) == physical.selections.map(\.range))
        #expect(editor.occurrenceSelectionHistory.count == history.count)
        #expect(editor.occurrenceSelectionHistory.last?.after.added == after.added)
        #expect(editor.occurrenceSelectionHistory.last?.source.utf16.elementsEqual("catcat".utf16) == true)
        #expect(editor.occurrenceTerm == after.term)
        #expect(editor.occurrenceWholeWord == after.wholeWord)
        #expect(editor.occurrenceAdded == after.added)
        #expect(editor.occurrenceSearchCursor == after.searchCursor)
        #expect(editor.occurrenceSelectionOwner == owner)
        #expect(editor.splitSelectionHistory == nil)
        #expect(harness.undoRegistrationCount == registrations)
    }

    @Test func lazySelectAllAnchorRejectsSubstitutedSource() throws {
        let harness = NativeEditorHarness(text: "cat catcat", debugManagedInputHistory: true)
        defer { harness.teardown() }
        let editor = try harness.focus()
        editor.setSelectedRange(NSRange(location: 0, length: 3))
        harness.press("l", [.command, .shift], keyCode: 37)
        #expect(editor.occurrenceAdded.map { [$0.location, $0.length] } == [[0, 3], [4, 3], [7, 3]])
        #expect(ranges(editor) == [NSRange(location: 0, length: 3), NSRange(location: 4, length: 6)])
        #expect(editor.occurrenceSelectionHistory.isEmpty)
        #expect(editor.occurrenceSelectAllHistory?.source.utf16.elementsEqual("cat catcat".utf16) == true)
        let anchor = editor.occurrenceSelectAllHistory
        let term = editor.occurrenceTerm
        let wholeWord = editor.occurrenceWholeWord
        let added = editor.occurrenceAdded
        let cursor = editor.occurrenceSearchCursor
        let physical = editor.multiSelectionSnapshot

        editor.string = "dog dogdog"
        editor.setSelectedRanges(
            [NSRange(location: 0, length: 3), NSRange(location: 4, length: 6)].map { NSValue(range: $0) },
            affinity: physical.affinity, stillSelecting: false
        )
        editor.occurrenceTerm = term
        editor.occurrenceWholeWord = wholeWord
        editor.occurrenceAdded = added
        editor.occurrenceSearchCursor = cursor
        editor.occurrenceSelectAllHistory = anchor
        let registrations = try #require(harness.undoRegistrationCount)
        #expect(editor.multiSelectionSnapshotsEqual(editor.multiSelectionSnapshot, physical))

        harness.press("u", .command, keyCode: 32)
        #expect(editor.string == "dog dogdog")
        #expect(editor.multiSelectionSnapshotsEqual(editor.multiSelectionSnapshot, physical))
        #expect(editor.occurrenceSelectionHistory.isEmpty)
        #expect(editor.occurrenceSelectAllHistory?.source.utf16.elementsEqual("cat catcat".utf16) == true)
        #expect(editor.occurrenceTerm == term)
        #expect(editor.occurrenceWholeWord == wholeWord)
        #expect(editor.occurrenceAdded == added)
        #expect(editor.occurrenceSearchCursor == cursor)
        #expect(editor.occurrenceSelectionOwner == nil)
        #expect(harness.undoRegistrationCount == registrations)
    }

    @Test func singleSetterRangeChangeInvalidatesEvenWithAnUnchangedPrimaryAPIValue() throws {
        let harness = NativeEditorHarness(text: "cat cat")
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        harness.press("d", .command, keyCode: 2)
        textView.multiRestoreSelections(NativeEditorTextView.MultiSelectionSnapshot(
            selections: [
                (NSRange(location: 0, length: 3), false),
                (NSRange(location: 4, length: 0), true),
            ],
            affinity: textView.selectionAffinity
        ))
        #expect(textView.occurrenceTerm == "cat")
        textView.setSelectedRange(NSRange(location: 0, length: 3), affinity: textView.selectionAffinity, stillSelecting: false)
        #expect(textView.occurrenceTerm == nil)
        #expect(textView.occurrenceAdded.isEmpty)
        #expect(textView.string == "cat cat")
        #expect(textView.undoManager?.canUndo == false)
    }

    /// Ordinary Core commands and the plain deletion fallback use the same
    /// exact primary capture as literal q, including a native logical primary
    /// carried by custom primary-plus-extras after Backspace.
    @Test func ordinaryPairAndPlainDeleteKeepExactUndoPrimary() throws {
        for wrapInstead in [true, false] {
            let source = "cat one cat cat"
            let cats = [NSRange(location: 0, length: 3), NSRange(location: 8, length: 3)]
            let harness = NativeEditorHarness(text: source, debugManagedInputHistory: true)
            defer { harness.teardown() }
            let editor = try harness.focus()
            // Formation is independent of this fixture: first+second, then third;
            // real occurrence Undo restores the first two with 8 as their owner.
            editor.setSelectedRange(cats[0])
            harness.press("d", .command, keyCode: 2)
            editor.multiRestoreSelections(NativeEditorTextView.MultiSelectionSnapshot(
                selections: [(range: cats[0], isPrimary: false), (range: cats[1], isPrimary: true)], affinity: .upstream
            ))
            editor.setSelectedRanges(cats.reversed().map { NSValue(range: $0) },
                                     affinity: .upstream, stillSelecting: false)
            harness.press("d", .command, keyCode: 2)
            harness.press("u", .command, keyCode: 32)
            #expect(editor.occurrenceAdded == cats)
            #expect(editor.validatedOccurrenceLogicalPrimary(
                ranges: editor.selectedRanges.map(\.rangeValue)
            ) == cats[1])
            #expect(editor.selectedRange() == cats[0])
            let before = editor.multiSelectionSnapshot
            #expect(before.logicalPrimaryAfterTextEdit == nil)
            #expect(before.textEditSource == nil)
            let state = EditorState(text: source, selections: [0..<3, 8..<11], primaryIndex: 1)
            let forward = try #require(wrapInstead
                ? MarkdownEditing.combine({ MarkdownEditing.wrap($0, with: "*") }, in: state)
                : MarkdownEditing.deleteBackward(in: state))
            let after = forward.applied(to: state)
            #expect(forward.inverse(from: state).applied(to: after) == state)
            #expect(after.text == (wrapInstead ? "*cat* one *cat* cat" : " one  cat"))
            let expected = [NSRange(location: 1, length: 3), NSRange(location: 11, length: 3)]
            let deleted = [NSRange(location: 0, length: 0), NSRange(location: 5, length: 0)]
            let destinations = wrapInstead ? expected : deleted
            #expect(after.selections == destinations.map { $0.location..<NSMaxRange($0) })
            #expect(after.primaryIndex == 1)
            var expectedBefore = before
            expectedBefore.logicalPrimaryAfterTextEdit = cats[1]
            expectedBefore.textEditSource = source
            let expectedAfter = NativeEditorTextView.MultiSelectionSnapshot(
                selections: [(range: destinations[0], isPrimary: false), (range: destinations[1], isPrimary: true)],
                affinity: .upstream, usesNativeRanges: wrapInstead,
                logicalPrimaryAfterTextEdit: destinations[1], textEditSource: after.text
            )
            let registrations = try #require(harness.undoRegistrationCount)
            let proposals = harness.coordinator.debugTextProposalHistory.count
            let forwardBatch = wrapInstead ? [
                NativeEditorView.Coordinator.DebugTextProposal(
                    range: NSRange(location: 8, length: 3), replacement: "*cat*"
                ),
                NativeEditorView.Coordinator.DebugTextProposal(
                    range: NSRange(location: 0, length: 3), replacement: "*cat*"
                ),
            ] : [
                NativeEditorView.Coordinator.DebugTextProposal(
                    range: NSRange(location: 8, length: 3), replacement: ""
                ),
                NativeEditorView.Coordinator.DebugTextProposal(
                    range: NSRange(location: 0, length: 3), replacement: ""
                ),
            ]
            let inverseBatch = wrapInstead ? [
                NativeEditorView.Coordinator.DebugTextProposal(
                    range: NSRange(location: 10, length: 5), replacement: "cat"
                ),
                NativeEditorView.Coordinator.DebugTextProposal(
                    range: NSRange(location: 0, length: 5), replacement: "cat"
                ),
            ] : [
                NativeEditorView.Coordinator.DebugTextProposal(
                    range: NSRange(location: 5, length: 0), replacement: "cat"
                ),
                NativeEditorView.Coordinator.DebugTextProposal(
                    range: NSRange(location: 0, length: 0), replacement: "cat"
                ),
            ]
            harness.event {
                if wrapInstead { harness.press("*", [], keyCode: 27) }
                else { editor.deleteBackward(nil) } // plain, not paired Backtick deletion
            }
            func assertForward() {
                #expect(editor.string == after.text)
                #expect(editor.multiSelections.map(\.range) == destinations)
                #expect(editor.multiSelections.map(\.isPrimary) == [false, true])
                #expect(editor.selectionAffinity == .upstream)
                #expect(editor.validatedTextEditLogicalPrimary(
                    ranges: editor.selectedRanges.map(\.rangeValue)
                ) == destinations[1])
                #expect(editor.multiSelectionSnapshotsEqual(editor.multiSelectionSnapshot, expectedAfter))
                #expect(editor.occurrenceTerm == nil)
                #expect(editor.occurrenceSelectionOwner == nil)
            }
            assertForward()
            #expect(harness.coordinator.debugTextProposalHistory.last == forwardBatch)
            #expect(harness.coordinator.debugTextProposalHistory.count == proposals + 1)
            #expect(harness.undoRegistrationCount == registrations + 1)
            editor.undoManager?.undo()
            #expect(editor.string == source)
            #expect(editor.selectedRanges.map(\.rangeValue) == cats)
            #expect(editor.selectedRange() == cats[0])
            #expect(editor.occurrenceTerm == nil)
            #expect(editor.occurrenceSelectionOwner == nil)
            #expect(editor.multiSelectionSnapshotsEqual(editor.multiSelectionSnapshot, expectedBefore))
            #expect(harness.coordinator.debugTextProposalHistory.last == inverseBatch)
            #expect(harness.coordinator.debugTextProposalHistory.count == proposals + 2)
            #expect(harness.undoRegistrationCount == registrations + 2)
            editor.undoManager?.redo()
            assertForward()
            #expect(harness.coordinator.debugTextProposalHistory.last == forwardBatch)
            #expect(harness.coordinator.debugTextProposalHistory.count == proposals + 3)
            #expect(harness.undoRegistrationCount == registrations + 3)
        }
    }

    /// A real Add/Undo restores an ownerless custom predecessor. Both direct
    /// Undo and external-removal/exhausted-Add Undo then keep one sole survivor.
    @Test(arguments: [false, true])
    func customOccurrenceUndoKeepsOneUniqueSurvivor(externalReplacementFirst: Bool) throws {
        let source = "`cat` one `cat` cat"
        let allCats = MarkdownEditing.occurrences(of: "cat", wholeWord: true, in: source).map {
            NSRange(location: $0.lowerBound, length: $0.count)
        }
        #expect(allCats == [
            NSRange(location: 1, length: 3),
            NSRange(location: 11, length: 3),
            NSRange(location: 16, length: 3),
        ])
        let cats = Array(allCats.prefix(2))
        let third = try #require(allCats.last)
        let thirdWithSeparator = NSRange(location: third.location - 1, length: third.length + 1)
        let target = (source as NSString).replacingCharacters(in: thirdWithSeparator, with: "!")
        #expect(target == "`cat` one `cat`!")
        #expect(source.utf16.count == 19 && target.utf16.count == 16)
        let harness = NativeEditorHarness(text: source, debugManagedInputHistory: true)
        defer { harness.teardown() }
        let editor = try harness.focus()

        // This complete declaration establishes semantic cat11 and custom cat1,
        // not an occurrence session. A real Add acquires all three literal cats.
        #expect(editor.multiRestoreAfterExternalReplacement(
            NativeEditorTextView.MultiSelectionSnapshot(
                selections: [(cats[0], false), (cats[1], true)],
                affinity: .upstream,
                logicalPrimaryAfterTextEdit: cats[1],
                textEditSource: source
            )
        ))
        #expect(editor.validatedBacktickLogicalPrimary(ranges: [cats[1]]) == cats[1])
        #expect(editor.occurrenceSelectionOwner == nil)
        harness.press("d", .command, keyCode: 2)
        #expect(editor.occurrenceAdded == cats + [third])
        #expect(editor.occurrenceSearchCursor == third)
        #expect(editor.occurrenceSelectionHistory.count == 1)
        #expect(editor.string == source)

        // The exact historical predecessor is custom, ownerless, and has no
        // lingering text declaration that could promote it on the next Add.
        harness.press("u", .command, keyCode: 32)
        assertCustomPredecessor(editor, cats: cats, source: source)
        #expect(editor.occurrenceRestartSeed == nil)

        if externalReplacementFirst {
            // Remove the third cat and its separator, preserving the custom pair.
            harness.coordinator.replaceBindingFromOutside(target)
            harness.update()
            assertCustomSelection(editor, cats: cats, source: target)
            #expect(editor.occurrenceTerm == nil)
            #expect(editor.occurrenceAdded.isEmpty)
            #expect(editor.occurrenceSearchCursor == nil)
            #expect(editor.occurrenceRestartSeed?.additionCursor == cats[1])

            // Exhaustion validates the retained pair and restores the custom
            // session. No declaration or owner can promote its physical first.
            harness.press("d", .command, keyCode: 2)
            assertCustomPredecessor(editor, cats: cats, source: target)
            #expect(editor.occurrenceRestartSeed == nil)
        }

        let registrations = try #require(harness.undoRegistrationCount)
        let proposals = harness.coordinator.debugTextProposalHistory.count
        harness.press("u", .command, keyCode: 32)
        assertCustomSoleSurvivor(
            editor, range: cats[0], source: externalReplacementFirst ? target : source,
            registrations: registrations, proposals: proposals, harness: harness
        )
    }

    @Test func mergedAdjacentCustomFallbackKeepsOneUniqueSurvivor() throws {
        let source = "catcat cat"
        let harness = NativeEditorHarness(text: source, debugManagedInputHistory: true)
        defer { harness.teardown() }
        let editor = try harness.focus()
        let cats = [
            NSRange(location: 0, length: 3),
            NSRange(location: 3, length: 3),
            NSRange(location: 7, length: 3),
        ]
        let merged = NSRange(location: 0, length: 6)
        editor.setSelectedRange(cats[0])
        harness.press("l", [.command, .shift], keyCode: 37)
        #expect(editor.occurrenceAdded == cats)
        #expect(editor.selectedRanges.map(\.rangeValue) == [merged, cats[2]])
        #expect(editor.occurrenceSelectAllHistory?.matches == cats)

        // A genuine custom projection of the Select All result has the third
        // cat as primary and the merged adjacent pair as a nonempty extra. Its
        // mismatch with lazy native history drives the survivor fallback.
        #expect(editor.multiRestoreAfterExternalReplacement(
            NativeEditorTextView.MultiSelectionSnapshot(
                selections: [(merged, false), (cats[2], true)], affinity: .upstream
            )
        ))
        #expect(editor.selectedRange() == cats[2])
        #expect(editor.multiExtras == [merged])
        #expect(editor.occurrenceSelectionOwner == nil)
        let registrations = try #require(harness.undoRegistrationCount)
        let proposals = harness.coordinator.debugTextProposalHistory.count

        harness.press("u", .command, keyCode: 32)
        // occurrenceAdded.last is cat3, absent from the merged physical survivor.
        // The sole survivor must be promoted once by index, never primary+extra.
        #expect(editor.string == source)
        #expect(editor.selectedRange() == merged)
        #expect(editor.selectedRanges.map(\.rangeValue) == [merged])
        #expect(editor.multiSelections.map(\.range) == [merged])
        #expect(editor.multiSelections.map(\.isPrimary) == [true])
        #expect(editor.multiExtras.isEmpty)
        #expect(editor.multiActive == false)
        #expect(editor.selectionAffinity == .upstream)
        #expect(editor.occurrenceTerm == "cat")
        #expect(editor.occurrenceAdded == Array(cats.prefix(2)))
        #expect(editor.occurrenceSearchCursor == cats[1])
        #expect(editor.occurrenceSelectionOwner == nil)
        #expect(editor.occurrenceSelectionHistory.isEmpty)
        #expect(editor.occurrenceSelectAllHistory == nil)
        #expect(editor.multiSelectionSnapshot.textEditSource == nil)
        #expect(editor.multiSelectionSnapshot.logicalPrimaryAfterTextEdit == nil)
        #expect(harness.model.text.data(using: .utf8) == source.data(using: .utf8))
        #expect(harness.undoRegistrationCount == registrations)
        #expect(harness.coordinator.debugTextProposalHistory.count == proposals)
    }

    @Test func customRestoreWithoutAnExplicitPrimaryNeverDuplicatesTheLastRange() throws {
        let harness = NativeEditorHarness(text: "catcat cat", debugManagedInputHistory: true)
        defer { harness.teardown() }
        let editor = try harness.focus()
        let registrations = try #require(harness.undoRegistrationCount)
        let proposals = harness.coordinator.debugTextProposalHistory.count
        let merged = NSRange(location: 0, length: 6)

        // Existing snapshot restoration may receive merged spans with no explicit
        // flag. Its deterministic last-range fallback must not mint an owner,
        // manufacture text history, or install that range as both primary/extra.
        #expect(editor.multiRestoreAfterExternalReplacement(
            NativeEditorTextView.MultiSelectionSnapshot(
                selections: [(range: merged, isPrimary: false)], affinity: .upstream
            )
        ))
        #expect(editor.selectedRange() == merged)
        #expect(editor.multiSelections.map(\.range) == [merged])
        #expect(editor.multiSelections.map(\.isPrimary) == [true])
        #expect(editor.multiExtras.isEmpty)
        #expect(editor.occurrenceSelectionOwner == nil)
        #expect(editor.occurrenceTerm == nil)
        #expect(editor.occurrenceSelectionHistory.isEmpty)
        #expect(editor.validatedTextEditLogicalPrimary(ranges: [merged]) == nil)
        #expect(editor.selectionAffinity == .upstream)
        #expect(editor.string == "catcat cat")
        #expect(harness.model.text == "catcat cat")
        #expect(harness.undoRegistrationCount == registrations)
        #expect(harness.coordinator.debugTextProposalHistory.count == proposals)
    }

    private func assertCustomPredecessor(
        _ editor: NativeEditorTextView, cats: [NSRange], source: String
    ) {
        assertCustomSelection(editor, cats: cats, source: source)
        #expect(editor.occurrenceTerm == "cat")
        #expect(editor.occurrenceAdded == cats)
        #expect(editor.occurrenceSearchCursor == cats[1])
    }

    private func assertCustomSelection(
        _ editor: NativeEditorTextView, cats: [NSRange], source: String
    ) {
        #expect(editor.string == source)
        #expect(editor.selectedRange() == cats[1])
        #expect(editor.selectedRanges.map(\.rangeValue) == [cats[1]])
        #expect(editor.multiExtras == [cats[0]])
        #expect(editor.multiSelections.count == 2)
        #expect(Set(editor.multiSelections.map(\.range)) == Set(cats))
        #expect(editor.multiSelections.filter { $0.range == cats[1] }.map(\.isPrimary) == [true])
        #expect(editor.multiSelections.filter { $0.range == cats[0] }.map(\.isPrimary) == [false])
        #expect(editor.multiSelectionSnapshot.textEditSource == nil)
        #expect(editor.multiSelectionSnapshot.logicalPrimaryAfterTextEdit == nil)
        #expect(editor.selectionAffinity == .upstream)
        #expect(editor.occurrenceSelectionOwner == nil)
        #expect(editor.validatedTextEditLogicalPrimary(ranges: [cats[1]]) == nil)
        #expect(editor.occurrenceSelectionHistory.isEmpty)
        #expect(editor.occurrenceSelectAllHistory == nil)
    }

    private func assertCustomSoleSurvivor(
        _ editor: NativeEditorTextView, range: NSRange, source: String,
        registrations: Int, proposals: Int, harness: NativeEditorHarness
    ) {
        #expect(editor.string == source)
        #expect(editor.selectedRange() == range)
        #expect(editor.selectedRanges.map(\.rangeValue) == [range])
        // Deliberately read live state, not the sanitized multiExtras accessors.
        #expect(editor.multiSelections.map(\.range) == [range])
        #expect(editor.multiSelections.map(\.isPrimary) == [true])
        #expect(editor.multiExtras.isEmpty)
        #expect(editor.multiActive == false)
        #expect(editor.selectionAffinity == .upstream)
        #expect(editor.occurrenceTerm == "cat")
        #expect(editor.occurrenceAdded == [range])
        #expect(editor.occurrenceSearchCursor == range)
        #expect(editor.occurrenceSelectionOwner == nil)
        #expect(editor.occurrenceSelectionHistory.isEmpty)
        #expect(editor.occurrenceSelectAllHistory == nil)
        #expect(editor.multiSelectionSnapshot.logicalPrimaryAfterTextEdit == nil)
        #expect(editor.validatedTextEditLogicalPrimary(
            ranges: editor.selectedRanges.map(\.rangeValue)
        ) == nil)
        #expect(editor.multiSelectionSnapshot.textEditSource == nil)
        #expect(harness.coordinator.debugTextProposalHistory.count == proposals)
        #expect(harness.model.text.data(using: .utf8) == source.data(using: .utf8))
        // Removing the only remaining addition falls back to its original caret;
        // that action still performs no text edit and installs no new owner.
        harness.press("u", .command, keyCode: 32)
        #expect(editor.selectedRange() == NSRange(location: range.location, length: 0))
        #expect(editor.occurrenceTerm == nil)
        #expect(editor.occurrenceAdded.isEmpty)
        #expect(editor.occurrenceSelectionOwner == nil)
        #expect(editor.occurrenceSelectionHistory.isEmpty)
        #expect(editor.occurrenceSelectAllHistory == nil)
        #expect(editor.multiExtras.isEmpty)
        #expect(editor.multiActive == false)
        #expect(editor.multiSelectionSnapshot.textEditSource == nil)
        #expect(harness.undoRegistrationCount == registrations)
        #expect(harness.coordinator.debugTextProposalHistory.count == proposals)
    }

    @Test func selectionMenuHasTheOccurrenceCommands() throws {
        let menu = try #require(NSApp.mainMenu?.items.first { $0.title == SelectionCommands.menuTitle }?.submenu)
        let expected: [(String, String, NSEvent.ModifierFlags, Selector)] = [
            ("Add Next Occurrence", "d", .command, #selector(NativeEditorTextView.skinnyDipAddNextOccurrence(_:))),
            ("Select All Occurrences", "l", [.command, .shift], #selector(NativeEditorTextView.skinnyDipSelectAllOccurrences(_:))),
            ("Undo Selection", "u", .command, #selector(NativeEditorTextView.skinnyDipUndoSelection(_:))),
            ("Select Line", "l", .command, #selector(NSResponder.selectLine(_:))),
        ]
        for (title, key, modifiers, action) in expected {
            let item = try #require(menu.items.first { $0.title == title }, "\(title)")
            #expect(item.keyEquivalent.lowercased() == key, "\(title)")
            let mask = item.keyEquivalentModifierMask.intersection([.command, .option, .shift, .control])
            #expect(mask == modifiers, "\(title)")
        }
        // The focused editor claims the occurrence keys itself.
        let harness = NativeEditorHarness(text: "cat cat")
        defer { harness.teardown() }
        let textView = try harness.focus()
        for (key, modifiers, action) in [("d", .command, #selector(NativeEditorTextView.skinnyDipAddNextOccurrence(_:))),
                                        ("l", [.command, .shift], #selector(NativeEditorTextView.skinnyDipSelectAllOccurrences(_:))),
                                        ("u", .command, #selector(NativeEditorTextView.skinnyDipUndoSelection(_:)))] as [(String, NSEvent.ModifierFlags, Selector)] {
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0, context: nil,
                characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: 0
            ))
            #expect(NativeEditorTextView.occurrenceCommand(for: event) == action, "\(key)")
        }
        _ = textView
    }

    @Test func occurrenceMenuItemsDisableWithNoText() throws {
        let harness = NativeEditorHarness(text: "")
        defer { harness.teardown() }
        let textView = try harness.focus()
        for action in [
            #selector(NativeEditorTextView.skinnyDipAddNextOccurrence(_:)),
            #selector(NativeEditorTextView.skinnyDipSelectAllOccurrences(_:)),
            #selector(NativeEditorTextView.skinnyDipUndoSelection(_:)),
        ] {
            let item = NSMenuItem(title: "x", action: action, keyEquivalent: "")
            #expect(!textView.validateUserInterfaceItem(item))
        }
        // With a word under the caret, ⌘D and ⇧⌘L enable; ⌘U stays off.
        let word = NativeEditorHarness(text: "cat")
        defer { word.teardown() }
        let editor = try word.focus()
        editor.setSelectedRange(NSRange(location: 1, length: 0))
        let add = NSMenuItem(title: "x", action: #selector(NativeEditorTextView.skinnyDipAddNextOccurrence(_:)), keyEquivalent: "")
        #expect(editor.validateUserInterfaceItem(add))
        let undo = NSMenuItem(title: "x", action: #selector(NativeEditorTextView.skinnyDipUndoSelection(_:)), keyEquivalent: "")
        #expect(!editor.validateUserInterfaceItem(undo))
    }
}
#endif