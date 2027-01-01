import Foundation

/// Editing Commands across a Multi-Selection (#120): a command runs once per
/// selection (or once on the union of touched lines, for line commands) and
/// the results combine into **one edit, one undo step** whose undo restores
/// every selection. All or nothing: a decline (`nil`) at any selection
/// declines for all, so a command never half-applies.
extension MarkdownEditing {
    /// Per-selection commands (Enter, wrap, ⌘B/⌘I, ⌘K): each selection sees the
    /// same original text with only its own range selected. The edits' spans
    /// must stay disjoint; overlapping results decline for all.
    public static func combine(_ command: (EditorState) -> TextEdit?, in state: EditorState) -> TextEdit? {
        guard state.selections.count > 1 else { return command(state) }
        var spans: [TextEdit.Span] = []
        var selections: [Range<Int>] = []
        var primaryIndex = 0
        var delta = 0
        let order = state.selections.indices.sorted { state.selections[$0].lowerBound < state.selections[$1].lowerBound }
        for index in order {
            let selection = state.selections[index]
            let sub = EditorState(text: state.text, selection: selection)
            guard let edit = command(sub) else { return nil }
            // Spans stay in OLD-text offsets: every edit was computed against
            // the same original text and they are disjoint. Only the resulting
            // selections rebase by the running delta of the earlier edits.
            spans += edit.spans
            let before = selections.count
            for sel in edit.selections {
                selections.append((sel.lowerBound + delta)..<(sel.upperBound + delta))
            }
            if index == state.primaryIndex { primaryIndex = before }
            delta += edit.spans.reduce(0) { $0 + $1.replacement.utf16.count - $1.range.count }
        }
        let sorted = spans.sorted { $0.range.lowerBound < $1.range.lowerBound }
        for (a, b) in zip(sorted, sorted.dropFirst()) where a.range.upperBound >= b.range.lowerBound {
            return nil
        }
        let merge = merged(selections, primaryIndex: primaryIndex)
        return TextEdit(spans: spans, selections: merge.selections, primaryIndex: merge.primaryIndex)
    }

    /// Line commands (⌥↑/⌥↓, ⇧⌥↑/⇧⌥↓, ⇧⌘K, Tab/⇧Tab, ⌘]/⌘[): act on the union of
    /// the lines the selections touch, each line once. Carets follow their
    /// lines when the command moves a contiguous block.
    public static func combineLines(_ command: (EditorState) -> TextEdit?, in state: EditorState) -> TextEdit? {
        guard state.selections.count > 1 else { return command(state) }
        let runs = touchedLineRuns(in: state)
        guard !runs.isEmpty else { return nil }
        let primaryLine = lineRange(containing: state.selections[state.primaryIndex].lowerBound, in: state.text).start
        var spans: [TextEdit.Span] = []
        var selections: [Range<Int>] = []
        var primaryIndex = 0
        var delta = 0
        for run in runs {
            guard let first = run.first, let last = run.last else { continue }
            let union = first.content.lowerBound..<last.content.upperBound
            let sub = EditorState(text: state.text, selection: union)
            guard let edit = command(sub) else { return nil }
            spans += edit.spans
            let before = selections.count
            for sel in edit.selections {
                selections.append((sel.lowerBound + delta)..<(sel.upperBound + delta))
            }
            if first.start <= primaryLine, primaryLine <= last.content.upperBound { primaryIndex = before }
            delta += edit.spans.reduce(0) { $0 + $1.replacement.utf16.count - $1.range.count }
        }
        let sorted = spans.sorted { $0.range.lowerBound < $1.range.lowerBound }
        for (a, b) in zip(sorted, sorted.dropFirst()) where a.range.upperBound >= b.range.lowerBound {
            return nil
        }
        let merge = merged(selections, primaryIndex: primaryIndex)
        return TextEdit(spans: spans, selections: merge.selections, primaryIndex: merge.primaryIndex)
    }

    /// Contiguous runs of the union of touched lines. The shared construction
    /// lets line commands apply once per run without changing Combine's generic
    /// selection or primary-index behavior.
    static func touchedLineRuns(in state: EditorState) -> [[LineRange]] {
        let touched = state.selections.flatMap { lineRanges(touching: $0, in: state.text) }
        let unique = Dictionary(grouping: touched, by: { $0.start }).values.compactMap { $0.first }
            .sorted { $0.start < $1.start }
        var runs: [[LineRange]] = []
        for line in unique {
            if var last = runs.last, let previous = last.last, previous.full.upperBound == line.start {
                last.append(line)
                runs[runs.count - 1] = last
            } else {
                runs.append([line])
            }
        }
        return runs
    }
}
