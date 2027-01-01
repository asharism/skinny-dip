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

    /// ⌘D: from an empty caret, first select the word under it (whole-word
    /// mode); from a selection, match substrings. Each press adds the next
    /// match after the primary, wrapping at the end; the new match is primary.
    @objc func skinnyDipAddNextOccurrence(_ sender: Any?) {
        let ranges = selectedRanges.map(\.rangeValue)
        if occurrenceTerm == nil {
            // External replacement intentionally clears term/offset history but
            // preserves the native ranges. A subsequent command starts from
            // those CURRENT selections, not the cleared occurrence's anchors.
            // AppKit keeps these nonempty selections in document order; adopt
            // the last as primary before the next addition extends the session.
            if ranges.count > 1, let anchor = ranges.last,
               let start = MarkdownEditing.occurrenceTerm(in: editorStateForOccurrences(anchor)) {
                occurrenceTerm = start.term
                occurrenceWholeWord = start.wholeWord
                occurrenceAdded = ranges
                return
            }
            guard ranges.count == 1,
                  let start = MarkdownEditing.occurrenceTerm(in: editorStateForOccurrences(ranges[0]))
            else { return }
            occurrenceTerm = start.term
            occurrenceWholeWord = start.wholeWord
            occurrenceAdded = [NSRange(location: start.range.lowerBound, length: start.range.count)]
            if start.range.isEmpty { return }
            if ranges[0].length == 0 {
                // First press from a caret: select the word, nothing more.
                occurrenceApplying = true
                setSelectedRanges([NSValue(range: occurrenceAdded[0])], affinity: .downstream, stillSelecting: false)
                occurrenceApplying = false
                scrollRangeToVisible(occurrenceAdded[0])
                return
            }
        }
        guard let term = occurrenceTerm,
              let primary = occurrenceAdded.last ?? ranges.last,
              let next = MarkdownEditing.nextOccurrence(
                  of: term,
                  wholeWord: occurrenceWholeWord,
                  after: primary.location..<NSMaxRange(primary),
                  existing: ranges.map { $0.location..<NSMaxRange($0) },
                  in: string
              )
        else { return }
        let added = NSRange(location: next.lowerBound, length: next.count)
        occurrenceAdded.append(added)
        occurrenceApplying = true
        setSelectedRanges((ranges + [added]).map { NSValue(range: $0) }, affinity: .downstream, stillSelecting: false)
        occurrenceApplying = false
        scrollRangeToVisible(added)
    }

    /// ⇧⌘L: every match at once, with the session's matching rule (or the
    /// start rule when no session is open). The last match is primary.
    @objc func skinnyDipSelectAllOccurrences(_ sender: Any?) {
        let ranges = selectedRanges.map(\.rangeValue)
        if occurrenceTerm == nil {
            guard ranges.count == 1,
                  let start = MarkdownEditing.occurrenceTerm(in: editorStateForOccurrences(ranges[0]))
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
            let remaining = selectedRanges.map(\.rangeValue).filter { $0 != removed }
            setSelectedRanges(remaining.map { NSValue(range: $0) }, affinity: .downstream, stillSelecting: false)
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
        let oldRanges = selectedRanges
        let oldAffinity = selectionAffinity
        nativeEditorTrace("OCCURRENCES phase:before ranges:\(oldRanges)->\(ranges) affinity:\(oldAffinity)->\(affinity) term:\(occurrenceTerm ?? "nil") added:\(occurrenceAdded) applying:\(occurrenceApplying) group:\(undoManager?.groupingLevel ?? -1)")
        if !occurrenceApplying,
           ranges.map(\.rangeValue) != oldRanges.map(\.rangeValue) || affinity != oldAffinity {
            occurrenceSessionEndedByExternalSelection()
            nativeEditorTrace("OCCURRENCES phase:external-clear term:\(occurrenceTerm ?? "nil") added:\(occurrenceAdded)")
        }
        // AppKit owning several ranges (column, find Select All): our extras
        // step aside so selections are not counted twice.
        if ranges.count != 1, !multiApplying { multiExtras = [] }
        if !multiApplying { multiBreakTyping() }
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        splitSelectionDidMove()
    }

    override func setSelectedRange(_ charRange: NSRange, affinity: NSSelectionAffinity, stillSelecting: Bool) {
        if !multiApplying { multiBreakTyping() }
        super.setSelectedRange(charRange, affinity: affinity, stillSelecting: stillSelecting)
        splitSelectionDidMove()
    }

    /// Any selection change the user makes outside the session ends it.
    func occurrenceSessionEndedByExternalSelection() {
        guard !occurrenceApplying else { return }
        occurrenceTerm = nil
        occurrenceAdded = []
    }

    private func editorStateForOccurrences(_ range: NSRange) -> EditorState {
        EditorState(text: string, selection: range.location..<NSMaxRange(range))
    }

    // MARK: Menu validation

    func validatesOccurrenceItem(_ action: Selector) -> Bool? {
        switch action {
        case #selector(skinnyDipAddNextOccurrence(_:)), #selector(skinnyDipSelectAllOccurrences(_:)):
            if occurrenceTerm != nil { return true }
            let ranges = selectedRanges.map(\.rangeValue)
            guard ranges.count == 1 else { return false }
            return MarkdownEditing.occurrenceTerm(in: editorStateForOccurrences(ranges[0])) != nil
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
