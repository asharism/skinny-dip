#if os(macOS)
import AppKit
import MarkdownCore

/// Multi-Selection (#119): empty carets and column typing on the native editor,
/// proved by the #115 spike. AppKit drops zero-length ranges from
/// `selectedRanges`, so extra carets live in `multiExtras` while the **primary**
/// stays in `selectedRange`; all-range selections (⌥-drag column, find's Select
/// All, ⌘D) stay in AppKit's `selectedRanges`. Extra carets are
/// `NSTextInsertionIndicator` subviews (the system caret view, so blinking stays
/// in sync); extra selected ranges are painted in `drawBackground`. Typing,
/// deleting and moving apply to every selection as one edit with one undo step
/// (ADR-0012's minimal-edit rule generalized to N spans).
extension NativeEditorTextView {
    // MARK: State

    /// True when our extra selections are live. AppKit still sees exactly one
    /// selection; marked text and Writing Tools collapse to it first.
    var multiActive: Bool {
        multiSelections.count > 1 && !hasMarkedText() && !isWritingToolsActive
    }

    /// Every selection in document order, flagging the primary. AppKit's own
    /// multiple ranges (⌥-drag column, find's Select All) count as they are;
    /// empty carets live in `multiExtras` because AppKit drops them.
    var multiSelections: [(range: NSRange, isPrimary: Bool)] {
        let ranges = selectedRanges.map(\.rangeValue)
        if ranges.count > 1 {
            let primary = selectedRange()
            var flagged = ranges.map { (range: $0, isPrimary: false) }
            // Only the first match is primary, even if AppKit ever hands us
            // duplicate ranges.
            if let index = flagged.firstIndex(where: { $0.range == primary }) {
                flagged[index].isPrimary = true
            } else {
                flagged[flagged.count - 1].isPrimary = true
            }
            return flagged
        }
        var all = multiExtras.map { (range: $0, isPrimary: false) }
        all.append((range: selectedRange(), isPrimary: true))
        all.sort { $0.range.location < $1.range.location }
        return all
    }

    /// Clamped and merged selections for the edit math. Un-hooked AppKit
    /// selectors (⌘A, word deletes, …) can move the primary onto an extra or
    /// leave extras past the end after an external edit; spans must be
    /// disjoint and in bounds before they are applied.
    var multiSanitizedSelections: [(range: NSRange, isPrimary: Bool)] {
        multiClampedSelections(multiSelections)
    }

    /// Clamp candidate ranges to the current text, retaining primary status
    /// through the same merge rules as a Multi-Selection edit.
    func multiClampedSelections(_ selections: [(range: NSRange, isPrimary: Bool)]) -> [(range: NSRange, isPrimary: Bool)] {
        let length = (string as NSString).length
        let clamped = selections.map { sel -> (range: NSRange, isPrimary: Bool) in
            let loc = min(max(sel.range.location, 0), length)
            let end = min(max(NSMaxRange(sel.range), loc), length)
            return (NSRange(location: loc, length: end - loc), sel.isPrimary)
        }
        return multiMerge(clamped)
    }

    /// Esc, a plain click, marked text: back to the primary selection alone.
    func multiCollapse() {
        multiBreakTyping()
        multiExtras = []
    }

    func multiBreakTyping() { multiTypingSession = nil }

    /// Sets the full selection list, merging overlaps and touches. The primary
    /// stays in `selectedRange`; a merged selection keeps primary status if
    /// either part had it.
    func multiSetSelections(_ selections: [(range: NSRange, isPrimary: Bool)]) {
        let merged = multiMerge(selections)
        let wasApplying = multiApplying
        multiApplying = true
        if merged.allSatisfy({ $0.range.length > 0 }) {
            multiExtras = []
            setSelectedRanges(merged.map { NSValue(range: $0.range) }, affinity: .downstream, stillSelecting: false)
        } else {
            multiExtras = merged.filter { !$0.isPrimary }.map(\.range)
            let primary = merged.first(where: { $0.isPrimary })?.range ?? merged.last?.range ?? NSRange(location: 0, length: 0)
            setSelectedRange(primary)
        }
        multiApplying = wasApplying
        multiRefreshCarets()
        // The apply suppressed selection notifications; sync the bindings now.
        if !wasApplying {
            editorCoordinator?.textViewDidChangeSelection(Notification(name: NSTextView.didChangeSelectionNotification, object: self))
        }
    }

