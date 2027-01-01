import Foundation
import Markdown

/// The Editor's native-Markdown outline. Titles are display text, not a rewrite
/// of Markdown Source: navigation offsets come from the same parsed AST.
public struct DocumentOutline: Equatable, Sendable {
    public struct Heading: Equatable, Hashable, Identifiable, Sendable {
        /// Source-order identity, stable only for this outline snapshot.
        public let id: Int
        public let title: String
        public let level: Int
        /// Strict ancestors, from the document's outermost heading to its parent.
        public let hierarchy: [String]
        /// A caret boundary in Markdown Source, not an HTML or UTF-8 position.
        public let utf16Offset: Int
        /// Length of the complete source heading, including its Markdown syntax.
        public let utf16Length: Int
        public let sourceLine: Int  // 1-based

        public var headingRange: NSRange {
            NSRange(location: utf16Offset, length: utf16Length)
        }

        public var path: String {
            (hierarchy + [title]).joined(separator: " › ")
        }
    }

    public let headings: [Heading]

    /// Bindings can change while a transient picker is open. Normalize a caret
    /// to the nearest following Character boundary, or the preceding boundary
    /// at the end. Extraction itself always produces a valid boundary.
    public static func normalizedCaret(in source: String, utf16Offset: Int) -> Int {
        let count = source.utf16.count
        let requested = min(max(0, utf16Offset), count)
        for offset in requested...count {
            if UTF16Selection.range(in: source, from: offset, to: offset) != nil { return offset }
        }
        for offset in (0...requested).reversed() {
            if UTF16Selection.range(in: source, from: offset, to: offset) != nil { return offset }
        }
        return 0
    }

    public init(markdown: String) {
        var visitor = Visitor(source: markdown)
        visitor.visit(Document(parsing: markdown, options: .disableSmartOpts))
        headings = visitor.result
    }

    public static func outline(of markdown: String) -> DocumentOutline {
        DocumentOutline(markdown: markdown)
    }
}

private struct Visitor: MarkupVisitor {
    let source: String
    let lineStarts: [String.Index]
    var result: [DocumentOutline.Heading] = []
    var ancestors: [(level: Int, title: String)] = []

    init(source: String) {
        self.source = source
        var starts = [source.startIndex]
        var index = source.startIndex
        while index < source.endIndex {
            let next = source.index(after: index)
            if source[index].isNewline { starts.append(next) }
            index = next
        }
        lineStarts = starts
    }

    private func utf16Offset(of location: SourceLocation) -> Int? {
        guard lineStarts.indices.contains(location.line - 1),
              let lineStart = lineStarts[location.line - 1].samePosition(in: source.utf8),
              let utf8Index = source.utf8.index(lineStart, offsetBy: location.column - 1, limitedBy: source.utf8.endIndex),
              let utf16Index = String.Index(utf8Index, within: source.utf16),
              String.Index(utf16Index, within: source) != nil
        else { return nil }
        return source.utf16.distance(from: source.utf16.startIndex, to: utf16Index)
    }

    mutating func defaultVisit(_ markup: any Markup) {
        for child in markup.children { visit(child) }
    }

    mutating func visitHeading(_ heading: Markdown.Heading) {
        guard let range = heading.range,
              let boundary = utf16Offset(of: range.lowerBound)
        else { return }

        while ancestors.last?.level ?? 0 >= heading.level {
            ancestors.removeLast()
        }
        let end = utf16Offset(of: range.upperBound) ?? boundary
        let title = heading.children.map(inlineText).joined()
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        result.append(DocumentOutline.Heading(
            id: result.count,
            title: title,
            level: heading.level,
            hierarchy: ancestors.map(\.title),
            utf16Offset: boundary,
            utf16Length: max(0, end - boundary),
            sourceLine: range.lowerBound.line
        ))
        ancestors.append((heading.level, title))
        for child in heading.children { visit(child) }
    }

    private func inlineText(_ markup: any Markup) -> String {
        switch markup {
        case let text as Markdown.Text: return text.string
        case let code as Markdown.InlineCode: return code.code
        case is Markdown.SoftBreak, is Markdown.LineBreak: return " "
        case is Markdown.InlineHTML, is Markdown.HTMLBlock: return ""
        default: return markup.children.map(inlineText).joined()
        }
    }
}
