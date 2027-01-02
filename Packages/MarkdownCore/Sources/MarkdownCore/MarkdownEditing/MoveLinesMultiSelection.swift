import Foundation

/// Multi-Selection Move Lines maps each original range through the same
/// transformation as a single-caret move, then applies the usual merge rule.
extension MarkdownEditing {
    /// Moves each touched contiguous run once, preserving every selection and
    /// the original primary as one combined, length-preserving edit.
    public static func combineMoveLines(up: Bool, in state: EditorState) -> TextEdit? {
        guard state.selections.count > 1 else { return moveLines(state, up: up) }
        let runs = touchedLineRuns(in: state)

        var owners: [Int: Int] = [:]
        for (index, run) in runs.enumerated() {
            for line in run { owners[line.start] = index }
        }
        var indices = Array(repeating: [Int](), count: runs.count)
        for index in state.selections.indices {
            guard let line = lineRanges(touching: state.selections[index], in: state.text).first,
                  let owner = owners[line.start]
            else { return nil }
            indices[owner].append(index)
        }

        var spans: [TextEdit.Span] = []
        var selections = state.selections
        for (index, run) in runs.enumerated() {
            var lines = run
            // EOF's empty pseudo-line has no content to move. It still owns
            // its caret in this run's mapping, while the real line's trailing
            // terminator stays a trailing terminator. `lineMove` retains the
            // decline when this pseudo-line is the entire run.
            let includesFinalPseudoLine: Bool
            if run.count > 1, let last = run.last, last.content.isEmpty, last.terminator == .none {
                lines.removeLast()
                includesFinalPseudoLine = true
            } else {
                includesFinalPseudoLine = false
            }
            let original = indices[index]
            guard !original.isEmpty, let move = lineMove(lines, up: up, text: state.text) else { return nil }
            spans.append(TextEdit.Span(range: move.range, replacement: move.replacement))
            for selection in original {
                let range = state.selections[selection]
                func map(_ offset: Int) -> Int {
                    includesFinalPseudoLine && offset == state.text.utf16.count
                        ? move.range.lowerBound + move.replacement.utf16.count
                        : move.map(offset)
                }
                selections[selection] = map(range.lowerBound)..<map(range.upperBound)
            }
        }
        for (a, b) in zip(spans, spans.dropFirst()) where a.range.upperBound > b.range.lowerBound {
            return nil
        }
        let merge = merged(selections, primaryIndex: state.primaryIndex)
        return TextEdit(spans: spans, selections: merge.selections, primaryIndex: merge.primaryIndex)
    }
}