    /// AppKit takes the primary for several nonempty ranges from the first range
    /// supplied to `setSelectedRanges`. Record whether AppKit owned multiple
    /// ranges so exact native restoration can supply its recorded primary first.
    /// Other snapshots keep their historical primary in `selectedRange`;
    /// `multiExtras` and `drawBackground` support their nonempty spans and empty carets.
    struct MultiSelectionSnapshot {
        var selections: [(range: NSRange, isPrimary: Bool)]
        var affinity: NSSelectionAffinity
        var usesNativeRanges = false

        func mapped(toUTF16Length length: Int) -> Self {
            let clamped = selections.map { selection -> (range: NSRange, isPrimary: Bool) in
                let start = min(max(selection.range.location, 0), length)
                let end = min(max(NSMaxRange(selection.range), start), length)
                return (NSRange(location: start, length: end - start), selection.isPrimary)
            }
            return Self(
                selections: clamped,
                affinity: affinity,
                usesNativeRanges: usesNativeRanges
            )
        }
    }

    var multiSelectionSnapshot: MultiSelectionSnapshot {
        MultiSelectionSnapshot(
            selections: multiSanitizedSelections,
            affinity: selectionAffinity,
            usesNativeRanges: selectedRanges.count > 1
        )
    }

    /// Restore a complete snapshot after a native edit or external replacement.
    /// Preserve UTF-16 offsets where valid, clamp them to the new text, and apply
    /// the established touch/overlap merge. No content-based guessing.
    func multiRestoreSelections(_ snapshot: MultiSelectionSnapshot, skipPrimaryAffinity: Bool = false) {
        let merged = multiClampedSelections(snapshot.selections)
        let primary = merged.first(where: { $0.isPrimary }) ?? merged.last ?? (range: NSRange(location: 0, length: 0), isPrimary: true)
        let wasApplying = multiApplying
        let wasOccurrenceApplying = occurrenceApplying
        multiApplying = true
        // Atomic snapshot restoration is not a user selection outside the
        // occurrence session. Real external edits invalidate that session in
        // the coordinator after restoring this snapshot.
        occurrenceApplying = true
        // Genuine native restoration supplies its recorded primary first and
        // keeps other ranges in document order. A primary-plus-extras selection
        // can also become entirely nonempty after wrapping; keep its historical
        // primary rather than falsifying native ownership.
        if snapshot.usesNativeRanges && merged.allSatisfy({ $0.range.length > 0 }) {
            var nativeOrdered = merged
            if let primaryIndex = nativeOrdered.firstIndex(where: { $0.isPrimary }) {
                let recordedPrimary = nativeOrdered.remove(at: primaryIndex)
                nativeOrdered.insert(recordedPrimary, at: 0)
            }
            setSelectedRanges(nativeOrdered.map { NSValue(range: $0.range) }, affinity: snapshot.affinity, stillSelecting: false)
            multiExtras = []
        } else if skipPrimaryAffinity {
            // Selection-only backtick moves must leave an empty AppKit caret's
            // native affinity alone rather than re-asserting a stale value.
            setSelectedRange(primary.range)
            multiExtras = merged.filter { !$0.isPrimary }.map(\.range)
        } else {
            setSelectedRange(primary.range, affinity: snapshot.affinity, stillSelecting: false)
            multiExtras = merged.filter { !$0.isPrimary }.map(\.range)
        }
        occurrenceApplying = wasOccurrenceApplying
        multiApplying = wasApplying
        multiRefreshCarets()
        if !wasApplying {
            editorCoordinator?.textViewDidChangeSelection(Notification(name: NSTextView.didChangeSelectionNotification, object: self))
        }
    }

    /// External document replacement entry point used by NativeEditorView.
    /// Native edits call the general snapshot restorer directly.
    func multiRestoreAfterExternalReplacement(_ snapshot: MultiSelectionSnapshot) {
        multiRestoreSelections(snapshot)
    }

