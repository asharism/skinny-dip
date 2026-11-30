import Foundation

/// Multi-Selection (#116): typing, deleting and moving act on every selection
/// as one edit with one undo step. Selections that overlap or touch merge
/// after every change; a merged selection keeps primary status if either part
/// had it. All offsets are UTF-16, as `NSTextView` reports.
extension MarkdownEditing {
    /// The directions a move applies to every selection. Up/down are logical
    /// lines here; the view layer maps visual (soft-wrapped) rows.
    public enum MoveDirection: Equatable, Sendable {
        case left, right, wordLeft, wordRight, lineStart, lineEnd, up, down
    }

    /// Merges overlapping or touching selections, in document order. The
    /// primary survives if either merged part had it.
    public static func merged(
        _ selections: [Range<Int>],
        primaryIndex: Int
    ) -> (selections: [Range<Int>], primaryIndex: Int) {
        let ordered = selections.enumerated().sorted { $0.element.lowerBound < $1.element.lowerBound }
        var result: [(range: Range<Int>, isPrimary: Bool)] = []
        for (index, range) in ordered {
            let isPrimary = index == primaryIndex
            if let last = result.last, range.lowerBound <= last.range.upperBound {
                let upper = max(last.range.upperBound, range.upperBound)
                result[result.count - 1] = (last.range.lowerBound..<upper, last.isPrimary || isPrimary)
            } else {
                result.append((range, isPrimary))
            }
        }
        let newPrimary = result.firstIndex { $0.isPrimary } ?? (result.count - 1)
        return (result.map(\.range), newPrimary)
    }

    /// Maps an old-text offset into the new text after `spans`: shifts by the
    /// length deltas of the spans that end at or before it; an offset inside a
    /// replaced span lands at that span's new end.
    public static func offset(_ offset: Int, after spans: [TextEdit.Span]) -> Int {
        var delta = 0
        for span in spans.sorted(by: { $0.range.lowerBound < $1.range.lowerBound }) {
            let length = span.replacement.utf16.count
            if span.range.upperBound <= offset {
                delta += length - span.range.count
            } else if span.range.lowerBound < offset {
                return span.range.lowerBound + delta + length
            } else {
                break
            }
        }
        return offset + delta
    }

    /// The edit math needs disjoint, in-bounds, grapheme-aligned selections.
    /// Callers may hand us coincident carets (⌥-click on an existing caret) or
    /// a caret inside a composed sequence; merge and snap before editing so
    /// spans never overlap.
    private static func sanitized(_ state: EditorState) -> (selections: [Range<Int>], primaryIndex: Int) {
        let ns = state.text as NSString
        let snapped = state.selections.map { selection -> Range<Int> in
            guard selection.isEmpty else { return selection }
            var loc = min(max(selection.lowerBound, 0), ns.length)
            if loc < ns.length {
                let composed = ns.rangeOfComposedCharacterSequence(at: loc)
                if composed.location < loc, loc < NSMaxRange(composed) { loc = composed.location }
            }
            return loc..<loc
        }
        return merged(snapped, primaryIndex: state.primaryIndex)
    }

    /// Typing or pasted text: replaces every range, inserts at every caret.
    /// Each resulting caret sits at the end of its inserted text.
    public static func type(_ text: String, in state: EditorState) -> TextEdit {
        let input = sanitized(state)
        let spans = input.selections.map { TextEdit.Span(range: $0, replacement: text) }
        let carets = input.selections.map { selection -> Range<Int> in
            let end = offset(selection.upperBound, after: spans)
            return end..<end
        }
        let merge = merged(carets, primaryIndex: input.primaryIndex)
        return TextEdit(spans: spans, selections: merge.selections, primaryIndex: merge.primaryIndex)
    }

    /// Backspace at every selection: deletes the range, or the composed
    /// character sequence before the caret. `nil` when nothing would change.
    public static func deleteBackward(in state: EditorState) -> TextEdit? {
        delete(in: state, forward: false)
    }

    /// Delete-forward at every selection: the range, or the composed character
    /// sequence after the caret. `nil` when nothing would change.
    public static func deleteForward(in state: EditorState) -> TextEdit? {
        delete(in: state, forward: true)
    }

    private static func delete(in state: EditorState, forward: Bool) -> TextEdit? {
        let input = sanitized(state)
        let ns = state.text as NSString
        var spans: [TextEdit.Span] = []
        var carets: [Range<Int>] = []
        for selection in input.selections {
            if !selection.isEmpty {
                spans.append(TextEdit.Span(range: selection, replacement: ""))
                carets.append(selection.lowerBound..<selection.lowerBound)
            } else if forward, selection.lowerBound < ns.length {
                let composed = ns.rangeOfComposedCharacterSequence(at: selection.lowerBound)
                spans.append(TextEdit.Span(range: composed.location..<NSMaxRange(composed), replacement: ""))
                carets.append(selection.lowerBound..<selection.lowerBound)
            } else if !forward, selection.lowerBound > 0 {
                let composed = ns.rangeOfComposedCharacterSequence(at: selection.lowerBound - 1)
                spans.append(TextEdit.Span(range: composed.location..<NSMaxRange(composed), replacement: ""))
                carets.append(composed.location..<composed.location)
            } else {
                carets.append(selection)
            }
        }
        guard !spans.isEmpty else { return nil }
        let shifted = carets.map { caret -> Range<Int> in
            let location = offset(caret.lowerBound, after: spans)
            return location..<location
        }
        let merge = merged(shifted, primaryIndex: input.primaryIndex)
        return TextEdit(spans: spans, selections: merge.selections, primaryIndex: merge.primaryIndex)
    }

