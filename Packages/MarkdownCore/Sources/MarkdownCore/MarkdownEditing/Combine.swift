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
        combine(command, in: state, rawCode: nil)
    }

    /// Whole-input Backtick typing lets a genuine zero-width skip advance
    /// beside a literal insertion. Any other span overlap keeps the ordinary
    /// all-or-nothing decline.
    static func combineBacktick(
        _ command: (EditorState) -> TextEdit?, in state: EditorState, rawCode: MarkdownRawCode
    ) -> TextEdit? {
        combine(command, in: state, rawCode: rawCode)
    }

    private static func combine(
        _ command: (EditorState) -> TextEdit?, in state: EditorState,
        rawCode: MarkdownRawCode?
    ) -> TextEdit? {
        guard state.selections.count > 1 else { return command(state) }
        var spans: [TextEdit.Span] = []
        var backtickSkips: Set<Int> = []
        var selections: [Range<Int>] = []
        var primaryIndex = 0
        var delta = 0
        let order = state.selections.indices.sorted { state.selections[$0].lowerBound < state.selections[$1].lowerBound }
        for index in order {
            let selection = state.selections[index]
            let sub = EditorState(text: state.text, selection: selection)
            guard let edit = command(sub) else { return nil }
            if let rawCode, selection.isEmpty,
               let skip = typeBacktick(sub, rawCode: rawCode), skip.isSelectionOnly,
               edit == skip {
                // Only the actual Backtick decision, using the supplied
                // one-pass raw snapshot, can establish a skip marker.
                // A generic selection-only command cannot opt into this rule.
                backtickSkips.insert(spans.count)
            }
            spans += edit.spans
            let before = selections.count
            for sel in edit.selections {
                selections.append((sel.lowerBound + delta)..<(sel.upperBound + delta))
            }
            if index == state.primaryIndex { primaryIndex = before }
            delta += edit.spans.reduce(0) { $0 + $1.replacement.utf16.count - $1.range.count }
        }
        var changes = spans
        if !backtickSkips.isEmpty {
            let skipRanges = backtickSkips.map { spans[$0].range }
            let duplicateClosers = Set(skipRanges).count != skipRanges.count
            let source = state.text as NSString
            changes = spans.enumerated().filter { offset, marker in
                guard backtickSkips.contains(offset), !duplicateClosers else { return true }
                let literalCarets = spans.enumerated().filter { candidate, literal in
                    guard candidate != offset, literal.replacement == "`",
                          literal.range.lowerBound == marker.range.lowerBound ||
                            literal.range.lowerBound == marker.range.lowerBound - 1
                    else { return false }
                    // A raw selection containing one literal tick produces a
                    // real, unchanged nonempty replacement. It collides with
                    // the adjacent closer marker too, but is never discarded:
                    // unlike the marker it retains its exact inverse and
                    // native delegate proposal. Changed text remains an
                    // ordinary overlapping write and declines below.
                    return literal.range.isEmpty ||
                        source.substring(with: NSRange(literal.range)) == literal.replacement
                }
                // A closer's zero-width marker has no delta, so the literal
                // collision cannot displace it. Other earlier writes still
                // rebase both destinations normally below. Ambiguous or
                // duplicated closers keep the original strict decline.
                return literalCarets.count != 1
            }.map(\.element)
        }
        let sorted = changes.sorted { $0.range.lowerBound < $1.range.lowerBound }
        for (a, b) in zip(sorted, sorted.dropFirst()) {
            guard a.range.upperBound < b.range.lowerBound else { return nil }
        }
        let merge = merged(selections, primaryIndex: primaryIndex)
        return TextEdit(spans: changes, selections: merge.selections, primaryIndex: merge.primaryIndex)
    }

    /// Line commands (⌥↑/⌥↓, ⇧⌥↑/⇧⌥↓, ⇧⌘K, Tab/⇧Tab, ⌘]/⌘[): act on the union of
    /// the lines the selections touch, each line once. Carets follow their
    /// lines when the command moves a contiguous block.
    public static func combineLines(_ command: (EditorState) -> TextEdit?, in state: EditorState) -> TextEdit? {
        guard state.selections.count > 1 else { return command(state) }
        let touched = state.selections.flatMap { lineRanges(touching: $0, in: state.text) }
        let unique = Dictionary(grouping: touched, by: { $0.start }).values.compactMap { $0.first }
            .sorted { $0.start < $1.start }
        guard !unique.isEmpty else { return nil }
        // Contiguous runs of touched lines: a line command acts on each run
        // once, and never on an untouched line between two runs.
        var runs: [[LineRange]] = []
        for line in unique {
            if var last = runs.last, let prev = last.last, prev.full.upperBound == line.start {
                last.append(line)
                runs[runs.count - 1] = last
            } else {
                runs.append([line])
            }
        }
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
}
