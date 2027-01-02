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
#if DEBUG
        if event.type == .keyDown, event.characters == "`" {
            let environment = ProcessInfo.processInfo.environment
            nativeEditorTrace("MARKED phase:keyDown-entry typed:\(event.characters.debugDescription) ignoringModifiers:\(event.charactersIgnoringModifiers.debugDescription) modifiers:\(event.modifierFlags.rawValue) env_BACKTICK:\(environment["SKINNYDIP_BACKTICK_TRACE"].debugDescription) env_NATIVE:\(environment["SKINNY_NATIVE_TRACE"].debugDescription) env_DIP:\(environment["SKINNYDIP_TRACE"].debugDescription) \(debugNativeTraceState)")
        }
#endif
        let outer = isTypingFromKeyboard
        isTypingFromKeyboard = true
        let wasHandlingKeyDown = isHandlingKeyDown
        isHandlingKeyDown = true
        defer {
            isHandlingKeyDown = wasHandlingKeyDown
            isTypingFromKeyboard = outer
        }
        // Only the real ordinary Backtick event is eligible. Editing modifiers
        // are not ignored: their existing native input paths stay untouched.
        if event.type == .keyDown,
           event.characters == "`", event.charactersIgnoringModifiers == "`",
           event.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty,
           hasMarkedText(), !isWritingToolsActive {
            let previous = markedKeyboardBacktickEvent
            let previousFrame = pendingMarkedBacktick
            defer {
                pendingMarkedBacktick = previousFrame
                markedKeyboardBacktickEvent = previous
            }
            guard let accepted = performMarkedKeyboardBacktickIfApplicable({
                MarkdownEditing.typeBacktick(in: $0)
            }) else {
#if DEBUG
                nativeEditorTrace("MARKED phase:admission-declined \(debugNativeTraceState)")
#endif
                // Admission declines before Core or this wrapper can mutate
                // Source. Only this event resumes, through AppKit exactly once.
                pendingMarkedBacktick = nil
                markedKeyboardBacktickEvent = .declined
                super.keyDown(with: event)
                return
            }
            pendingMarkedBacktick = accepted
            markedKeyboardBacktickEvent = .owned
            applyBacktick(accepted.edit, acceptedMarkedBacktick: accepted)
            return
        }
        super.keyDown(with: event)
    }

    override func insertText(_ string: Any, replacementRange: NSRange) {
        let typed = (string as? String) ?? (string as? NSAttributedString)?.string
#if DEBUG
        if isTypingFromKeyboard, typed == "`" {
            nativeEditorTrace("MARKED phase:insertText-entry replacement:\(replacementRange) event:\(String(describing: markedKeyboardBacktickEvent)) \(debugNativeTraceState)")
        }
#endif
        if isTypingFromKeyboard, typed == "`" {
            switch markedKeyboardBacktickEvent {
            case .owned:
#if DEBUG
                nativeEditorTrace("MARKED phase:owned-insertText-swallowed typed:\(typed.debugDescription) replacement:\(replacementRange) \(debugNativeTraceState)")
#endif
                // The native commit has returned; a re-entrant composition
                // callback must not create another edit.
                return
            case .declined:
                super.insertText(string, replacementRange: replacementRange)
                return
            case nil:
                break
            }
        }
        if isTypingFromKeyboard, typed == "`",
           replacementRange.location == NSNotFound || replacementRange == selectedRange(),
           performKeyboardBacktick({ MarkdownEditing.typeBacktick(in: $0) }) {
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
        if multiInsertText(
            string, replacementRange: replacementRange,
            preservingBacktickLogicalPrimary: isTypingFromKeyboard
        ) { return }
        // An insert the Multi-Selection declined (autocorrect, marked text):
        // collapse so no stale extra caret survives a single-selection insert.
        if multiSelections.count > 1, !hasMarkedText(), !isWritingToolsActive { multiCollapse() }
        // Native literal Backticks use the same delegated text-edit boundary
        // as the other commands: exactly one should-change/did-change decision.
        // Unlike additional selection-only Undo callbacks, the exact snapshots
        // here cannot be overwritten by AppKit's later text-Undo caret.
        if typed == "`", multiSelections.count == 1, !hasMarkedText(), !isWritingToolsActive {
            insertLiteralBacktick(replacementRange: replacementRange)
            return
        }
        super.insertText(string, replacementRange: replacementRange)
    }

    override func doCommand(by selector: Selector) {
        if selector == #selector(insertText(_:)), markedKeyboardBacktickEvent != nil {
#if DEBUG
            if markedKeyboardBacktickEvent == .owned {
                nativeEditorTrace("MARKED phase:owned-doCommand-swallowed selector:\(NSStringFromSelector(selector)) \(debugNativeTraceState)")
            }
#endif
            guard markedKeyboardBacktickEvent != .declined else {
                super.doCommand(by: selector)
                return
            }
            // Core already applied the one accepted event synchronously.
            return
        }
        super.doCommand(by: selector)
    }

    private func insertLiteralBacktick(replacementRange: NSRange) {
#if DEBUG
        nativeEditorTrace("BACKTICK phase:literal-entry replacement:\(replacementRange) \(debugNativeTraceState)")
#endif
        let before = multiSelectionSnapshot
        let range = replacementRange.location == NSNotFound ? selectedRange() : replacementRange
        // Compute the caret from the replacement's UTF-16 size, never the
        // replaced range's end. Accepted identical replacements count as edits;
        // Source equality is deliberately not an acceptance signal.
        let after = (NSRange(location: range.location + 1, length: 0), true)
        multiApply(
            [MultiSpan(range: range, replacement: "`")],
            after: [after],
            usesNativeRanges: before.usesNativeRanges
        )
#if DEBUG
        nativeEditorTrace("BACKTICK phase:literal-exit \(debugNativeTraceState)")
#endif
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
@MainActor var isTypingFromKeyboard = false
#endif
