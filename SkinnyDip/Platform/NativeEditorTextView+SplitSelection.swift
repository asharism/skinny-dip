#if os(macOS)
import AppKit
import MarkdownCore

/// Split Selection into Lines through the Selection menu (no new key binding).
/// This is a logical-Source operation, not a soft-wrapped layout-row split.
extension NativeEditorTextView {
    /// The exact one-step Split history. AppKit's single-range affinity is the
    /// direction state it exposes; there is no general per-caret anchor stack.
    struct SplitSelectionHistory {
        let source: String
        let before: MultiSelectionSnapshot
        let after: MultiSelectionSnapshot
        // Primitive copies deliberately keep Split history independent of the
        // occurrence implementation. They restore the session it interrupted,
        // rather than turning the pre-Split ranges into a fake occurrence step.
        let occurrenceTerm: String?
        let occurrenceWholeWord: Bool
        let occurrenceAdded: [NSRange]
    }

    static let splitSelectionMenuTitle = "Split Selection into Lines"

    @objc func skinnyDipSplitSelectionIntoLines(_ sender: Any?) {
        guard !hasMarkedText(), !isWritingToolsActive, let edit = splitSelectionEdit() else { return }
        let before = multiSelectionSnapshot
        let occurrenceTerm = self.occurrenceTerm
        let occurrenceWholeWord = self.occurrenceWholeWord
        let occurrenceAdded = self.occurrenceAdded
        multiBreakTyping()

        // Split always ends an occurrence session only when it really moves a
        // selection. A single-line range/no-op must not invent a session step.
        occurrenceSessionEndedByExternalSelection()
        restoredAfterSplit(edit, affinity: before.affinity)

        splitSelectionHistory = SplitSelectionHistory(
            source: string,
            before: before,
            after: multiSelectionSnapshot,
            occurrenceTerm: occurrenceTerm,
            occurrenceWholeWord: occurrenceWholeWord,
            occurrenceAdded: occurrenceAdded
        )
        scrollRangeToVisible(selectedRange())
    }

    /// Native consumers use the same pure transform and empty-span `TextEdit`
    /// as MarkdownCore tests, but restore through the Multi-Selection snapshot
    /// rather than `apply(_:)`, which changes text or collapses to one range.
    private func splitSelectionEdit() -> TextEdit? {
        let selections = multiSanitizedSelections
        let primary = selections.firstIndex(where: { $0.isPrimary }) ?? selections.count - 1
        let state = EditorState(
            text: string,
            selections: selections.map { $0.range.location..<NSMaxRange($0.range) },
            primaryIndex: primary
        )
        return MarkdownEditing.splitSelectionIntoLines(state)
    }

    private func restoredAfterSplit(_ edit: TextEdit, affinity: NSSelectionAffinity) {
        let after = edit.selections.enumerated().map {
            (NSRange(location: $0.element.lowerBound, length: $0.element.count), $0.offset == edit.primaryIndex)
        }
        multiRestoreAfterExternalReplacement(MultiSelectionSnapshot(selections: after, affinity: affinity))
    }

    /// ⌘U routes here before occurrence history. A successful Split refuses
    /// only until its output/Source changes; there is deliberately no redo or
    /// undo across an unrelated later edit. The one-shot record is consumed.
    func skinnyDipUndoSplitSelectionIfPossible() -> Bool {
        guard splitSelectionCanRestore else {
            splitSelectionHistory = nil
            return false
        }
        guard let history = splitSelectionHistory else { return false }
        splitSelectionHistory = nil
        occurrenceApplying = true
        occurrenceTerm = history.occurrenceTerm
        occurrenceWholeWord = history.occurrenceWholeWord
        occurrenceAdded = history.occurrenceAdded
        multiBreakTyping()
        multiRestoreAfterExternalReplacement(history.before)
        occurrenceApplying = false
        scrollRangeToVisible(selectedRange())
        return true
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
            return splitSelectionCanRestore
        default:
            return nil
        }
    }

    /// Called by native selection-change hooks, not invented event handling.
    /// A programmatic restatement of exactly the Split output is harmless;
    /// moving/extending to another selection discards the record.
    func splitSelectionDidMove() {
        guard !multiApplying, !occurrenceApplying, !splitSelectionCanRestore else { return }
        splitSelectionHistory = nil
    }

    override func didChangeText() {
        splitSelectionHistory = nil
        super.didChangeText()
    }

    private func sameSplitSelections(_ lhs: MultiSelectionSnapshot, _ rhs: MultiSelectionSnapshot) -> Bool {
        lhs.affinity == rhs.affinity && lhs.selections.count == rhs.selections.count &&
            zip(lhs.selections, rhs.selections).allSatisfy {
                $0.range == $1.range && $0.isPrimary == $1.isPrimary
            }
    }
}
#endif