    private func multiMerge(_ selections: [(range: NSRange, isPrimary: Bool)]) -> [(range: NSRange, isPrimary: Bool)] {
        let sorted = selections.sorted { $0.range.location < $1.range.location }
        var result: [(range: NSRange, isPrimary: Bool)] = []
        for sel in sorted {
            if let last = result.last, sel.range.location <= NSMaxRange(last.range) {
                let upper = max(NSMaxRange(last.range), NSMaxRange(sel.range))
                result[result.count - 1] = (
                    NSRange(location: last.range.location, length: upper - last.range.location),
                    last.isPrimary || sel.isPrimary
                )
            } else {
                result.append(sel)
            }
        }
        return result
    }

    // MARK: One combined edit, one undo step

    struct MultiSpan {
        var range: NSRange
        var replacement: String
    }

    /// Maps an old-text offset into the new text after `spans`: shifts by the
    /// length deltas of the spans that end at or before it; an offset inside a
    /// replaced span lands at that span's new end.
    func multiOffsetInNewText(_ offset: Int, spans: [MultiSpan]) -> Int {
        var delta = 0
        for span in spans.sorted(by: { $0.range.location < $1.range.location }) {
            let length = (span.replacement as NSString).length
            if NSMaxRange(span.range) <= offset {
                delta += length - span.range.length
            } else if span.range.location < offset {
                return span.range.location + delta + length
            } else {
                break
            }
        }
        return offset + delta
    }

    /// Applies N spans against the old text as one change, bottom-up so earlier
    /// offsets stay valid, and registers one inverse edit so undo restores the
    /// text **and every selection**. AppKit's own text undo is skipped, as in
    /// `apply(_:)`. `coalesce` leaves the undo group open for typing runs.
    /// `redo` is the exact output of the edit registered by an inverse. Keeping
    /// it separate from the current caret makes an intervening closer skip a
    /// selection-only move, not an accidental rewrite of the recorded redo.
    /// The result reports an actual text application, not merely delegate acceptance.
    @discardableResult
    func multiApply(
        _ spans: [MultiSpan],
        after: [(range: NSRange, isPrimary: Bool)],
        undoable: Bool = true,
        coalesce: Bool = false,
        skipPrimaryAffinity: Bool = false,
        usesNativeRanges: Bool? = nil,
        redo: MultiSelectionSnapshot? = nil,
        afterSnapshot: MultiSelectionSnapshot? = nil
    ) -> Bool {
        let before = multiSelectionSnapshot
        let destination = afterSnapshot ?? MultiSelectionSnapshot(
            selections: after, affinity: before.affinity, usesNativeRanges: usesNativeRanges ?? before.usesNativeRanges
        )
        // Empty deletions in TextEdit are selection markers, not text changes.
        // Do not call shouldChangeText/didChangeText or register an undo step.
        guard !spans.allSatisfy({ $0.range.length == 0 && $0.replacement.isEmpty }) else {
            multiRestoreSelections(destination, skipPrimaryAffinity: true)
            return false
        }
        // AppKit adjusts the selection inside shouldChangeText/didChangeText;
        // those internal sets must not break the typing session.
        multiApplying = true
        defer {
            multiApplying = false
            // The apply suppressed selection notifications; sync the bindings.
            editorCoordinator?.textViewDidChangeSelection(Notification(name: NSTextView.didChangeSelectionNotification, object: self))
        }
        // Bottom-up so earlier offsets stay valid; at equal locations (inverse
        // inserts), the later span goes first so text lands in document order.
        let ordered = spans.enumerated()
            .sorted { ($0.element.range.location, $0.offset) > ($1.element.range.location, $1.offset) }
            .map(\.element)
        let ns = string as NSString
        if !coalesce { breakUndoCoalescing() }
        let allowedUndo = allowsUndo
        allowsUndo = false
        editorCoordinator?.multiSuppressAppKitUndo = true
        // Per-span single-range changes, bottom-up; AppKit's undo is withheld
        // for the whole window (it registers a phantom step otherwise).
        var changed = false
        var applied: [(span: MultiSpan, removed: String)] = []
        let attributes = editorCoordinator?.baseAttributes ?? typingAttributes
        // Preflight every span before any storage mutation. Evaluate all
        // decisions eagerly: one refusal declines the whole combined edit.
        let accepted = ordered.map {
            shouldChangeText(in: $0.range, replacementString: $0.replacement)
        }.allSatisfy { $0 }
        for span in ordered where accepted {
            let old = ns.substring(with: span.range)
            textStorage?.replaceCharacters(in: span.range, with: NSAttributedString(string: span.replacement, attributes: attributes))
            applied.append((span, old))
            changed = true
        }
        if changed { didChangeText() }
        // Acceptance, rather than a textual difference, determines the edit.
        // A refused combined edit must not even move the caret. A
        // Source-identical accepted replacement still has exact selection history.
        // Only this direct invocation may leave a moved caret's affinity to
        // AppKit. An inverse receives its default false and restores the exact
        // recorded snapshot rather than inheriting the originating flag.
        multiRestoreSelections(changed ? destination : before, skipPrimaryAffinity: skipPrimaryAffinity)
        if !coalesce { breakUndoCoalescing() }
        editorCoordinator?.multiSuppressAppKitUndo = false
        allowsUndo = allowedUndo
        guard changed, allowedUndo, undoable else { return changed }
        // The inverse spans live in the NEW text: walk ascending, shifting by
        // each earlier span's length delta. Only spans that actually applied.
        var delta = 0
        var inverse: [MultiSpan] = []
        for (span, old) in applied.sorted(by: { $0.span.range.location < $1.span.range.location }) {
            let length = (span.replacement as NSString).length
            inverse.append(MultiSpan(range: NSRange(location: span.range.location + delta, length: length), replacement: old))
            delta += length - span.range.length
        }
        // An inverse alternates its two recorded endpoints. In particular,
        // Redo is not a request to Undo back into its own post-edit state.
        // The snapshot also owns primary affinity and AppKit-range provenance;
        // neither may be reconstructed from whichever caret invoked history.
        let undoTarget = redo ?? before
        undoManager?.registerUndo(withTarget: self) {
            $0.multiApply(
                inverse,
                after: undoTarget.selections,
                redo: destination,
                afterSnapshot: undoTarget
            )
        }
        return true
    }

