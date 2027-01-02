#if os(macOS)
import AppKit
import MarkdownCore

/// Occurrence selection (#117): ⌘D Add Next Occurrence, ⇧⌘L Select All
/// Occurrences, ⌘U Undo Selection, in the Selection menu. The matching rules
/// are pure MarkdownCore (`MarkdownEditing.occurrences`); this holds the
/// session (term, whole-word mode, addition order) and the selections.
///
/// Selections are non-empty ranges, so AppKit's own `selectedRanges` holds
/// them; the primary (the one added last) is tracked here for scrolling and
/// ⌘U. Selection-only: no text undo step. Empty carets arrive with #119.
extension NativeEditorTextView {
    /// The shortcuts, matched like the line commands; `SelectionCommands`
    /// shows the same keys.
    static let occurrenceShortcuts: [(key: String, modifiers: NSEvent.ModifierFlags, action: Selector)] = [
        ("d", .command, #selector(skinnyDipAddNextOccurrence(_:))),
        ("l", [.command, .shift], #selector(skinnyDipSelectAllOccurrences(_:))),
        ("u", .command, #selector(skinnyDipUndoSelection(_:))),
    ]

    static func occurrenceCommand(for event: NSEvent) -> Selector? {
        guard event.type == .keyDown, let key = event.charactersIgnoringModifiers?.lowercased() else { return nil }
        let flags = event.modifierFlags.intersection([.command, .option, .shift, .control])
        return occurrenceShortcuts.first { $0.key == key && $0.modifiers == flags }?.action
    }

    // MARK: Commands

    struct OccurrenceRestartSeed {
        let term: String
        let wholeWord: Bool
        /// Where the logical session added its last occurrence. This is only
        /// a search cursor after replacement, never a range to select again.
        let additionCursor: NSRange
    }

    /// One occurrence command's exact before/after state. AppKit can merge
    /// nonempty ranges, so Undo must never invent a predecessor from the
    /// currently visible merged span.
    struct OccurrenceSelectionStep {
        struct State {
            let selections: MultiSelectionSnapshot
            let term: String?
            let wholeWord: Bool
            let added: [NSRange]
            let searchCursor: NSRange?
        }
        let before: State
        let after: State
    }

    /// ⌘D: from an empty caret, first select the word under it (whole-word
    /// mode); from a selection, match substrings. Each press adds the next
    /// match after the primary, wrapping at the end; the new match is primary.
    @objc func skinnyDipAddNextOccurrence(_ sender: Any?) {
        var before = occurrenceSelectionState()
        let selections = multiSanitizedSelections
        guard let currentPrimary = selections.first(where: { $0.isPrimary })?.range ?? selections.last?.range else { return }
        let continuingSession = occurrenceTerm != nil
        if occurrenceTerm == nil {
            occurrenceSelectionHistory = []
            occurrenceAdded = []
            if let seed = occurrenceRestartSeed,
               let current = validatedOccurrenceRestart(seed, selections: selections) {
                // AppKit's first native range may now contain a different word.
                // Revalidate the old logical term with retained current ranges;
                // recompute its matches from this Source before using its cursor.
                occurrenceTerm = seed.term
                occurrenceWholeWord = seed.wholeWord
                occurrenceAdded = current
                occurrenceSearchCursor = seed.additionCursor
            }
            // A pending restart belongs to this one Add Next. If no retained
            // range still matches, fall through to the actual primary instead.
            occurrenceRestartSeed = nil
        }
        if occurrenceTerm == nil {
            // An unrelated selection or an unvalidated seed starts a fresh
            // session at the actual primary, using only the current Source.
            // Retained empty selections are not occurrences.
            guard let start = MarkdownEditing.occurrenceTerm(in: editorStateForOccurrences(currentPrimary))
            else { return }
            occurrenceTerm = start.term
            occurrenceWholeWord = start.wholeWord
            occurrenceSearchCursor = currentPrimary
            if selections.count == 1 {
                occurrenceAdded = [NSRange(location: start.range.lowerBound, length: start.range.count)]
                if start.range.isEmpty { return }
                if currentPrimary.length == 0 {
                    // First press from a lone caret: select the word, nothing more.
                    occurrenceApplying = true
                    setSelectedRanges([NSValue(range: occurrenceAdded[0])], affinity: .downstream, stillSelecting: false)
                    occurrenceApplying = false
                    recordOccurrenceSelectionStep(from: before)
                    scrollRangeToVisible(occurrenceAdded[0])
                    return
                }
            } else {
                // Empty extras are genuine selections, but not occurrence
                // matches or occurrence-Undo entries. Other nonempty retained
                // ranges count only when they match the newly acquired term.
                let matches = Set(MarkdownEditing.occurrences(
                    of: start.term, wholeWord: start.wholeWord, in: string
                ).map { NSRange(location: $0.lowerBound, length: $0.count) })
                let current = selections.map(\.range).filter { matches.contains($0) }
                // The native primary is this fresh session's effective search
                // cursor, even when AppKit orders it before another match.
                // Preserve that logical position through Undo and Add Next.
                occurrenceAdded = current.contains(currentPrimary)
                    ? current.filter { $0 != currentPrimary } + [currentPrimary]
                    : current
            }
        }
        if !continuingSession {
            // Restart validation or fresh-session acquisition has changed the
            // logical state, not the physical selection. Undo this ordinary
            // addition must return to that initialized session. Lone-caret
            // expansion above deliberately retains its command-entry state.
            before = occurrenceSelectionState()
        }
        let primary = occurrenceSearchCursor ?? (continuingSession ? occurrenceAdded.last ?? currentPrimary : currentPrimary)
        guard let term = occurrenceTerm else { return }
        let existing = selections.map { $0.range.location..<NSMaxRange($0.range) } +
            // Native range merging may hide an already-added logical match
            // (adjacent cats become one selected span). Keep that logical
            // match out of the search without flattening occurrence history.
            occurrenceAdded.map { $0.location..<NSMaxRange($0) }
        // Core excludes exact selected ranges. At this native boundary a
        // merged physical range can cover several current matches, so exclude
        // each covered occurrence too; none is a new one-match addition.
        let coveredMatches = MarkdownEditing.occurrences(
            of: term, wholeWord: occurrenceWholeWord, in: string
        ).filter { match in
            existing.contains { selected in
                selected.lowerBound <= match.lowerBound && selected.upperBound >= match.upperBound
            }
        }
        guard let next = MarkdownEditing.nextOccurrence(
            of: term,
            wholeWord: occurrenceWholeWord,
            after: primary.location..<NSMaxRange(primary),
            existing: existing + coveredMatches,
            in: string
        )
        else { return }
        let added = NSRange(location: next.lowerBound, length: next.count)
        occurrenceAdded.append(added)
        occurrenceSearchCursor = added
        occurrenceApplying = true
        multiSetSelections(selections.map { ($0.range, false) } + [(added, true)])
        occurrenceApplying = false
        recordOccurrenceSelectionStep(from: before)
        scrollRangeToVisible(added)
    }

    /// ⇧⌘L: every match at once, with the session's matching rule (or the
    /// start rule when no session is open). The last match is primary.
    @objc func skinnyDipSelectAllOccurrences(_ sender: Any?) {
        // A fresh all-occurrences command establishes its own logical session.
        // It must not leave a consumed-by-Add-Next restart seed behind.
        occurrenceRestartSeed = nil
        let selections = multiSanitizedSelections
        if occurrenceTerm == nil {
            guard let primary = selections.first(where: { $0.isPrimary })?.range ?? selections.last?.range,
                  let start = MarkdownEditing.occurrenceTerm(in: editorStateForOccurrences(primary))
            else { return }
            occurrenceSelectionHistory = []
            occurrenceTerm = start.term
            occurrenceWholeWord = start.wholeWord
        }
        guard let term = occurrenceTerm else { return }
        let matches = MarkdownEditing.occurrences(of: term, wholeWord: occurrenceWholeWord, in: string)
        guard let last = matches.last else { return }
        occurrenceAdded = matches.map { NSRange(location: $0.lowerBound, length: $0.count) }
        occurrenceSearchCursor = occurrenceAdded.last
        let allSelections = occurrenceAdded.enumerated().map {
            ($0.element, $0.offset == occurrenceAdded.count - 1)
        }
        // Disjoint matches retain the established fallback Undo. Touching
        // matches need exact per-occurrence predecessors because AppKit merges
        // them into a single physical span.
        let needsExactHistory = multiClampedSelections(allSelections).count < allSelections.count
        occurrenceApplying = true
        // Replace the complete Multi-Selection, including custom extras when
        // only one match exists. Select All has no whole-command predecessor:
        // adjacent matches instead record one exact predecessor per addition.
        multiSetSelections(allSelections)
        // Multi-Selection suppresses its nested native setter. Apply the same
        // exact Split-output invalidation as the former direct setter.
        splitSelectionDidMove()
        occurrenceSelectionHistory = []
        if needsExactHistory { recordSelectAllOccurrenceSteps(matches: occurrenceAdded) }
        occurrenceApplying = false
        scrollRangeToVisible(NSRange(location: last.lowerBound, length: last.count))
    }

    /// ⌘U restores one unchanged Split result, else keeps its existing
    /// occurrence history. Neither route registers text undo.
    @objc func skinnyDipUndoSelection(_ sender: Any?) {
        if skinnyDipUndoSplitSelectionIfPossible() { return }
        guard !occurrenceAdded.isEmpty else { return }
        if let step = occurrenceSelectionHistory.last,
           step.after.added.last != nil,
           occurrenceSelectionStatesEqual(occurrenceSelectionState(), step.after) {
            // AppKit's merged representation cannot reconstruct a retained
            // non-occurrence. Restore only an exact known predecessor through
            // the existing snapshot owner, with its logical session as well.
            occurrenceSelectionHistory.removeLast()
            occurrenceApplying = true
            occurrenceTerm = step.before.term
            occurrenceWholeWord = step.before.wholeWord
            occurrenceAdded = step.before.added
            occurrenceSearchCursor = step.before.searchCursor
            multiRestoreAfterExternalReplacement(step.before.selections)
            occurrenceApplying = false
            if let primary = occurrenceAdded.last { scrollRangeToVisible(primary) }
            return
        }
        // A command history whose post-state no longer matches is never a
        // predecessor. Retain only the established non-snapshot Undo fallback.
        occurrenceSelectionHistory = []
        let removed = occurrenceAdded.removeLast()
        occurrenceSearchCursor = occurrenceAdded.last
        occurrenceApplying = true
        if occurrenceAdded.isEmpty {
            occurrenceTerm = nil
            setSelectedRange(NSRange(location: removed.location, length: 0))
        } else if multiExtras.isEmpty {
            let before = selectedRanges.map(\.rangeValue)
            // A current, successful Add Next was restored from its exact
            // predecessor above, including all retained non-occurrences.
            // Keep the established nonmerged fallback otherwise.
            setSelectedRanges(
                before.filter { $0 != removed }.map { NSValue(range: $0) },
                affinity: .downstream, stillSelecting: false
            )
            if let primary = occurrenceAdded.last { scrollRangeToVisible(primary) }
        } else {
            // An exact Split restore can hold a historical primary plus other
            // nonempty ranges in Multi-Selection state. AppKit's selectedRanges
            // contains only the primary there; do not discard the other ranges
            // merely because the removed occurrence is not that primary.
            let before = multiSelectionSnapshot
            let remaining = before.selections.filter { $0.range != removed }
            multiRestoreAfterExternalReplacement(MultiSelectionSnapshot(
                selections: remaining, affinity: before.affinity
            ))
            if let primary = occurrenceAdded.last { scrollRangeToVisible(primary) }
        }
        occurrenceApplying = false
    }

    /// Record the actual post-command selection, after native range merging.
    /// Repeating a command with no selection/session change creates no step.
    private func recordOccurrenceSelectionStep(from before: OccurrenceSelectionStep.State) {
        let after = occurrenceSelectionState()
        guard !occurrenceSelectionStatesEqual(before, after) else { return }
        occurrenceSelectionHistory.append(OccurrenceSelectionStep(before: before, after: after))
    }

    private func occurrenceSelectionState() -> OccurrenceSelectionStep.State {
        OccurrenceSelectionStep.State(
            selections: multiSelectionSnapshot,
            term: occurrenceTerm,
            wholeWord: occurrenceWholeWord,
            added: occurrenceAdded,
            searchCursor: occurrenceSearchCursor
        )
    }

    private func occurrenceSelectionStatesEqual(
        _ lhs: OccurrenceSelectionStep.State,
        _ rhs: OccurrenceSelectionStep.State
    ) -> Bool {
        lhs.term == rhs.term &&
            lhs.wholeWord == rhs.wholeWord &&
            lhs.added == rhs.added &&
            lhs.searchCursor == rhs.searchCursor &&
            lhs.selections.affinity == rhs.selections.affinity &&
            lhs.selections.usesNativeRanges == rhs.selections.usesNativeRanges &&
            lhs.selections.selections.elementsEqual(rhs.selections.selections) {
                $0.range == $1.range && $0.isPrimary == $1.isPrimary
            }
    }

    /// Exact per-match steps for Select All's merged physical selections.
    /// Use the existing Multi-Selection normalizer; never split a merged span
    /// or reconstruct a predecessor from its current visible representation.
    private func recordSelectAllOccurrenceSteps(matches: [NSRange]) {
        var predecessor: OccurrenceSelectionStep.State?
        for index in matches.indices {
            let added = Array(matches.prefix(index + 1))
            let selections = multiClampedSelections(added.enumerated().map {
                ($0.element, $0.offset == added.count - 1)
            })
            let state = OccurrenceSelectionStep.State(
                selections: MultiSelectionSnapshot(
                    selections: selections,
                    affinity: .downstream,
                    usesNativeRanges: selections.count > 1
                ),
                term: occurrenceTerm,
                wholeWord: occurrenceWholeWord,
                added: added,
                searchCursor: added.last
            )
            if let predecessor {
                occurrenceSelectionHistory.append(OccurrenceSelectionStep(before: predecessor, after: state))
            }
            predecessor = state
        }
        // The last synthesized state must be the one AppKit actually applied;
        // otherwise none of these steps has a verified post-state to undo.
        if let after = predecessor,
           !occurrenceSelectionStatesEqual(occurrenceSelectionState(), after) {
            occurrenceSelectionHistory = []
        }
    }

    /// Esc with several selections: keep the primary, drop the rest.
    func collapseOccurrencesToPrimary() {
        guard selectedRanges.count > 1 else { return }
        let primary = occurrenceAdded.last ?? selectedRanges.map(\.rangeValue).last ?? NSRange(location: 0, length: 0)
        occurrenceApplying = true
        occurrenceTerm = nil
        occurrenceAdded = []
        occurrenceSearchCursor = nil
        occurrenceSelectionHistory = []
        setSelectedRange(primary)
        occurrenceApplying = false
    }

    override func cancelOperation(_ sender: Any?) {
        if multiSelections.count > 1 {
            // Keep the primary: the occurrence session's last-added selection,
            // else the last caret in document order.
            let primary = occurrenceAdded.last ?? selectedRange()
            occurrenceSessionEndedByExternalSelection()
            multiBreakTyping()
            multiSetSelections([(primary, true)])
            return
        }
        super.cancelOperation(sender)
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        let unchanged = if ranges.count == 1 {
            // A primary restatement keeps the custom extras, so include them.
            occurrenceSelectionsAreUnchanged(
                multiExtras.map { ($0, false) } + [(ranges[0].rangeValue, true)],
                affinity: affinity
            )
        } else {
            // Only an entirely nonempty restatement can preserve a session
            // while AppKit owns multiple ranges. It drops every empty range,
            // whether that empty selection is our primary or a custom extra.
            // Nonempty extras may validly become AppKit-owned ranges.
            ranges.allSatisfy { $0.rangeValue.length > 0 } &&
                multiSanitizedSelections.allSatisfy { $0.range.length > 0 } &&
                occurrenceSelectionsAreUnchanged(
                    ranges.enumerated().map { ($0.element.rangeValue, $0.offset == 0) },
                    affinity: affinity
                )
        }
        if !occurrenceApplying, !unchanged, affinity != selectionAffinity {
            // Even an unchanged-range restatement invalidates the exact
            // predecessor if its affinity no longer matches the recorded post-state.
            occurrenceSelectionHistory = []
        }
        if !occurrenceApplying, !unchanged {
            occurrenceSessionEndedByExternalSelection()
#if DEBUG
            nativeEditorTrace("OCCURRENCES phase:external-clear term:\(occurrenceTerm ?? "nil") added:\(occurrenceAdded)")
#endif
        }
        // AppKit owning several ranges (column, find Select All): our extras
        // step aside so selections are not counted twice.
        if ranges.count != 1, !multiApplying { multiExtras = [] }
        if !multiApplying { multiBreakTyping() }
        // An identical plural restatement is atomic, including any nested
        // primary setter AppKit performs. It is not an external collapse.
        let wasOccurrenceApplying = occurrenceApplying
        if unchanged { occurrenceApplying = true }
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        occurrenceApplying = wasOccurrenceApplying
        splitSelectionDidMove()
    }

    override func setSelectedRange(_ charRange: NSRange, affinity: NSSelectionAffinity, stillSelecting: Bool) {
        let unchanged = occurrenceSelectionsAreUnchanged([(charRange, true)], affinity: affinity)
        if !occurrenceApplying, !unchanged, affinity != selectionAffinity {
            // Even an unchanged-range restatement invalidates the exact
            // predecessor if its affinity no longer matches the recorded post-state.
            occurrenceSelectionHistory = []
        }
        if !occurrenceApplying, !unchanged { occurrenceSessionEndedByExternalSelection() }
        if !multiApplying { multiBreakTyping() }
        let wasOccurrenceApplying = occurrenceApplying
        if unchanged { occurrenceApplying = true }
        super.setSelectedRange(charRange, affinity: affinity, stillSelecting: stillSelecting)
        occurrenceApplying = wasOccurrenceApplying
        splitSelectionDidMove()
    }

    private func occurrenceSelectionsAreUnchanged(
        _ selections: [(range: NSRange, isPrimary: Bool)],
        affinity: NSSelectionAffinity
    ) -> Bool {
        let current = multiSanitizedSelections
        let incoming = multiClampedSelections(selections)
        return affinity == selectionAffinity && incoming.elementsEqual(current) {
            $0.range == $1.range && $0.isPrimary == $1.isPrimary
        }
    }

    /// Capture only the open logical session. The cursor is not translated
    /// through an edit and is never a stale match for the replacement Source.
    var occurrenceSeedForExternalReplacement: OccurrenceRestartSeed? {
        guard let occurrenceTerm,
              let cursor = occurrenceSearchCursor ?? occurrenceAdded.last
        else { return nil }
        return OccurrenceRestartSeed(
            term: occurrenceTerm, wholeWord: occurrenceWholeWord, additionCursor: cursor
        )
    }

    /// Complete one accepted replacement using the state captured before it.
    /// With no open session, this also discards an unconsumed seed: two Source
    /// replacements do not resurrect a session from the first one's content.
    func occurrenceSessionEndedByExternalReplacement(seed: OccurrenceRestartSeed?) {
        occurrenceRestartSeed = seed
        occurrenceTerm = nil
        occurrenceAdded = []
        occurrenceSearchCursor = nil
        occurrenceSelectionHistory = []
    }

    /// Any selection change the user makes outside the session ends it and
    /// clears a pending restart. Selection actions may not consume a stale seed.
    func occurrenceSessionEndedByExternalSelection() {
        guard !occurrenceApplying else { return }
        occurrenceRestartSeed = nil
        occurrenceTerm = nil
        occurrenceAdded = []
        occurrenceSearchCursor = nil
        occurrenceSelectionHistory = []
    }

    /// At least one retained nonempty range must match the old term in the
    /// current Source. Other retained ranges (for example "dog") stay selected
    /// without entering `occurrenceAdded`; empty extras never validate a seed.
    private func validatedOccurrenceRestart(
        _ seed: OccurrenceRestartSeed,
        selections: [(range: NSRange, isPrimary: Bool)]
    ) -> [NSRange]? {
        let matches = Set(MarkdownEditing.occurrences(
            of: seed.term, wholeWord: seed.wholeWord, in: string
        ).map { NSRange(location: $0.lowerBound, length: $0.count) })
        let current = selections.map(\.range).filter { matches.contains($0) }
        guard !current.isEmpty else { return nil }
        // Native ranges are document-sorted; logical occurrence order is not.
        // Keep the surviving wrapped addition last so Undo then Add Next still
        // searches from the same cursor rather than AppKit's first range.
        if matches.contains(seed.additionCursor), current.contains(seed.additionCursor) {
            return current.filter { $0 != seed.additionCursor } + [seed.additionCursor]
        }
        return current
    }

    private func editorStateForOccurrences(_ range: NSRange) -> EditorState {
        EditorState(text: string, selection: range.location..<NSMaxRange(range))
    }

    // MARK: Menu validation

    func validatesOccurrenceItem(_ action: Selector) -> Bool? {
        switch action {
        case #selector(skinnyDipAddNextOccurrence(_:)), #selector(skinnyDipSelectAllOccurrences(_:)):
            if occurrenceTerm != nil { return true }
            let selections = multiSanitizedSelections
            if let seed = occurrenceRestartSeed,
               action == #selector(skinnyDipAddNextOccurrence(_:)),
               validatedOccurrenceRestart(seed, selections: selections) != nil { return true }
            guard let primary = selections.first(where: { $0.isPrimary })?.range ?? selections.last?.range else { return false }
            return MarkdownEditing.occurrenceTerm(in: editorStateForOccurrences(primary)) != nil
        case #selector(skinnyDipUndoSelection(_:)):
            return splitSelectionCanRestore || !occurrenceAdded.isEmpty
        default:
            return nil
        }
    }
}
#if DEBUG
/// Opt-in native-owner checkpoints. Ordinary input and tests do no logging
/// or event spinning; the Captain enables this for the exact-head trace.
func nativeEditorTrace(_ message: String) {
    guard ProcessInfo.processInfo.environment["SKINNYDIP_BACKTICK_TRACE"] == "1" else { return }
    FileHandle.standardError.write(Data((message + "\n").utf8))
}
#endif
#endif
