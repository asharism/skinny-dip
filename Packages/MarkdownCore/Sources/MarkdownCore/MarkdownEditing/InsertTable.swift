import Foundation
import Markdown

extension MarkdownEditing {
    /// Format ▸ Insert Table: a fixed two-column, two-body-row Editing Command.
    public static func insertTable(_ state: EditorState) -> TextEdit? {
        guard state.selections.count == 1, state.selection.isEmpty else { return nil }
        let range = MarkdownEditing.lineRange(containing: state.selection.lowerBound, in: state.text)
        guard range.content.isEmpty else { return nil }
        guard TableInsertionGuard.allows(state.text, caret: state.selection.lowerBound) else { return nil }

        let ending = MarkdownEditing.lineEnding(near: state.selection.lowerBound, in: state.text)
        let table = ["| Header 1 | Header 2 |", "| --- | --- |", "|  |  |", "|  |  |"]
            .joined(separator: ending)
        let header = state.selection.lowerBound + 2
        return TextEdit(range: state.selection, replacement: table,
                        selection: header..<(header + "Header 1".utf16.count))
    }
}

private struct TableInsertionGuard: MarkupWalker {
    let caret: Int
    let map: SourceMap
    let fenceOpenedAbove: Bool
    var allowed = true

    static func allows(_ source: String, caret: Int) -> Bool {
        let fenceOpenedAbove = MarkdownEditing.isInsideFencedCode(line: caret, in: source)
        var walker = TableInsertionGuard(caret: caret, map: SourceMap(source), fenceOpenedAbove: fenceOpenedAbove)
        walker.visit(Document(parsing: source, options: .disableSmartOpts))
        return walker.allowed
    }

    mutating func defaultVisit(_ markup: Markup) {
        if markup is CodeBlock || markup is InlineCode || markup is Markdown.Table,
           map.containsUTF16Offset(caret, in: markup, includingEnd: true) || (markup is CodeBlock && fenceOpenedAbove) {
            allowed = false
            return
        }
        // A list/quote's cmark range may end at the next line's column one.
        // That boundary is not a marked/indented empty line: its line-prefix
        // check above has already rejected `- `, `1. ` and `>` containers.
        if markup is ListItem || markup is BlockQuote,
           map.containsUTF16Offset(caret, in: markup) {
            allowed = false
            return
        }
        descendInto(markup)
    }
}
