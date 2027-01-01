#if os(macOS)
import AppKit
import MarkdownCore

/// Wrap (#93): a pair character typed over a selection wraps it, and ⌘B / ⌘I
/// toggle bold and italic. The rules are `MarkdownEditing.wrap` and
/// `MarkdownEditing.toggleEmphasis`.
///
/// Keys taken over from AppKit: typing `*` `_` `` ` `` `~` `[` `(` `"` over a
/// one-line selection no longer replaces it. ⌘B and ⌘I are free in Skinny:
/// there is no Font menu, so nothing else answers them.
extension NativeEditorTextView {
    /// Only a key press wraps. Paste and other programmatic inserts call
    /// `insertText` too, but never inside `keyDown`, so they replace as usual.
    override func keyDown(with event: NSEvent) {
        let outer = isTypingFromKeyboard
        isTypingFromKeyboard = true
        defer { isTypingFromKeyboard = outer }
        super.keyDown(with: event)
    }

    override func insertText(_ string: Any, replacementRange: NSRange) {
        let typed = (string as? String) ?? (string as? NSAttributedString)?.string
        if isTypingFromKeyboard, typed == "`",
           replacementRange.location == NSNotFound || replacementRange == selectedRange(),
           performBacktick({ MarkdownEditing.typeBacktick(in: $0) }) {
            // The owned command already mutated Source and its exact inverse.
            // Additional AppKit insertion would duplicate or reject that edit.
            return
        }
        // Backticks have their own contextual path. Their generic Core wrapPairs
        // entry remains available to direct callers, but cannot bypass raw-code
        // handling here. The Cmd-B/Cmd-I emphasis routes below are unchanged.
        if isTypingFromKeyboard,
           replacementRange.location == NSNotFound || replacementRange == selectedRange(),
           let typed, typed.count == 1, let character = typed.first,
           character != "`", MarkdownEditing.wrapPairs[character] != nil {
            // #120: wrap each selection, all or nothing; a decline types the
            // character at every selection instead.
            if multiSelections.count > 1 {
                if performMulti({ MarkdownEditing.wrap($0, with: character) }) { return }
            } else if perform({ MarkdownEditing.wrap($0, with: character) }) {
                return
            }
        }
        // Multi-Selection (#119): type at every selection.
        if multiInsertText(string, replacementRange: replacementRange) { return }
        // An insert the Multi-Selection declined (autocorrect, marked text):
        // collapse so no stale extra caret survives a single-selection insert.
        if multiSelections.count > 1, !hasMarkedText(), !isWritingToolsActive { multiCollapse() }
        // Native literal insertion remains AppKit's, including its delegate,
        // replacement-range, and text-history ownership. Add only selection
        // restoration for Backtick's exact original/post-insertion snapshots.
        if typed == "`", multiSelections.count == 1, !hasMarkedText(), !isWritingToolsActive {
            insertNativeLiteralBacktick(string, replacementRange: replacementRange)
            return
        }
        super.insertText(string, replacementRange: replacementRange)
    }

    private func insertNativeLiteralBacktick(_ string: Any, replacementRange: NSRange) {
        let before = multiSelectionSnapshot
        let oldSource = self.string
        let range = replacementRange.location == NSNotFound ? selectedRange() : replacementRange
        let replacement = (string as? String) ?? (string as? NSAttributedString)?.string ?? "`"
        let after = MultiSelectionSnapshot(
            selections: [(NSRange(location: range.location + replacement.utf16.count, length: 0), true)],
            affinity: before.affinity
        )
        // The one and only AppKit insertion: its own delegate decides acceptance,
        // including identical replacements. Observe that accepted edit below.
        nativeLiteralChangeAccepted = false
        nativeLiteralInsertionPending = true
        defer { nativeLiteralInsertionPending = false }
        super.insertText(string, replacementRange: replacementRange)
        guard nativeLiteralChangeAccepted else {
            multiRestoreSelections(before)
            return
        }
        multiRestoreSelections(after)
        registerNativeLiteralSelectionUndo(before: before, oldSource: oldSource, after: after, newSource: self.string)
    }

    /// Called by the existing didChangeText override. That method is the native
    /// accepted-edit notification; a vetoed input never emits it. It is scoped
    /// to this pending input, so replacements elsewhere keep their own behavior.
    func didChangeTextDuringPendingNativeLiteral() {
        if nativeLiteralInsertionPending { nativeLiteralChangeAccepted = true }
    }

    /// Join AppKit's already-open literal-input group; never open another one
    /// or replace text a second time. The inverse restores the range only when
    /// its expected Source is current so an intervening edit cannot be undone
    /// into a stale selection. Recursion joins the other direction's group.
    private func registerNativeLiteralSelectionUndo(
        before: MultiSelectionSnapshot,
        oldSource: String,
        after: MultiSelectionSnapshot,
        newSource: String
    ) {
        guard allowsUndo, let undoManager else { return }
        undoManager.registerUndo(withTarget: self) { textView in
            guard textView.string == newSource, textView.multiSelections.count == 1 else { return }
            textView.multiRestoreSelections(before)
            textView.registerNativeLiteralSelectionUndo(
                before: after, oldSource: newSource, after: before, newSource: oldSource
            )
        }
    }

    @objc func skinnyDipToggleBold(_ sender: Any?) {
        if performMulti({ MarkdownEditing.toggleEmphasis($0, marker: "**") }) { return }
        perform { MarkdownEditing.toggleEmphasis($0, marker: "**") }
    }

    @objc func skinnyDipToggleItalic(_ sender: Any?) {
        if performMulti({ MarkdownEditing.toggleEmphasis($0, marker: "*") }) { return }
        perform { MarkdownEditing.toggleEmphasis($0, marker: "*") }
    }
}

/// The Format menu's Wrap selectors.
enum WrapCommands {
    static let boldSelector = #selector(NativeEditorTextView.skinnyDipToggleBold(_:))
    static let italicSelector = #selector(NativeEditorTextView.skinnyDipToggleItalic(_:))
}

/// Set while a key press is being interpreted (one editor has focus at a time).
@MainActor private var isTypingFromKeyboard = false
#endif
