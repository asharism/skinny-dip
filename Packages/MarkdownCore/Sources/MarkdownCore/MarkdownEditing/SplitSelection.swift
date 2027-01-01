import Foundation

/// §Split Selection into Lines — one range per source line, not per visual wrap.
extension MarkdownEditing {
    /// Split every nonempty selection at its logical-line intersections. Existing carets keep their
    /// bounds; touching/overlapping results merge with the usual primary-survival rule. The final
    /// fragment of the old primary selection is primary. The result is selection-only: no text span,
    /// no content undo step. Raw bounds are clamped to the UTF-16 source; native callers supply
    /// grapheme-aligned caret bounds.
    public static func splitSelectionIntoLines(_ state: EditorState) -> TextEdit? {
        var fragments: [Range<Int>] = []
        var primaryFragment: Range<Int>?
        let length = state.text.utf16.count

        for (index, selection) in state.selections.enumerated() {
            guard !selection.isEmpty else {
                let offset = snappedCaret(selection.lowerBound, in: state.text)
                fragments.append(offset..<offset)
                if index == state.primaryIndex { primaryFragment = offset..<offset }
                continue
            }
            let lower = min(max(selection.lowerBound, 0), length)
            let upper = min(max(selection.upperBound, lower), length)
            var last = lower..<lower
            let lines = lineRanges(touching: lower..<upper, in: state.text)
            if lines.isEmpty {
                last = lower..<lower
                // An out-of-UTF16-bounds span can clamp to an empty Source. It
                // still represents one location, never an empty selections list.
                fragments.append(lower..<lower)
            }
            for line in lines {
                let start = max(lower, line.content.lowerBound)
                let end = min(upper, line.content.upperBound)
                last = start..<max(start, end)
                fragments.append(last)
            }
            if index == state.primaryIndex {
                primaryFragment = last
            }
        }
        let merged = merged(fragments, primaryIndex: primaryFragment.map { fragments.lastIndex(of: $0)! }
            ?? fragments.count - 1)
        let next = EditorState(text: state.text, selections: merged.selections, primaryIndex: merged.primaryIndex)
        guard next.selections != state.selections || next.primaryIndex != state.primaryIndex else { return nil }
        let spans = next.selections.map { selection in
            TextEdit.Span(range: selection.lowerBound..<selection.lowerBound, replacement: "")
        }
        return TextEdit(spans: spans, selections: next.selections, primaryIndex: next.primaryIndex)
    }

    private static func snappedCaret(_ offset: Int, in text: String) -> Int {
        let ns = text as NSString
        var offset = min(max(offset, 0), ns.length)
        if offset < ns.length {
            let composed = ns.rangeOfComposedCharacterSequence(at: offset)
            if composed.location < offset, offset < NSMaxRange(composed) { offset = composed.location }
        }
        return offset
    }
}
