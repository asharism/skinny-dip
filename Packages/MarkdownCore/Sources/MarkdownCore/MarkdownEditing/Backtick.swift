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
        guard let range = utf16Range(for: code) else { return }
        inline.append(range)
    }

    mutating func visitCodeBlock(_ block: CodeBlock) {
        guard var sourceRange = sourceUTF8Range(for: block, includeIndentation: true) else { return }
        // A block's AST range can include its final line break. Trim it while
        // still in cmark's UTF-8 coordinates, never with a UTF-16 offset.
        var upper = sourceRange.upperBound
        while upper > sourceRange.lowerBound,
              let byte = map.byte(at: upper - 1), byte == 0x0A || byte == 0x0D {
            upper -= 1
        }
        sourceRange = sourceRange.lowerBound..<upper
        guard let range = utf16Range(for: sourceRange) else { return }
        blocks.append(range)
    }

    private func sourceUTF8Range(for markup: some Markup, includeIndentation: Bool = false) -> Range<Int>? {
        guard let sourceRange = markup.range else { return nil }
        let lower = map.offset(sourceRange.lowerBound)
        let upper = map.offset(sourceRange.upperBound)
        let start = includeIndentation ? map.lineStart(of: lower) : lower
        guard upper > start else { return nil }
        return start..<upper
    }

    private func utf16Range(for markup: some Markup) -> Range<Int>? {
        guard let sourceRange = sourceUTF8Range(for: markup) else { return nil }
        return utf16Range(for: sourceRange)
    }

    private func utf16Range(for sourceRange: Range<Int>) -> Range<Int>? {
        guard let whole = map.nsRange(sourceRange.lowerBound, sourceRange.upperBound) else { return nil }
        return whole.location..<NSMaxRange(whole)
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
            // AST code ranges trim trailing newlines, but an unclosed fence
            // owns the rest of the document, including that newline.
            guard !rawCode.intersects(selection),
                  !MarkdownEditing.isInsideFencedCode(line: selection.lowerBound, in: state.text) else { return nil }
            let start = selection.lowerBound + 1
            return TextEdit(
                spans: [
                    TextEdit.Span(range: selection.lowerBound..<selection.lowerBound, replacement: "`"),
                    TextEdit.Span(range: selection.upperBound..<selection.upperBound, replacement: "`"),
                ],
                selections: [start..<(start + selection.count)],
                primaryIndex: 0
            )
        }

        let caret = selection.lowerBound
        if rawCode.containsCaret(caret) {
            // Build 4215's inline binding: markup.raw, excluding code fences
            // and meta.code-fence, plus following_text ^`. It is not limited
            // to the matching raw.end; body and delimiter runs move too.
            if MarkdownEditing.isBacktick(source, at: caret) {
                return .select((caret + 1)..<(caret + 1))
            }
            return nil
        }
        // The separate outside-raw binding needs only ` before and after.
        // No pairing boundary applies. Fences remain excluded above and here.
        if !rawCode.isBlockCaret(caret, source: state.text),
           MarkdownEditing.isBacktick(source, at: caret - 1),
           MarkdownEditing.isBacktick(source, at: caret) {
            return .select((caret + 1)..<(caret + 1))
        }
        // Official Markdown/Default.sublime-keymap: preceding [^\w`] and
        // following (?:\t| |\)|\]|\}|\.|,|$). Confined to an ASCII \w
        // interpretation, hence é/é + combining mark are non-word boundaries.
        guard !rawCode.isBlockCaret(caret, source: state.text), isPairBoundary(source, at: caret) else { return nil }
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
        let combined = combineBacktick({ selection in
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
        }, in: state, rawCode: rawCode)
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
        guard !rawCode.isBlockCaret(caret, source: state.text),
              rawCode.isInlineOpeningDelimiter(at: start, source: source) ||
                (!rawCode.containsCaret(caret) && rawCode.isExactEmptyPair(caret, source: source))
        else { return nil }
        return TextEdit(range: start..<(caret + 1), replacement: "", selection: start..<start)
    }

    /// One parsed raw-code context shared by every Backspace decision. A
    /// literal range is the same composed-character deletion AppKit would make.
    /// When no range needs paired deletion, decline so native Backspace owns
    /// the whole event instead of manufacturing another undo path.
    public static func deleteBackwardBacktick(in state: EditorState) -> TextEdit? {
        let rawCode = MarkdownRawCode(state.text)
        let source = state.text as NSString
        var special = false
        let combined = combine({ selection in
            if let edit = deleteBackwardBacktick(selection, rawCode: rawCode) {
                special = true
                return edit
            }
            let range = selection.selection
            guard isInBounds(range, source: source) else { return nil }
            if !range.isEmpty {
                return TextEdit(range: range, replacement: "", selection: range.lowerBound..<range.lowerBound)
            }
            let caret = range.lowerBound
            guard caret > 0 else { return .select(caret..<caret) }
            let deleted = source.rangeOfComposedCharacterSequence(at: caret - 1)
            let start = deleted.location
            return TextEdit(range: start..<NSMaxRange(deleted), replacement: "", selection: start..<start)
        }, in: state)
        return special ? combined : nil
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

    func isBlockCaret(_ caret: Int, source: String) -> Bool {
        // A parsed block omits some source-only blank lines. In particular,
        // an unclosed fence's trailing newline can put the caret just beyond
        // the block range. Reuse the editor's established fence-line policy;
        // inline editable raw scope and indented code remain parser-derived.
        intersectsBlock(caret) || MarkdownEditing.isInsideFencedCode(line: caret, in: source)
    }

    func isInlineOpeningDelimiter(at offset: Int, source: NSString) -> Bool {
        inline.contains { range in
            guard range.contains(offset) else { return false }
            let opening = backtickRunLength(startingAt: range.lowerBound, source: source)
            // The grammar captures (`+) as one raw.begin. Any scalar in that
            // run receives the macro; body and closing ticks do not.
            return offset < range.lowerBound + opening
        }
    }

    func isExactEmptyPair(_ caret: Int, source: NSString) -> Bool {
        MarkdownEditing.isBacktick(source, at: caret - 1) && MarkdownEditing.isBacktick(source, at: caret) &&
            !MarkdownEditing.isBacktick(source, at: caret - 2) && MarkdownEditing.hasPairPredecessor(source, at: caret - 1) &&
            !MarkdownEditing.isBacktick(source, at: caret + 1) && MarkdownEditing.hasPairSuccessor(source, at: caret + 1)
    }

    private func backtickRunLength(startingAt offset: Int, source: NSString) -> Int {
        var end = offset
        while end < source.length && source.character(at: end) == 0x60 { end += 1 }
        return end - offset
    }
}
