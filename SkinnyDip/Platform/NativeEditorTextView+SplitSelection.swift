#if os(macOS)
import AppKit
import MarkdownCore

/// One Split step, borrowed only while its exact output remains current.
/// Imported native-editor types do not make this type part of MarkdownCore.
struct SplitSelectionHistory {
    let source: String
    let before: NativeEditorTextView.MultiSelectionSnapshot
    let after: NativeEditorTextView.MultiSelectionSnapshot
    // Split ends an occurrence session just like any other multi-selection
    // operation. Restore its primitives with its whole exact selection state,
    // then let the next ⌘U continue the existing occurrence history.
    let occurrenceTerm: String?
    let occurrenceWholeWord: Bool
    let occurrenceAdded: [NSRange]
    // Borrow the occurrence-owned exact predecessors and independent cursor
    // only for this one valid Split handoff. They are not Split's policy or a
    // generic checkpoint; the next ordinary command/external move still clears.
    let occurrenceSearchCursor: NSRange?
    let occurrenceSelectionHistory: [NativeEditorTextView.OccurrenceSelectionStep]
    let occurrenceSelectAllHistory: NativeEditorTextView.OccurrenceSelectAllHistory?
}

extension NativeEditorTextView {
    static let splitSelectionMenuTitle = "Split Selection into Lines"

    /// Split logical source lines only. TextKit's soft-wrapped layout rows are
    /// deliberately not consulted. No text edit or UndoManager registration.
    @objc func skinnyDipSplitSelectionIntoLines(_ sender: Any?) {
        guard !hasMarkedText(), !isWritingToolsActive,
              let edit = splitSelectionEdit() else { return }
        let before = multiSelectionSnapshot
        let term = occurrenceTerm
        let wholeWord = occurrenceWholeWord
        let added = occurrenceAdded
        let searchCursor = occurrenceSearchCursor
        let occurrenceHistory = occurrenceSelectionHistory
        let selectAllHistory = occurrenceSelectAllHistory
        // Match the session-ending behavior of other multi-selection commands.
        // The values above are used only if this exact Split is undone.
        occurrenceSessionEndedByExternalSelection()

        // The snapshot gateway retains a historical, non-last primary and
        // its NSSelectionAffinity. It also carries every nonempty extra range
        // and every empty caret without relying on AppKit to represent them.
        applySplitSelection(MultiSelectionSnapshot(
            selections: edit.selections.enumerated().map { index, range in
                (NSRange(location: range.lowerBound, length: range.count), index == edit.primaryIndex)
            },
            // Preserve the new primary's native direction, not an arbitrary
            // downstream affinity from the now different first range.
            affinity: selectionAffinity
        ))
        splitSelectionHistory = SplitSelectionHistory(
            source: string,
            before: before,
            after: multiSelectionSnapshot,
            occurrenceTerm: term,
            occurrenceWholeWord: wholeWord,
            occurrenceAdded: added,
            occurrenceSearchCursor: searchCursor,
            occurrenceSelectionHistory: occurrenceHistory,
            occurrenceSelectAllHistory: selectAllHistory
        )
        editorCoordinator?.textViewDidChangeSelection(
            Notification(name: NSTextView.didChangeSelectionNotification, object: self)
        )
        scrollRangeToVisible(selectedRange())
    }

    private func splitSelectionEdit() -> TextEdit? {
        // The existing native adapter preserves a historical non-last primary
        // and merges duplicates/carets before handing bounds to MarkdownCore.
        let selections = multiSanitizedSelections
        let primary = selections.firstIndex(where: { $0.isPrimary }) ?? selections.count - 1
        return MarkdownEditing.splitSelectionIntoLines(EditorState(
            text: string,
            selections: selections.map { $0.range.location..<NSMaxRange($0.range) },
            primaryIndex: primary
        ))
    }

    /// ⌘U routes here before occurrence history. One restore is consumed;
    /// unrelated Source/selection changes discard the record without ever
    /// inventing an undo step across them. There is deliberately no redo.
    func skinnyDipUndoSplitSelectionIfPossible() -> Bool {
        guard splitSelectionCanRestore, let history = splitSelectionHistory else {
            splitSelectionHistory = nil
            return false
        }
        splitSelectionHistory = nil
        occurrenceTerm = history.occurrenceTerm
        occurrenceWholeWord = history.occurrenceWholeWord
        occurrenceAdded = history.occurrenceAdded
        occurrenceSearchCursor = history.occurrenceSearchCursor
        occurrenceSelectionHistory = history.occurrenceSelectionHistory
        occurrenceSelectAllHistory = history.occurrenceSelectAllHistory
        multiBreakTyping()
        applySplitSelection(history.before)
        editorCoordinator?.textViewDidChangeSelection(
            Notification(name: NSTextView.didChangeSelectionNotification, object: self)
        )
        scrollRangeToVisible(selectedRange())
        return true
    }

    private func applySplitSelection(_ snapshot: MultiSelectionSnapshot) {
        let wasMultiApplying = multiApplying
        let wasOccurrenceApplying = occurrenceApplying
        multiApplying = true
        occurrenceApplying = true
        multiRestoreAfterExternalReplacement(snapshot)
        occurrenceApplying = wasOccurrenceApplying
        multiApplying = wasMultiApplying
    }

    var splitSelectionCanRestore: Bool {
        guard let history = splitSelectionHistory, history.source == string else { return false }
        return sameSplitSelections(multiSelectionSnapshot, history.after)
    }

    func validatesSplitSelectionItem(_ action: Selector) -> Bool? {
        switch action {
        case #selector(skinnyDipSplitSelectionIntoLines(_:)):
            return !hasMarkedText() && !isWritingToolsActive && splitSelectionEdit() != nil
        case #selector(skinnyDipUndoSelection(_:)):
            // No Split step means the occurrence validator still owns ⌘U.
            return splitSelectionCanRestore ? true : nil
        default:
            return nil
        }
    }

    /// A genuine native selection change invalidates Split history, while
    /// atomic Split/restoration setters stay behind the Multi-Selection guard.
    /// `occurrenceApplying` is not an exclusion: those are real selection moves.
    func splitSelectionDidMove() {
        guard !multiApplying, !splitSelectionCanRestore else { return }
        splitSelectionHistory = nil
    }

    override func didChangeText() {
        splitSelectionHistory = nil
        super.didChangeText()
    }

    private func sameSplitSelections(
        _ lhs: MultiSelectionSnapshot, _ rhs: MultiSelectionSnapshot
    ) -> Bool {
        lhs.affinity == rhs.affinity && lhs.selections.count == rhs.selections.count
            && zip(lhs.selections, rhs.selections).allSatisfy {
                $0.range == $1.range && $0.isPrimary == $1.isPrimary
            }
    }
}
#endif
