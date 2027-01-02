#if os(macOS)
import AppKit
import MarkdownCore
import SwiftUI
import Testing
@testable import SkinnyDip

/// The native editor (ADR-0010, #64), hosted in a real window with SwiftUI
/// bindings into a plain model.
@MainActor
struct NativeEditorTests {
    @Test func textRoundTrip() async throws {
        let harness = NativeEditorHarness(text: "Hello")
        defer { harness.teardown() }
        #expect(harness.textView.string == "Hello")

        // Typing reaches the binding after the debounce, without echoing back.
        harness.textView.setSelectedRange(NSRange(location: 5, length: 0))
        harness.event { harness.textView.insertText(" world", replacementRange: harness.textView.selectedRange()) }
        #expect(harness.model.text == "Hello")
        try await harness.waitForBinding { $0.text == "Hello world" }
        harness.event { harness.update() }
        #expect(harness.textView.string == "Hello world")

        // An outside change (restore, a reload) replaces the text as one undoable edit.
        harness.model.text = "Replaced"
        harness.event { harness.update() }
        #expect(harness.textView.string == "Replaced")
        harness.textView.undoManager?.undo()
        #expect(harness.textView.string == "Hello world")
    }

    @Test func previewCopyCanFlushTheSameEditorBeforeReadingSource() {
        let harness = NativeEditorHarness(text: "")
        defer { harness.teardown() }
        harness.event {
            harness.textView.insertText("![local](image.png)", replacementRange: harness.textView.selectedRange())
        }
        #expect(harness.model.text == "")
        #expect(harness.controller.nativeTextView === harness.textView)
        harness.event {
            #expect(harness.controller.preparedSource(fallback: harness.model.text) == "![local](image.png)")
        }
        #expect(harness.model.text == "![local](image.png)")
    }