    // MARK: Typing

    /// A run of plain typing at unchanged carets is one undo step, like
    /// AppKit's typing coalescing. The session records what was inserted at
    /// each start caret; its undo deletes the accumulated runs in the final
    /// text and restores the start selections.
    final class MultiTypingSession {
        let start: [(range: NSRange, isPrimary: Bool)]
        var inserted: [String]

        init(start: [(range: NSRange, isPrimary: Bool)]) {
            self.start = start
            inserted = Array(repeating: "", count: start.count)
        }

        /// Where the carets must be now for the run to continue.
        func currentSelections() -> [(range: NSRange, isPrimary: Bool)] {
            var shift = 0
            return start.enumerated().map { index, sel in
                let length = (inserted[index] as NSString).length
                let caret = sel.range.location + shift + length
                shift += length
                return (NSRange(location: caret, length: 0), sel.isPrimary)
            }
        }

        /// Deletes everything the run inserted, in the final text's offsets.
        func inverseSpans() -> [MultiSpan] {
            var shift = 0
            return start.enumerated().map { index, sel in
                let length = (inserted[index] as NSString).length
                defer { shift += length }
                return MultiSpan(range: NSRange(location: sel.range.location + shift, length: length), replacement: "")
            }
        }
    }

    /// Handles an insert at every selection. Returns false to leave the insert
    /// to the existing single-selection path.
    func multiInsertText(_ string: Any, replacementRange: NSRange) -> Bool {
        guard multiActive,
              replacementRange.location == NSNotFound || replacementRange == selectedRange(),
              let text = (string as? String) ?? (string as? NSAttributedString)?.string,
              !text.isEmpty
        else { return false }
        let selections = multiSanitizedSelections
        let spans = selections.map { MultiSpan(range: $0.range, replacement: text) }
        let after = selections.map {
            (NSRange(location: multiOffsetInNewText(NSMaxRange($0.range), spans: spans), length: 0), $0.isPrimary)
        }

        if let session = multiTypingSession,
           session.currentSelections().elementsEqual(selections, by: { $0.range == $1.range && $0.isPrimary == $1.isPrimary }) {
            guard multiApply(spans, after: after, undoable: false, coalesce: true) else { return true }
            for index in session.inserted.indices { session.inserted[index] += text }
            return true
        }
        multiBreakTyping()
        if selections.allSatisfy({ $0.range.length == 0 }) {
            let session = MultiTypingSession(start: selections)
            guard multiApply(spans, after: after, undoable: false, coalesce: true) else { return true }
            session.inserted = Array(repeating: text, count: selections.count)
            undoManager?.registerUndo(withTarget: self) { [session] textView in
                textView.multiBreakTyping()
                let spans = session.inverseSpans()
                // An external edit (autocorrect) may have rewritten the typed
                // text; only undo while every span still holds the run's text.
                let ns = textView.string as NSString
                let intact = zip(spans, session.inserted).allSatisfy { span, inserted in
                    NSMaxRange(span.range) <= ns.length && ns.substring(with: span.range) == inserted
                }
                guard intact else { return }
                textView.multiApply(spans, after: session.start)
            }
            multiTypingSession = session
        } else {
            _ = multiApply(spans, after: after)
        }
        return true
    }

