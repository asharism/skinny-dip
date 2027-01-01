import Foundation

/// Multi-Selection Move Lines maps each original range through the same
/// transformation as a single-caret move, then applies the usual merge rule.
extension MarkdownEditing {
    /// Moves each touched contiguous run once, preserving every selection and
    /// the original primary as one combined, length-preserving edit.
    public static func combineMoveLines(up: Bool, in state: EditorState) -> TextEdit? {
        guard state.selections.count > 1 else { return moveLines(state, up: up) }
        let touched = state.selections.flatMap { lineRanges(touching: $0, in: state.text) }
        let unique = Dictionary(grouping: touched, by: { $0.start }).values.compactMap { $0.first }
            .sorted { $0.start < $1.start }
        guard !unique.isEmpty else { return nil }
        var runs: [[LineRange]] = []
        for line in unique {
            if var last = runs.last, let previous = last.last, previous.full.upperBound == line.start {
                last.append(line)
                runs[runs.count - 1] = last
            } else {
                runs.append([line])
            }
        }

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
            let original = indices[index]
            guard !original.isEmpty, let move = lineMove(run, up: up, text: state.text) else { return nil }
            spans.append(TextEdit.Span(range: move.range, replacement: move.replacement))
            for selection in original {
                let range = state.selections[selection]
                selections[selection] = move.map(range.lowerBound)..<move.map(range.upperBound)
            }
        }
        let sorted = spans.sorted { $0.range.lowerBound < $1.range.lowerBound }
        for (a, b) in zip(sorted, sorted.dropFirst()) where a.range.upperBound > b.range.lowerBound {
            return nil
        }
        let merge = merged(selections, primaryIndex: state.primaryIndex)
        return TextEdit(spans: spans, selections: merge.selections, primaryIndex: merge.primaryIndex)
    }
}
