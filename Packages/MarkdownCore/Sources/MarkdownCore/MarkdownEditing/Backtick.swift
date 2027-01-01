import Foundation
import Markdown

/// Parsed Markdown raw-code source ranges in the editor's UTF-16 coordinates.
/// One native input event constructs this once for all of its selections.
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
        guard let range = sourceRange(code) else { return }
        inline.append(range)
    }

    mutating func visitCodeBlock(_ block: CodeBlock) {
        guard let range = sourceRange(block, includeIndentation: true) else { return }
        // A block's AST range can include its final line break. The following
        // caret is outside the block, not in an empty line of raw source.
        var upper = range.upperBound
        while upper > range.lowerBound,
              let byte = map.byte(at: upper - 1), byte == 0x0A || byte == 0x0D {
            upper -= 1
        }
        blocks.append(range.lowerBound..<upper)
    }

    private func sourceRange(_ markup: some Markup, includeIndentation: Bool = false) -> Range<Int>? {
        guard let sourceRange = markup.range else { return nil }
        let lower = map.offset(sourceRange.lowerBound)
        let upper = map.offset(sourceRange.upperBound)
        guard upper > lower, let whole = map.nsRange(lower, upper) else { return nil }
        let start = includeIndentation ? map.lineStart(of: lower) : whole.location
        return start..<NSMaxRange(whole)
    }
}
extension MarkdownEditing {
    /// One selection's backtick behavior, decided against the same source snapshot.
    /// `nil` means AppKit's ordinary literal insertion. It does not decline a
    /// whole multi-selection when another caret has a Markdown-aware edit.
    public static func typeBacktick(
        _ state: EditorState,
        rawCode suppliedRawCode: MarkdownRawCode? = nil
    ) -> TextEdit? {
        let source = state.text as NSString
        let rawCode = suppliedRawCode ?? MarkdownRawCode(state.text)
        let selection = state.selection
        guard isInBounds(selection, source: source) else { return nil }

        if !selection.isEmpty {
            // Wrap the literal UTF-16 slice, rather than running it through the
            // bold/italic toggle command or otherwise normalizing its Markdown.
            guard !rawCode.intersects(selection) else { return nil }
            return TextEdit(
                range: selection,
                replacement: "`\(source.substring(with: NSRange(selection)))`",
                selection: (selection.lowerBound + 1)..<(selection.upperBound + 1)
            )
        }

        let caret = selection.lowerBound
        if rawCode.containsCaret(caret) {
            // The AST's boundaries, rather than the adjacent character alone,
            // distinguish an acquired inline-code closer from a code fence.
            if rawCode.isInlineClosingDelimiter(caret, source: source) {
                return .select((caret + 1)..<(caret + 1))
            }
            return nil
        }
        // The immediate empty pair can skip its closer without an InlineCode
        // AST node. Other unmatched source takes the literal-input path.
        if !rawCode.intersectsBlock(caret), rawCode.isExactEmptyPair(caret, source: source) {
            return .select((caret + 1)..<(caret + 1))
        }
        // Official Markdown/Default.sublime-keymap: preceding [^\w`] and
        // following (?:\t| |\)|\]|\}|\.|,|$). Confined to an ASCII \w
        // interpretation, hence é/é + combining mark are non-word boundaries.
        guard isPairBoundary(source, at: caret) else { return nil }
        return TextEdit(
            range: caret..<caret,
            replacement: "``",
            selection: (caret + 1)..<(caret + 1)
        )
    }

    /// The whole native input transaction: parse source and inspect every
    /// selected range BEFORE editing. Literal insertions for carets without a
    /// special edit are combined with the special edits, not filtered out.
    public static func typeBacktick(in state: EditorState) -> TextEdit? {
        let rawCode = MarkdownRawCode(state.text)
        let source = state.text as NSString
        var special = false
        let combined = combine({ selection in
            guard let edit = typeBacktick(selection, rawCode: rawCode) else {
                let range = selection.selection
                guard isInBounds(range, source: source) else { return nil }
                return TextEdit(
                    range: range,
                    replacement: "`",
                    selection: (range.lowerBound + 1)..<(range.lowerBound + 1)
                )
            }
            special = true
            return edit
        }, in: state)
        return special ? combined : nil
    }

