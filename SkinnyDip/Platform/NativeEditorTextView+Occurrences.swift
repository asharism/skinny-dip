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

    /// ⌘D: from an empty caret, first select the word under it (whole-word
    /// mode); from a selection, match substrings. Each press adds the next
    /// match after the primary, wrapping at the end; the new match is primary.
    @objc func skinnyDipAddNextOccurrence(_ sender: Any?) {
        let selections = multiSanitizedSelections
        guard let currentPrimary = selections.first(where: { $0.isPrimary })?.range ?? selections.last?.range else { return }
        let continuingSession = occurrenceTerm != nil
        var restartCursor: NSRange?
        if occurrenceTerm == nil {
            occurrenceAdded = []
            if let seed = occurrenceRestartSeed,
               let current = validatedOccurrenceRestart(seed, selections: selections) {
                // AppKit's first native range may now contain a different word.
                // Revalidate the old logical term with retained current ranges;
                // recompute its matches from this Source before using its cursor.
                occurrenceTerm = seed.term
                occurrenceWholeWord = seed.wholeWord
                occurrenceAdded = current
                restartCursor = seed.additionCursor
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
            if selections.count == 1 {
                occurrenceAdded = [NSRange(location: start.range.lowerBound, length: start.range.count)]
                if start.range.isEmpty { return }
                if currentPrimary.length == 0 {
                    // First press from a lone caret: select the word, nothing more.
                    occurrenceApplying = true
                    setSelectedRanges([NSValue(range: occurrenceAdded[0])], affinity: .downstream, stillSelecting: false)
                    occurrenceApplying = false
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
                occurrenceAdded = selections.map(\.range).filter { matches.contains($0) }
            }
        }
        let primary = restartCursor ?? (continuingSession ? occurrenceAdded.last ?? currentPrimary : currentPrimary)
        guard let term = occurrenceTerm,
              let next = MarkdownEditing.nextOccurrence(
                  of: term,
                  wholeWord: occurrenceWholeWord,
                  after: primary.location..<NSMaxRange(primary),
                  existing: selections.map { $0.range.location..<NSMaxRange($0.range) } +
                      // Native range merging may hide an already-added logical
                      // match (adjacent cats become one selected span). Keep
                      // that logical match out of the search without flattening
                      // the occurrence history or changing generic merge rules.
                      occurrenceAdded.map { $0.location..<NSMaxRange($0) },
                  in: string
              )
        else { return }
        let added = NSRange(location: next.lowerBound, length: next.count)
        occurrenceAdded.append(added)
        occurrenceApplying = true
        multiSetSelections(selections.map { ($0.range, false) } + [(added, true)])
        occurrenceApplying = false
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
            occurrenceTerm = start.term
            occurrenceWholeWord = start.wholeWord
        }
        guard let term = occurrenceTerm else { return }
        let matches = MarkdownEditing.occurrences(of: term, wholeWord: occurrenceWholeWord, in: string)
        guard let last = matches.last else { return }
        occurrenceAdded = matches.map { NSRange(location: $0.lowerBound, length: $0.count) }
        occurrenceApplying = true
        setSelectedRanges(occurrenceAdded.map { NSValue(range: $0) }, affinity: .downstream, stillSelecting: false)
        occurrenceApplying = false
        scrollRangeToVisible(NSRange(location: last.lowerBound, length: last.count))
    }

    /// ⌘U restores one unchanged Split result, else keeps its existing
    /// occurrence history. Neither route registers text undo.
    @objc func skinnyDipUndoSelection(_ sender: Any?) {
        if skinnyDipUndoSplitSelectionIfPossible() { return }
        guard !occurrenceAdded.isEmpty else { return }
        let removed = occurrenceAdded.removeLast()
        occurrenceApplying = true
        if occurrenceAdded.isEmpty {
            occurrenceTerm = nil
            setSelectedRange(NSRange(location: removed.location, length: 0))
        } else if multiExtras.isEmpty {
            let before = selectedRanges.map(\.rangeValue)
            // If AppKit merged the removed match with another occurrence, an
            // exact-range filter would leave the joined selection untouched.
            // Rebuild only that affected range from surviving logical matches;
            // every unrelated native range is retained and generic merging,
            // snapshots and usesNativeRanges remain the existing owners.
            if let merged = before.first(where: {
                $0 != removed && $0.location <= removed.location &&
                    NSMaxRange($0) >= NSMaxRange(removed)
            }) {
                let restored = occurrenceAdded.filter {
                    $0.location >= merged.location && NSMaxRange($0) <= NSMaxRange(merged)
                }
                if !restored.isEmpty {
                    let unrelated = before.filter { $0 != merged }.map { ($0, false) }
                    let logical = restored.map { ($0, $0 == occurrenceAdded.last) }
                    multiSetSelections(unrelated + logical)
                } else {
                    // Exact removal is the established non-merged path (also
                    // handles a removed final match within an unrelated range).
                    setSelectedRanges(
                        before.filter { $0 != removed }.map { NSValue(range: $0) },
                        affinity: .downstream, stillSelecting: false
                    )
                }
            } else {
                setSelectedRanges(
                    before.filter { $0 != removed }.map { NSValue(range: $0) },
                    affinity: .downstream, stillSelecting: false
                )
            }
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

    /// Esc with several selections: keep the primary, drop the rest.
    func collapseOccurrencesToPrimary() {
        guard selectedRanges.count > 1 else { return }
        let primary = occurrenceAdded.last ?? selectedRanges.map(\.rangeValue).last ?? NSRange(location: 0, length: 0)
        occurrenceApplying = true
        occurrenceTerm = nil
        occurrenceAdded = []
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
        guard let occurrenceTerm, let last = occurrenceAdded.last else { return nil }
        return OccurrenceRestartSeed(
            term: occurrenceTerm, wholeWord: occurrenceWholeWord, additionCursor: last
        )
    }

    /// Complete one accepted replacement using the state captured before it.
    /// With no open session, this also discards an unconsumed seed: two Source
    /// replacements do not resurrect a session from the first one's content.
    func occurrenceSessionEndedByExternalReplacement(seed: OccurrenceRestartSeed?) {
        occurrenceRestartSeed = seed
        occurrenceTerm = nil
        occurrenceAdded = []
    }

    /// Any selection change the user makes outside the session ends it and
    /// clears a pending restart. Selection actions may not consume a stale seed.
    func occurrenceSessionEndedByExternalSelection() {
        guard !occurrenceApplying else { return }
        occurrenceRestartSeed = nil
        occurrenceTerm = nil
        occurrenceAdded = []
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
        return current.isEmpty ? nil : current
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