    // MARK: Deleting

    override func deleteBackward(_ sender: Any?) {
        guard multiActive else {
            multiBreakTyping()
            if performBacktick({ MarkdownEditing.deleteBackwardBacktick(in: $0) }) { return }
            super.deleteBackward(sender)
            return
        }
        multiBreakTyping()
        if performBacktick({ MarkdownEditing.deleteBackwardBacktick(in: $0) }) { return }
        let ns = string as NSString
        var spans: [MultiSpan] = []
        var after: [(range: NSRange, isPrimary: Bool)] = []
        for sel in multiSanitizedSelections {
            if sel.range.length > 0 {
                spans.append(MultiSpan(range: sel.range, replacement: ""))
                after.append((NSRange(location: sel.range.location, length: 0), sel.isPrimary))
            } else if sel.range.location > 0 {
                let composed = ns.rangeOfComposedCharacterSequence(at: sel.range.location - 1)
                spans.append(MultiSpan(range: composed, replacement: ""))
                after.append((NSRange(location: composed.location, length: 0), sel.isPrimary))
            } else {
                after.append(sel)
            }
        }
        after = after.map { (NSRange(location: multiOffsetInNewText($0.range.location, spans: spans), length: 0), $0.isPrimary) }
        multiApply(spans, after: after)
    }

    override func deleteForward(_ sender: Any?) {
        guard multiActive else {
            multiBreakTyping()
            super.deleteForward(sender)
            return
        }
        multiBreakTyping()
        let ns = string as NSString
        var spans: [MultiSpan] = []
        var after: [(range: NSRange, isPrimary: Bool)] = []
        for sel in multiSanitizedSelections {
            if sel.range.length > 0 {
                spans.append(MultiSpan(range: sel.range, replacement: ""))
                after.append((NSRange(location: sel.range.location, length: 0), sel.isPrimary))
            } else if sel.range.location < ns.length {
                let composed = ns.rangeOfComposedCharacterSequence(at: sel.range.location)
                spans.append(MultiSpan(range: composed, replacement: ""))
                after.append((NSRange(location: sel.range.location, length: 0), sel.isPrimary))
            } else {
                after.append(sel)
            }
        }
        after = after.map { (NSRange(location: multiOffsetInNewText($0.range.location, spans: spans), length: 0), $0.isPrimary) }
        multiApply(spans, after: after)
    }

    // MARK: Moving

    /// Runs one of AppKit's own move selectors at every selection, so word,
    /// line-end and vertical moves keep AppKit semantics (wrap rows, composed
    /// characters). Selection-change side effects are suppressed while it runs;
    /// the primary is scrolled into view at the end.
    func multiMove(_ move: (Any?) -> Void) -> Bool {
        guard multiActive else { return false }
        multiBreakTyping()
        let selections = multiSanitizedSelections
        var results: [(range: NSRange, isPrimary: Bool)] = []
        multiApplying = true
        for sel in selections {
            setSelectedRange(sel.range)
            move(nil)
            results.append((selectedRange(), sel.isPrimary))
        }
        multiApplying = false
        multiSetSelections(results)
        if let primary = multiSelections.first(where: { $0.isPrimary }) {
            scrollRangeToVisible(primary.range)
        }
        return true
    }

