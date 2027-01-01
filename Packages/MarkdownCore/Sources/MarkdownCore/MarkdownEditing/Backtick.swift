import Foundation
import Markdown

/// Parsed Markdown raw-code source ranges in the UTF-16 coordinate system used
/// by the editor. Parsing is shared by every caret in one native input event.
public struct MarkdownRawCode: Sendable {
    let inline: [Range<Int>]
    let blocks: [Range<Int>]

    public init(_ source: String) {
        guard !source.isEmpty else {
            inline = []
            blocks = []
            return
        }
        var walker = RawCodeWalker(map: SourceMap(source))
        walker.visit(Document(parsing: source, options: .disableSmartOpts))
        inline = walker.inline
        blocks = walker.blocks
    }
}

private struct RawCodeWalker: MarkupWalker {
    let map: SourceMap
    var inline: [Range<Int>] = []
    var blocks: [Range<Int>] = []

    mutating func visitInlineCode(_ code: InlineCode) {
        guard let range = bounds(code) else { return }
        inline.append(range)
    }

    mutating func visitCodeBlock(_ block: CodeBlock) {
        guard var range = bounds(block) else { return }
        // A block's AST range can include its final line break. The following
        // caret is outside the block, not an empty line of raw source.
        while range.upperBound > range.lowerBound,
              let byte = map.byte(at: range.upperBound - 1), byte == 0x0A || byte == 0x0D {
            range = range.lowerBound..<(range.upperBound - 1)
        }
        blocks.append(range)
    }

    private func bounds(_ markup: some Markup) -> Range<Int>? {
        guard let sourceRange = markup.range else { return nil }
        let lower = map.offset(sourceRange.lowerBound)
        let upper = map.offset(sourceRange.upperBound)
        guard upper > lower, let whole = map.nsRange(lower, upper) else { return nil }
        return whole.location..<NSMaxRange(whole)
    }
}

extension MarkdownEditing {
    /// The Markdown package's backtick typing bindings from Sublime Text 4.
    /// `nil` deliberately leaves literal text insertion to the native editor.
    /// The official `\w` boundary is implemented conservatively as ASCII
    /// `[A-Za-z0-9_]`: non-ASCII scalars (including `é`) are not word bytes.
    public static func typeBacktick(
        _ state: EditorState,
        rawCode suppliedRawCode: MarkdownRawCode? = nil
    ) -> TextEdit? {
        let rawCode = suppliedRawCode ?? MarkdownRawCode(state.text)
        let selection = state.selection
        guard selection.lowerBound >= 0, selection.upperBound <= state.text.utf16.count else { return nil }

        if !selection.isEmpty {
            // The official selection binding wraps, never toggles or normalizes;
            // its scope exclusions keep existing inline code and code fences raw.
            guard !rawCode.intersects(selection) else { return nil }
            let selected = (state.text as NSString).substring(with: NSRange(selection))
            return TextEdit(
                range: selection,
                replacement: "`\(selected)`",
                selection: (selection.lowerBound + 1)..<(selection.upperBound + 1)
            )
        }

        let caret = selection.lowerBound
        let source = state.text as NSString
        guard !rawCode.containsCaret(caret) else {
            // Inside markup.raw, an immediately following backtick is stepped
            // over rather than inserted (the official move_right binding).
            if rawCode.containsInlineCaret(caret), isBacktick(source, at: caret) {
                return TextEdit(range: caret..<caret, replacement: "", selection: (caret + 1)..<(caret + 1))
            }
            return nil
        }
        guard isPairBoundary(source, at: caret) else { return nil }
        return TextEdit(
            range: caret..<caret,
            replacement: "``",
            selection: (caret + 1)..<(caret + 1)
        )
    }

    /// The Delete Left Right macro applies only to an empty raw-code pair.
    /// cmark does not expose the adjacent pair made by `typeBacktick` as an
    /// InlineCode node, so the native editor supplies that exact pair's caret.
    /// Any other caller, including an ordinary manually typed "``", declines.
    public static func deleteBackwardBacktick(
        _ state: EditorState,
        rawCode suppliedRawCode: MarkdownRawCode? = nil,
        pairedCaret: Bool
    ) -> TextEdit? {
        guard pairedCaret, state.selection.isEmpty else { return nil }
        let caret = state.selection.lowerBound
        let rawCode = suppliedRawCode ?? MarkdownRawCode(state.text)
        let source = state.text as NSString
        guard caret > 0, caret < source.length,
              !rawCode.containsBlockCaret(caret),
              isBacktick(source, at: caret - 1), isBacktick(source, at: caret)
        else { return nil }

        // Delete Left Right: one pure two-character replacement covers both
        // selectors, so the native inverse restores text and selection as one.
        return TextEdit(
            range: (caret - 1)..<(caret + 1),
            replacement: "",
            selection: (caret - 1)..<(caret - 1)
        )
    }

    public static func typeBacktick(in state: EditorState) -> TextEdit? {
        combine({ typeBacktick($0) }, in: state)
    }

    private static func isPairBoundary(_ source: NSString, at caret: Int) -> Bool {
        if caret > 0 {
            let previous = source.character(at: caret - 1)
            if previous == 0x60 || isASCIIAlphanumericOrUnderscore(previous) { return false }
        }
        guard caret < source.length else { return true }
        switch source.character(at: caret) {
        case 0x09, 0x20, 0x29, 0x5D, 0x7D, 0x2E, 0x2C: return true
        default: return false
        }
    }

    private static func isASCIIAlphanumericOrUnderscore(_ character: unichar) -> Bool {
        switch character {
        case 0x30...0x39, 0x41...0x5A, 0x61...0x7A, 0x5F: return true
        default: return false
        }
    }

    private static func isBacktick(_ source: NSString, at offset: Int) -> Bool {
        offset >= 0 && offset < source.length && source.character(at: offset) == 0x60
    }
}

private extension MarkdownRawCode {
    func intersects(_ selection: Range<Int>) -> Bool {
        (inline + blocks).contains { raw in
            selection.lowerBound < raw.upperBound && raw.lowerBound < selection.upperBound
        }
    }

    func containsCaret(_ caret: Int) -> Bool {
        (inline + blocks).contains { raw in raw.lowerBound < caret && caret < raw.upperBound }
    }

    func containsBlockCaret(_ caret: Int) -> Bool {
        blocks.contains { raw in raw.lowerBound < caret && caret < raw.upperBound }
    }

    func containsInlineCaret(_ caret: Int) -> Bool {
        inline.contains { raw in raw.lowerBound < caret && caret < raw.upperBound }
    }
}