    /// Delete Left Right applies at a parsed inline raw.begin. The isolated
    /// two-tick source left by empty pairing is the explicit non-AST exception.
    public static func deleteBackwardBacktick(
        _ state: EditorState,
        rawCode suppliedRawCode: MarkdownRawCode? = nil
    ) -> TextEdit? {
        let source = state.text as NSString
        let caret = state.selection.lowerBound
        guard state.selection.isEmpty,
              isInBounds(state.selection, source: source),
              caret > 0, caret < source.length,
              source.character(at: caret - 1) == 0x60,
              source.character(at: caret) == 0x60
        else { return nil }
        let start = caret - 1
        let rawCode = suppliedRawCode ?? MarkdownRawCode(state.text)
        // No history or approximate raw-scope scan: recognize a parsed
        // raw.begin, or an isolated `` whose exact keymap boundaries persist.
        guard !rawCode.intersectsBlock(caret),
              rawCode.isInlineOpeningDelimiter(at: start) ||
                (!rawCode.containsCaret(caret) && rawCode.isExactEmptyPair(caret, source: source))
        else { return nil }
        return TextEdit(range: start..<(caret + 1), replacement: "", selection: start..<start)
    }

    /// One parsed raw-code context shared by every Backspace decision.
    public static func deleteBackwardBacktick(in state: EditorState) -> TextEdit? {
        let rawCode = MarkdownRawCode(state.text)
        return combine({ deleteBackwardBacktick($0, rawCode: rawCode) }, in: state)
    }

    fileprivate static func isInBounds(_ range: Range<Int>, source: NSString) -> Bool {
        range.lowerBound >= 0 && range.upperBound >= range.lowerBound && range.upperBound <= source.length
    }

    fileprivate static func isBacktick(_ source: NSString, at offset: Int) -> Bool {
        offset >= 0 && offset < source.length && source.character(at: offset) == 0x60
    }

    private static func isPairBoundary(_ source: NSString, at caret: Int) -> Bool {
        hasPairPredecessor(source, at: caret) && hasPairSuccessor(source, at: caret)
    }

    fileprivate static func hasPairPredecessor(_ source: NSString, at caret: Int) -> Bool {
        guard caret > 0 else { return true }
        let previous = source.character(at: caret - 1)
        return previous != 0x60 && !isASCIIWord(previous)
    }

    fileprivate static func hasPairSuccessor(_ source: NSString, at caret: Int) -> Bool {
        guard caret < source.length else { return true }
        switch source.character(at: caret) {
        case 0x09, 0x20, 0x29, 0x5D, 0x7D, 0x2E, 0x2C: return true
        default: return false
        }
    }

    private static func isASCIIWord(_ character: unichar) -> Bool {
        switch character {
        case 0x30...0x39, 0x41...0x5A, 0x61...0x7A, 0x5F: return true
        default: return false
        }
    }
}

private extension MarkdownRawCode {
    func intersects(_ selection: Range<Int>) -> Bool {
        (inline + blocks).contains {
            selection.lowerBound < $0.upperBound && $0.lowerBound < selection.upperBound
        }
    }

    func containsCaret(_ caret: Int) -> Bool {
        inline.contains { $0.contains(caret) }
    }

    func intersectsBlock(_ caret: Int) -> Bool {
        blocks.contains { $0.lowerBound < caret && caret < $0.upperBound }
    }

    func isInlineOpeningDelimiter(at offset: Int) -> Bool {
        inline.contains { $0.lowerBound == offset }
    }

    func isExactEmptyPair(_ caret: Int, source: NSString) -> Bool {
        MarkdownEditing.isBacktick(source, at: caret - 1) && MarkdownEditing.isBacktick(source, at: caret) &&
            !MarkdownEditing.isBacktick(source, at: caret - 2) && MarkdownEditing.hasPairPredecessor(source, at: caret - 1) &&
            !MarkdownEditing.isBacktick(source, at: caret + 1) && MarkdownEditing.hasPairSuccessor(source, at: caret + 1)
    }

    func isInlineClosingDelimiter(_ caret: Int, source: NSString) -> Bool {
        inline.contains { range in
            guard range.lowerBound < caret && caret < range.upperBound,
                  source.character(at: caret) == 0x60,
                  let closer = backtickRunLength(endingAt: range.upperBound, source: source),
                  closer == backtickRunLength(startingAt: range.lowerBound, source: source)
            else { return false }
            return caret >= range.upperBound - closer
        }
    }

    private func backtickRunLength(startingAt offset: Int, source: NSString) -> Int {
        var end = offset
        while end < source.length && source.character(at: end) == 0x60 { end += 1 }
        return end - offset
    }

    private func backtickRunLength(endingAt offset: Int, source: NSString) -> Int? {
        var start = offset
        while start > 0 && source.character(at: start - 1) == 0x60 { start -= 1 }
        let length = offset - start
        return length > 0 ? length : nil
    }
}