    /// Restore/reload keeps affinity at each old offset. Extra carets are not
    /// in AppKit's selectedRanges, but are still part of the user's selection.
    @Test func externalReplacementKeepsSelectionStructure() {
        let harness = NativeEditorHarness(text: "one two three four five")
        defer { harness.teardown() }
        harness.textView.setSelectedRange(NSRange(location: 15, length: 4))
        harness.textView.multiExtras = [4, 8].map { NSRange(location: $0, length: 0) }

        harness.model.text = "one two replacement four five"
        harness.event { harness.update() }

        #expect(harness.textView.multiSelections.map { [$0.range.location, $0.range.length, $0.isPrimary ? 1 : 0] } == [
            [4, 0, 0], [8, 0, 0], [15, 4, 1],
        ])
        #expect(harness.controller.selectionCount == 3)
    }

    @Test func externalReplacementClampsAndMergesSelectionsAtTheNewEnd() {
        let harness = NativeEditorHarness(text: "one two three four five")
        defer { harness.teardown() }
        harness.textView.setSelectedRanges([
            NSValue(range: NSRange(location: 4, length: 3)),
            NSValue(range: NSRange(location: 15, length: 4)),
        ], affinity: .downstream, stillSelecting: false)
        harness.textView.multiBreakTyping()

        harness.model.text = "short"
        harness.event { harness.update() }

        // Both ends clamp to five; touching ranges merge and retain primary status.
        #expect(harness.textView.multiSelections.map { [$0.range.location, $0.range.length, $0.isPrimary ? 1 : 0] } == [[4, 1, 1]])
    }

    @Test func externalReplacementPreservesAppKitMultipleRanges() {
        let harness = NativeEditorHarness(text: "one two three four five")
        defer { harness.teardown() }
        harness.textView.setSelectedRanges([
            NSValue(range: NSRange(location: 0, length: 3)),
            NSValue(range: NSRange(location: 4, length: 3)),
            NSValue(range: NSRange(location: 15, length: 4)),
        ], affinity: .downstream, stillSelecting: false)
        harness.textView.multiBreakTyping()

        harness.model.text = "prefix one two three four five"
        harness.event { harness.update() }

        #expect(harness.textView.multiSelections.map { [$0.range.location, $0.range.length, $0.isPrimary ? 1 : 0] } == [
            [0, 3, 1], [4, 3, 0], [15, 4, 0],
        ])
    }

    @Test func externalReplacementUndoRedoUseTheCurrentTextSize() throws {
        let harness = NativeEditorHarness(text: "old text")
        defer { harness.teardown() }
        harness.model.text = "new external text"
        harness.event { harness.update(); harness.display() }
        harness.themeVars["--editor-font-size"] = "26.0px"
        harness.themeVars["--zoom"] = "2.0"
        harness.update()
        let font = NativeEditorTheme(vars: harness.themeVars).font
        harness.textView.undoManager?.undo()
        #expect(harness.model.text == "old text")
        #expect(harness.textView.textStorage?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont == font)
        harness.textView.undoManager?.redo()
        #expect(harness.model.text == "new external text")
        #expect(harness.textView.textStorage?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont == font)
    }

    @Test func externalReplacementViewportSurvivesUndoRedoAndClampsWhenShortened() throws {
        let oldText = String(repeating: "one two three four five\n", count: 70)
        let harness = NativeEditorHarness(text: oldText)
        defer { harness.teardown() }
        let scroll = try #require(harness.scrollView)
        harness.textView.setSelectedRange(NSRange(location: 0, length: 0))
        harness.textView.sizeToFit()
        harness.event { scroll.contentView.scroll(to: NSPoint(x: 0, y: 200)) }
        let original = scroll.contentView.bounds.origin
        #expect(original.y > 0)

        harness.model.text += "More content"
        harness.event { harness.update(); harness.display() }
        #expect(scroll.contentView.bounds.origin == original)
        harness.model.text = "short"
        harness.event { harness.update(); harness.display() }
        #expect(scroll.contentView.bounds.origin.y == 0)
        harness.textView.undoManager?.undo()
        #expect(scroll.contentView.bounds.origin == original)
        harness.textView.undoManager?.redo()
        #expect(scroll.contentView.bounds.origin.y == 0)
    }

    @Test func externalReplacementDoesNotRevealOffscreenPrimary() {
        let harness = NativeEditorHarness(text: String(repeating: "one two three four five\n", count: 70))
        defer { harness.teardown() }
        let scroll = try! #require(harness.scrollView)
        let offset = (harness.model.text as NSString).length - 4
        harness.textView.setSelectedRange(NSRange(location: offset, length: 4))
        harness.textView.multiBreakTyping()
        harness.textView.sizeToFit()
        harness.event { harness.textView.scrollRangeToVisible(NSRange(location: offset, length: 4)) }
        #expect(scroll.contentView.bounds.origin.y > 0)
        harness.event { scroll.contentView.scroll(to: .zero) }
        #expect(scroll.contentView.bounds.origin.y == 0)

        harness.model.text += "External replacement"
        harness.event { harness.update(); harness.display() }

        #expect(harness.textView.selectedRange == NSRange(location: offset, length: 4))
        // An off-screen selection must not pull the viewport to its location.
        #expect(scroll.contentView.bounds.origin.y == 0)
    }

    @Test func externalReplacementNoOpPreservesMultipleRangesExactly() {
        let harness = NativeEditorHarness(text: "one two three four five")
        defer { harness.teardown() }
        harness.textView.setSelectedRange(NSRange(location: 2, length: 2), affinity: .upstream, stillSelecting: false)
        harness.textView.multiExtras = [NSRange(location: 7, length: 0), NSRange(location: 16, length: 0)]
        harness.model.text = "one two three four five"
        harness.update()
        #expect(harness.textView.multiSelections.map { [$0.range.location, $0.range.length, $0.isPrimary ? 1 : 0] } == [[2, 2, 1], [7, 0, 0], [16, 0, 0]])
        #expect(harness.textView.selectionAffinity == .upstream)
        #expect(harness.textView.undoManager?.canUndo == false)
    }

    @Test func equalReplaceAllAtCoordinatorMismatchDoesNotMutateOrRegisterUndo() {
        let harness = NativeEditorHarness(text: "ONE TWO THREE FOUR FIVE")
        defer { harness.teardown() }
        harness.textView.multiApplying = true
        harness.textView.setSelectedRange(NSRange(location: 2, length: 2), affinity: .upstream, stillSelecting: false)
        harness.textView.multiExtras = [NSRange(location: 7, length: 0), NSRange(location: 16, length: 0)]
        harness.textView.multiBreakTyping()
        harness.textView.multiApplying = false
        let before = harness.textView.multiSelections.map { [$0.range.location, $0.range.length, $0.isPrimary ? 1 : 0] }
        // The binding and view agree, but SwiftUI has a marker from an earlier
        // document version. This genuinely reaches replaceAll's equality guard.
        harness.coordinator.markBindingStaleForTesting()
        harness.update()
        #expect(harness.textView.multiSelections.map { [$0.range.location, $0.range.length, $0.isPrimary ? 1 : 0] } == before)
        #expect(harness.textView.selectionAffinity == .upstream)
        #expect(harness.textView.undoManager?.canUndo == false)
    }

    @Test func externalReplacementUndoRedoRestoreTheCompleteSelectionAndTypeInOldText() {
        let harness = NativeEditorHarness(text: "zero one two three four")
        defer { harness.teardown() }
        harness.textView.multiApplying = true
        harness.textView.setSelectedRange(NSRange(location: 3, length: 2), affinity: .downstream, stillSelecting: false)
        harness.textView.multiExtras = [NSRange(location: 9, length: 0), NSRange(location: 0, length: 0)]
        harness.textView.multiApplying = false
        let before = harness.textView.multiSelections
        #expect(before.map(\.isPrimary) == [false, true, false])
        harness.model.text = "replaced"
        harness.event { harness.update() }
        let after = harness.textView.multiSelections
        #expect(after.map { [$0.range.location, $0.range.length, $0.isPrimary ? 1 : 0] } == [[0, 0, 0], [3, 2, 1], [8, 0, 0]], "Mapped selections: \(after); primary \(harness.textView.selectedRange())")
        #expect(harness.textView.selectedRange() == NSRange(location: 3, length: 2))

        harness.textView.undoManager?.undo()
        #expect(harness.textView.string == "zero one two three four")
        #expect(harness.model.text == "zero one two three four")
        #expect(harness.textView.multiSelections.map { [$0.range.location, $0.range.length, $0.isPrimary ? 1 : 0] } ==
                before.map { [$0.range.location, $0.range.length, $0.isPrimary ? 1 : 0] })
        #expect(harness.textView.selectedRange() == NSRange(location: 3, length: 2))

        // A direct AppKit undo must synchronize the document model; update
        // cannot mistake the inverse edit for another external replacement.
        harness.update()
        #expect(harness.model.text == "zero one two three four")
        #expect(harness.textView.string == "zero one two three four")
        harness.textView.undoManager?.redo()
        #expect(harness.textView.string == "replaced")
        #expect(harness.model.text == "replaced")
        harness.update()
        #expect(harness.textView.string == "replaced")
        #expect(harness.model.text == "replaced")
        #expect(harness.textView.multiSelections.map { [$0.range.location, $0.range.length, $0.isPrimary ? 1 : 0] } ==
                after.map { [$0.range.location, $0.range.length, $0.isPrimary ? 1 : 0] })

        harness.textView.undoManager?.undo()
        #expect(harness.textView.string == "zero one two three four")
        harness.event { harness.textView.insertText("X", replacementRange: harness.textView.selectedRange()) }
        #expect(harness.textView.string == "XzerXone Xtwo three four")
        #expect(harness.textView.selectedRange().length == 0)
        #expect(harness.textView.multiSelections.map(\.range) == [
            NSRange(location: 1, length: 0), NSRange(location: 5, length: 0), NSRange(location: 10, length: 0),
        ])
    }

    @Test func refusedExternalReplacementLeavesTextSelectionAndUndoAlone() {
        let harness = NativeEditorHarness(text: "abc")
        defer { harness.teardown() }
        harness.textView.setSelectedRange(NSRange(location: 1, length: 1))
        harness.coordinator.acceptsExternalReplacement = false
        harness.model.text = "replacement"
        harness.update()
        #expect(harness.textView.string == "abc")
        #expect(harness.textView.selectedRange() == NSRange(location: 1, length: 1))
        #expect(harness.textView.undoManager?.canUndo == false)
        // A refusal must not claim the new binding was already committed.
        harness.coordinator.acceptsExternalReplacement = true
        harness.event { harness.update() }
        #expect(harness.textView.string == "replacement")
        #expect(harness.textView.undoManager?.canUndo == true)
    }

    @Test func externalReplacementAffinitySurvivesUndoRedoAndLaterExtension() {
        for affinity in [NSSelectionAffinity.upstream, .downstream] {
            let harness = NativeEditorHarness(text: "alpha\nbeta\ngamma")
            defer { harness.teardown() }
            harness.textView.setSelectedRange(NSRange(location: 5, length: 1), affinity: affinity, stillSelecting: false)
            #expect(harness.textView.selectionAffinity == affinity)
            harness.model.text = "alpha\nbeta\ngamma plus"
            harness.event { harness.update() }
            #expect(harness.textView.selectionAffinity == affinity)
            harness.textView.undoManager?.undo()
            #expect(harness.textView.selectionAffinity == affinity)
            harness.textView.undoManager?.redo()
            #expect(harness.textView.selectionAffinity == affinity)
            // Native key binding is covered elsewhere. AppKit ignores this
            // synthetic Shift-arrow in the non-key test-host window; restoration
            // must nevertheless keep the primary range and affinity above.
            #expect(harness.textView.selectedRange() == NSRange(location: 5, length: 1))
            #expect(harness.textView.selectionAffinity == affinity)
        }
    }

    @Test func externalReplacementInvalidatesOccurrenceOffsets() throws {
        let harness = NativeEditorHarness(text: "cat cat", debugManagedInputHistory: true)
        defer { harness.teardown() }
        _ = try harness.focus()
        let textView = harness.textView!
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        harness.press("d", .command, keyCode: 2)
        #expect(textView.occurrenceTerm == "cat")
        harness.press("d", .command, keyCode: 2)
        #expect(textView.occurrenceAdded == [NSRange(location: 0, length: 3), NSRange(location: 4, length: 3)])

        harness.model.text = "cat cat cat"
        harness.update()
        #expect(textView.occurrenceTerm == nil)
        #expect(textView.occurrenceAdded.isEmpty)
        #expect(textView.occurrenceRestartSeed?.term == "cat")
        #expect(textView.occurrenceRestartSeed?.wholeWord == true)
        #expect(textView.occurrenceRestartSeed?.additionCursor == NSRange(location: 4, length: 3))
        let catThreeUndoCount = try #require(harness.undoRegistrationCount)
        harness.press("d", .command, keyCode: 2)
        #expect(textView.occurrenceTerm == "cat")
        #expect(textView.selectedRanges.map(\.rangeValue) == [
            NSRange(location: 0, length: 3), NSRange(location: 4, length: 3), NSRange(location: 8, length: 3)
        ])
        #expect(textView.occurrenceAdded == [
            NSRange(location: 0, length: 3), NSRange(location: 4, length: 3), NSRange(location: 8, length: 3)
        ])
        #expect(textView.multiExtras.isEmpty)
        #expect(textView.undoManager?.canUndo == true)
        #expect(harness.undoRegistrationCount == catThreeUndoCount)

        // A later real edit introduces a retained non-occurrence selection and
        // two new current-Source matches. AppKit restores the first native
        // range ("dog") as primary; the logical cat session owns the restart.
        harness.model.text = "dog cat cat cat cat"
        harness.update()
        #expect(textView.string == "dog cat cat cat cat")
        #expect(textView.occurrenceTerm == nil)
        #expect(textView.occurrenceAdded.isEmpty)
        #expect(textView.occurrenceRestartSeed?.term == "cat")
        #expect(textView.occurrenceRestartSeed?.additionCursor == NSRange(location: 8, length: 3))
        #expect(textView.undoManager?.canUndo == true)
        let retainedDogUndoCount = try #require(harness.undoRegistrationCount)
        #expect(textView.selectedRange() == NSRange(location: 0, length: 3))
        #expect(textView.multiSanitizedSelections.map { [$0.range.location, $0.range.length, $0.isPrimary ? 1 : 0] } == [
            [0, 3, 1], [4, 3, 0], [8, 3, 0],
        ])
        #expect(harness.undoRegistrationCount == retainedDogUndoCount)
        harness.press("d", .command, keyCode: 2)
        #expect(textView.occurrenceTerm == "cat")
        #expect(textView.occurrenceRestartSeed == nil)
        #expect(textView.occurrenceAdded == [
            NSRange(location: 4, length: 3), NSRange(location: 8, length: 3),
            NSRange(location: 12, length: 3),
        ])
        #expect(textView.occurrenceAdded.last == NSRange(location: 12, length: 3))
        #expect(textView.selectedRanges.map(\.rangeValue) == [
            NSRange(location: 0, length: 3), NSRange(location: 4, length: 3),
            NSRange(location: 8, length: 3), NSRange(location: 12, length: 3),
        ])
        // AppKit retains its native first-range primary here; the logical
        // session's last addition is the authoritative current match.
        #expect(textView.occurrenceAdded.allSatisfy {
            (textView.string as NSString).substring(with: $0) == "cat"
        })
        #expect(harness.undoRegistrationCount == retainedDogUndoCount)
        // Every nonempty selection becomes AppKit-owned after Add Next. Its
        // retained "dog" selection is not an occurrence; the next invocation
        // continues after occurrenceAdded.last and adds exactly one more match.
        harness.press("d", .command, keyCode: 2)
        #expect(textView.occurrenceAdded == [
            NSRange(location: 4, length: 3), NSRange(location: 8, length: 3),
            NSRange(location: 12, length: 3), NSRange(location: 16, length: 3),
        ])
        #expect(textView.selectedRanges.map(\.rangeValue) == [
            NSRange(location: 0, length: 3), NSRange(location: 4, length: 3),
            NSRange(location: 8, length: 3), NSRange(location: 12, length: 3),
            NSRange(location: 16, length: 3),
        ])
        #expect(textView.occurrenceAdded.last == NSRange(location: 16, length: 3))
        #expect(textView.occurrenceAdded.allSatisfy {
            (textView.string as NSString).substring(with: $0) == "cat"
        })
        #expect(textView.occurrenceRestartSeed == nil)
        #expect(textView.undoManager?.canUndo == true)
        #expect(harness.undoRegistrationCount == retainedDogUndoCount)
        // Undoing the last cat must retain the disjoint non-occurrence dog.
        // It is still AppKit's first primary; the logical cursor is cat12.
        harness.press("u", .command, keyCode: 32)
        #expect(textView.string == "dog cat cat cat cat")
        #expect(textView.occurrenceAdded == [
            NSRange(location: 4, length: 3), NSRange(location: 8, length: 3),
            NSRange(location: 12, length: 3),
        ])
        #expect(textView.occurrenceAdded.last == NSRange(location: 12, length: 3))
        #expect(textView.selectedRanges.map(\.rangeValue) == [
            NSRange(location: 0, length: 3), NSRange(location: 4, length: 3),
            NSRange(location: 8, length: 3), NSRange(location: 12, length: 3),
        ])
        #expect(textView.selectedRange() == NSRange(location: 0, length: 3))
        #expect(harness.undoRegistrationCount == retainedDogUndoCount)
    }

    @Test func occurrenceUndoRetainsADisjointDogInANativeMergedRange() throws {
        let harness = NativeEditorHarness(text: "cat123cat", debugManagedInputHistory: true)
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.setSelectedRange(NSRange(location: 0, length: 3))
        harness.press("d", .command, keyCode: 2)
        #expect(textView.occurrenceWholeWord == false)
        #expect(textView.occurrenceAdded == [
            NSRange(location: 0, length: 3), NSRange(location: 6, length: 3),
        ])
        harness.model.text = "catcatdog"
        harness.update()
        let count = try #require(harness.undoRegistrationCount)
        #expect(textView.occurrenceTerm == nil)
        #expect(textView.occurrenceAdded.isEmpty)
        #expect(textView.occurrenceRestartSeed?.term == "cat")
        #expect(textView.selectedRanges.map(\.rangeValue) == [
            NSRange(location: 0, length: 3), NSRange(location: 6, length: 3),
        ])
        harness.press("d", .command, keyCode: 2)
        #expect(textView.occurrenceAdded == [
            NSRange(location: 0, length: 3), NSRange(location: 3, length: 3),
        ])
        #expect(textView.selectedRanges.map(\.rangeValue) == [NSRange(location: 0, length: 9)])
        #expect(harness.undoRegistrationCount == count)
        harness.press("u", .command, keyCode: 32)
        #expect(textView.string == "catcatdog")
        #expect(textView.occurrenceAdded == [NSRange(location: 0, length: 3)])
        #expect(textView.selectedRanges.map(\.rangeValue) == [
            NSRange(location: 0, length: 3), NSRange(location: 6, length: 3),
        ])
        // This restored native selection's actual primary is the first range.
        #expect(textView.selectedRange() == NSRange(location: 0, length: 3))
        #expect(textView.multiSelectionSnapshot.selections.map(\.range) == [
            NSRange(location: 0, length: 3), NSRange(location: 6, length: 3),
        ])
        #expect(textView.multiSelectionSnapshot.selections.map(\.isPrimary) == [true, false])
        #expect(textView.multiSelectionSnapshot.usesNativeRanges)
        #expect(textView.multiSelectionSnapshot.affinity == .downstream)
        #expect(textView.multiExtras.isEmpty)
        #expect(textView.occurrenceTerm == "cat")
        #expect(textView.occurrenceSelectionHistory.isEmpty)
        #expect(harness.undoRegistrationCount == count)
    }

    @Test func occurrenceRestartUndoRetainsTheCursorPastANonOccurrence() throws {
        let harness = NativeEditorHarness(text: "cat one cat", debugManagedInputHistory: true)
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.setSelectedRange(NSRange(location: 0, length: 3))
        harness.press("d", .command, keyCode: 2)
        #expect(textView.occurrenceAdded == [
            NSRange(location: 0, length: 3), NSRange(location: 8, length: 3),
        ])
        #expect(textView.occurrenceSearchCursor == NSRange(location: 8, length: 3))

        // Cat0 validates the logical term, but old cursor8 now addresses dog.
        // That physical dog stays selected without becoming a logical match.
        harness.model.text = "cat cat dog cat"
        harness.update()
        let count = try #require(harness.undoRegistrationCount)
        #expect(textView.occurrenceRestartSeed?.additionCursor == NSRange(location: 8, length: 3))
        #expect(textView.occurrenceSearchCursor == nil)
        #expect(textView.selectedRanges.map(\.rangeValue) == [
            NSRange(location: 0, length: 3), NSRange(location: 8, length: 3),
        ])
        harness.press("d", .command, keyCode: 2)
        #expect(textView.occurrenceAdded == [
            NSRange(location: 0, length: 3), NSRange(location: 12, length: 3),
        ])
        #expect(textView.occurrenceAdded.allSatisfy {
            (textView.string as NSString).substring(with: $0) == "cat"
        })
        #expect(textView.occurrenceSearchCursor == NSRange(location: 12, length: 3))
        #expect(textView.selectedRanges.map(\.rangeValue) == [
            NSRange(location: 0, length: 3), NSRange(location: 8, length: 3),
            NSRange(location: 12, length: 3),
        ])
        #expect(textView.occurrenceRestartSeed == nil)
        #expect(harness.undoRegistrationCount == count)

        harness.press("u", .command, keyCode: 32)
        // Exact Undo restores the surviving cat0 and retained physical dog8,
        // plus the independent search cursor8, not an inferred cursor cat0.
        #expect(textView.occurrenceAdded == [NSRange(location: 0, length: 3)])
        #expect(textView.occurrenceSearchCursor == NSRange(location: 8, length: 3))
        #expect(textView.selectedRanges.map(\.rangeValue) == [
            NSRange(location: 0, length: 3), NSRange(location: 8, length: 3),
        ])
        #expect(textView.selectedRange() == NSRange(location: 0, length: 3))
        #expect(textView.multiSelectionSnapshot.selections.map(\.isPrimary) == [true, false])
        #expect(textView.multiSelectionSnapshot.affinity == .downstream)
        #expect(textView.multiSelectionSnapshot.usesNativeRanges)
        #expect(textView.occurrenceSelectionHistory.isEmpty)
        #expect(harness.undoRegistrationCount == count)

        harness.press("d", .command, keyCode: 2)
        #expect(textView.occurrenceAdded == [
            NSRange(location: 0, length: 3), NSRange(location: 12, length: 3),
        ])
        #expect(textView.occurrenceSearchCursor == NSRange(location: 12, length: 3))
        #expect(textView.occurrenceAdded.allSatisfy {
            (textView.string as NSString).substring(with: $0) == "cat"
        })
        #expect(textView.string == "cat cat dog cat")
        #expect(harness.undoRegistrationCount == count)
    }

    @Test func occurrenceRestartUndoRetainsAWrappedLogicalCursor() throws {
        let harness = NativeEditorHarness(text: "cat one cat", debugManagedInputHistory: true)
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.setSelectedRange(NSRange(location: 8, length: 3))
        harness.press("d", .command, keyCode: 2)
        #expect(textView.occurrenceWholeWord == false)
        #expect(textView.occurrenceAdded == [
            NSRange(location: 8, length: 3), NSRange(location: 0, length: 3),
        ])
        #expect(textView.selectedRanges.map(\.rangeValue) == [
            NSRange(location: 0, length: 3), NSRange(location: 8, length: 3),
        ])
        // The replacement grows from 11 to 15 UTF-16 units. Offset-only
        // mapping keeps {0,3} and {8,3} in bounds; logical addition order still
        // ends in cat0, reached by wrapping from the initially selected cat8.
        harness.model.text = "cat cat cat cat"
        harness.update()
        let count = try #require(harness.undoRegistrationCount)
        #expect(textView.string == "cat cat cat cat")
        #expect(textView.selectedRanges.map(\.rangeValue) == [
            NSRange(location: 0, length: 3), NSRange(location: 8, length: 3),
        ])
        #expect(textView.occurrenceTerm == nil)
        #expect(textView.occurrenceAdded.isEmpty)
        #expect(textView.occurrenceRestartSeed?.term == "cat")
        #expect(textView.occurrenceRestartSeed?.wholeWord == false)
        #expect(textView.occurrenceRestartSeed?.additionCursor == NSRange(location: 0, length: 3))
        #expect(textView.occurrenceSelectionHistory.isEmpty)
        harness.press("d", .command, keyCode: 2)
        #expect(textView.occurrenceRestartSeed == nil)
        #expect(textView.occurrenceAdded == [
            NSRange(location: 8, length: 3), NSRange(location: 0, length: 3),
            NSRange(location: 4, length: 3),
        ])
        #expect(textView.selectedRanges.map(\.rangeValue) == [
            NSRange(location: 0, length: 3), NSRange(location: 4, length: 3),
            NSRange(location: 8, length: 3),
        ])
        harness.press("u", .command, keyCode: 32)
        #expect(textView.occurrenceAdded == [
            NSRange(location: 8, length: 3), NSRange(location: 0, length: 3),
        ])
        #expect(textView.occurrenceAdded.last == NSRange(location: 0, length: 3))
        #expect(textView.selectedRanges.map(\.rangeValue) == [
            NSRange(location: 0, length: 3), NSRange(location: 8, length: 3),
        ])
        harness.press("d", .command, keyCode: 2)
        #expect(textView.occurrenceAdded.last == NSRange(location: 4, length: 3))
        #expect(textView.selectedRanges.map(\.rangeValue) == [
            NSRange(location: 0, length: 3), NSRange(location: 4, length: 3),
            NSRange(location: 8, length: 3),
        ])
        #expect(textView.string == "cat cat cat cat")
        #expect(textView.occurrenceSelectionHistory.count == 1)
        #expect(harness.undoRegistrationCount == count)
    }

    @Test func occurrenceFallbackUndoRetainsTheEffectiveFreshSessionCursor() throws {
        let harness = NativeEditorHarness(text: "dog one dog", debugManagedInputHistory: true)
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.setSelectedRange(NSRange(location: 0, length: 3))
        harness.press("d", .command, keyCode: 2)
        #expect(textView.occurrenceAdded == [
            NSRange(location: 0, length: 3), NSRange(location: 8, length: 3),
        ])

        // No retained range matches the old dog seed. AppKit's actual primary
        // is fox0, so it—not document-ordered occurrenceAdded.last fox8—is the
        // fresh search cursor that exact Undo must preserve.
        harness.model.text = "fox fox fox fox"
        harness.update()
        #expect(textView.occurrenceRestartSeed?.term == "dog")
        #expect(textView.selectedRanges.map(\.rangeValue) == [
            NSRange(location: 0, length: 3), NSRange(location: 8, length: 3),
        ])
        #expect(textView.selectedRange() == NSRange(location: 0, length: 3))
        let count = try #require(harness.undoRegistrationCount)
        harness.press("d", .command, keyCode: 2)
        #expect(textView.occurrenceTerm == "fox")
        #expect(textView.occurrenceRestartSeed == nil)
        #expect(textView.occurrenceAdded == [
            NSRange(location: 8, length: 3), NSRange(location: 0, length: 3),
            NSRange(location: 4, length: 3),
        ])
        #expect(textView.selectedRanges.map(\.rangeValue) == [
            NSRange(location: 0, length: 3), NSRange(location: 4, length: 3),
            NSRange(location: 8, length: 3),
        ])
        harness.press("u", .command, keyCode: 32)
        #expect(textView.occurrenceAdded == [
            NSRange(location: 8, length: 3), NSRange(location: 0, length: 3),
        ])
        #expect(textView.occurrenceAdded.last == NSRange(location: 0, length: 3))
        #expect(textView.selectedRanges.map(\.rangeValue) == [
            NSRange(location: 0, length: 3), NSRange(location: 8, length: 3),
        ])
        #expect(textView.selectedRange() == NSRange(location: 0, length: 3))
        #expect(textView.occurrenceSelectionHistory.isEmpty)
        harness.press("d", .command, keyCode: 2)
        #expect(textView.occurrenceAdded.last == NSRange(location: 4, length: 3))
        #expect(textView.occurrenceAdded == [
            NSRange(location: 8, length: 3), NSRange(location: 0, length: 3),
            NSRange(location: 4, length: 3),
        ])
        #expect(textView.string == "fox fox fox fox")
        #expect(textView.occurrenceSelectionHistory.count == 1)
        #expect(harness.undoRegistrationCount == count)
    }

    @Test func occurrenceRestartRejectsAnExternalSelectionAndUnvalidatedTerm() throws {
        let harness = NativeEditorHarness(text: "cat cat", debugManagedInputHistory: true)
        defer { harness.teardown() }
        _ = try harness.focus()
        let textView = try #require(harness.textView)
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        harness.press("d", .command, keyCode: 2)
        harness.press("d", .command, keyCode: 2)
        harness.model.text = "dog dog cat"
        harness.update()
        #expect(textView.occurrenceTerm == nil)
        #expect(textView.occurrenceAdded.isEmpty)
        #expect(textView.occurrenceRestartSeed?.term == "cat")
        #expect(textView.undoManager?.canUndo == true)
        let dogReplacementUndoCount = try #require(harness.undoRegistrationCount)

        // A real external selection, not snapshot restoration, drops the seed.
        // Add Next therefore starts at the selected dog and adds just one dog.
        textView.setSelectedRange(NSRange(location: 0, length: 3))
        #expect(textView.occurrenceRestartSeed == nil)
        harness.press("d", .command, keyCode: 2)
        #expect(textView.occurrenceTerm == "dog")
        #expect(textView.occurrenceAdded == [
            NSRange(location: 0, length: 3), NSRange(location: 4, length: 3),
        ])
        #expect(textView.occurrenceAdded.last == NSRange(location: 4, length: 3))
        #expect(textView.selectedRanges.map(\.rangeValue) == textView.occurrenceAdded)
        #expect(harness.undoRegistrationCount == dogReplacementUndoCount)

        // The next equal-width replacement carries dog's cursor, but no
        // retained range still contains dog. Discard the seed and use fox.
        harness.model.text = "fox fox fox"
        harness.update()
        #expect(textView.string == "fox fox fox")
        #expect(textView.occurrenceTerm == nil)
        #expect(textView.occurrenceAdded.isEmpty)
        #expect(textView.occurrenceRestartSeed?.term == "dog")
        #expect(textView.undoManager?.canUndo == true)
        let replacementUndoCount = try #require(harness.undoRegistrationCount)
        #expect(textView.selectedRange() == NSRange(location: 0, length: 3))
        harness.press("d", .command, keyCode: 2)
        #expect(textView.occurrenceTerm == "fox")
        #expect(textView.occurrenceRestartSeed == nil)
        // Fox0 was the actual native primary used for this fresh search;
        // initialized fox4 precedes it only in physical document order.
        #expect(textView.occurrenceAdded == [
            NSRange(location: 4, length: 3), NSRange(location: 0, length: 3),
            NSRange(location: 8, length: 3),
        ])
        #expect(textView.occurrenceAdded.last == NSRange(location: 8, length: 3))
        #expect(textView.selectedRanges.map(\.rangeValue) == [
            NSRange(location: 0, length: 3), NSRange(location: 4, length: 3),
            NSRange(location: 8, length: 3),
        ])
        #expect(textView.occurrenceAdded.allSatisfy {
            (textView.string as NSString).substring(with: $0) == "fox"
        })
        #expect(textView.string == "fox fox fox")
        #expect(harness.undoRegistrationCount == replacementUndoCount)
        #expect(textView.undoManager?.canUndo == true)
    }

    @Test func occurrenceRestartRetainsExtrasAndAddsOnTheFirstMenuInvocation() throws {
        let harness = NativeEditorHarness(text: "cat cat", debugManagedInputHistory: true)
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        harness.press("d", .command, keyCode: 2)
        harness.press("d", .command, keyCode: 2)
        textView.multiSetSelections([
            // Disjoint from the 4..<7 primary; a caret at its end would merge.
            (NSRange(location: 0, length: 0), false),
            (NSRange(location: 4, length: 3), true),
        ])
        #expect(textView.multiSanitizedSelections.map { [$0.range.location, $0.range.length, $0.isPrimary ? 1 : 0] } == [
            [0, 0, 0], [4, 3, 1],
        ])
        harness.model.text = "cat cat cat"
        harness.update()
        #expect(textView.occurrenceTerm == nil)
        #expect(textView.occurrenceAdded.isEmpty)
        #expect(textView.multiSanitizedSelections.map { [$0.range.location, $0.range.length, $0.isPrimary ? 1 : 0] } == [
            [0, 0, 0], [4, 3, 1],
        ])

        let item = NSMenuItem(title: "Add Next", action: #selector(NativeEditorTextView.skinnyDipAddNextOccurrence(_:)), keyEquivalent: "")
        let firstReplacementUndoCount = try #require(harness.undoRegistrationCount)
        #expect(textView.validateUserInterfaceItem(item))
        textView.skinnyDipAddNextOccurrence(item)
        #expect(textView.occurrenceAdded == [NSRange(location: 4, length: 3), NSRange(location: 8, length: 3)])
        #expect(textView.selectedRange() == NSRange(location: 8, length: 3))
        #expect(textView.multiSanitizedSelections.map { [$0.range.location, $0.range.length, $0.isPrimary ? 1 : 0] } == [
            [0, 0, 0], [4, 3, 0], [8, 3, 1],
        ])
        #expect(textView.string == "cat cat cat")
        #expect(textView.undoManager?.canUndo == true)
        #expect(harness.undoRegistrationCount == firstReplacementUndoCount)

        // The retained empty extra is not an occurrence. A further genuine
        // Source edit changes both the matching ranges and the next offset.
        harness.model.text = "dog cat cat cat cat"
        harness.update()
        #expect(textView.string == "dog cat cat cat cat")
        #expect(textView.occurrenceTerm == nil)
        #expect(textView.occurrenceAdded.isEmpty)
        #expect(textView.undoManager?.canUndo == true)
        let secondReplacementUndoCount = try #require(harness.undoRegistrationCount)
        #expect(textView.multiSanitizedSelections.map { [$0.range.location, $0.range.length, $0.isPrimary ? 1 : 0] } == [
            [0, 0, 0], [4, 3, 0], [8, 3, 1],
        ])
        textView.skinnyDipAddNextOccurrence(item)
        #expect(textView.occurrenceAdded == [
            NSRange(location: 4, length: 3), NSRange(location: 8, length: 3),
            NSRange(location: 12, length: 3),
        ])
        #expect(textView.selectedRange() == NSRange(location: 12, length: 3))
        #expect(textView.multiSanitizedSelections.map { [$0.range.location, $0.range.length, $0.isPrimary ? 1 : 0] } == [
            [0, 0, 0], [4, 3, 0], [8, 3, 0], [12, 3, 1],
        ])
        #expect(harness.undoRegistrationCount == secondReplacementUndoCount)
        // The first restart adds one occurrence. A second explicit invocation
        // adds the fourth current-Source match; it is not part of the first one.
        textView.skinnyDipAddNextOccurrence(item)
        #expect(textView.occurrenceAdded == [
            NSRange(location: 4, length: 3), NSRange(location: 8, length: 3),
            NSRange(location: 12, length: 3), NSRange(location: 16, length: 3),
        ])
        #expect(textView.selectedRange() == NSRange(location: 16, length: 3))
        #expect(textView.multiSanitizedSelections.map { [$0.range.location, $0.range.length, $0.isPrimary ? 1 : 0] } == [
            [0, 0, 0], [4, 3, 0], [8, 3, 0], [12, 3, 0], [16, 3, 1],
        ])
        #expect(textView.string == "dog cat cat cat cat")
        #expect(textView.undoManager?.canUndo == true)
        #expect(harness.undoRegistrationCount == secondReplacementUndoCount)
    }

    @Test func externalReplacementPreservesARequestedNonFirstPrimary() {
        let harness = NativeEditorHarness(text: "zero one two three four")
        defer { harness.teardown() }
        harness.textView.multiApplying = true
        harness.textView.setSelectedRange(NSRange(location: 15, length: 5), affinity: .downstream, stillSelecting: false)
        // A requested primary need not be AppKit's first nonempty range.
        harness.textView.multiExtras = [NSRange(location: 5, length: 3), NSRange(location: 15, length: 0)]
        harness.textView.multiApplying = false
        #expect(harness.textView.selectedRange() == NSRange(location: 15, length: 5))

        harness.model.text = "zero one two three four again"
        harness.event { harness.update() }
        #expect(harness.textView.selectedRange() == NSRange(location: 15, length: 5))
        #expect(harness.textView.multiSelections.map { [$0.range.location, $0.range.length, $0.isPrimary ? 1 : 0] } == [[5, 3, 0], [15, 5, 1]])
        #expect(harness.textView.multiSanitizedSelections.map(\.range) == [NSRange(location: 5, length: 3), NSRange(location: 15, length: 5)])
    }

    @Test func selectionUTF16AroundEmoji() {
        let harness = NativeEditorHarness(text: "a👋🏽b\r\nc")
        defer { harness.teardown() }

        harness.textView.setSelectedRange(NSRange(location: 1, length: 4))
        #expect(harness.model.selection.map { String(harness.model.text[$0]) } == "👋🏽")
        #expect(harness.model.hasEditorSelection)
        #expect(harness.controller.cursorUTF16 == 1)

        harness.textView.setSelectedRange(NSRange(location: 8, length: 1))
        #expect(harness.model.selection.map { String(harness.model.text[$0]) } == "c")
        #expect(harness.controller.cursorUTF16 == 8)

        harness.textView.setSelectedRange(NSRange(location: 3, length: 0))
        #expect(harness.model.selection == nil)
        #expect(!harness.model.hasEditorSelection)
    }

    @Test func pasteAsMarkdownIsOneUndoStep() async throws {
        let pasteboard = NSPasteboard(name: .init("SkinnyDipTests.native.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let harness = NativeEditorHarness(text: "")
        defer { harness.teardown() }
        harness.textView.pasteboard = pasteboard

        harness.event { harness.textView.insertText("Intro\n", replacementRange: NSRange(location: 0, length: 0)) }
        let item = NSPasteboardItem()
        item.setString("<h1>Title</h1><ul><li><b>Bold</b> item</li></ul>", forType: .html)
        item.setString("Title\nBold item", forType: .string)
        pasteboard.clearContents()
        pasteboard.writeObjects([item])

        harness.event { harness.textView.insertMarkdownFromPasteboard(plain: false) }
        #expect(harness.textView.string == "Intro\n# Title\n\n- **Bold** item")
        try await harness.waitForBinding { $0.canUndo }
        harness.textView.skinnyDipUndo(nil)
        #expect(harness.textView.string == "Intro\n")

        harness.event { harness.textView.insertMarkdownFromPasteboard(plain: true) }
        #expect(harness.textView.string == "Intro\nTitle\nBold item")
    }

    /// Pasting Skinny's own Copy as Rich Text back in takes the Markdown flavor,
    /// so the source comes back exactly, not a lossy HTML round trip.
    @Test func pastingOurOwnCopyInsertsItsMarkdownSource() {
        let pasteboard = NSPasteboard(name: .init("SkinnyDipTests.native.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let harness = NativeEditorHarness(text: "")
        defer { harness.teardown() }
        harness.textView.pasteboard = pasteboard

        #expect(MacClipboard(pasteboard: pasteboard).write(CopyAsRichText.payload(for: "# Notes\n\n* starred_item\n")))
        harness.event { harness.textView.insertMarkdownFromPasteboard(plain: false) }
        #expect(harness.textView.string == "# Notes\n\n* starred_item\n")
    }

    // MARK: Editing Commands (ADR-0012)

    /// An Editing Command is one undo step, and undo puts back the selection
    /// it started from, not just the text. Typing just before it stays its own step.
    @Test func applyIsOneUndoStepAndRestoresSelection() throws {
        let harness = NativeEditorHarness(text: "- a\nnext 👋🏽")
        defer { harness.teardown() }
        let textView = harness.textView!
        let undoManager = try #require(textView.undoManager)

        textView.setSelectedRange(NSRange(location: 3, length: 0))
        harness.event { textView.insertText("b", replacementRange: textView.selectedRange()) }
        textView.setSelectedRange(NSRange(location: 1, length: 2))
        #expect(textView.editorState == EditorState(text: "- ab\nnext 👋🏽", selection: 1..<3))

        let edit = TextEdit(range: 4..<4, replacement: "\n- ", selection: 7..<7)
        harness.event { textView.apply(edit) }
        #expect(textView.string == "- ab\n- \nnext 👋🏽")
        #expect(textView.selectedRange() == NSRange(location: 7, length: 0))
        // The theme's base attributes, not whatever the caret was sitting on.
        let font = textView.textStorage?.attribute(.font, at: 5, effectiveRange: nil) as? NSFont
        #expect(font == NativeEditorTheme(vars: harness.themeVars).font)

        undoManager.undo()
        #expect(textView.string == "- ab\nnext 👋🏽")
        #expect(textView.selectedRange() == NSRange(location: 1, length: 2))

        undoManager.redo()
        #expect(textView.string == "- ab\n- \nnext 👋🏽")
        #expect(textView.selectedRange() == NSRange(location: 7, length: 0))

        // Undo twice: the command, then the typed "b".
        undoManager.undo()
        undoManager.undo()
        #expect(textView.string == "- a\nnext 👋🏽")

        // Replacing text away from the selection (an outdent): undo still
        // lands on the selection the command saw, and redo on the one it set.
        textView.setSelectedRange(NSRange(location: 4, length: 4))
        let outdent = TextEdit(range: 0..<2, replacement: "", selection: 0..<0)
        harness.event { textView.apply(outdent) }
        #expect(textView.string == "a\nnext 👋🏽")
        undoManager.undo()
        #expect(textView.string == "- a\nnext 👋🏽")
        #expect(textView.selectedRange() == NSRange(location: 4, length: 4))
        undoManager.redo()
        #expect(textView.selectedRange() == NSRange(location: 0, length: 0))
        undoManager.undo()

        // An edit that swallows the selection (moving a line): same again.
        textView.setSelectedRange(NSRange(location: 5, length: 2))
        let move = TextEdit(range: 0..<13, replacement: "next 👋🏽\n- a", selection: 1..<3)
        harness.event { textView.apply(move) }
        #expect(textView.string == "next 👋🏽\n- a")
        undoManager.undo()
        #expect(textView.string == "- a\nnext 👋🏽")
        #expect(textView.selectedRange() == NSRange(location: 5, length: 2))
        undoManager.redo()
        #expect(textView.string == "next 👋🏽\n- a")
        #expect(textView.selectedRange() == NSRange(location: 1, length: 2))
    }

    /// A selection-only command (⌘L) moves the selection and leaves no undo step.
    @Test func selectionOnlyEditAddsNoUndoStep() {
        let harness = NativeEditorHarness(text: "one\ntwo")
        defer { harness.teardown() }
        harness.textView.setSelectedRange(NSRange(location: 1, length: 0))
        #expect(harness.textView.perform { _ in .select(0..<4) })
        #expect(harness.textView.selectedRange() == NSRange(location: 0, length: 4))
        #expect(harness.textView.undoManager?.canUndo == false)
    }

    /// With several selections, marked text, or a command that declines,
    /// `perform` returns false so the caller falls through to AppKit.
    @Test func performFallsThroughWithMultipleSelections() {
        let harness = NativeEditorHarness(text: "one two")
        defer { harness.teardown() }
        let textView = harness.textView!
        var calls = 0
        let command: (EditorState) -> TextEdit? = { state in
            calls += 1
            return TextEdit(range: state.selection, replacement: "X", selection: state.selection.lowerBound ..< state.selection.lowerBound + 1)
        }

        textView.selectedRanges = [NSValue(range: NSRange(location: 0, length: 1)), NSValue(range: NSRange(location: 4, length: 1))]
        #expect(textView.selectedRanges.count == 2)
        #expect(textView.editorState == nil)
        #expect(!textView.perform(command))
        #expect(calls == 0)
        #expect(textView.string == "one two")

        textView.setSelectedRange(NSRange(location: 3, length: 0))
        harness.event { textView.setMarkedText("k", selectedRange: NSRange(location: 1, length: 0), replacementRange: textView.selectedRange()) }
        #expect(textView.hasMarkedText())
        #expect(textView.editorState == nil)
        #expect(!textView.perform(command))
        harness.event { textView.unmarkText() }

        textView.setSelectedRange(NSRange(location: 0, length: 0))
        let before = textView.string
        #expect(!textView.perform { _ in nil })
        #expect(textView.string == before)
        #expect(calls == 0)
    }

    @Test func highlightingAddsNoUndoAndNoEdit() async throws {
        let harness = NativeEditorHarness(text: "# Heading\n\nSome *soft* text\n")
        defer { harness.teardown() }
        let storage = try #require(harness.textView.textStorage)

        harness.coordinator.highlightNow()
        let heading = storage.attribute(.foregroundColor, at: 3, effectiveRange: nil) as? NSColor
        #expect(heading == NativeEditorTheme(vars: harness.themeVars).color(for: .heading))
        #expect(harness.textView.undoManager?.canUndo == false)
        #expect(!harness.model.canUndo)
        #expect(harness.model.textWrites == 0)
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(harness.model.textWrites == 0)
    }

    /// A pass sets only attributes that differ. Any attribute change throws
    /// away TextKit 2's layout for its range, and recoloring the whole document
    /// blanked the bottom of long files after each pause in typing.
    @Test func highlightingTouchesOnlyWhatChanged() throws {
        let block = "## Head\n\nSome **bold** and *it* with `code`.\n\n"
        let harness = NativeEditorHarness(text: String(repeating: block, count: 50))
        defer { harness.teardown() }
        let storage = try #require(harness.textView.textStorage)
        harness.coordinator.highlightNow()

        var edited: [NSRange] = []
        let observer = NotificationCenter.default.addObserver(
            forName: NSTextStorage.didProcessEditingNotification, object: storage, queue: nil
        ) { _ in edited.append(storage.editedRange) }
        defer { NotificationCenter.default.removeObserver(observer) }

        harness.coordinator.highlightNow()
        #expect(edited.isEmpty)

        // Typing "**" at the end makes only the new text a marker.
        storage.append(NSAttributedString(string: "**x**", attributes: harness.coordinator.baseAttributes))
        edited = []
        harness.coordinator.highlightNow()
        #expect(edited.count == 1)
        #expect((edited.first?.location ?? 0) >= storage.length - 5)
    }

    private func installForeignHighlighting(in storage: NSTextStorage) {
        let whole = NSRange(location: 0, length: storage.length)
        storage.beginEditing()
        storage.addAttributes([
            .font: NSFont.boldSystemFont(ofSize: 31),
            .foregroundColor: NSColor.systemRed,
            .backgroundColor: NSColor.systemYellow,
            .underlineColor: NSColor.systemPink,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
        ], range: whole)
        // Keep distinct live runs, including one at location zero, so cleanup
        // cannot pass by handling only the first or last attribute run.
        let first = NSRange(location: 0, length: min(2, whole.length))
        storage.addAttributes([
            .foregroundColor: NSColor.systemMint,
            .backgroundColor: NSColor.systemPurple,
            .underlineColor: NSColor.systemOrange,
            .underlineStyle: NSUnderlineStyle.double.rawValue,
        ], range: first)
        storage.endEditing()
    }

    private func expectCompleteThemeHighlighting(
        in storage: NSTextStorage,
        source: String,
        theme: NativeEditorTheme
    ) {
        #expect(storage.string == source)
        #expect(storage.length == (source as NSString).length)
        let runs = highlightRuns(for: highlightSpans(in: source), length: storage.length)
        var enumeratedRanges: [NSRange] = []
        var covered = 0
        storage.enumerateAttributes(in: NSRange(location: 0, length: storage.length)) { attributes, range, _ in
            enumeratedRanges.append(range)
            #expect(range.location == covered, "Attribute ranges cover the complete storage without gaps")
            #expect(attributes[.backgroundColor] == nil)
            #expect(attributes[.underlineColor] == nil)
            #expect(attributes[.underlineStyle] == nil)
            for index in range.location ..< NSMaxRange(range) {
                guard let run = runs.first(where: { NSLocationInRange(index, $0.range) }) else {
                    Issue.record("No parsed highlight run at UTF-16 offset \(index)")
                    continue
                }
                let font = theme.font(bold: run.bold, italic: run.italic)
                let color = run.color.map { theme.color(for: $0) } ?? theme.foreground
                #expect(attributes[.font] as? NSFont == font, "Theme font at UTF-16 offset \(index)")
                #expect(attributes[.foregroundColor] as? NSColor == color, "Theme foreground at UTF-16 offset \(index)")
            }
            covered = NSMaxRange(range)
        }
        #expect(covered == storage.length)
        if storage.length > 0 {
            #expect(enumeratedRanges.first?.location == 0)
            #expect(!enumeratedRanges.isEmpty)
        }
    }

    @Test func highlightingIsolatesForeignAttributesAcrossWholeStorage() throws {
        let text = "import * as iOS"
        let harness = NativeEditorHarness(text: text)
        defer { harness.teardown() }
        let storage = try #require(harness.textView.textStorage)
        installForeignHighlighting(in: storage)

        harness.coordinator.highlightNow()

        expectCompleteThemeHighlighting(
            in: storage, source: text, theme: NativeEditorTheme(vars: harness.themeVars)
        )
        #expect(harness.textView.undoManager?.canUndo == false)
        #expect(harness.model.textWrites == 0)
    }

    @Test func highlightingIsolatesAttributesWithoutChangingNestedTraits() throws {
        let text = "# Head\n\n**bold** and *it* and ***bi*** x\n"
        let harness = NativeEditorHarness(text: text)
        defer { harness.teardown() }
        let storage = try #require(harness.textView.textStorage)
        installForeignHighlighting(in: storage)

        harness.coordinator.highlightNow()

        let theme = NativeEditorTheme(vars: harness.themeVars)
        expectCompleteThemeHighlighting(in: storage, source: text, theme: theme)
        func font(at index: Int) -> NSFont? {
            storage.attribute(.font, at: index, effectiveRange: nil) as? NSFont
        }
        #expect(font(at: 10) == theme.font(bold: true, italic: false))
        #expect(font(at: 22) == theme.font(bold: false, italic: true))
        #expect(font(at: 33) == theme.font(bold: true, italic: true))
        #expect(font(at: 39) == theme.font(bold: false, italic: false))
    }

    @Test func highlightingThemeChangeIsolatesWholeStorage() throws {
        let text = "***bi*** and import * as iOS"
        let harness = NativeEditorHarness(text: text)
        defer { harness.teardown() }
        let storage = try #require(harness.textView.textStorage)
        installForeignHighlighting(in: storage)
        harness.themeVars["--fg"] = "#102030"
        harness.themeVars["--emphasis"] = "#405060"
        harness.themeVars["--marker"] = "#607080"
        harness.themeVars["--editor-font-size"] = "26.0px"
        harness.themeVars["--zoom"] = "2.0"

        harness.update()

        let theme = NativeEditorTheme(vars: harness.themeVars)
        #expect(theme.fontSize == 26)
        expectCompleteThemeHighlighting(in: storage, source: text, theme: theme)
        #expect(storage.string == text)
        #expect(harness.model.textWrites == 0)
    }

    @Test func highlightingMarkdownToPlainRestoresWholeStorage() throws {
        let text = "import * as iOS"
        let harness = NativeEditorHarness(text: "***bi***")
        defer { harness.teardown() }
        let storage = try #require(harness.textView.textStorage)
        storage.replaceCharacters(in: NSRange(location: 0, length: storage.length), with: text)
        installForeignHighlighting(in: storage)

        harness.coordinator.highlightNow()

        expectCompleteThemeHighlighting(
            in: storage, source: text, theme: NativeEditorTheme(vars: harness.themeVars)
        )
        #expect(storage.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
            == NativeEditorTheme(vars: harness.themeVars).font)
    }

    @Test func highlightingEmptyStorageIsANoOp() throws {
        let harness = NativeEditorHarness(text: "")
        defer { harness.teardown() }
        let storage = try #require(harness.textView.textStorage)

        harness.coordinator.highlightNow()

        expectCompleteThemeHighlighting(
            in: storage, source: "", theme: NativeEditorTheme(vars: harness.themeVars)
        )
        #expect(storage.length == 0)
        #expect(harness.textView.undoManager?.canUndo == false)
        #expect(harness.model.textWrites == 0)
    }

    /// Bold and italic are display-only: they follow the parse, so a run that
    /// stops being `**strong**` goes back to Regular, and the text never changes.
    @Test func highlightingSetsBoldAndItalic() throws {
        let text = "# Head\n\n**bold** and *it* and ***bi*** x\n"
        let harness = NativeEditorHarness(text: text)
        defer { harness.teardown() }
        let storage = try #require(harness.textView.textStorage)
        func font(at index: Int) -> String? {
            (storage.attribute(.font, at: index, effectiveRange: nil) as? NSFont)?.fontName
        }

        harness.coordinator.highlightNow()
        #expect(font(at: 2) == "CommitMono-Bold")         // H of the heading
        #expect(font(at: 10) == "CommitMono-Bold")        // b of **bold**
        #expect(font(at: 22) == "CommitMono-Italic")      // i of *it*
        #expect(font(at: 33) == "CommitMono-BoldItalic")  // b of ***bi***
        #expect(font(at: 39) == "CommitMono-Regular")     // plain x
        #expect(storage.string == text)

        // Break the strong run: its letters go back to Regular.
        storage.replaceCharacters(in: NSRange(location: 8, length: 2), with: "")
        harness.coordinator.highlightNow()
        #expect(font(at: 8) == "CommitMono-Regular")
    }

    /// Commit Mono reaches the editor only if `ATSApplicationFontsPath` still
    /// points at the bundled folder; otherwise it falls back to SF Mono silently.
    @Test func editorUsesBundledCommitMono() {
        let theme = NativeEditorTheme(vars: [:])
        #expect(theme.font.fontName == "CommitMono-Regular")
        #expect(theme.lineHeight == (theme.fontSize * 1.8).rounded())
    }

    /// Expanded line height should leave the same space above and below the
    /// font's ascent/descent, including the continuation rows of a paragraph.
    @Test(arguments: [13.0, 14.0, 20.0, 26.0])
    func textIsVerticallyCenteredInExpandedLines(fontSize: Double) throws {
        let harness = NativeEditorHarness(text: "Call out\n" + String(repeating: "exploration words ", count: 12))
        defer { harness.teardown() }
        // Exercise the same restyling path used by Zoom and font-size changes.
        harness.themeVars["--editor-font-size"] = "\(fontSize)px"
        harness.themeVars["--zoom"] = "\(fontSize / 13)"
        harness.update()
        let manager = try #require(harness.textView.textLayoutManager)
        manager.ensureLayout(for: manager.documentRange)
        let theme = NativeEditorTheme(vars: harness.themeVars)
        let font = theme.font
        var count = 0
        manager.enumerateTextLayoutFragments(from: manager.documentRange.location, options: [.ensuresLayout]) { fragment in
            for line in fragment.textLineFragments where line.characterRange.length > 0 {
                let offset = line.attributedString.attribute(.baselineOffset, at: line.characterRange.location, effectiveRange: nil) as? CGFloat ?? 0
                let fontCenter = line.typographicBounds.minY + line.glyphOrigin.y - offset - (font.ascender + font.descender) / 2
                #expect(abs(fontCenter - line.typographicBounds.midY) < 0.6,
                        "font center \(fontCenter), row center \(line.typographicBounds.midY), baseline \(line.glyphOrigin.y)")
                #expect(abs(line.typographicBounds.height - theme.lineHeight) < 0.6)
                count += 1
            }
            return true
        }
        #expect(count >= 3)
        #expect(harness.textView.undoManager?.canUndo == false)
        #expect(harness.model.textWrites == 0)
    }

    @Test func copySourceUsesSelection() {
        let harness = NativeEditorHarness(text: "one **two** three")
        defer { harness.teardown() }
        harness.textView.setSelectedRange(NSRange(location: 4, length: 7))
        let source = harness.textView.copySource()
        #expect(source.markdown == "one **two** three")
        #expect(source.selection.map { String(source.markdown[$0]) } == "**two**")

        harness.textView.setSelectedRange(NSRange(location: 0, length: 0))
        #expect(harness.textView.copySource().selection == nil)
    }

    /// ADR-0011: ⌘C and ⌘X write the selected Markdown as plain text only.
    @Test func copyWritesPlainTextOnly() {
        let pasteboard = NSPasteboard(name: .init("SkinnyDipTests.native.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let harness = NativeEditorHarness(text: "one **two** three")
        defer { harness.teardown() }
        harness.textView.pasteboard = pasteboard

        harness.textView.setSelectedRange(NSRange(location: 4, length: 7))
        harness.textView.copy(nil)
        #expect(pasteboard.onlyFlavors == [.string])
        #expect(pasteboard.string(forType: .string) == "**two**")
        #expect(harness.textView.string == "one **two** three")
    }

    @Test func copyWithNoSelectionDoesNothingAndIsDisabled() {
        let pasteboard = NSPasteboard(name: .init("SkinnyDipTests.native.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let harness = NativeEditorHarness(text: "one **two** three")
        defer { harness.teardown() }
        harness.textView.pasteboard = pasteboard
        #expect(MacClipboard(pasteboard: pasteboard).write(plainText: "before"))

        harness.textView.setSelectedRange(NSRange(location: 3, length: 0))
        harness.textView.copy(nil)
        #expect(pasteboard.string(forType: .string) == "before")

        let copyItem = NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        #expect(!harness.textView.validateUserInterfaceItem(copyItem))
        harness.textView.setSelectedRange(NSRange(location: 0, length: 3))
        #expect(harness.textView.validateUserInterfaceItem(copyItem))
    }

    @Test func cutWritesPlainTextAndUndoesInOneStep() {
        let pasteboard = NSPasteboard(name: .init("SkinnyDipTests.native.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let text = "first\nsecond **line**\nthird"
        let harness = NativeEditorHarness(text: text)
        defer { harness.teardown() }
        harness.textView.pasteboard = pasteboard

        harness.textView.setSelectedRange((text as NSString).range(of: "second **line**\n"))
        harness.event { harness.textView.cut(nil) }
        #expect(harness.textView.string == "first\nthird")
        #expect(pasteboard.onlyFlavors == [.string])
        #expect(pasteboard.string(forType: .string) == "second **line**\n")

        // Pasting it back arrives unchanged; one undo removes the paste, one more restores the cut.
        harness.event { harness.textView.paste(nil) }
        #expect(harness.textView.string == text)
        harness.textView.undoManager?.undo()
        #expect(harness.textView.string == "first\nthird")
        harness.textView.undoManager?.undo()
        #expect(harness.textView.string == text)
    }

    @Test func failedCutPreservesSourceSelectionAndExistingUndoRedo() {
        let original = "Cafe\u{0301}"
        let draft = " draft"
        let id = UUID()
        let harness = NativeEditorHarness(text: original, documentID: id)
        defer { harness.teardown() }
        let textView = harness.textView!
        textView.setSelectedRange(NSRange(location: (original as NSString).length, length: 0))
        harness.event { textView.insertText(draft, replacementRange: textView.selectedRange()) }
        harness.coordinator.flushPendingEdit()

        // The failed command must not replace or destroy this earlier edit's history.
        #expect(textView.undoManager?.canUndo == true)
        #expect(textView.undoManager?.canRedo == false)
        let source = original + draft
        let selectedRange = (source as NSString).range(of: draft)
        textView.setSelectedRange(selectedRange)
        textView.multiBreakTyping()
        let selectionsBefore = textView.multiSelections.map { (range: $0.range, isPrimary: $0.isPrimary) }
        let appKitSelectionsBefore = textView.selectedRanges.map(\.rangeValue)
        let affinityBefore = textView.selectionAffinity
        let clipboard = RecordingClipboard()
        clipboard.writeResult = false
        textView.copyClipboardOverride = clipboard
        let recorder = CopyFeedbackRecorder(documentID: id)

        // A no-op command stays outside harness.event's explicit Undo group.
        // groupsByEvent == false makes an unintended registration detectable.
        textView.cut(nil)

        #expect(clipboard.attempts == 1)
        #expect(clipboard.plainText == draft)
        #expect(recorder.successKinds.isEmpty)
        #expect(recorder.failureMessages == [CopyFailureStatus.message])
        #expect(recorder.failureDocuments == [id])
        #expect(Data(textView.string.utf8) == Data(source.utf8))
        #expect(Data(harness.model.text.utf8) == Data(source.utf8))
        #expect(textView.multiSelections.map(\.range) == selectionsBefore.map(\.range))
        #expect(textView.multiSelections.map(\.isPrimary) == selectionsBefore.map(\.isPrimary))
        #expect(textView.selectedRanges.map(\.rangeValue) == appKitSelectionsBefore)
        #expect(textView.selectionAffinity == affinityBefore)
        #expect(textView.undoManager?.canUndo == true)
        #expect(textView.undoManager?.canRedo == false)

        // These are the prior typing operation, not a deletion or phantom failed-cut step.
        textView.undoManager?.undo()
        #expect(textView.undoManager?.canUndo == false)
        #expect(Data(textView.string.utf8) == Data(original.utf8))
        harness.coordinator.flushPendingEdit()
        #expect(Data(harness.model.text.utf8) == Data(original.utf8))
        textView.undoManager?.redo()
        #expect(Data(textView.string.utf8) == Data(source.utf8))
        harness.coordinator.flushPendingEdit()
        #expect(Data(harness.model.text.utf8) == Data(source.utf8))
    }

    /// ADR-0002: canonical Unicode equality must not hide a normalization-only reload.
    @Test func undoPreservesANormalizationOnlyExternalSource() throws {
        let original = "Cafe\u{0301}"
        let draft = " draft"
        let committedSource = original + draft
        let externalSource = "Caf\u{00E9}" + draft
        try #require(committedSource == externalSource)
        try #require(Data(committedSource.utf8) != Data(externalSource.utf8))

        let harness = NativeEditorHarness(text: original)
        defer { harness.teardown() }
        let textView = harness.textView!
        let undoManager = try #require(textView.undoManager)
        textView.setSelectedRange(NSRange(location: (original as NSString).length, length: 0))
        harness.event { textView.insertText(draft, replacementRange: textView.selectedRange()) }
        harness.coordinator.flushPendingEdit()
        try #require(Data(harness.model.text.utf8) == Data(committedSource.utf8))
        try #require(undoManager.canUndo)

        // Leave the reload pending in the native view when its Undo notification arrives.
        harness.coordinator.replaceBindingFromOutside(externalSource)
        try #require(Data(harness.model.text.utf8) == Data(externalSource.utf8))
        undoManager.undo()
        try #require(Data(textView.string.utf8) == Data(original.utf8))

        harness.coordinator.flushPendingEdit()
        #expect(Data(harness.model.text.utf8) == Data(externalSource.utf8))
    }

    /// Exact UTF-16 boundaries and affinity round-trip through either Unicode
    /// direction even though canonical String equality is unchanged.
    @Test(arguments: [false, true])
    func externalNormalizationReloadRoundTripsNativeSelections(precomposedFirst: Bool) throws {
        let decomposed = "e\u{301} cat cat"
        let precomposed = "\u{e9} cat cat"
        let source = precomposedFirst ? precomposed : decomposed
        let external = precomposedFirst ? decomposed : precomposed
        #expect(source == external)
        #expect(source.data(using: .utf8) != external.data(using: .utf8))
        let harness = NativeEditorHarness(text: source, debugManagedInputHistory: true)
        defer { harness.teardown() }
        let editor = try harness.focus()
        let prefix = NSRange(location: 3, length: 2)
        let last = NSRange(location: 7, length: source.utf16.count - 7)
        let externalLast = NSRange(location: 7, length: precomposedFirst ? 3 : 2)
        editor.setSelectedRanges([last, prefix].map { NSValue(range: $0) },
                                 affinity: .upstream, stillSelecting: false)
        let before = editor.multiSelectionSnapshot
        #expect(before.logicalPrimaryAfterTextEdit == nil)
        #expect(before.textEditSource == nil)
        let registrations = try #require(harness.undoRegistrationCount)
        harness.coordinator.replaceBindingFromOutside(external)
        harness.update()
        func assertForm(_ text: String, last: NSRange) {
            #expect(Data(editor.string.utf8) == Data(text.utf8))
            #expect(Data(harness.model.text.utf8) == Data(text.utf8))
            #expect(editor.selectedRanges.map(\.rangeValue) == [prefix, last])
            #expect(editor.selectedRange() == prefix)
            #expect(editor.selectionAffinity == .upstream)
            #expect(editor.multiExtras.isEmpty)
            #expect(editor.occurrenceTerm == nil)
            #expect(editor.occurrenceSelectionOwner == nil)
        }
        assertForm(external, last: externalLast)
        #expect(harness.undoRegistrationCount == registrations + 1)
        editor.undoManager?.undo()
        assertForm(source, last: last)
        #expect(editor.multiSelectionSnapshotsEqual(editor.multiSelectionSnapshot, before))
        #expect(harness.undoRegistrationCount == registrations + 2)
        editor.undoManager?.redo()
        assertForm(external, last: externalLast)
        #expect(harness.undoRegistrationCount == registrations + 3)
        #expect(harness.coordinator.flushPendingEdit() == nil)
    }

    @Test func servicesWriteSelectionReturnsSuccessAndPreservesMarkdown() {
        let source = "one **two** three"
        let pasteboard = NSPasteboard(name: .init("SkinnyDipTests.services.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let harness = NativeEditorHarness(text: source)
        defer { harness.teardown() }
        harness.textView.setSelectedRange(NSRange(location: 4, length: 7))
        let selectionBefore = harness.textView.selectedRange()
        let recorder = CopyFeedbackRecorder(documentID: harness.documentID)

        // This is AppKit's real destination-backed override, not native Services UI.
        #expect(harness.textView.writeSelection(to: pasteboard, types: [.string]))
        #expect(pasteboard.onlyFlavors == [.string])
        #expect(pasteboard.string(forType: .string) == "**two**")
        #expect(harness.textView.string == source)
        #expect(harness.model.text == source)
        #expect(harness.textView.selectedRange() == selectionBefore)
        #expect(harness.textView.undoManager?.canUndo == false)
        #expect(recorder.successKinds.isEmpty)
        #expect(recorder.failureMessages.isEmpty)
    }

    /// The context menu's Copy is the plain Copy, followed by Copy as Rich Text and Copy as HTML.
    @Test func contextMenuOffersPlainCopyRichTextAndHTML() throws {
        let harness = NativeEditorHarness(text: "one **two** three")
        defer { harness.teardown() }
        harness.textView.setSelectedRange(NSRange(location: 4, length: 7))
        let event = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: NSPoint(x: 20, y: 20), modifierFlags: [], timestamp: 0,
            windowNumber: harness.textView.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ))
        let menu = try #require(harness.textView.menu(for: event))
        let titles = menu.items.map(\.title)
        let copyIndex = try #require(titles.firstIndex(of: "Copy"))
        #expect(Array(titles[copyIndex...].prefix(3)) == ["Copy", "Copy as Rich Text", "Copy as HTML"])
        #expect(!titles.contains("Copy as Markdown"))
    }

    @Test func viewportReportsTopLineAfterScroll() async throws {
        let text = (1...300).map { "Line \($0)" }.joined(separator: "\n")
        let harness = NativeEditorHarness(text: text)
        defer { harness.teardown() }

        harness.coordinator.scrollToLine(120)
        try await harness.waitForController { $0.viewport.topLine == 120 }
        #expect(harness.controller.viewport.topLine == 120)
        #expect(harness.controller.viewport.fraction < 0.5)
    }

    @Test func resizingWindowKeepsEditorViewport() async throws {
        let text = (1...200).map {
            "Paragraph \($0): The reading place must remain stable when the window size changes and long text wraps differently."
        }.joined(separator: "\n\n")
        let harness = NativeEditorHarness(text: text)
        defer { harness.teardown() }

        harness.textView.window?.makeFirstResponder(harness.textView)
        harness.coordinator.scrollToLine(200)
        try await harness.waitForController { $0.viewport.topLine == 200 }
        let before = harness.controller.viewport

        harness.textView.window?.setContentSize(NSSize(width: 240, height: 300))
        harness.display()
        try await Task.sleep(for: .milliseconds(100))
        let after = try #require(harness.coordinator.currentViewport())
        #expect(after == before)
        #expect(harness.controller.viewport == before)
    }

    @Test func clipViewScrollDuringReflowSupersedesPendingRestoration() async throws {
        let text = (1...200).map {
            "Paragraph \($0): The reading place must remain stable when the window size changes and long text wraps differently."
        }.joined(separator: "\n\n")
        let harness = NativeEditorHarness(text: text)
        defer { harness.teardown() }
        harness.coordinator.scrollToLine(200)
        try await harness.waitForController { $0.viewport.topLine == 200 }
        harness.textView.window?.setContentSize(NSSize(width: 240, height: 300))
        let scroll = try #require(harness.scrollView)
        harness.event { scroll.contentView.scroll(to: NSPoint(x: 0, y: 140)) }
        harness.display()
        try await harness.waitForController { $0.viewport.topLine < 200 }
        try await Task.sleep(for: .milliseconds(100))
        #expect(harness.coordinator.currentViewport()?.topLine != 200)
        #expect(harness.controller.viewport.topLine == harness.coordinator.currentViewport()?.topLine)
    }

    @Test func deliberateScrollDuringReflowSupersedesPendingRestoration() async throws {
        let text = (1...200).map {
            "Paragraph \($0): The reading place must remain stable when the window size changes and long text wraps differently."
        }.joined(separator: "\n\n")
        let harness = NativeEditorHarness(text: text)
        defer { harness.teardown() }

        harness.textView.window?.makeFirstResponder(harness.textView)
        harness.coordinator.scrollToLine(200)
        try await harness.waitForController { $0.viewport.topLine == 200 }
        harness.textView.window?.setContentSize(NSSize(width: 240, height: 300))
        harness.coordinator.scrollToLine(120)
        harness.display()

        try await harness.waitForController { $0.viewport.topLine == 120 }
        try await Task.sleep(for: .milliseconds(100))
        #expect(harness.coordinator.currentViewport()?.topLine == 120)
        #expect(harness.controller.viewport.topLine == 120)
    }

    @Test func zoomingTextKeepsEditorViewport() async throws {
        let text = (1...200).map {
            "Paragraph \($0): The reading place must remain stable when the text size changes and long text wraps differently."
        }.joined(separator: "\n\n")
        let harness = NativeEditorHarness(text: text)
        defer { harness.teardown() }

        harness.coordinator.scrollToLine(200)
        try await harness.waitForController { $0.viewport.topLine == 200 }
        let before = harness.controller.viewport

        harness.themeVars["--editor-font-size"] = "26.0px"
        harness.themeVars["--zoom"] = "2.0"
        harness.update()
        harness.display()
        try await Task.sleep(for: .milliseconds(100))
        #expect(harness.coordinator.currentViewport() == before)
        #expect(harness.controller.viewport == before)
    }

    @Test func tabCloseReleasesTextView() async throws {
        weak var textView: NativeEditorTextView?
        weak var coordinator: NativeEditorView.Coordinator?
        autoreleasepool {
            let harness = NativeEditorHarness(text: "# Title\n\nBody *text*\n")
            textView = harness.textView
            coordinator = harness.coordinator
            harness.event { harness.textView.insertText("x", replacementRange: NSRange(location: 0, length: 0)) }
            harness.coordinator.highlightNow()
            harness.teardown()
        }
        // AppKit's own delayed work (spell checking) lets go of the view a moment later.
        let deadline = Date().addingTimeInterval(3)
        while textView != nil && Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        #expect(textView == nil)
        #expect(coordinator == nil)
    }

    @Test func smartQuotesOff() {
        let harness = NativeEditorHarness(text: "")
        defer { harness.teardown() }
        let textView: NativeEditorTextView = harness.textView
        #expect(!textView.isAutomaticQuoteSubstitutionEnabled)
        #expect(!textView.isAutomaticDashSubstitutionEnabled)
        #expect(!textView.isAutomaticTextReplacementEnabled)
        #expect(textView.isContinuousSpellCheckingEnabled)
        #expect(textView.isAutomaticSpellingCorrectionEnabled == NSSpellChecker.isAutomaticSpellingCorrectionEnabled)
        #expect(!textView.isRichText)
        #expect(textView.writingToolsBehavior == .complete)
        #expect(textView.textLayoutManager != nil)
    }

    // MARK: Line numbers (#76)

    @Test func lineNumberGutterKeepsTextKit2() async throws {
        var fellBack: [ObjectIdentifier] = []
        let observer = NotificationCenter.default.addObserver(
            forName: NSTextView.willSwitchToNSLayoutManagerNotification, object: nil, queue: nil
        ) { note in
            if let object = note.object as AnyObject? { fellBack.append(ObjectIdentifier(object)) }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        let text = (1...150).map { "Line \($0) " + String(repeating: "wrap ", count: $0 % 7 == 0 ? 40 : 1) }.joined(separator: "\n")
        let harness = NativeEditorHarness(text: text)
        defer { harness.teardown() }
        let textView: NativeEditorTextView = harness.textView

        // Draw, type, scroll, zoom and toggle: every path the gutter takes.
        harness.display()
        harness.event { textView.insertText("\nnew", replacementRange: NSRange(location: 0, length: 0)) }
        harness.display()
        harness.coordinator.scrollToLine(120)
        harness.display()
        harness.themeVars["--editor-font-size"] = "16.0px"
        harness.themeVars["--zoom"] = "1.2"
        harness.update()
        harness.display()
        harness.model.showsLineNumbers = false
        harness.update()
        harness.display()
        harness.model.showsLineNumbers = true
        harness.update()
        harness.display()
        try await Task.sleep(nanoseconds: 100_000_000)

        #expect(textView.textLayoutManager != nil)
        #expect(!fellBack.contains(ObjectIdentifier(textView)))
        #expect(fellBack.isEmpty)
    }

    @Test func gutterWidthGrowsAtHundredLines() {
        let ninetyNine = (1...99).map { "\($0)" }.joined(separator: "\n")
        let harness = NativeEditorHarness(text: ninetyNine)
        defer { harness.teardown() }
        let narrow = harness.coordinator.gutterWidth
        let narrowOrigin = harness.textView.textContainerOrigin.x
        #expect(narrow > 0)

        harness.event { harness.textView.insertText("\n100", replacementRange: NSRange(location: (ninetyNine as NSString).length, length: 0)) }
        #expect(harness.coordinator.gutterWidth > narrow)
        #expect(harness.textView.textContainerOrigin.x > narrowOrigin)

        // Back under 100 lines, it narrows again.
        harness.event { harness.textView.insertText("", replacementRange: NSRange(location: (ninetyNine as NSString).length, length: 4)) }
        #expect(harness.textView.string == ninetyNine)
        #expect(harness.coordinator.gutterWidth == narrow)
    }

    @Test func gutterNumbersLogicalLinesOnly() {
        let long = String(repeating: "wrapping words ", count: 40)
        let harness = NativeEditorHarness(text: "short\n\(long)\nend\n")
        defer { harness.teardown() }
        let textView: NativeEditorTextView = harness.textView
        let rows = harness.coordinator.gutterRows(in: textView.bounds, textView: textView)
        // The wrapped paragraph gets one number, and the empty last line is numbered.
        #expect(rows.map(\.line) == [1, 2, 3, 4])
        let lineHeight = NativeEditorTheme(vars: harness.themeVars).lineHeight
        #expect(rows.allSatisfy { abs($0.rect.height - lineHeight) < 1 })
        #expect(rows[2].rect.minY - rows[1].rect.minY > lineHeight * 3)
        #expect(rows[3].rect.minY > rows[2].rect.minY)

        let empty = NativeEditorHarness(text: "")
        defer { empty.teardown() }
        #expect(empty.coordinator.gutterRows(in: empty.textView.bounds, textView: empty.textView).map(\.line) == [1])
    }

    @Test func gutterMatchesLinesFarDown() async throws {
        let text = (1...2000).map { "Line \($0)" }.joined(separator: "\n")
        let harness = NativeEditorHarness(text: text)
        defer { harness.teardown() }
        let textView: NativeEditorTextView = harness.textView
        harness.coordinator.scrollToLine(1500)
        let rows = harness.coordinator.gutterRows(in: textView.visibleRect, textView: textView)
        let first = try #require(rows.first { $0.rect.minY >= textView.visibleRect.minY - 1 })
        #expect(first.line == 1500)
        // One number per row, consecutive, with no gaps or repeats.
        let numbers = rows.map(\.line)
        #expect(numbers == Array(numbers[0]..<(numbers[0] + numbers.count)))
        // Scroll sync still reports the same top line, with the gutter on and off.
        try await harness.waitForController { $0.viewport.topLine == 1500 }
        #expect(harness.controller.viewport.topLine == 1500)
        harness.model.showsLineNumbers = false
        harness.update()
        harness.coordinator.scrollToLine(1200)
        try await harness.waitForController { $0.viewport.topLine == 1200 }
        #expect(harness.controller.viewport.topLine == 1200)
    }

    @Test func toggleHidesGutter() {
        let harness = NativeEditorHarness(text: "one\ntwo\nthree")
        defer { harness.teardown() }
        let theme = NativeEditorTheme(vars: harness.themeVars)
        #expect(harness.coordinator.gutterWidth > 0)
        #expect(harness.textView.textContainerOrigin.x > theme.inlinePadding)
        // A separate column (strip tint, border2 hairline), then the gap, then the text.
        let gutter = harness.coordinator.gutter
        #expect(gutter.columnWidth > 0)
        #expect(abs(harness.textView.textContainerOrigin.x - gutter.columnWidth - 8) < 0.01, "\(harness.textView.textContainerOrigin.x) \(gutter.columnWidth)")
        #expect(gutter.numberRight < gutter.columnWidth - NativeEditorGutter.hairline)
        #expect(theme.gutterBackground == NativeEditorTheme.color(css: harness.themeVars["--gutter-bg"] ?? ""))
        #expect(theme.gutterBorder == NativeEditorTheme.color(css: harness.themeVars["--gutter-border"] ?? ""))

        harness.model.showsLineNumbers = false
        harness.update()
        #expect(harness.coordinator.gutterWidth == 0)
        #expect(harness.textView.textContainerOrigin == NSPoint(x: theme.inlinePadding, y: theme.insets.top))

        harness.model.showsLineNumbers = true
        harness.update()
        #expect(harness.coordinator.gutterWidth > 0)
    }
}

// MARK: Current-line highlight (#77)

@MainActor
struct NativeEditorCurrentLineTests {
    @Test func currentLineRectCoversWrappedParagraph() throws {
        let long = String(repeating: "wrapping words ", count: 40)
        let harness = NativeEditorHarness(text: "short\n\(long)\nend")
        defer { harness.teardown() }
        let textView: NativeEditorTextView = harness.textView
        let layoutManager = try #require(textView.textLayoutManager)
        let contentManager = try #require(layoutManager.textContentManager)
        let paragraphStart = 6
        let location = try #require(contentManager.location(layoutManager.documentRange.location, offsetBy: paragraphStart))
        layoutManager.ensureLayout(for: layoutManager.documentRange)
        let fragment = try #require(layoutManager.textLayoutFragment(for: location))
        #expect(fragment.textLineFragments.count >= 3)
        let third = fragment.textLineFragments[2]

        textView.setSelectedRange(NSRange(location: paragraphStart + third.characterRange.location + 2, length: 0))
        let rect = try #require(harness.coordinator.currentLineRect())
        #expect(abs(rect.height - fragment.layoutFragmentFrame.height) < 0.5)
        #expect(abs(rect.minY - (fragment.layoutFragmentFrame.minY + textView.textContainerOrigin.y)) < 0.5)
        // One band from the left edge to the right edge of the text view.
        #expect(rect.minX == 0)
        #expect(rect.width == textView.bounds.width)

        // A one-row line, and the last line.
        textView.setSelectedRange(NSRange(location: 2, length: 0))
        let short = try #require(harness.coordinator.currentLineRect())
        #expect(short.height < rect.height / 2)
        textView.setSelectedRange(NSRange(location: (textView.string as NSString).length, length: 0))
        #expect(harness.coordinator.currentLineRect()?.minY ?? 0 > rect.maxY - 1)
    }

    @Test func currentLineOnEmptyLastLine() throws {
        let harness = NativeEditorHarness(text: "a\nb\n")
        defer { harness.teardown() }
        harness.textView.setSelectedRange(NSRange(location: 2, length: 0))
        let second = try #require(harness.coordinator.currentLineRect())
        harness.textView.setSelectedRange(NSRange(location: 4, length: 0))
        let last = try #require(harness.coordinator.currentLineRect())
        #expect(abs(last.minY - second.maxY) < 1)
        #expect(abs(last.height - second.height) < 1)

        let empty = NativeEditorHarness(text: "")
        defer { empty.teardown() }
        let rect = try #require(empty.coordinator.currentLineRect())
        #expect(abs(rect.height - second.height) < 1)
    }

    @Test func noHighlightWithSelection() {
        let harness = NativeEditorHarness(text: "one\ntwo\nthree")
        defer { harness.teardown() }
        harness.textView.setSelectedRange(NSRange(location: 4, length: 0))
        #expect(harness.coordinator.currentLineRect() != nil)
        harness.textView.setSelectedRange(NSRange(location: 4, length: 2))
        #expect(harness.coordinator.currentLineRect() == nil)
        harness.textView.setSelectedRange(NSRange(location: 5, length: 0))
        #expect(harness.coordinator.currentLineRect() != nil)
    }

    @Test func highlightDoesNotEditOrUndo() async throws {
        let harness = NativeEditorHarness(text: "# Title\n\nBody text\nMore")
        defer { harness.teardown() }
        let storage = try #require(harness.textView.textStorage)
        let before = NSAttributedString(attributedString: storage)
        for offset in [0, 3, 9, 14, 20, 2] {
            harness.textView.setSelectedRange(NSRange(location: offset, length: 0))
            harness.display()
        }
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(harness.textView.undoManager?.canUndo == false)
        #expect(!harness.model.canUndo)
        #expect(harness.model.textWrites == 0)
        // No background attributes: the band is drawn, never stored in the text.
        #expect(storage.isEqual(to: before))
        storage.enumerateAttribute(.backgroundColor, in: NSRange(location: 0, length: storage.length)) { value, _, _ in
            #expect(value == nil)
        }
    }
}

@MainActor
final class NativeEditorModel {
    var text: String { didSet { textWrites += 1 } }
    var selection: Range<String.Index>?
    var canUndo = false
    var canRedo = false
    var hasEditorSelection = false
    var showsLineNumbers = true
    var textWrites = 0

    init(text: String) {
        self.text = text
        textWrites = 0
    }
}

/// AppKit's closure-based registration reaches this ObjC entry point too;
/// counting both surfaces proves that an event really owns no text history.
private final class NativeEventUndoManager: UndoManager {
    private(set) var actionCount = 0
    private(set) var registeredTargets: [String] = []
    weak var textView: NativeEditorTextView?
    var traceEnabled: Bool { ProcessInfo.processInfo.environment["SKINNYDIP_BACKTICK_TRACE"] == "1" }

    override func registerUndo(withTarget target: Any, selector: Selector, object: Any?) {
        actionCount += 1
        registeredTargets.append("selector:\(NSStringFromSelector(selector)) target:\(String(describing: type(of: target)))")
        super.registerUndo(withTarget: target, selector: selector, object: object)
    }
    override func __registerUndoWithTarget(_ target: Any, handler: @escaping @MainActor @Sendable (Any) -> Void) {
        actionCount += 1
        registeredTargets.append("closure target:\(String(describing: type(of: target)))")
        super.__registerUndoWithTarget(target, handler: handler)
    }
    override func undo() { traceSnapshot("undo:begin"); super.undo(); traceSnapshot("undo:end") }
    override func redo() { traceSnapshot("redo:begin"); super.redo(); traceSnapshot("redo:end") }

    func traceSnapshot(_ prefix: String) {
        guard traceEnabled, let textView else { return }
        trace("\(prefix) count:\(actionCount) level:\(groupingLevel) text:\(String(textView.string.prefix(300)).debugDescription) selectedRanges:\(textView.selectedRanges) selections:\(textView.multiSelections) undo:\(canUndo) targets:\(registeredTargets)")
    }
    func trace(_ message: String) {
        if traceEnabled { FileHandle.standardError.write(Data((message + "\n").utf8)) }
    }
}

@MainActor
final class NativeEditorHarness {
    let model: NativeEditorModel
    let controller = EditorController()
    var themeVars: [String: String]
    private(set) var coordinator: NativeEditorView.Coordinator!
    let documentID: UUID
    private(set) var scrollView: NSScrollView?
    private(set) var textView: NativeEditorTextView!
    private var window: NSWindow?
    var hostWindow: NSWindow { window! }

    init(text: String, documentID: UUID = UUID(), debugManagedInputHistory: Bool = false) {
        self.documentID = documentID
        model = NativeEditorModel(text: text)
        var vars = ThemeStore().resolved(mode: ThemeSelection.matchSystem, fixed: ThemeSelection.defaultLight, light: ThemeSelection.defaultLight, dark: ThemeSelection.defaultDark, systemIsDark: false).cssVariables()
        vars["--editor-font-size"] = "13.0px"
        vars["--editor-inline-pad"] = "22.0px"
        vars["--zoom"] = "1.0"
        themeVars = vars
        let view = makeView()
#if DEBUG
        NativeEditorView.testUndoManagerFactory = debugManagedInputHistory ? { NativeEventUndoManager() } : nil
        coordinator = view.makeCoordinator()
        NativeEditorView.testUndoManagerFactory = nil
#else
        coordinator = view.makeCoordinator()
#endif
        let scrollView = coordinator.makeScrollView()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 300),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        // The order-in/out transform animation leaves a CADisplayLink scheduled
        // on a background thread after the window is released. Test windows
        // don't need that animation; enough leaked links stall WebKit later
        // in this process.
        window.animationBehavior = .none
        window.orderFrontRegardless()
        scrollView.frame = window.contentView!.bounds
        scrollView.autoresizingMask = [.width, .height]
        window.contentView!.addSubview(scrollView)
        self.scrollView = scrollView
        self.window = window
        textView = coordinator.textView
        textView.undoManager?.groupsByEvent = false
        if let undoManager = textView.undoManager as? NativeEventUndoManager {
            precondition(textView.undoManager === undoManager)
            undoManager.textView = textView
        }
        window.layoutIfNeeded()
        window.displayIfNeeded()
        coordinator.update(from: view)
    }

    func makeView() -> NativeEditorView {
        let model = model
        return NativeEditorView(
            text: Binding(get: { model.text }, set: { model.text = $0 }),
            selection: Binding(get: { model.selection }, set: { model.selection = $0 }),
            canUndo: Binding(get: { model.canUndo }, set: { model.canUndo = $0 }),
            canRedo: Binding(get: { model.canRedo }, set: { model.canRedo = $0 }),
            hasEditorSelection: Binding(get: { model.hasEditorSelection }, set: { model.hasEditorSelection = $0 }),
            documentID: documentID,
            themeVars: themeVars,
            controller: controller,
            showsLineNumbers: model.showsLineNumbers
        )
    }

    /// Draws the window now, so the gutter's drawing code runs.
    func display() {
        window?.layoutIfNeeded()
        window?.contentView?.needsDisplay = true
        window?.displayIfNeeded()
    }

    var undoRegistrationCount: Int? {
        (textView.undoManager as? NativeEventUndoManager)?.actionCount
    }

    /// Hosted tests explicitly create event-scope groups. Close and discard
    /// only the group this event created and proved contains no registration;
    /// never infer ownership from canUndo and never pop an ancestor group.
    func event(_ body: () -> Void) {
        guard let undoManager = textView.undoManager as? NativeEventUndoManager else {
            let undoManager = textView.undoManager
            undoManager?.beginUndoGrouping()
            body()
            undoManager?.endUndoGrouping()
            return
        }
        let startLevel = undoManager.groupingLevel
        let startActions = undoManager.actionCount
        let startRange = textView.selectedRange()
        undoManager.beginUndoGrouping()
        body()
        undoManager.endUndoGrouping()
        let addedActions = undoManager.actionCount - startActions
        if addedActions == 0, startLevel == 0, undoManager.groupingLevel == 0 {
            undoManager.undoNestedGroup()
        }
        undoManager.trace("INPUT level:\(startLevel)->\(undoManager.groupingLevel) actions:\(addedActions) selection:\(startRange)->\(textView.selectedRange()) undo:\(undoManager.canUndo)")
        if addedActions > 0 { undoManager.traceSnapshot("INPUT registered") }
    }

    /// What SwiftUI does after a binding changes.
    func update() {
        coordinator.update(from: makeView())
    }

    func waitForBinding(timeout: TimeInterval = 2, _ condition: (NativeEditorModel) -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(model) && Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    func waitForController(timeout: TimeInterval = 2, _ condition: (EditorController) -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(controller) && Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    func teardown() {
        window?.animationBehavior = .none
        coordinator?.tearDown()
        window?.makeFirstResponder(nil)
        window?.contentView?.subviews.forEach { $0.removeFromSuperview() }
        window?.close()
        window = nil
        coordinator = nil
        textView = nil
    }
}
#endif
