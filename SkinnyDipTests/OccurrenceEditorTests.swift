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