    /// A move (char, word, line start/end, logical line up/down) applies to
    /// every selection; `extending` moves the selection's edge instead of
    /// collapsing it. Then the merge rule applies. Selection-only: no undo step.
    public static func move(_ direction: MoveDirection, extending: Bool, in state: EditorState) -> TextEdit {
        let input = sanitized(state)
        let ns = state.text as NSString
        // Known limitation (#119 owns fidelity): no anchor/head memory, so an
        // extend always moves the same edge; the view layer uses AppKit's own
        // per-caret moves, which keep the anchor.
        let moved = input.selections.map { selection -> Range<Int> in
            switch direction {
            case .left, .right:
                let edge = direction == .left ? selection.lowerBound : selection.upperBound
                let target = charTarget(edge, direction: direction, in: ns)
                return extending ? extend(selection, edge: direction == .left ? .lower : .upper, to: target) : target..<target
            case .wordLeft, .wordRight:
                let edge = direction == .wordLeft ? selection.lowerBound : selection.upperBound
                let target = wordTarget(edge, direction: direction, in: state.text)
                return extending ? extend(selection, edge: direction == .wordLeft ? .lower : .upper, to: target) : target..<target
            case .lineStart:
                let target = smartLineStart(caret: selection.lowerBound, in: state.text)
                return extending ? extend(selection, edge: .lower, to: target) : target..<target
            case .lineEnd:
                // Collapse to the selection's end, as a focus-based editor does.
                let edge = selection.upperBound
                let target = lineRange(containing: edge, in: state.text).content.upperBound
                return extending ? extend(selection, edge: .upper, to: target) : target..<target
            case .up, .down:
                let edge = direction == .up ? selection.lowerBound : selection.upperBound
                let target = verticalTarget(edge, direction: direction, in: state.text)
                return extending ? extend(selection, edge: direction == .up ? .lower : .upper, to: target) : target..<target
            }
        }
        let merge = merged(moved, primaryIndex: input.primaryIndex)
        return TextEdit(spans: [], selections: merge.selections, primaryIndex: merge.primaryIndex)
    }

    /// Esc: back to the primary selection alone. Selection-only.
    public static func collapseToPrimary(in state: EditorState) -> TextEdit {
        .select(state.selection)
    }

    // MARK: Move targets

    private enum Edge { case lower, upper }

    private static func extend(_ selection: Range<Int>, edge: Edge, to target: Int) -> Range<Int> {
        switch edge {
        case .lower: return min(target, selection.upperBound)..<max(target, selection.upperBound)
        case .upper: return min(selection.lowerBound, target)..<max(selection.lowerBound, target)
        }
    }

    private static func charTarget(_ offset: Int, direction: MoveDirection, in ns: NSString) -> Int {
        if direction == .left {
            guard offset > 0 else { return 0 }
            return ns.rangeOfComposedCharacterSequence(at: offset - 1).location
        }
        guard offset < ns.length else { return ns.length }
        return NSMaxRange(ns.rangeOfComposedCharacterSequence(at: offset))
    }

    private static func wordTarget(_ offset: Int, direction: MoveDirection, in text: String) -> Int {
        let ns = text as NSString
        var words: [Range<Int>] = []
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: [.byWords, .substringNotRequired]) { _, range, _, _ in
            words.append(range.location..<NSMaxRange(range))
        }
        if direction == .wordLeft {
            return words.last(where: { $0.lowerBound < offset })?.lowerBound ?? 0
        }
        return words.first(where: { $0.upperBound > offset })?.upperBound ?? ns.length
    }

    private static func verticalTarget(_ offset: Int, direction: MoveDirection, in text: String) -> Int {
        let line = lineRange(containing: offset, in: text)
        let column = offset - line.start
        let lines = allLines(in: text)
        guard let index = lines.firstIndex(where: { $0.start == line.start }) else { return offset }
        let next = direction == .up ? index - 1 : index + 1
        guard lines.indices.contains(next) else { return offset }
        let target = lines[next]
        return target.start + min(column, target.content.count)
    }

    private static func allLines(in text: String) -> [LineRange] {
        var lines: [LineRange] = []
        var offset = 0
        while true {
            let line = lineRange(containing: offset, in: text)
            lines.append(line)
            guard line.terminator != .none else { break }
            offset = line.full.upperBound
        }
        return lines
    }
}