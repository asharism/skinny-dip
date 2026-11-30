#if os(macOS)
import AppKit
import MarkdownCore

/// Spike #115: can the native editor own a Multi-Selection with empty carets?
///
/// AppKit drops zero-length ranges from `selectedRanges`, so the extra
/// selections live in `spikeExtras` and the **primary** stays in
/// `selectedRange`: spell check, Writing Tools and accessibility keep seeing a
/// normal single selection. Extra carets are `NSTextInsertionIndicator`
/// subviews (the system caret view, so blinking stays in sync); extra selected
/// ranges are painted in `drawBackground`. Typing, deleting and moving are
/// intercepted and applied as one combined edit with one undo step, the
/// ADR-0012 minimal-edit rule generalized to N spans.
///
/// This is throwaway spike code: #116 builds the pure model, #119 ships the
/// feature. Selectors already overridden elsewhere (`insertText`, the smart
/// line-start moves) hook in from their existing overrides.
extension NativeEditorTextView {
    // MARK: State

    /// True when our extra selections are live. AppKit still sees exactly one
    /// selection; marked text and Writing Tools collapse to it first.
    var spikeActive: Bool {
        !spikeExtras.isEmpty && selectedRanges.count == 1 && !hasMarkedText() && !isWritingToolsActive
    }

    /// Every selection in document order, flagging the primary.
    var spikeSelections: [(range: NSRange, isPrimary: Bool)] {
        var all = spikeExtras.map { (range: $0, isPrimary: false) }
        all.append((range: selectedRange(), isPrimary: true))
        all.sort { $0.range.location < $1.range.location }
        return all
    }

    /// Clamped and merged selections for the edit math. Un-hooked AppKit
    /// selectors (⌘A, word deletes, …) can move the primary onto an extra or
    /// leave extras past the end after an external edit; spans must be
    /// disjoint and in bounds before they are applied.
    var spikeSanitizedSelections: [(range: NSRange, isPrimary: Bool)] {
        let length = (string as NSString).length
        let clamped = spikeSelections.map { sel -> (range: NSRange, isPrimary: Bool) in
            let loc = min(max(sel.range.location, 0), length)
            let end = min(max(NSMaxRange(sel.range), loc), length)
            return (NSRange(location: loc, length: end - loc), sel.isPrimary)
        }
        return spikeMerge(clamped)
    }

    /// Esc, a plain click, marked text: back to the primary selection alone.
    func spikeCollapse() {
        spikeBreakTyping()
        spikeExtras = []
    }

    func spikeBreakTyping() { spikeTypingSession = nil }

    /// Sets the full selection list, merging overlaps and touches. The primary
    /// stays in `selectedRange`; a merged selection keeps primary status if
    /// either part had it.
    func spikeSetSelections(_ selections: [(range: NSRange, isPrimary: Bool)]) {
        let merged = spikeMerge(selections)
        let wasApplying = spikeApplying
        spikeApplying = true
        spikeExtras = merged.filter { !$0.isPrimary }.map(\.range)
        let primary = merged.first(where: { $0.isPrimary })?.range ?? merged.last?.range ?? NSRange(location: 0, length: 0)
        setSelectedRange(primary)
        spikeApplying = wasApplying
        spikeRefreshCarets()
        // The apply suppressed selection notifications; sync the bindings now.
        if !wasApplying {
            editorCoordinator?.textViewDidChangeSelection(Notification(name: NSTextView.didChangeSelectionNotification, object: self))
        }
    }

