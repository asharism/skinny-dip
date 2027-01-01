#if os(macOS)
import AppKit
import MarkdownCore

/// Editing Commands (ADR-0012): the Markdown rules are pure functions in
/// `MarkdownCore/MarkdownEditing`; this is only the bridge that runs one on the
/// text view's state and applies its edit as one undo step.
///
/// Each feature hooks in from its own `NativeEditorTextView+<Feature>.swift`
/// extension, overriding the `NSTextView` action it takes over and falling
/// through to `super` when `perform` returns false:
///
///     override func insertNewline(_ sender: Any?) {
///         if !perform(MarkdownEditing.newline) { super.insertNewline(sender) }
///     }
extension NativeEditorTextView {
    /// The text and the one selection, in UTF-16 offsets. `nil` whenever an
    /// Editing Command should leave the key to AppKit: several selections
    /// (⌥-drag), marked text (IME, dictation), or an active Writing Tools session.
    var editorState: EditorState? {
        let ranges = selectedRanges.map(\.rangeValue)
        guard ranges.count == 1, let range = ranges.first, multiSelections.count == 1, !hasMarkedText(), !isWritingToolsActive else { return nil }
        return EditorState(text: string, selection: range.location..<NSMaxRange(range))
    }

    /// Runs `command` on the current state and applies its edit. Returns false
    /// when there's no state or the command declines (`nil`), so the caller can
    /// fall through to `super`.
    @discardableResult
    func perform(_ command: (EditorState) -> TextEdit?) -> Bool {
        guard let state = editorState, let edit = command(state) else { return false }
        apply(edit)
        return true
    }

    /// Runs an Editing Command across the Multi-Selection (#120): once per
    /// selection, or once on the union of touched lines for line commands.
    /// All or nothing; one edit, one undo step. Returns false when there is no
    /// Multi-Selection or the command declines, so the caller falls through.
    func performMulti(
        _ command: (EditorState) -> TextEdit?,
        lines: Bool = false,
        skipPrimaryAffinity: Bool = false
    ) -> Bool {
        let selections = multiSelectionSnapshot.selections
        guard selections.count > 1, !hasMarkedText(), !isWritingToolsActive else { return false }
        let primary = selections.firstIndex { $0.isPrimary } ?? (selections.count - 1)
        let state = EditorState(text: string, selections: selections.map { $0.range.location..<NSMaxRange($0.range) }, primaryIndex: primary)
        let edit = lines ? MarkdownEditing.combineLines(command, in: state) : MarkdownEditing.combine(command, in: state)
        guard let edit else { return false }
        let spans = edit.spans.map {
            MultiSpan(range: NSRange(location: $0.range.lowerBound, length: $0.range.count), replacement: $0.replacement)
        }
        let after = edit.selections.enumerated().map {
            (NSRange(location: $0.element.lowerBound, length: $0.element.count), $0.offset == edit.primaryIndex)
        }
        multiApply(spans, after: after, skipPrimaryAffinity: skipPrimaryAffinity || edit.isSelectionOnly)
        return true
    }

    /// Runs a contextual command across the entire native input snapshot.
    /// Unlike performMulti, the command itself combines per-range decisions;
    /// its caller can parse once before any mutation and retain literal input
    /// for a caret that does not receive a special edit.
    func performBacktick(_ command: (EditorState) -> TextEdit?) -> Bool {
        guard !hasMarkedText(), !isWritingToolsActive else { return false }
        guard let edit = backtickEdit(command, snapshot: multiSelectionSnapshot) else { return false }
        applyBacktick(edit)
        return true
    }