    /// The smart line-start rule (⌘←, #95) at every selection, pure.
    func multiMoveLineStart(extending: Bool) -> Bool {
        guard multiActive else { return false }
        multiBreakTyping()
        let text = string
        let results = multiSanitizedSelections.map { sel -> (range: NSRange, isPrimary: Bool) in
            let target = MarkdownEditing.smartLineStart(caret: sel.range.lowerBound, in: text)
            if extending {
                let anchor = sel.range.upperBound
                return (NSRange(location: min(target, anchor), length: abs(anchor - target)), sel.isPrimary)
            }
            return (NSRange(location: target, length: 0), sel.isPrimary)
        }
        multiSetSelections(results)
        if extending {
            multiApplying = true
            setSelectedRange(selectedRange(), affinity: .upstream, stillSelecting: false)
            multiApplying = false
        }
        if let primary = multiSelections.first(where: { $0.isPrimary }) {
            scrollRangeToVisible(primary.range)
        }
        return true
    }

    override func moveLeft(_ sender: Any?) {
        if !multiMove({ super.moveLeft($0) }) { super.moveLeft(sender) }
    }

    override func moveRight(_ sender: Any?) {
        if !multiMove({ super.moveRight($0) }) { super.moveRight(sender) }
    }

    override func moveLeftAndModifySelection(_ sender: Any?) {
        if !multiMove({ super.moveLeftAndModifySelection($0) }) { super.moveLeftAndModifySelection(sender) }
    }

    override func moveRightAndModifySelection(_ sender: Any?) {
        if !multiMove({ super.moveRightAndModifySelection($0) }) { super.moveRightAndModifySelection(sender) }
    }

    override func moveWordLeft(_ sender: Any?) {
        if !multiMove({ super.moveWordLeft($0) }) { super.moveWordLeft(sender) }
    }

    override func moveWordRight(_ sender: Any?) {
        if !multiMove({ super.moveWordRight($0) }) { super.moveWordRight(sender) }
    }

    override func moveWordLeftAndModifySelection(_ sender: Any?) {
        if !multiMove({ super.moveWordLeftAndModifySelection($0) }) { super.moveWordLeftAndModifySelection(sender) }
    }

    override func moveWordRightAndModifySelection(_ sender: Any?) {
        if !multiMove({ super.moveWordRightAndModifySelection($0) }) { super.moveWordRightAndModifySelection(sender) }
    }

    override func moveUp(_ sender: Any?) {
        if !multiMove({ super.moveUp($0) }) { super.moveUp(sender) }
    }

    override func moveDown(_ sender: Any?) {
        if !multiMove({ super.moveDown($0) }) { super.moveDown(sender) }
    }

    override func moveUpAndModifySelection(_ sender: Any?) {
        if !multiMove({ super.moveUpAndModifySelection($0) }) { super.moveUpAndModifySelection(sender) }
    }

    override func moveDownAndModifySelection(_ sender: Any?) {
        if !multiMove({ super.moveDownAndModifySelection($0) }) { super.moveDownAndModifySelection(sender) }
    }

    override func moveToEndOfLine(_ sender: Any?) {
        if !multiMove({ super.moveToEndOfLine($0) }) { super.moveToEndOfLine(sender) }
    }

    override func moveToEndOfLineAndModifySelection(_ sender: Any?) {
        if !multiMove({ super.moveToEndOfLineAndModifySelection($0) }) { super.moveToEndOfLineAndModifySelection(sender) }
    }

    override func moveToRightEndOfLine(_ sender: Any?) {
        if !multiMove({ super.moveToRightEndOfLine($0) }) { super.moveToRightEndOfLine(sender) }
    }

    override func moveToRightEndOfLineAndModifySelection(_ sender: Any?) {
        if !multiMove({ super.moveToRightEndOfLineAndModifySelection($0) }) { super.moveToRightEndOfLineAndModifySelection(sender) }
    }

    override func moveToBeginningOfDocument(_ sender: Any?) {
        if !multiMove({ super.moveToBeginningOfDocument($0) }) { super.moveToBeginningOfDocument(sender) }
    }

    override func moveToBeginningOfDocumentAndModifySelection(_ sender: Any?) {
        if !multiMove({ super.moveToBeginningOfDocumentAndModifySelection($0) }) { super.moveToBeginningOfDocumentAndModifySelection(sender) }
    }

    override func moveToEndOfDocument(_ sender: Any?) {
        if !multiMove({ super.moveToEndOfDocument($0) }) { super.moveToEndOfDocument(sender) }
    }