    private func spikeMerge(_ selections: [(range: NSRange, isPrimary: Bool)]) -> [(range: NSRange, isPrimary: Bool)] {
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

    struct SpikeSpan {
        var range: NSRange
        var replacement: String
    }

    /// Maps an old-text offset into the new text after `spans`: shifts by the
    /// length deltas of the spans that end at or before it; an offset inside a
    /// replaced span lands at that span's new end.
    func spikeOffsetInNewText(_ offset: Int, spans: [SpikeSpan]) -> Int {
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
    func spikeApply(
        _ spans: [SpikeSpan],
        after: [(range: NSRange, isPrimary: Bool)],
        undoable: Bool = true,
        coalesce: Bool = false
    ) {
        let before = spikeSelections
        // AppKit adjusts the selection inside shouldChangeText/didChangeText;
        // those internal sets must not break the typing session.
        spikeApplying = true
        defer {
            spikeApplying = false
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
        editorCoordinator?.spikeSuppressAppKitUndo = true
        // Per-span single-range changes, bottom-up; AppKit's undo is withheld
        // for the whole window (it registers a phantom step otherwise).
        var changed = false
        var applied: [(span: SpikeSpan, removed: String)] = []
        let attributes = editorCoordinator?.baseAttributes ?? typingAttributes
        for span in ordered {
            guard shouldChangeText(in: span.range, replacementString: span.replacement) else { continue }
            let old = ns.substring(with: span.range)
            textStorage?.replaceCharacters(in: span.range, with: NSAttributedString(string: span.replacement, attributes: attributes))
            applied.append((span, old))
            changed = true
        }
        if changed { didChangeText() }
        spikeSetSelections(after)
        if !coalesce { breakUndoCoalescing() }
        editorCoordinator?.spikeSuppressAppKitUndo = false
        allowsUndo = allowedUndo
        guard changed, allowedUndo, undoable else { return }
        // The inverse spans live in the NEW text: walk ascending, shifting by
        // each earlier span's length delta. Only spans that actually applied.
        var delta = 0
        var inverse: [SpikeSpan] = []
        for (span, old) in applied.sorted(by: { $0.span.range.location < $1.span.range.location }) {
            let length = (span.replacement as NSString).length
            inverse.append(SpikeSpan(range: NSRange(location: span.range.location + delta, length: length), replacement: old))
            delta += length - span.range.length
        }
        undoManager?.registerUndo(withTarget: self) { $0.spikeApply(inverse, after: before) }
    }

    // MARK: Typing

    /// A run of plain typing at unchanged carets is one undo step, like
    /// AppKit's typing coalescing. The session records what was inserted at
    /// each start caret; its undo deletes the accumulated runs in the final
    /// text and restores the start selections.
    final class SpikeTypingSession {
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
        func inverseSpans() -> [SpikeSpan] {
            var shift = 0
            return start.enumerated().map { index, sel in
                let length = (inserted[index] as NSString).length
                defer { shift += length }
                return SpikeSpan(range: NSRange(location: sel.range.location + shift, length: length), replacement: "")
            }
        }
    }

    /// Handles an insert at every selection. Returns false to leave the insert
    /// to the existing single-selection path.
    func spikeInsertText(_ string: Any, replacementRange: NSRange) -> Bool {
        guard spikeActive,
              replacementRange.location == NSNotFound || replacementRange == selectedRange(),
              let text = (string as? String) ?? (string as? NSAttributedString)?.string,
              !text.isEmpty
        else { return false }
        let selections = spikeSanitizedSelections
        let spans = selections.map { SpikeSpan(range: $0.range, replacement: text) }
        let after = selections.map {
            (NSRange(location: spikeOffsetInNewText(NSMaxRange($0.range), spans: spans), length: 0), $0.isPrimary)
        }

        if let session = spikeTypingSession,
           session.currentSelections().elementsEqual(selections, by: { $0.range == $1.range && $0.isPrimary == $1.isPrimary }) {
            spikeApply(spans, after: after, undoable: false, coalesce: true)
            for index in session.inserted.indices { session.inserted[index] += text }
            return true
        }
        spikeBreakTyping()
        if selections.allSatisfy({ $0.range.length == 0 }) {
            let session = SpikeTypingSession(start: selections)
            session.inserted = Array(repeating: text, count: selections.count)
            spikeApply(spans, after: after, undoable: false, coalesce: true)
            undoManager?.registerUndo(withTarget: self) { [session] textView in
                textView.spikeBreakTyping()
                let spans = session.inverseSpans()
                // An external edit (autocorrect) may have rewritten the typed
                // text; only undo while every span still holds the run's text.
                let ns = textView.string as NSString
                let intact = zip(spans, session.inserted).allSatisfy { span, inserted in
                    NSMaxRange(span.range) <= ns.length && ns.substring(with: span.range) == inserted
                }
                guard intact else { return }
                textView.spikeApply(spans, after: session.start)
            }
            spikeTypingSession = session
        } else {
            spikeApply(spans, after: after)
        }
        return true
    }

    // MARK: Deleting

    override func deleteBackward(_ sender: Any?) {
        guard spikeActive else {
            spikeBreakTyping()
            super.deleteBackward(sender)
            return
        }
        spikeBreakTyping()
        let ns = string as NSString
        var spans: [SpikeSpan] = []
        var after: [(range: NSRange, isPrimary: Bool)] = []
        for sel in spikeSanitizedSelections {
            if sel.range.length > 0 {
                spans.append(SpikeSpan(range: sel.range, replacement: ""))
                after.append((NSRange(location: sel.range.location, length: 0), sel.isPrimary))
            } else if sel.range.location > 0 {
                let composed = ns.rangeOfComposedCharacterSequence(at: sel.range.location - 1)
                spans.append(SpikeSpan(range: composed, replacement: ""))
                after.append((NSRange(location: composed.location, length: 0), sel.isPrimary))
            } else {
                after.append(sel)
            }
        }
        after = after.map { (NSRange(location: spikeOffsetInNewText($0.range.location, spans: spans), length: 0), $0.isPrimary) }
        spikeApply(spans, after: after)
    }

    override func deleteForward(_ sender: Any?) {
        guard spikeActive else {
            spikeBreakTyping()
            super.deleteForward(sender)
            return
        }
        spikeBreakTyping()
        let ns = string as NSString
        var spans: [SpikeSpan] = []
        var after: [(range: NSRange, isPrimary: Bool)] = []
        for sel in spikeSanitizedSelections {
            if sel.range.length > 0 {
                spans.append(SpikeSpan(range: sel.range, replacement: ""))
                after.append((NSRange(location: sel.range.location, length: 0), sel.isPrimary))
            } else if sel.range.location < ns.length {
                let composed = ns.rangeOfComposedCharacterSequence(at: sel.range.location)
                spans.append(SpikeSpan(range: composed, replacement: ""))
                after.append((NSRange(location: sel.range.location, length: 0), sel.isPrimary))
            } else {
                after.append(sel)
            }
        }
        after = after.map { (NSRange(location: spikeOffsetInNewText($0.range.location, spans: spans), length: 0), $0.isPrimary) }
        spikeApply(spans, after: after)
    }

    // MARK: Moving

    /// Runs one of AppKit's own move selectors at every selection, so word,
    /// line-end and vertical moves keep AppKit semantics (wrap rows, composed
    /// characters). Selection-change side effects are suppressed while it runs;
    /// the primary is scrolled into view at the end.
    func spikeMove(_ move: (Any?) -> Void) -> Bool {
        guard spikeActive else { return false }
        spikeBreakTyping()
        let selections = spikeSanitizedSelections
        var results: [(range: NSRange, isPrimary: Bool)] = []
        spikeApplying = true
        for sel in selections {
            setSelectedRange(sel.range)
            move(nil)
            results.append((selectedRange(), sel.isPrimary))
        }
        spikeApplying = false
        spikeSetSelections(results)
        if let primary = spikeSelections.first(where: { $0.isPrimary }) {
            scrollRangeToVisible(primary.range)
        }
        return true
    }

    /// The smart line-start rule (⌘←, #95) at every selection, pure.
    func spikeMoveLineStart(extending: Bool) -> Bool {
        guard spikeActive else { return false }
        spikeBreakTyping()
        let text = string
        let results = spikeSanitizedSelections.map { sel -> (range: NSRange, isPrimary: Bool) in
            let target = MarkdownEditing.smartLineStart(caret: sel.range.lowerBound, in: text)
            if extending {
                let anchor = sel.range.upperBound
                return (NSRange(location: min(target, anchor), length: abs(anchor - target)), sel.isPrimary)
            }
            return (NSRange(location: target, length: 0), sel.isPrimary)
        }
        spikeSetSelections(results)
        if extending {
            spikeApplying = true
            setSelectedRange(selectedRange(), affinity: .upstream, stillSelecting: false)
            spikeApplying = false
        }
        if let primary = spikeSelections.first(where: { $0.isPrimary }) {
            scrollRangeToVisible(primary.range)
        }
        return true
    }

    override func moveLeft(_ sender: Any?) {
        if !spikeMove({ super.moveLeft($0) }) { super.moveLeft(sender) }
    }

    override func moveRight(_ sender: Any?) {
        if !spikeMove({ super.moveRight($0) }) { super.moveRight(sender) }
    }

    override func moveLeftAndModifySelection(_ sender: Any?) {
        if !spikeMove({ super.moveLeftAndModifySelection($0) }) { super.moveLeftAndModifySelection(sender) }
    }

    override func moveRightAndModifySelection(_ sender: Any?) {
        if !spikeMove({ super.moveRightAndModifySelection($0) }) { super.moveRightAndModifySelection(sender) }
    }

    override func moveWordLeft(_ sender: Any?) {
        if !spikeMove({ super.moveWordLeft($0) }) { super.moveWordLeft(sender) }
    }

    override func moveWordRight(_ sender: Any?) {
        if !spikeMove({ super.moveWordRight($0) }) { super.moveWordRight(sender) }
    }

    override func moveWordLeftAndModifySelection(_ sender: Any?) {
        if !spikeMove({ super.moveWordLeftAndModifySelection($0) }) { super.moveWordLeftAndModifySelection(sender) }
    }

    override func moveWordRightAndModifySelection(_ sender: Any?) {
        if !spikeMove({ super.moveWordRightAndModifySelection($0) }) { super.moveWordRightAndModifySelection(sender) }
    }

    override func moveUp(_ sender: Any?) {
        if !spikeMove({ super.moveUp($0) }) { super.moveUp(sender) }
    }

    override func moveDown(_ sender: Any?) {
        if !spikeMove({ super.moveDown($0) }) { super.moveDown(sender) }
    }

    override func moveUpAndModifySelection(_ sender: Any?) {
        if !spikeMove({ super.moveUpAndModifySelection($0) }) { super.moveUpAndModifySelection(sender) }
    }

    override func moveDownAndModifySelection(_ sender: Any?) {
        if !spikeMove({ super.moveDownAndModifySelection($0) }) { super.moveDownAndModifySelection(sender) }
    }

    override func moveToEndOfLine(_ sender: Any?) {
        if !spikeMove({ super.moveToEndOfLine($0) }) { super.moveToEndOfLine(sender) }
    }

    override func moveToEndOfLineAndModifySelection(_ sender: Any?) {
        if !spikeMove({ super.moveToEndOfLineAndModifySelection($0) }) { super.moveToEndOfLineAndModifySelection(sender) }
    }

    override func moveToRightEndOfLine(_ sender: Any?) {
        if !spikeMove({ super.moveToRightEndOfLine($0) }) { super.moveToRightEndOfLine(sender) }
    }

    override func moveToRightEndOfLineAndModifySelection(_ sender: Any?) {
        if !spikeMove({ super.moveToRightEndOfLineAndModifySelection($0) }) { super.moveToRightEndOfLineAndModifySelection(sender) }
    }

    override func moveToBeginningOfDocument(_ sender: Any?) {
        if !spikeMove({ super.moveToBeginningOfDocument($0) }) { super.moveToBeginningOfDocument(sender) }
    }

    override func moveToBeginningOfDocumentAndModifySelection(_ sender: Any?) {
        if !spikeMove({ super.moveToBeginningOfDocumentAndModifySelection($0) }) { super.moveToBeginningOfDocumentAndModifySelection(sender) }
    }

    override func moveToEndOfDocument(_ sender: Any?) {
        if !spikeMove({ super.moveToEndOfDocument($0) }) { super.moveToEndOfDocument(sender) }
    }

    override func moveToEndOfDocumentAndModifySelection(_ sender: Any?) {
        if !spikeMove({ super.moveToEndOfDocumentAndModifySelection($0) }) { super.moveToEndOfDocumentAndModifySelection(sender) }
    }

    // MARK: Collapse rules

    /// ⌘A and the word/line deletes are not multi-selection aware in the
    /// spike: collapse to the primary first so no stale extra survives.
    override func selectAll(_ sender: Any?) {
        if !spikeExtras.isEmpty { spikeCollapse() }
        super.selectAll(sender)
    }

    override func deleteWordBackward(_ sender: Any?) {
        if !spikeExtras.isEmpty { spikeCollapse() }
        super.deleteWordBackward(sender)
    }

    override func deleteWordForward(_ sender: Any?) {
        if !spikeExtras.isEmpty { spikeCollapse() }
        super.deleteWordForward(sender)
    }

    override func deleteToBeginningOfLine(_ sender: Any?) {
        if !spikeExtras.isEmpty { spikeCollapse() }
        super.deleteToBeginningOfLine(sender)
    }

    override func deleteToEndOfLine(_ sender: Any?) {
        if !spikeExtras.isEmpty { spikeCollapse() }
        super.deleteToEndOfLine(sender)
    }

    override func cancelOperation(_ sender: Any?) {
        guard !spikeExtras.isEmpty else {
            super.cancelOperation(sender)
            return
        }
        spikeCollapse()
    }

    /// IME and dictation: collapse to the primary selection first, then let
    /// AppKit own the marked text.
    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        if !spikeExtras.isEmpty { spikeCollapse() }
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
    }

    /// A plain click collapses; ⌥-drag keeps AppKit's column selection.
    override func mouseDown(with event: NSEvent) {
        if !spikeExtras.isEmpty, !event.modifierFlags.contains(.option) { spikeCollapse() }
        super.mouseDown(with: event)
    }

    override func setSelectedRange(_ charRange: NSRange, affinity: NSSelectionAffinity, stillSelecting: Bool) {
        if !spikeApplying { spikeBreakTyping() }
        super.setSelectedRange(charRange, affinity: affinity, stillSelecting: stillSelecting)
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        if !spikeApplying {
            spikeBreakTyping()
            // AppKit owning several ranges (⌥-drag, find's Select All): our
            // extras step aside.
            if ranges.count != 1 { spikeExtras = [] }
        }
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
    }

    // MARK: Drawing

    /// Extra carets as system insertion indicators: blinking stays in sync
    /// with the primary caret at every Zoom level, and they scroll with the
    /// text because they are subviews of the text view.
    func spikeRefreshCarets() {
        let carets = spikeExtras.filter { $0.length == 0 }
        // Only our own indicators: AppKit may keep its own subviews.
        var reuse = spikeIndicators
        var kept: [NSTextInsertionIndicator] = []
        let focused = window?.isKeyWindow == true && window?.firstResponder === self
        for caret in carets {
            guard let rect = spikeCaretRect(at: caret.location) else { continue }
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
        spikeIndicators = kept
    }

    /// The caret rect in text view coordinates, from TextKit 2 layout.
    func spikeCaretRect(at offset: Int) -> NSRect? {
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
    func spikeDrawExtraSelections(in rect: NSRect) {
        guard !spikeExtras.isEmpty else { return }
        let color = (selectedTextAttributes[.backgroundColor] as? NSColor) ?? .selectedTextBackgroundColor
        color.setFill()
        for sel in spikeExtras where sel.length > 0 {
            for selectionRect in spikeSelectionRects(for: sel) where selectionRect.intersects(rect) {
                selectionRect.intersection(rect).fill()
            }
        }
    }

    func spikeSelectionRects(for range: NSRange) -> [NSRect] {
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
}
#endif