    /// An ordinary Backtick key may arrive while AppKit still has a marked
    /// primary and a semantic co-selection. Decide against every selection in
    /// the unchanged Source first. Only an accepted edit commits the preedit;
    /// restoring its exact snapshot keeps the primary, affinity and range
    /// representation before the existing owner applies one inverse.
    /// A lone marked primary still falls through to AppKit, as do all generic
    /// marked-text commands and an active Writing Tools session.
    func performKeyboardBacktick(_ command: (EditorState) -> TextEdit?) -> Bool {
        guard hasMarkedText(), multiSelections.count > 1 else { return performBacktick(command) }
        guard !isWritingToolsActive else { return false }
        let snapshot = multiSelectionSnapshot
        guard let edit = backtickEdit(command, snapshot: snapshot) else { return false }
        let source = string
        unmarkText()
        multiRestoreSelections(snapshot)
        // unmarkText only ends marking. Do not apply Source-relative offsets
        // if AppKit ever changed the text while committing the composition.
        guard string == source else { return false }
        applyBacktick(edit)
        return true
    }

    private func backtickEdit(
        _ command: (EditorState) -> TextEdit?,
        snapshot: MultiSelectionSnapshot
    ) -> TextEdit? {
        let primary = snapshot.selections.firstIndex { $0.isPrimary } ?? (snapshot.selections.count - 1)
        return command(EditorState(
            text: string,
            selections: snapshot.selections.map { $0.range.location..<NSMaxRange($0.range) },
            primaryIndex: primary
        ))
    }

    private func applyBacktick(_ edit: TextEdit) {
        let spans = edit.spans.map {
            MultiSpan(range: NSRange(location: $0.range.lowerBound, length: $0.range.count), replacement: $0.replacement)
        }
        let after = edit.selections.enumerated().map {
            (NSRange(location: $0.element.lowerBound, length: $0.element.count), $0.offset == edit.primaryIndex)
        }
        // One Backtick edit is still a native input transaction, even when it
        // has one span. multiApply keeps NSTextView's native inverse out of its
        // explicit source/selection transaction, preserving the exact primary
        // and affinity. Its marker-only branch handles every skipped closer.
        multiApply(spans, after: after, skipPrimaryAffinity: edit.isSelectionOnly)
#if DEBUG
        nativeEditorTrace("BACKTICK performed selection-only:\(edit.isSelectionOnly) spans:\(spans.count) text:\(string.debugDescription) selections:\(multiSelections) group:\(undoManager?.groupingLevel ?? -1)")
#endif
    }

    /// Applies `edit` as one undo step whose undo restores the old text and the
    /// selection the command saw, and whose redo restores the edit and its
    /// selection. AppKit's own text undo doesn't reliably restore the selection
    /// (it often leaves a caret at the edit), so this edit skips it and
    /// registers its inverse `TextEdit` instead; applying that registers the
    /// redo the same way. A selection-only edit just moves the selection, with
    /// no undo step.
    func apply(_ edit: TextEdit) {
        let selection = NSRange(location: edit.selection.lowerBound, length: edit.selection.count)
        guard !edit.isSelectionOnly else {
            setSelectedRange(selection)
            return
        }
        let range = NSRange(location: edit.range.lowerBound, length: edit.range.count)
        let before = selectedRange()
        let removed = (string as NSString).substring(with: range)
        breakUndoCoalescing()
        let allowedUndo = allowsUndo
        allowsUndo = false
        let changed = shouldChangeText(in: range, replacementString: edit.replacement)
        if changed {
            textStorage?.replaceCharacters(in: range, with: NSAttributedString(string: edit.replacement, attributes: editingAttributes))
            didChangeText()
        }
        allowsUndo = allowedUndo
        // A delegate veto is a no-op: do not move the selection to an insertion
        // that never happened, and do not register undo for it.
        guard changed else {
            breakUndoCoalescing()
            return
        }
        setSelectedRange(selection)
        breakUndoCoalescing()
        guard changed, allowedUndo else { return }
        let inverse = TextEdit(
            range: edit.range.lowerBound..<(edit.range.lowerBound + edit.replacement.utf16.count),
            replacement: removed,
            selection: before.location..<NSMaxRange(before)
        )
        undoManager?.registerUndo(withTarget: self) { $0.apply(inverse) }
    }

    /// The theme's base attributes, as `replaceAll` uses: never whatever run the
    /// caret was sitting on. The highlighter restyles the text after the edit.
    private var editingAttributes: [NSAttributedString.Key: Any] {
        editorCoordinator?.baseAttributes ?? typingAttributes
    }
}
#endif
