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

    /// Runs one contextual command without entering the marked-text route.
    /// Marked primary-plus-extras handling belongs only to the ordinary real
    /// keyDown above; a lone marked primary still falls through to AppKit.
    func performKeyboardBacktick(_ command: (EditorState) -> TextEdit?) -> Bool {
        // An owned composition may end synchronously; it must not be handled
        // again through the unmarked contextual Backtick route for this event.
        guard markedKeyboardBacktickEvent != .owned else { return true }
        return performBacktick(command)
    }

    struct AcceptedMarkedBacktick {
        let edit: TextEdit
        let source: String
        let snapshot: MultiSelectionSnapshot
        let markedRange: NSRange
        let storage: ObjectIdentifier
        let coordinator: ObjectIdentifier
        /// Selection destinations of actual Core closer skips, in post-edit
        /// coordinates. They carry no text edit or delegate ownership.
        let markerDestinations: Set<NSRange>
        let markerOnly: Bool
    }

    /// KeyDown admits only a marked primary plus the custom extras it retains.
    /// Occurrence/composition overlap remains AppKit-owned. A nil Core result
    /// returns false and the same event is immediately forwarded to AppKit.
    func performMarkedKeyboardBacktickIfApplicable(_ command: (EditorState) -> TextEdit?) -> AcceptedMarkedBacktick? {
        guard isHandlingKeyDown, isTypingFromKeyboard,
              hasMarkedText(), !isWritingToolsActive,
              selectedRanges.count == 1, !multiExtras.isEmpty, !multiApplying,
              occurrenceTerm == nil, occurrenceAdded.isEmpty, occurrenceSearchCursor == nil
        else {
#if DEBUG
            nativeEditorTrace("MARKED phase:key-not-admitted handling:\(isHandlingKeyDown) typing:\(isTypingFromKeyboard) marked:\(hasMarkedText()) selected:\(selectedRanges.map(\.rangeValue)) extras:\(multiExtras) applying:\(multiApplying) tools:\(isWritingToolsActive) occurrences:\(occurrenceTerm.debugDescription)")
#endif
            return nil
        }
        let marked = markedRange()
        let primary = selectedRange()
        guard marked.location != NSNotFound, marked.length > 0,
              marked.location <= primary.location,
              NSMaxRange(primary) <= NSMaxRange(marked)
        else {
#if DEBUG
            nativeEditorTrace("MARKED phase:admission-mark-refused primary:\(primary) \(debugNativeTraceState)")
#endif
            return nil
        }
        let snapshot = multiSelectionSnapshot
        let end = (string as NSString).length
        guard snapshot.affinity == selectionAffinity,
              snapshot.selections.count == multiExtras.count + 1,
              snapshot.selections.filter(\.isPrimary).count == 1,
              snapshot.selections.map(\.range) == multiClampedSelections(snapshot.selections).map(\.range),
              let storage = textStorage, let coordinator = editorCoordinator,
              coordinator.textView === self,
              multiExtras.allSatisfy({
                  $0.location >= 0 && NSMaxRange($0) <= end &&
                      (NSMaxRange($0) <= marked.location || NSMaxRange(marked) <= $0.location)
              })
        else {
#if DEBUG
            nativeEditorTrace("MARKED phase:admission identities affinity:\(snapshot.affinity.rawValue) liveAffinity:\(selectionAffinity.rawValue) ranges:\(snapshot.selections) extras:\(multiExtras) marked:\(marked) nativePrimary:\(primary)")
#endif
            return nil
        }
        guard let edit = backtickEdit(command, snapshot: snapshot),
              !edit.spans.isEmpty, !edit.selections.isEmpty
        else {
#if DEBUG
            nativeEditorTrace("MARKED phase:core-declined text:\(string.debugDescription) ranges:\(snapshot.selections)")
#endif
            return nil
        }
        let markerDestinations = markedBacktickDestinations(edit)
#if DEBUG
        nativeEditorTrace("MARKED phase:admitted destinations:\(markerDestinations) markerOnly:\(edit.spans.allSatisfy { $0.range.isEmpty && $0.replacement.isEmpty }) editSpans:\(edit.spans) editSelections:\(edit.selections) \(debugNativeTraceState)")
#endif
        return AcceptedMarkedBacktick(
            edit: edit, source: string, snapshot: snapshot, markedRange: marked,
            storage: ObjectIdentifier(storage), coordinator: ObjectIdentifier(coordinator),
            markerDestinations: markerDestinations,
            markerOnly: edit.spans.allSatisfy { $0.range.isEmpty && $0.replacement.isEmpty }
        )
    }

    private func markedBacktickDestinations(_ edit: TextEdit) -> Set<NSRange> {
        // A skip span carries its final destination relative to Core's
        // document-ordered pre-edit spans. Earlier literal insertions shift
        // that destination, but the marker itself contributes no delta.
        var delta = 0
        var destinations: Set<NSRange> = []
        for span in edit.spans {
            let offset = span.range.lowerBound + delta
            if span.range.isEmpty, span.replacement.isEmpty,
               edit.selections.contains(where: { $0.isEmpty && $0.lowerBound == offset }) {
                destinations.insert(NSRange(location: offset, length: 0))
            }
            delta += span.replacement.utf16.count - span.range.count
        }
        return destinations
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

    func applyBacktick(_ edit: TextEdit, acceptedMarkedBacktick: AcceptedMarkedBacktick? = nil) {
#if DEBUG
        nativeEditorTrace("BACKTICK phase:apply-entry acceptedMarked:\(acceptedMarkedBacktick != nil) markerOnly:\(acceptedMarkedBacktick?.markerOnly == true) editSpans:\(edit.spans) editSelections:\(edit.selections) \(debugNativeTraceState)")
#endif
        let spans = edit.spans.map {
            MultiSpan(range: NSRange(location: $0.range.lowerBound, length: $0.range.count), replacement: $0.replacement)
        }
        let after = edit.selections.enumerated().map {
            (NSRange(location: $0.element.lowerBound, length: $0.element.count), $0.offset == edit.primaryIndex)
        }
        var destination: MultiSelectionSnapshot?
        if acceptedMarkedBacktick == nil, !edit.isSelectionOnly,
           let liveSemanticPrimary = validatedBacktickLogicalPrimary() {
            // Opt in only when this exact input already has one validated
            // nonfirst, nonempty semantic primary. Native document-first ranges
            // alone cannot authorize a declaration in its text-Undo history.
            let before = multiSelectionSnapshot
            let state = EditorState(
                text: string,
                selections: before.selections.map { $0.range.location..<NSMaxRange($0.range) },
                primaryIndex: before.selections.firstIndex(where: \.isPrimary) ?? max(before.selections.count - 1, 0)
            )
            var logical: NSRange?
            for (range, isPrimary) in after where isPrimary {
                logical = range
            }
            if let logical,
               logical != after.map(\.0).min(by: { $0.location < $1.location }) {
                destination = MultiSelectionSnapshot(
                    selections: after.map { (range: $0.0, isPrimary: $0.1) }, affinity: before.affinity,
                    usesNativeRanges: after.allSatisfy { $0.0.length > 0 },
                    logicalPrimaryAfterTextEdit: logical,
                    textEditSource: edit.applied(to: state).text
                )
            }
        }
        // One Backtick edit is still a native input transaction, even when it
        // has one span. multiApply keeps NSTextView's native inverse out of its
        // explicit source/selection transaction, preserving the exact primary
        // and affinity. Its marker-only branch handles every skipped closer.
        multiApply(
            spans, after: after, skipPrimaryAffinity: edit.isSelectionOnly,
            afterSnapshot: destination, acceptedMarkedBacktick: acceptedMarkedBacktick,
            preservingBacktickLogicalPrimary: acceptedMarkedBacktick == nil
        )
#if DEBUG
        if let acceptedMarkedBacktick {
            nativeEditorTrace("MARKED phase:apply-return markerOnly:\(acceptedMarkedBacktick.markerOnly) \(debugNativeTraceState)")
        }
#endif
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