    override func moveToEndOfDocumentAndModifySelection(_ sender: Any?) {
        if !multiMove({ super.moveToEndOfDocumentAndModifySelection($0) }) { super.moveToEndOfDocumentAndModifySelection(sender) }
    }

    // MARK: Collapse rules

    /// ⌘A and the word/line deletes are not multi-selection aware in the
    /// spike: collapse to the primary first so no stale extra survives.
    override func selectAll(_ sender: Any?) {
        if multiSelections.count > 1 { multiCollapse() }
        super.selectAll(sender)
    }

    override func deleteWordBackward(_ sender: Any?) {
        if multiSelections.count > 1 { multiCollapse() }
        super.deleteWordBackward(sender)
    }

    override func deleteWordForward(_ sender: Any?) {
        if multiSelections.count > 1 { multiCollapse() }
        super.deleteWordForward(sender)
    }

    override func deleteToBeginningOfLine(_ sender: Any?) {
        if multiSelections.count > 1 { multiCollapse() }
        super.deleteToBeginningOfLine(sender)
    }

    override func deleteToEndOfLine(_ sender: Any?) {
        if multiSelections.count > 1 { multiCollapse() }
        super.deleteToEndOfLine(sender)
    }

    /// IME and dictation: collapse to the primary selection first, then let
    /// AppKit own the marked text.
    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        if multiSelections.count > 1 { multiCollapse() }
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
    }

    // MARK: Drawing

    /// Extra carets as system insertion indicators: blinking stays in sync
    /// with the primary caret at every Zoom level, and they scroll with the
    /// text because they are subviews of the text view.
    func multiRefreshCarets() {
        let carets = multiExtras.filter { $0.length == 0 }
        // Only our own indicators: AppKit may keep its own subviews.
        var reuse = multiIndicators
        var kept: [NSTextInsertionIndicator] = []
        let focused = window?.isKeyWindow == true && window?.firstResponder === self
        for caret in carets {
            guard let rect = multiCaretRect(at: caret.location) else { continue }
            let indicator: NSTextInsertionIndicator
            if let existing = reuse.popLast() {
                indicator = existing
            } else {
                indicator = NSTextInsertionIndicator(frame: .zero)
                addSubview(indicator)
            }
            indicator.frame = NSRect(x: rect.minX, y: rect.minY, width: max(2, rect.width), height: rect.height)
            indicator.color = insertionPointColor
            indicator.displayMode = focused ? .automatic : .hidden
            kept.append(indicator)
        }
        reuse.forEach { $0.removeFromSuperview() }
        multiIndicators = kept
    }

    /// The caret rect in text view coordinates, from TextKit 2 layout.
    func multiCaretRect(at offset: Int) -> NSRect? {
        guard let layoutManager = textLayoutManager,
              let contentManager = layoutManager.textContentManager,
              let location = contentManager.location(layoutManager.documentRange.location, offsetBy: offset)
        else { return nil }
        let range = NSTextRange(location: location)
        var frame: NSRect?
        layoutManager.enumerateTextSegments(in: range, type: .selection, options: []) { _, segmentFrame, _, _ in
            frame = segmentFrame
            return false
        }
        let origin = textContainerOrigin
        if let frame, frame.height > 0 {
            return frame.offsetBy(dx: origin.x, dy: origin.y)
        }
        // End of document or an empty trailing line: the segment has no height;
        // take the line fragment row the location belongs to.
        guard let fragment = layoutManager.textLayoutFragment(for: location) else { return nil }
        let inParagraph = contentManager.offset(from: fragment.rangeInElement.location, to: location)
        var row = fragment.textLineFragments.first?.typographicBounds ?? .zero
        for line in fragment.textLineFragments where line.characterRange.location <= inParagraph {
            row = line.typographicBounds
        }
        let fragmentFrame = fragment.layoutFragmentFrame
        return NSRect(
            x: fragmentFrame.minX + row.minX + origin.x,
            y: fragmentFrame.minY + row.minY + origin.y,
            width: 2,
            height: row.height
        )
    }

    /// Extra selected ranges, painted under the text in `drawBackground`.
    func multiDrawExtraSelections(in rect: NSRect) {
        guard !multiExtras.isEmpty else { return }
        let color = (selectedTextAttributes[.backgroundColor] as? NSColor) ?? .selectedTextBackgroundColor
        color.setFill()
        for sel in multiExtras where sel.length > 0 {
            for selectionRect in multiSelectionRects(for: sel) where selectionRect.intersects(rect) {
                selectionRect.intersection(rect).fill()
            }
        }
    }

    func multiSelectionRects(for range: NSRange) -> [NSRect] {
        guard let layoutManager = textLayoutManager,
              let contentManager = layoutManager.textContentManager,
              let start = contentManager.location(layoutManager.documentRange.location, offsetBy: range.location),
              let end = contentManager.location(start, offsetBy: range.length),
              let textRange = NSTextRange(location: start, end: end)
        else { return [] }
        let origin = textContainerOrigin
        var rects: [NSRect] = []
        layoutManager.enumerateTextSegments(in: textRange, type: .selection, options: []) { _, frame, _, _ in
            rects.append(frame.offsetBy(dx: origin.x, dy: origin.y))
            return true
        }
        return rects
    }

    // MARK: Caret above / below (⌥⌘↑ / ⌥⌘↓)

    /// The shortcuts, matched like the line and occurrence commands.
    static let multiCaretShortcuts: [(key: String, modifiers: NSEvent.ModifierFlags, action: Selector)] = [
        (String(UnicodeScalar(NSUpArrowFunctionKey)!), [.command, .option], #selector(skinnyDipAddCaretAbove(_:))),
        (String(UnicodeScalar(NSDownArrowFunctionKey)!), [.command, .option], #selector(skinnyDipAddCaretBelow(_:))),
    ]

    static func multiCaretCommand(for event: NSEvent) -> Selector? {
        guard event.type == .keyDown, let key = event.charactersIgnoringModifiers else { return nil }
        let flags = event.modifierFlags.intersection([.command, .option, .shift, .control])
        return multiCaretShortcuts.first { $0.key == key && $0.modifiers == flags }?.action
    }

    @objc func skinnyDipAddCaretAbove(_ sender: Any?) { addCaret(vertical: -1) }
    @objc func skinnyDipAddCaretBelow(_ sender: Any?) { addCaret(vertical: 1) }

    /// Adds a caret on the line above/below the primary at the same column,
    /// clamped to that line's length. The new caret becomes primary.
    private func addCaret(vertical: Int) {
        guard !hasMarkedText(), !isWritingToolsActive else { return }
        let primary = selectedRange()
        guard let rect = multiCaretRect(at: primary.location) else { return }
        let point = NSPoint(x: rect.minX, y: rect.midY + CGFloat(vertical) * rect.height)
        let index = characterIndexForInsertion(at: point)
        guard index != NSNotFound else { return }
        occurrenceSessionEndedByExternalSelection()
        var selections = multiSelections.map { (range: $0.range, isPrimary: false) }
        selections.append((NSRange(location: index, length: 0), true))
        multiSetSelections(selections)
        scrollRangeToVisible(NSRange(location: index, length: 0))
    }

    // MARK: ⌥-click adds / removes a caret

    override func mouseDown(with event: NSEvent) {
        multiClickLocation = nil
        if event.modifierFlags.contains(.option) {
            multiClickLocation = convert(event.locationInWindow, from: nil)
            multiClickRangesBefore = selectedRanges.map(\.rangeValue)
        } else if !multiExtras.isEmpty {
            multiCollapse()
        }
        super.mouseDown(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        guard let point = multiClickLocation else { return }
        multiClickLocation = nil
        // A drag made a column selection: keep AppKit's result.
        guard selectedRanges.map(\.rangeValue) == multiClickRangesBefore else { return }
        multiToggleCaret(atViewPoint: point)
    }

    /// ⌥-click on an existing extra caret removes it; elsewhere it adds one.
    /// Split out so tests can drive it without AppKit's modal mouse tracking.
    func multiToggleCaret(atViewPoint point: NSPoint) {
        let index = characterIndexForInsertion(at: point)
        guard index != NSNotFound else { return }
        let caret = NSRange(location: index, length: 0)
        var selections = multiSelections
        if let existing = selections.firstIndex(where: { $0.range == caret && !$0.isPrimary }) {
            selections.remove(at: existing)
        } else if !selections.contains(where: { $0.range == caret }) {
            selections.append((caret, false))
        }
        occurrenceSessionEndedByExternalSelection()
        multiSetSelections(selections)
    }
}
#endif
