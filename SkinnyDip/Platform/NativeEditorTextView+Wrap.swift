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
        super.insertText(string, replacementRange: replacementRange)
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
