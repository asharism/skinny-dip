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
        // Exact UTF-16 provenance, not normalized/textually equivalent Source.
        // Selection-only commands cannot move their steps to substituted text.
        let source: String
        let before: State
        let after: State
    }

    /// One linear anchor, not N eagerly copied logical/physical prefixes.
    /// Only the current Undo derives its predecessor; Add Next steps stay in
    /// `occurrenceSelectionHistory` above this session's Select All anchor.
    struct OccurrenceSelectAllHistory {
        /// Lazy prefixes, like recorded steps, belong only to this exact Source.
        let source: String
        let matches: [NSRange]
        let term: String
        let wholeWord: Bool
    }

    /// ⌘D: from an empty caret, first select the word under it (whole-word
    /// mode); from a selection, match substrings. Each press adds the next
    /// match after the primary, wrapping at the end; the new match is primary.
    @objc func skinnyDipAddNextOccurrence(_ sender: Any?) {
        var before = occurrenceSelectionState()
        let commandEntry = multiSelectionSnapshot
        let commandEntryPrimary = validatedBacktickLogicalPrimary()
        let commandEntrySource = string
        let selections = multiSanitizedSelections
        guard let currentPrimary = selections.first(where: { $0.isPrimary })?.range ?? selections.last?.range else { return }
        let continuingSession = occurrenceTerm != nil
        if occurrenceTerm == nil {
            clearOccurrenceSelectionHistory()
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
            // Use the already validated command-entry selections: setting the
            // new term intentionally retires a prior text-edit declaration,
            // but cannot change which exact range was the semantic primary.
            before = occurrenceSelectionState(preserving: selections)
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
        else {
            if !continuingSession, let commandEntryPrimary {
                _ = preserveExhaustedAddPrimary(
                    from: commandEntry, source: commandEntrySource,
                    declaredPrimary: commandEntryPrimary
                )
            }
            return
        }
        let added = NSRange(location: next.lowerBound, length: next.count)
        occurrenceAdded.append(added)
        occurrenceSearchCursor = added
        occurrenceApplying = true
        multiSetSelections(selections.map { ($0.range, false) } + [(added, true)])
        occurrenceApplying = false
        recordOccurrenceSelectionStep(from: before)
        scrollRangeToVisible(added)
    }

    /// An exhausted fresh Add may initialize a term, but it must not replace a
    /// verified command-entry primary with AppKit's physical first. Nonempty
    /// custom selections use the existing exact custom-to-native projection;
    /// no match is added and no selection-history step is recorded.
    private func preserveExhaustedAddPrimary(
        from commandEntry: MultiSelectionSnapshot, source: String,
        declaredPrimary: NSRange
    ) -> Bool {
        let current = multiSelectionSnapshot
        let commandRanges = commandEntry.selections.map(\.range)
        let currentRanges = selectedRanges.map(\.rangeValue) + multiExtras
        // Term initialization intentionally retires a text declaration, whose
        // logical flag otherwise falls back to AppKit's physical first. Compare
        // the validated entry snapshot with the still-unchanged membership,
        // never with those newly inferred flags. A custom nonempty entry may
        // also project to native ranges through the bounded proof below.
        let currentMembership = currentRanges.count == commandRanges.count
            && currentRanges.count == Set(currentRanges).count
            && Set(currentRanges) == Set(commandRanges)
        let canonicalEntry = multiClampedSelections(commandEntry.selections)
        let entryMembership = canonicalEntry.elementsEqual(commandEntry.selections, by: {
            $0.range == $1.range && $0.isPrimary == $1.isPrimary
        })
        // The primary was validated before term initialization. Requiring its
        // exact flag, all members, affinity and Source to remain current keeps
        // this a handoff, not a new selection step or an inferred addition.
        guard commandEntry.selections.filter(\.isPrimary).map(\.range) == [declaredPrimary],
              commandEntry.textEditSource == nil
                || commandEntry.textEditSource?.utf16.elementsEqual(source.utf16) == true,
              source.utf16.elementsEqual(string.utf16),
              declaredPrimary.length > 0, declaredPrimary != currentRangePhysicalFirst,
              commandEntry.selections.count > 1,
              commandEntry.selections.allSatisfy({ $0.range.length > 0 }),
              currentMembership, entryMembership, occurrenceTerm != nil,
              commandEntry.affinity == current.affinity,
              commandEntry.affinity == selectionAffinity
        else { return false }
        let saved = occurrenceSelectionState()
        let savedOwner = occurrenceSelectionOwner
        let physical = selectedRanges.map(\.rangeValue)
        let affinity = selectionAffinity
        let native = MultiSelectionSnapshot(
            selections: commandEntry.selections,
            affinity: commandEntry.affinity, usesNativeRanges: true
        )
        let wasApplying = occurrenceApplying
        occurrenceApplying = true
        defer { occurrenceApplying = wasApplying }
        let restored = multiRestoreSelections(
            native, restoringOccurrencePrimary: OccurrenceLogicalPrimaryProof(
                source: source, declaredPrimary: declaredPrimary
            )
        )
        guard restored,
              validatedOccurrenceLogicalPrimary(
                ranges: selectedRanges.map(\.rangeValue)
              ) == declaredPrimary,
              multiSelections.elementsEqual(commandEntry.selections, by: {
                  $0.range == $1.range && $0.isPrimary == $1.isPrimary
              })
        else {
            // A failed bounded handoff is not a new addition. Roll back the
            // physical projection without minting or trusting a stale owner.
            restoreOccurrencePrimitives(saved)
            return restoreOccurrencePhysicalCheckpoint(
                saved, owner: savedOwner, physicalRanges: physical, affinity: affinity
            )
        }
        return true
    }

    private var currentRangePhysicalFirst: NSRange? {
        multiSanitizedSelections.map(\.range).min { $0.location < $1.location }
    }

    /// ⇧⌘L: every match at once, using the session's matching rule or a fresh
    /// term's start rule. Logical order ends at the last match; AppKit's
    /// plural physical primary is its first range. Those are distinct roles.
    @objc func skinnyDipSelectAllOccurrences(_ sender: Any?) {
        // A fresh all-occurrences command establishes its own logical session.
        // It must not leave a consumed-by-Add-Next restart seed behind.
        occurrenceRestartSeed = nil
        let selections = multiSanitizedSelections
        if occurrenceTerm == nil {
            guard let primary = selections.first(where: { $0.isPrimary })?.range ?? selections.last?.range,
                  let start = MarkdownEditing.occurrenceTerm(in: editorStateForOccurrences(primary))
            else { return }
            clearOccurrenceSelectionHistory()
            occurrenceTerm = start.term
            occurrenceWholeWord = start.wholeWord
        }
        guard let term = occurrenceTerm else { return }
        let matches = MarkdownEditing.occurrences(of: term, wholeWord: occurrenceWholeWord, in: string)
        guard !matches.isEmpty else { return }
        let added = matches.map { NSRange(location: $0.lowerBound, length: $0.count) }
        guard let last = added.last else { return }
        occurrenceAdded = added
        occurrenceSearchCursor = last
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
        clearOccurrenceSelectionHistory()
        if needsExactHistory { prepareSelectAllOccurrenceHistory(matches: occurrenceAdded) }
        occurrenceApplying = false
        // Scroll the newly computed primary; no prior additions are required.
        scrollRangeToVisible(last)
    }

    /// ⌘U restores one unchanged Split result, else keeps its existing
    /// occurrence history. Neither route registers text undo.
    @objc func skinnyDipUndoSelection(_ sender: Any?) {
        if skinnyDipUndoSplitSelectionIfPossible() { return }
        guard !occurrenceAdded.isEmpty,
              occurrenceSelectionSourcesAreCurrent
        else { return }
        if let step = currentOccurrenceSelectionStep(),
           occurrenceSelectionStatesEqual(occurrenceSelectionState(), step.after) {
            let replayed = performExactOccurrenceUndo(
                step, usingSelectAllHistory: occurrenceSelectionHistory.isEmpty
            )
            // A matched predecessor that fails physical replay must not be
            // mistaken for the established mismatched-prefix fallback.
            guard replayed else { return }
            return
        }
        // No matched exact predecessor: retain b1's established fallback for
        // lone-caret acquisition and invalid/reconstructed lazy-prefix states.
        occurrenceSelectionOwner = nil
        clearOccurrenceSelectionHistory()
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
            // Keep exactly one valid primary when a custom predecessor did not
            // yield an exact command step. Readback can merge overlapping native
            // ranges even though the unsanitized live state has every addition.
            // Never manufacture a text/occurrence declaration from physical order.
            let before = multiSelectionSnapshot
            let removedWasPrimary = before.selections.first { $0.range == removed }?.isPrimary == true
            var remaining: [(range: NSRange, isPrimary: Bool)] = []
            for selection in before.selections {
                guard selection.range != removed,
                      !remaining.contains(where: { $0.range == selection.range }) else { continue }
                remaining.append((
                    range: selection.range,
                    isPrimary: selection.isPrimary && !removedWasPrimary
                ))
            }
            if !remaining.contains(where: { $0.isPrimary }) {
                // Prefer the remaining occurrence addition, but merged native
                // readback can erase that exact range. Its final live range is
                // still one primary, never both a primary and an extra.
                let index = occurrenceAdded.last.flatMap { primary in
                    remaining.firstIndex(where: { $0.range == primary })
                } ?? remaining.indices.last
                if let index { remaining[index].isPrimary = true }
            }
            if let index = remaining.firstIndex(where: { $0.isPrimary }) {
                for other in remaining.indices where other != index {
                    remaining[other].isPrimary = false
                }
            }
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
        occurrenceSelectionHistory.append(OccurrenceSelectionStep(
            source: string, before: before, after: after
        ))
    }

    /// Restore a fully verified command predecessor, independent of AppKit's
    /// native primary order. A failed physical replay consumes no history.
    private func performExactOccurrenceUndo(
        _ step: OccurrenceSelectionStep, usingSelectAllHistory: Bool
    ) -> Bool {
        guard step.source.utf16.elementsEqual(string.utf16) else { return false }
        let saved = occurrenceSelectionState()
        let savedOwner = occurrenceSelectionOwner
        let savedPhysicalRanges = selectedRanges.map(\.rangeValue)
        let savedAffinity = selectionAffinity
        let savedHistory = occurrenceSelectionHistory
        let savedSelectAllHistory = occurrenceSelectAllHistory
        let savedSplitHistory = splitSelectionHistory
        let wasApplying = occurrenceApplying
        var verifiedOutcome = true
        occurrenceApplying = true
        defer {
            occurrenceApplying = wasApplying
            // An unverified physical rollback must not notify the coordinator
            // and thereby discard the retained Split or occurrence history.
            if verifiedOutcome {
                editorCoordinator?.textViewDidChangeSelection(
                    Notification(name: NSTextView.didChangeSelectionNotification, object: self)
                )
            }
        }
        if replayExactOccurrenceUndo(step, usingSelectAllHistory: usingSelectAllHistory) {
            return true
        }

        // Restore every physical/session field, including a separate saved
        // Split step. A nil owner stays nil: raw native ranges are never an
        // occurrence session or logical-primary authorization.
        restoreOccurrencePrimitives(saved)
        verifiedOutcome = restoreOccurrencePhysicalCheckpoint(
            saved, owner: savedOwner,
            physicalRanges: savedPhysicalRanges, affinity: savedAffinity
        )
        occurrenceSelectionHistory = savedHistory
        occurrenceSelectAllHistory = savedSelectAllHistory
        splitSelectionHistory = savedSplitHistory
        return false
    }

    private func replayExactOccurrenceUndo(
        _ step: OccurrenceSelectionStep, usingSelectAllHistory: Bool
    ) -> Bool {
        let before = step.before
        let snapshot = before.selections
        guard step.source.utf16.elementsEqual(string.utf16),
              validateExactOccurrencePrimitiveMembership(snapshot)
        else { return false }
        let restored: Bool
        occurrenceTerm = before.term
        occurrenceWholeWord = before.wholeWord
        occurrenceAdded = before.added
        occurrenceSearchCursor = before.searchCursor
        if snapshot.usesNativeRanges && before.term != nil {
            // Split may have just cleared this saved session. A nonempty
            // flagged match and full physical/semantic readback establish its
            // primary; argument order never supplies that identity.
            guard let primary = snapshot.selections.first(where: \.isPrimary)?.range,
                  primary.length > 0
            else { return false }
            let proof = OccurrenceLogicalPrimaryProof(source: string, declaredPrimary: primary)
            restored = multiRestoreSelections(snapshot, restoringOccurrencePrimary: proof)
                && multiSelectionSnapshotsEqual(multiSelectionSnapshot, snapshot)
        } else {
            // Ordinary native plural selections have no occurrence term to
            // authorize. Their complete physical snapshot supplies the exact
            // restoration, with primary/affinity readback below.
            occurrenceSelectionOwner = nil
            restored = multiRestoreSelections(snapshot, skipPrimaryAffinity: false)
                && multiSelectionSnapshotsEqual(multiSelectionSnapshot, snapshot)
        }
        guard restored,
              occurrenceTerm == before.term,
              occurrenceWholeWord == before.wholeWord,
              occurrenceAdded == before.added,
              occurrenceSearchCursor == before.searchCursor
        else { return false }
        if usingSelectAllHistory {
            occurrenceSelectAllHistory = before.added.count > snapshot.selections.count
                ? occurrenceSelectAllHistory : nil
        } else if !occurrenceSelectionHistory.isEmpty {
            occurrenceSelectionHistory.removeLast()
        }
        if let last = before.added.last { scrollRangeToVisible(last) }
        return true
    }

    func performExactSplitUndo(_ history: SplitSelectionHistory) -> Bool {
        guard history.source == string,
              sameSplitSelections(multiSelectionSnapshot, history.after),
              occurrenceTerm == nil, occurrenceAdded.isEmpty,
              occurrenceSearchCursor == nil,
              validateExactOccurrencePrimitiveMembership(history.before)
        else { return false }
        let savedHistory = history.occurrenceSelectionHistory
        let usingSelectAllHistory = savedHistory.isEmpty
        multiBreakTyping()
        let state = OccurrenceSelectionStep.State(
            selections: history.before,
            term: history.occurrenceTerm,
            wholeWord: history.occurrenceWholeWord,
            added: history.occurrenceAdded,
            searchCursor: history.occurrenceSearchCursor
        )
        guard history.occurrenceTerm != nil else {
            let restored = performExactOccurrenceUndo(
                OccurrenceSelectionStep(
                    source: history.source,
                    before: state, after: occurrenceSelectionState()
                ),
                usingSelectAllHistory: false
            )
            if restored {
                occurrenceSelectionHistory = savedHistory
                occurrenceSelectAllHistory = history.occurrenceSelectAllHistory
            }
            return restored
        }
        let restored = performExactOccurrenceUndo(
            OccurrenceSelectionStep(
                source: history.source,
                before: state,
                after: OccurrenceSelectionStep.State(
                    selections: history.after, term: nil,
                    wholeWord: history.occurrenceWholeWord,
                    added: [], searchCursor: nil
                )
            ),
            usingSelectAllHistory: usingSelectAllHistory
        )
        if restored {
            occurrenceSelectionHistory = savedHistory
            occurrenceSelectAllHistory = history.occurrenceSelectAllHistory
        }
        return restored
    }

    /// Membership and disjointness are structural. A selected retained
    /// non-occurrence is not required to occur in the search-term matches.
    func validateExactOccurrencePrimitiveMembership(_ snapshot: MultiSelectionSnapshot) -> Bool {
        let length = string.utf16.count
        guard !snapshot.selections.isEmpty,
              snapshot.selections.filter(\.isPrimary).count == 1,
              Set(snapshot.selections.map(\.range)).count == snapshot.selections.count,
              snapshot.selections.allSatisfy({
                  $0.range.location <= length && NSMaxRange($0.range) <= length
              })
        else { return false }
        let canonical = multiClampedSelections(snapshot.selections)
        if snapshot.usesNativeRanges {
            guard snapshot.selections.count > 1,
                  snapshot.selections.allSatisfy({ $0.range.length > 0 }),
                  canonical.elementsEqual(snapshot.selections, by: {
                      $0.range == $1.range && $0.isPrimary == $1.isPrimary
                  })
            else { return false }
        }
        return true
    }

    private func occurrenceSelectionState(
        preserving commandEntrySelections: [(range: NSRange, isPrimary: Bool)]? = nil
    ) -> OccurrenceSelectionStep.State {
        let current = multiSelectionSnapshot
        let selections = commandEntrySelections.map {
            MultiSelectionSnapshot(
                selections: $0, affinity: current.affinity, usesNativeRanges: current.usesNativeRanges,
                logicalPrimaryAfterTextEdit: current.logicalPrimaryAfterTextEdit,
                textEditSource: current.textEditSource
            )
        } ?? current
        return OccurrenceSelectionStep.State(
            selections: selections,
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
        guard lhs.term == rhs.term,
              lhs.wholeWord == rhs.wholeWord,
              lhs.added == rhs.added,
              lhs.searchCursor == rhs.searchCursor,
              lhs.selections.affinity == rhs.selections.affinity,
              lhs.selections.usesNativeRanges == rhs.selections.usesNativeRanges
        else { return false }
        return exactOccurrenceSnapshotsEqual(lhs.selections, rhs.selections)
    }

    func exactOccurrenceSnapshotsEqual(_ lhs: MultiSelectionSnapshot, _ rhs: MultiSelectionSnapshot) -> Bool {
        let leftPrimary = lhs.selections.filter(\.isPrimary)
        let rightPrimary = rhs.selections.filter(\.isPrimary)
        guard lhs.affinity == rhs.affinity,
              lhs.usesNativeRanges == rhs.usesNativeRanges,
              lhs.selections.count == rhs.selections.count,
              Set(lhs.selections.map(\.range)).count == lhs.selections.count,
              Set(rhs.selections.map(\.range)).count == rhs.selections.count,
              leftPrimary.count == 1,
              rightPrimary.count == 1,
              Set(lhs.selections.map(\.range)) == Set(rhs.selections.map(\.range))
        else { return false }
        return leftPrimary[0].range == rightPrimary[0].range
    }

    /// Lazily derive one verified Select All prefix only when Undo needs it.
    /// Logical match count is independent of AppKit's merged physical count.
    private var occurrenceSelectionSourcesAreCurrent: Bool {
        if let step = occurrenceSelectionHistory.last,
           !step.source.utf16.elementsEqual(string.utf16) { return false }
        if let anchor = occurrenceSelectAllHistory,
           !anchor.source.utf16.elementsEqual(string.utf16) { return false }
        return true
    }

    private func currentOccurrenceSelectionStep() -> OccurrenceSelectionStep? {
        if let step = occurrenceSelectionHistory.last {
            return step.source.utf16.elementsEqual(string.utf16) ? step : nil
        }
        guard let history = occurrenceSelectAllHistory,
              history.source.utf16.elementsEqual(string.utf16),
              history.term == occurrenceTerm,
              history.wholeWord == occurrenceWholeWord,
              occurrenceAdded.count > 1,
              occurrenceAdded.count <= history.matches.count,
              occurrenceAdded.elementsEqual(history.matches.prefix(occurrenceAdded.count))
        else { return nil }
        let before = Array(history.matches.prefix(occurrenceAdded.count - 1))
        return OccurrenceSelectionStep(
            source: history.source,
            before: selectAllOccurrenceState(added: before, term: history.term, wholeWord: history.wholeWord),
            after: selectAllOccurrenceState(added: occurrenceAdded, term: history.term, wholeWord: history.wholeWord)
        )
    }

    private func selectAllOccurrenceState(
        added: [NSRange],
        term: String,
        wholeWord: Bool
    ) -> OccurrenceSelectionStep.State {
        var selections = multiClampedSelections(added.map { ($0, true) })
        // AppKit's plural native primary is document-first, while this session
        // retains its last-added logical search cursor independently.
        if selections.count > 1 {
            selections = selections.enumerated().map { ($0.element.range, $0.offset == 0) }
        }
        return OccurrenceSelectionStep.State(
            selections: MultiSelectionSnapshot(
                selections: selections,
                affinity: .downstream,
                usesNativeRanges: selections.count > 1
            ),
            term: term,
            wholeWord: wholeWord,
            added: added,
            searchCursor: added.last
        )
    }

    /// Retain one Select All sequence iff its real native after-state matches
    /// the normalized representation. No whole-command predecessor or eager
    /// logical-prefix/physical-snapshot product is stored.
    private func prepareSelectAllOccurrenceHistory(matches: [NSRange]) {
        guard let term = occurrenceTerm else { return }
        let after = selectAllOccurrenceState(added: matches, term: term, wholeWord: occurrenceWholeWord)
        guard occurrenceSelectionStatesEqual(occurrenceSelectionState(), after) else { return }
        occurrenceSelectAllHistory = OccurrenceSelectAllHistory(
            source: string,
            matches: matches, term: term, wholeWord: occurrenceWholeWord
        )
    }

    private func clearOccurrenceSelectionHistory() {
        occurrenceSelectionHistory = []
        occurrenceSelectAllHistory = nil
    }

    /// Esc with several selections: keep the primary, drop the rest.
    func collapseOccurrencesToPrimary() {
        guard selectedRanges.count > 1 else { return }
        let primary = occurrenceAdded.last ?? selectedRanges.map(\.rangeValue).last ?? NSRange(location: 0, length: 0)
        occurrenceApplying = true
        occurrenceTerm = nil
        occurrenceAdded = []
        occurrenceSearchCursor = nil
        clearOccurrenceSelectionHistory()
        setSelectedRange(primary)
        occurrenceApplying = false
    }

    override func cancelOperation(_ sender: Any?) {
        if multiSelections.count > 1 {
            // Keep the occurrence session's last-added selection, else retain
            // the exact Core text-edit primary proven for these native ranges.
            // Physical document-first AppKit order is not semantic identity.
            let primary = validatedOccurrenceLogicalPrimary(
                ranges: selectedRanges.map(\.rangeValue)
            )
                ?? validatedTextEditLogicalPrimary(ranges: selectedRanges.map(\.rangeValue))
                ?? occurrenceAdded.last ?? multiSelections.first(where: \.isPrimary)?.range ?? selectedRange()
            occurrenceSessionEndedByExternalSelection()
            multiBreakTyping()
            multiSetSelections([(primary, true)])
            return
        }
        super.cancelOperation(sender)
    }

    func restoreOccurrenceLogicalPrimary(from snapshot: MultiSelectionSnapshot, declaredPrimary: NSRange) -> Bool {
        guard snapshot.usesNativeRanges, declaredPrimary.length > 0,
              snapshot.selections.filter(\.isPrimary).map(\.range) == [declaredPrimary],
              installOccurrenceLogicalPrimary(from: snapshot, sameSource: string)
        else { return false }
        return validatedOccurrenceLogicalPrimary(ranges: selectedRanges.map(\.rangeValue)) == declaredPrimary
    }

    /// Only a verified exact predecessor/Split handoff can carry semantic
    /// primary identity through a native range projection. A bare NSRange is
    /// deliberately not replay authorization. A nil term and empty caret remain
    /// valid selection predecessors; they simply cannot install an owner.
    struct OccurrenceLogicalPrimaryProof {
        let source: String
        let declaredPrimary: NSRange
    }

    struct TextEditLogicalPrimaryDeclaration {
        let primary: NSRange
        let ranges: Set<NSRange>
        let source: String
        let affinity: NSSelectionAffinity
    }

    func validatedBacktickLogicalPrimary(ranges: [NSRange]? = nil) -> NSRange? {
        // An explicit range argument means AppKit's plural projection. With
        // no override, one native primary PLUS nonempty extras is already the
        // custom presentation: it must not be rejected as though it were sole.
        let physicalFirst: NSRange? = if let ranges {
            ranges.min(by: { $0.location < $1.location })
        } else if selectedRanges.count == 1 && !multiExtras.isEmpty { nil } else {
            selectedRanges.map(\.rangeValue).min(by: { $0.location < $1.location })
        }
        guard let primary = validatedOccurrenceLogicalPrimary(ranges: ranges ?? selectedRanges.map(\.rangeValue))
                            ?? validatedTextEditLogicalPrimary(ranges: ranges ?? selectedRanges.map(\.rangeValue)),
              primary != physicalFirst
        else { return nil }
        return primary
    }

    func validatedTextEditLogicalPrimary(ranges: [NSRange]) -> NSRange? {
        // An exact accepted nonempty native plural or explicit custom-caret
        // snapshot may carry semantic identity, never ownership or a session.
        let allRanges = ranges + multiExtras
        let hasExactMembership: Bool = {
            if ranges.count > 1 {
                return multiExtras.isEmpty && allRanges.allSatisfy { $0.length > 0 }
            }
            return ranges.count == 1 && allRanges.count > 1 && !multiExtras.isEmpty
        }()
        guard let declaration = textEditLogicalPrimary,
              occurrenceSelectionOwner == nil, occurrenceTerm == nil,
              occurrenceAdded.isEmpty, occurrenceSearchCursor == nil,
              occurrenceSelectionHistory.isEmpty, occurrenceSelectAllHistory == nil,
              // The one-shot seed belongs only to search restart. A historical
              // range declaration is independent of that pending search cursor.
              hasExactMembership,
              allRanges.count == declaration.ranges.count,
              allRanges.count == Set(allRanges).count,
              Set(allRanges) == declaration.ranges,
              declaration.source.utf16.elementsEqual(string.utf16),
              declaration.affinity == selectionAffinity,
              declaration.ranges.contains(declaration.primary),
              selectedRange() != declaration.primary || (ranges.count == 1 && !multiExtras.isEmpty)
        else { return nil }
        return declaration.primary
    }

    /// A serialized Core selection identity, not an occurrence session proof.
    /// Every member and the new Source are read back before this is admitted.
    func restoreTextEditLogicalPrimary(
        from snapshot: MultiSelectionSnapshot, declaredPrimary: NSRange
    ) -> Bool {
        let actual = selectedRanges.map(\.rangeValue)
        let allActual = actual + multiExtras
        let expected = multiClampedSelections(snapshot.selections)
        let nativeMatches = snapshot.usesNativeRanges && actual.count > 1 && multiExtras.isEmpty
            && actual.allSatisfy { $0.length > 0 }
            && actual == expected.map(\.range)
        let customMatches = !snapshot.usesNativeRanges && actual.count == 1
            && multiSelections.elementsEqual(expected, by: {
                $0.range == $1.range && $0.isPrimary == $1.isPrimary
            })
        guard snapshot.logicalPrimaryAfterTextEdit == declaredPrimary,
              snapshot.selections.filter(\.isPrimary).map(\.range) == [declaredPrimary],
              snapshot.textEditSource?.utf16.elementsEqual(string.utf16) == true,
              nativeMatches || customMatches,
              allActual.count == expected.count,
              Set(allActual).count == allActual.count,
              Set(allActual) == Set(expected.map(\.range)),
              selectionAffinity == snapshot.affinity
        else { return false }
        // End the exact session explicitly, even while the Backtick
        // transaction suppresses the coordinator's ordinary selection cleanup.
        occurrenceRestartSeed = nil
        occurrenceSelectionOwner = nil
        textEditLogicalPrimary = nil
        occurrenceTerm = nil
        occurrenceAdded = []
        occurrenceSearchCursor = nil
        clearOccurrenceSelectionHistory()
        textEditLogicalPrimary = TextEditLogicalPrimaryDeclaration(
            primary: declaredPrimary, ranges: Set(allActual),
            source: string, affinity: selectionAffinity
        )
        guard validatedTextEditLogicalPrimary(ranges: actual) == declaredPrimary else {
            textEditLogicalPrimary = nil
            return false
        }
        return true
    }

    struct LogicalOccurrenceSnapshot {
        let snapshot: MultiSelectionSnapshot
        let source: String
        let term: String
        let wholeWord: Bool
    }

    /// Only an exact predecessor saved for this session or the actual complete
    /// custom-to-native restatement can supply semantic primary identity.
    private func logicalOccurrenceSnapshot(
        for requested: [NSRange], affinity: NSSelectionAffinity
    ) -> LogicalOccurrenceSnapshot? {
        guard occurrenceTerm != nil, !hasMarkedText(), !isWritingToolsActive,
              !correctingHardLFUpstreamAffinity, affinity == selectionAffinity,
              requested.count > 1, requested.count == Set(requested).count,
              requested.allSatisfy({ $0.length > 0 })
        else { return nil }
        let current = multiSelectionSnapshot
        let sameMembership = requested.count == current.selections.count
            && Set(requested) == Set(current.selections.map(\.range))
        let completeCustomPromotion = !multiApplying && !occurrenceApplying
            && !current.usesNativeRanges && selectedRange().length > 0
            && !multiExtras.isEmpty && multiExtras.allSatisfy { $0.length > 0 }
            && current.selections.first(where: \.isPrimary)?.range == selectedRange()
        let liveNativeOwner = !multiApplying && !occurrenceApplying
            && validatedOccurrenceLogicalPrimary(ranges: selectedRanges.map(\.rangeValue)) != nil
        if sameMembership && (completeCustomPromotion || liveNativeOwner),
           multiClampedSelections(current.selections).elementsEqual(current.selections, by: {
               $0.range == $1.range && $0.isPrimary == $1.isPrimary
           }) {
            return LogicalOccurrenceSnapshot(
                snapshot: MultiSelectionSnapshot(
                    selections: current.selections, affinity: affinity, usesNativeRanges: true
                ), source: string, term: occurrenceTerm!, wholeWord: occurrenceWholeWord
            )
        }
        // Only that fully validated current logical selection may promote a
        // custom-to-native restatement. The one caller supplies canonical
        // document order. A later command's history is never authorization.
        return nil
    }

    /// Apply one document-order native request and verify the real AppKit result.
    /// The saved logical snapshot is never inferred from the returned range.
    private func performOccurrenceNativeRestatement(
        _ restatement: LogicalOccurrenceSnapshot, requested: [NSRange],
        affinity: NSSelectionAffinity, stillSelecting: Bool
    ) -> Bool {
        let saved = occurrenceSelectionState()
        let savedOwner = occurrenceSelectionOwner
        let savedPhysicalRanges = selectedRanges.map(\.rangeValue)
        let savedAffinity = selectionAffinity
        let wasMultiApplying = multiApplying
        let wasOccurrenceApplying = occurrenceApplying
        var verifiedOutcome = false
        multiApplying = true
        occurrenceApplying = true
        defer {
            occurrenceApplying = wasOccurrenceApplying
            multiApplying = wasMultiApplying
            // A verified rollback or a committed native restatement gets one
            // notification. Never let a failed projection leave mixed state or
            // invalidate history from a transient cleared-extras mismatch.
            if verifiedOutcome {
                editorCoordinator?.textViewDidChangeSelection(
                    Notification(name: NSTextView.didChangeSelectionNotification, object: self)
                )
            }
        }
        multiExtras = []
        super.setSelectedRanges(
            requested.map { NSValue(range: $0) },
            affinity: affinity, stillSelecting: stillSelecting
        )
        let physical = selectedRanges.map(\.rangeValue)
        let target = restatement.snapshot.selections.map(\.range)
            .sorted { $0.location < $1.location }
        guard string.utf16.elementsEqual(restatement.source.utf16),
              occurrenceTerm == restatement.term,
              occurrenceWholeWord == restatement.wholeWord,
              physical == target,
              physical.count == Set(physical).count,
              multiExtras.isEmpty, selectionAffinity == affinity,
              installOccurrenceLogicalPrimary(
                from: restatement.snapshot, sameSource: restatement.source
              ),
              let primary = restatement.snapshot.selections.first(where: \.isPrimary)?.range,
              validatedOccurrenceLogicalPrimary(ranges: selectedRanges.map(\.rangeValue)) == primary
        else {
            restoreOccurrencePrimitives(saved)
            verifiedOutcome = restoreOccurrencePhysicalCheckpoint(
                saved, owner: savedOwner,
                physicalRanges: savedPhysicalRanges, affinity: savedAffinity
            )
            return verifiedOutcome
        }
        verifiedOutcome = true
        return true
    }

    private func restoreOccurrencePrimitives(_ state: OccurrenceSelectionStep.State) {
        occurrenceSelectionOwner = nil
        occurrenceTerm = state.term
        occurrenceWholeWord = state.wholeWord
        occurrenceAdded = state.added
        occurrenceSearchCursor = state.searchCursor
    }

    /// Replay and native projection share only physical/session rollback;
    /// exact history remains owned by its caller with its provenance. Captured
    /// native ranges are observed AppKit state, not primary authorization.
    private func restoreOccurrencePhysicalCheckpoint(
        _ state: OccurrenceSelectionStep.State,
        owner: OccurrenceSelectionOwner?,
        physicalRanges: [NSRange],
        affinity: NSSelectionAffinity
    ) -> Bool {
        let snapshot = state.selections
        guard !hasMarkedText(), !isWritingToolsActive,
              !physicalRanges.isEmpty,
              owner == nil || snapshot.usesNativeRanges,
              occurrenceTerm == state.term,
              occurrenceWholeWord == state.wholeWord,
              occurrenceAdded == state.added,
              occurrenceSearchCursor == state.searchCursor
        else { return false }
        let proof = owner.map {
            OccurrenceLogicalPrimaryProof(source: $0.source, declaredPrimary: $0.primary)
        }
        if multiRestoreSelections(snapshot, restoringOccurrencePrimary: proof),
           multiSelectionSnapshotsEqual(multiSelectionSnapshot, snapshot),
           occurrenceSelectionOwner == owner {
            return true
        }

        // If requested affinity/identity cannot be read back, use the actual
        // physical values observed on entry. A nil owner stays nil; any earlier
        // owner must be validated and reproduced against the unchanged Source.
        let wasMultiApplying = multiApplying
        let wasOccurrenceApplying = occurrenceApplying
        multiApplying = true
        occurrenceApplying = true
        defer {
            occurrenceApplying = wasOccurrenceApplying
            multiApplying = wasMultiApplying
        }
        occurrenceSelectionOwner = nil
        multiExtras = []
        if physicalRanges.count > 1 {
            super.setSelectedRanges(physicalRanges.map { NSValue(range: $0) }, affinity: affinity, stillSelecting: false)
        } else {
            super.setSelectedRange(physicalRanges[0], affinity: affinity, stillSelecting: false)
        }
        guard selectedRanges.map(\.rangeValue) == physicalRanges,
              selectionAffinity == affinity
        else { return false }
        if snapshot.usesNativeRanges {
            guard owner == nil || installOccurrenceLogicalPrimary(from: snapshot)
            else { return false }
        } else {
            guard multiRestoreSelections(snapshot),
                  multiSelectionSnapshotsEqual(multiSelectionSnapshot, snapshot)
            else { return false }
        }
        return multiSelectionSnapshotsEqual(multiSelectionSnapshot, snapshot)
            && occurrenceSelectionOwner == owner
            && selectedRanges.map(\.rangeValue) == physicalRanges
            && selectionAffinity == affinity
            && occurrenceTerm == state.term
            && occurrenceWholeWord == state.wholeWord
            && occurrenceAdded == state.added
            && occurrenceSearchCursor == state.searchCursor
    }

    /// The live reader never fabricates a custom logical primary from native
    /// state. Owner source, session, full membership and affinity must all hold.
    func validatedOccurrenceLogicalPrimary(ranges: [NSRange]) -> NSRange? {
        guard let owner = occurrenceSelectionOwner,
              ranges.count > 1, multiExtras.isEmpty,
              owner.term == occurrenceTerm, owner.wholeWord == occurrenceWholeWord,
              owner.source.utf16.elementsEqual(string.utf16), owner.affinity == selectionAffinity,
              ranges.count == owner.ranges.count, Set(ranges) == owner.ranges,
              owner.primary.length > 0, owner.ranges.contains(owner.primary)
        else { return nil }
        return owner.primary
    }

    func installOccurrenceLogicalPrimary(
        from snapshot: MultiSelectionSnapshot,
        sameSource: String? = nil
    ) -> Bool {
        let primary = snapshot.selections.filter(\.isPrimary).map(\.range)
        let actual = selectedRanges.map(\.rangeValue)
        guard let term = occurrenceTerm,
              (sameSource == nil || sameSource!.utf16.elementsEqual(string.utf16)),
              snapshot.selections.count > 1,
              snapshot.selections.allSatisfy({ $0.range.length > 0 }),
              primary.count == 1, primary[0].length > 0,
              Set(snapshot.selections.map(\.range)) == Set(actual),
              actual.count == snapshot.selections.count,
              actual.allSatisfy({ $0.length > 0 }),
              multiExtras.isEmpty, selectionAffinity == snapshot.affinity
        else { return false }
        occurrenceSelectionOwner = OccurrenceSelectionOwner(
            primary: primary[0], ranges: Set(actual), source: string,
            affinity: selectionAffinity, term: term, wholeWord: occurrenceWholeWord
        )
        return validatedOccurrenceLogicalPrimary(ranges: actual) == primary[0]
    }

    private struct ExternalCustomNativeCollapse {
        let survivors: [NSRange]
        let declaredPrimary: NSRange
        let affinity: NSSelectionAffinity
    }

    /// Classify only a genuine external collapse of a native primary plus
    /// custom empty extras. The original request is proof; no operation flag,
    /// search hit, filtered count or surviving occurrence can substitute.
    private func externalCustomNativeCollapse(
        _ requested: [NSRange], affinity: NSSelectionAffinity, stillSelecting: Bool
    ) -> ExternalCustomNativeCollapse? {
        guard !multiApplying, !occurrenceApplying,
              !stillSelecting,
              requested.count > 1, requested.count == Set(requested).count,
              requested.contains(where: { $0.length == 0 }),
              requested.contains(where: { $0.length > 0 }),
              selectedRanges.count == 1, selectedRange().length > 0,
              !multiExtras.isEmpty, multiExtras.allSatisfy({ $0.length == 0 }),
              affinity == selectionAffinity
        else { return nil }
        let logical = multiSelectionSnapshot
        let primary = logical.selections.filter(\.isPrimary).map(\.range)
        guard primary.count == 1, primary[0] == selectedRange(),
              logical.selections.count == requested.count,
              Set(logical.selections.map(\.range)) == Set(requested),
              multiClampedSelections(logical.selections).elementsEqual(logical.selections, by: {
                  $0.range == $1.range && $0.isPrimary == $1.isPrimary
              })
        else { return nil }
        let survivors = requested.filter { $0.length > 0 }
        guard !survivors.isEmpty, survivors.count == Set(survivors).count,
              survivors.allSatisfy({ $0.length > 0 })
        else { return nil }
        return ExternalCustomNativeCollapse(
            survivors: survivors, declaredPrimary: primary[0], affinity: affinity
        )
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        let requested = ranges.map(\.rangeValue)
        guard !requested.isEmpty else { return }

        if let logical = logicalOccurrenceSnapshot(for: requested, affinity: affinity) {
            if performOccurrenceNativeRestatement(
                logical, requested: requested.sorted { $0.location < $1.location },
                affinity: affinity, stillSelecting: stillSelecting
            ) {
                splitSelectionDidMove()
            }
            return
        }

        let collapse = externalCustomNativeCollapse(
            requested, affinity: affinity, stillSelecting: stillSelecting
        )
        let unchanged: Bool
        if requested.count == 1 {
            // A genuine primary-only restatement carries all custom extras,
            // including empty carets, and is not a plural collapse.
            unchanged = collapse == nil && occurrenceSelectionsAreUnchanged(
                multiExtras.map { ($0, false) } + [(requested[0], true)], affinity: affinity
            )
        } else {
            let current = multiSanitizedSelections
            unchanged = collapse == nil && affinity == selectionAffinity &&
                requested.allSatisfy { $0.length > 0 } &&
                current.allSatisfy { $0.range.length > 0 } &&
                requested.count == Set(requested).count &&
                requested.count == selectedRanges.count &&
                current.count == Set(current.map(\.range)).count &&
                Set(requested) == Set(current.map(\.range)) &&
                multiExtras.isEmpty
        }
        if unchanged {
            // Preserve the ordinary no-op setter's final commit and marking
            // cleanup. Occurrence identity only suppresses session invalidation.
            if !multiApplying { multiBreakTyping() }
            let wasOccurrenceApplying = occurrenceApplying
            occurrenceApplying = true
            super.setSelectedRanges(
                requested.map { NSValue(range: $0) },
                affinity: affinity, stillSelecting: stillSelecting
            )
            occurrenceApplying = wasOccurrenceApplying
            splitSelectionDidMove()
            return
        }
        if !occurrenceApplying {
            textEditLogicalPrimary = nil
            if affinity != selectionAffinity { clearOccurrenceSelectionHistory() }
            // Invalidate from the original request before a mixed projection.
            occurrenceSelectionOwner = nil
            occurrenceSessionEndedByExternalSelection()
        }

        let forwarded = collapse?.survivors ?? requested
        guard !forwarded.isEmpty else { return }
        if requested.count != 1, !multiApplying, !unchanged {
            multiExtras = []
        }
        if !multiApplying { multiBreakTyping() }
        let wasOccurrenceApplying = occurrenceApplying
        if unchanged { occurrenceApplying = true }
        let appliedAffinity = collapse?.affinity ?? affinity
        super.setSelectedRanges(
            forwarded.map { NSValue(range: $0) },
            affinity: appliedAffinity, stillSelecting: stillSelecting
        )
        occurrenceApplying = wasOccurrenceApplying
        if collapse != nil {
            // Sync the completed projection, not the pre-request custom state
            // nor an intermediate period where the coordinator was suppressed.
            editorCoordinator?.textViewDidChangeSelection(
                Notification(name: NSTextView.didChangeSelectionNotification, object: self)
            )
        }
        splitSelectionDidMove()
    }

    override func setSelectedRange(_ range: NSRange, affinity: NSSelectionAffinity, stillSelecting: Bool) {
        let unchanged = occurrenceSelectionsAreUnchanged([(range, true)], affinity: affinity)
        if !occurrenceApplying, !unchanged {
            textEditLogicalPrimary = nil
            if affinity != selectionAffinity { clearOccurrenceSelectionHistory() }
            occurrenceSelectionOwner = nil
            occurrenceSessionEndedByExternalSelection()
        }
        if !multiApplying { multiBreakTyping() }
        let wasOccurrenceApplying = occurrenceApplying
        if unchanged { occurrenceApplying = true }
        super.setSelectedRange(range, affinity: affinity, stillSelecting: stillSelecting)
#if DEBUG
        nativeEditorTrace("AFFINITY phase:setter-readback requested:\(range) requestedAffinity:\(affinity.rawValue) stillSelecting:\(stillSelecting) \(debugNativeTraceState)")
#endif
        occurrenceApplying = wasOccurrenceApplying
        if !multiApplying {
            _ = requestUpstreamHardLFProjectionAfterSetter(
                range: range, affinity: affinity, stillSelecting: stillSelecting
            )
        }
        splitSelectionDidMove()
    }

    enum HardLFAffinityProjectionOutcome {
        case retained, notEligible, nativeMismatch
    }

    /// A bounded candidate at the existing public boundary, not a repair
    /// guarantee. A synchronous snapshot setter may explicitly admit itself;
    /// every other caller must reach the public setter outside Multi-Selection.
    @discardableResult
    func requestUpstreamHardLFProjectionAfterSetter(
        range requested: NSRange, affinity: NSSelectionAffinity,
        stillSelecting: Bool, admittingOwnedSnapshot: Bool = false
    ) -> HardLFAffinityProjectionOutcome {
#if DEBUG
        nativeEditorTrace("AFFINITY phase:entry requested:\(requested) requestedAffinity:\(affinity.rawValue) stillSelecting:\(stillSelecting) admitsOwnedSnapshot:\(admittingOwnedSnapshot) correcting:\(correctingHardLFUpstreamAffinity) occurrenceApplying:\(occurrenceApplying) \(debugNativeTraceState)")
#endif
        guard affinity == .upstream, !stillSelecting,
              !correctingHardLFUpstreamAffinity, !hasMarkedText(), !isWritingToolsActive,
              requested.length == 0, selectedRange() == requested
        else {
#if DEBUG
            nativeEditorTrace("AFFINITY phase:return-notEligible:admission requested:\(requested) affinity:\(affinity.rawValue) \(debugNativeTraceState)")
#endif
            return .notEligible
        }
        // Extra carets or non-LF text do not undo an already-correct affinity.
        if selectionAffinity == .upstream {
#if DEBUG
            nativeEditorTrace("AFFINITY phase:return-existing-upstream outcome:\(selectedRanges.map(\.rangeValue) == [requested] ? "retained" : "nativeMismatch") \(debugNativeTraceState)")
#endif
            return selectedRanges.map(\.rangeValue) == [requested] ? .retained : .nativeMismatch
        }
        guard requested.location > 0,
              requested.location <= (string as NSString).length,
              (string as NSString).character(at: requested.location - 1) == 0x0A,
              multiExtras.isEmpty, selectedRanges.map(\.rangeValue) == [requested]
        else {
#if DEBUG
            nativeEditorTrace("AFFINITY phase:return-notEligible:hardLF \(debugNativeTraceState)")
#endif
            return .notEligible
        }
        if !admittingOwnedSnapshot {
            guard !multiApplying, !occurrenceApplying else {
#if DEBUG
                nativeEditorTrace("AFFINITY phase:return-notEligible:applying \(debugNativeTraceState)")
#endif
                return .notEligible
            }
        }
        // A selected-range setter already proves correct affinity where it has
        // one native range. Extra-caret snapshots are checked by their caller.
        if !admittingOwnedSnapshot, selectionAffinity == .upstream {
#if DEBUG
            nativeEditorTrace("AFFINITY phase:return-retained:setter-upstream \(debugNativeTraceState)")
#endif
            return .retained
        }
        guard selectionAffinity == .downstream,
              let layout = textLayoutManager, layout.textSelections.count == 1,
              let content = layout.textContentManager
        else {
#if DEBUG
            nativeEditorTrace("AFFINITY phase:return-nativeMismatch:layout \(debugNativeTraceState)")
#endif
            return .nativeMismatch
        }
        let current = layout.textSelections[0]
        guard !current.isTransient, current.secondarySelectionLocation == nil,
              current.affinity == .downstream, current.textRanges.count == 1,
              content.offset(from: layout.documentRange.location, to: current.textRanges[0].location) == requested.location,
              content.offset(from: current.textRanges[0].location, to: current.textRanges[0].endLocation) == 0
        else {
#if DEBUG
            nativeEditorTrace("AFFINITY phase:return-nativeMismatch:current currentAffinity:\(current.affinity.rawValue) transient:\(current.isTransient) secondary:\(String(describing: current.secondarySelectionLocation)) ranges:\(current.textRanges.count) \(debugNativeTraceState)")
#endif
            return .nativeMismatch
        }
#if DEBUG
        nativeEditorTrace("AFFINITY phase:pre-projection admittedGuards:true requested:\(requested) currentAffinity:\(current.affinity.rawValue) transient:\(current.isTransient) secondaryNil:\(current.secondarySelectionLocation == nil) ranges:\(current.textRanges.count) granularity:\(current.granularity.rawValue) logical:\(current.isLogical) anchor:\(current.anchorPositionOffset) \(debugNativeTraceState)")
#endif

        // Reuse the one real TextKit range and preserve selection navigation
        // and typing metadata. Public SDK evidence does not guarantee that this
        // assignment will be reflected by NSTextView; verify it exactly once.
        let selectionTypingAttributes = current.typingAttributes
        let viewTypingAttributes = typingAttributes
        let candidate = NSTextSelection(
            current.textRanges, affinity: .upstream, granularity: current.granularity
        )
        candidate.anchorPositionOffset = current.anchorPositionOffset
        candidate.isLogical = current.isLogical
        candidate.secondarySelectionLocation = nil
        candidate.typingAttributes = selectionTypingAttributes
#if DEBUG
        nativeEditorTrace("AFFINITY phase:candidate affinity:\(candidate.affinity.rawValue) transient:\(candidate.isTransient) ranges:\(candidate.textRanges.count) granularity:\(candidate.granularity.rawValue) logical:\(candidate.isLogical) anchor:\(candidate.anchorPositionOffset)")
#endif
        correctingHardLFUpstreamAffinity = true
        layout.textSelections = [candidate]
#if DEBUG
        nativeEditorTrace("AFFINITY phase:assignment-readback after0Affinity:\(layout.textSelections.first?.affinity.rawValue ?? -1) after0Transient:\(layout.textSelections.first?.isTransient == true) selectedRange:\(selectedRange()) selectionAffinity:\(selectionAffinity.rawValue) correcting:\(correctingHardLFUpstreamAffinity) \(debugNativeTraceState)")
#endif
        correctingHardLFUpstreamAffinity = false
        if !NSDictionary(dictionary: viewTypingAttributes).isEqual(to: typingAttributes) {
            typingAttributes = viewTypingAttributes
        }

        let after = layout.textSelections
        guard selectedRanges.map(\.rangeValue) == [requested], selectedRange() == requested,
              selectedRanges.count == 1, multiExtras.isEmpty,
              selectionAffinity == .upstream, after.count == 1,
              after[0].textRanges.count == 1,
              after[0].affinity == .upstream, !after[0].isTransient,
              after[0].secondarySelectionLocation == nil,
              after[0].granularity == current.granularity,
              after[0].isLogical == current.isLogical,
              after[0].anchorPositionOffset == current.anchorPositionOffset,
              content.offset(from: layout.documentRange.location, to: after[0].textRanges[0].location) == requested.location,
              content.offset(from: after[0].textRanges[0].location, to: after[0].textRanges[0].endLocation) == 0,
              NSDictionary(dictionary: after[0].typingAttributes).isEqual(to: selectionTypingAttributes),
              NSDictionary(dictionary: viewTypingAttributes).isEqual(to: typingAttributes)
        else {
#if DEBUG
            nativeEditorTrace("AFFINITY phase:return-nativeMismatch:projection after0Affinity:\(after.first?.affinity.rawValue ?? -1) after0Transient:\(after.first?.isTransient == true) \(debugNativeTraceState)")
#endif
            return .nativeMismatch
        }
#if DEBUG
        nativeEditorTrace("AFFINITY phase:return-retained:projection after0Affinity:\(after[0].affinity.rawValue) \(debugNativeTraceState)")
#endif
        return .retained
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
        occurrenceSelectionOwner = nil
        occurrenceRestartSeed = seed
        occurrenceTerm = nil
        occurrenceAdded = []
        occurrenceSearchCursor = nil
        clearOccurrenceSelectionHistory()
    }

    /// Any selection change the user makes outside the session ends it and
    /// clears a pending restart. Selection actions may not consume a stale seed.
    func occurrenceSessionEndedByExternalSelection() {
        guard !occurrenceApplying else { return }
        occurrenceRestartSeed = nil
        textEditLogicalPrimary = nil
        occurrenceSelectionOwner = nil
        occurrenceTerm = nil
        occurrenceAdded = []
        occurrenceSearchCursor = nil
        clearOccurrenceSelectionHistory()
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
extension NativeEditorTextView {
    /// Complete native readback, identical for every phase of one event.
    /// This temporary diagnostic head deliberately includes full short Source
    /// fixtures rather than a prefix that could hide a marker transition.
    var debugNativeTraceState: String {
        "source:\(string.debugDescription) marked:\(hasMarkedText()) markedRange:\(markedRange()) selectedRanges:\(selectedRanges.map(\.rangeValue)) extras:\(multiExtras) affinity:\(selectionAffinity.rawValue) layoutCount:\(textLayoutManager?.textSelections.count ?? -1) layoutAffinity:\(textLayoutManager?.textSelections.first?.affinity.rawValue ?? -1) applying:\(multiApplying) tools:\(isWritingToolsActive) undoGroup:\(undoManager?.groupingLevel ?? -1) canUndo:\(undoManager?.canUndo ?? false) canRedo:\(undoManager?.canRedo ?? false)"
    }
}

/// Temporary observability revision: unconditional for this DEBUG-only head.
/// The final repair must restore opt-in/no-routine-log behavior. No stdout,
/// environment, or xcresult retention is assumed by this sink.
func nativeEditorTrace(_ message: String) {
    let line = "SKINNYDIP_BACKTICK_EVENT pid:\(ProcessInfo.processInfo.processIdentifier) timestamp:\(ISO8601DateFormatter().string(from: Date())) \(message)"
    let data = Data((line + "\n").utf8)
    NSLog("%@", line)
    FileHandle.standardError.write(data)
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("SkinnyDipBacktickTrace.log")
    if !FileManager.default.fileExists(atPath: url.path) {
        FileManager.default.createFile(atPath: url.path, contents: nil)
    }
    if let handle = try? FileHandle(forWritingTo: url) {
        try? handle.seekToEnd()
        try? handle.write(contentsOf: data)
        try? handle.close()
    }
}
#endif
#endif
