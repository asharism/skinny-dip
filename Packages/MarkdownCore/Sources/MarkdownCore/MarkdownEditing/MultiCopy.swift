import Foundation

/// Copy and paste with a Multi-Selection (#121, amends ADR-0011): copy joins
/// the selected ranges with newlines; paste distributes clipboard lines when
/// the counts match.
extension MarkdownEditing {
    /// ⌘C / ⌘X: the non-empty selections in document order, joined with `\n`,
    /// as Markdown plain text. Empty carets contribute nothing.
    public static func joinedCopy(selections: [Range<Int>], in text: String) -> String {
        let ns = text as NSString
        return selections
            .filter { !$0.isEmpty }
            .sorted { $0.lowerBound < $1.lowerBound }
            .map { ns.substring(with: NSRange(location: $0.lowerBound, length: $0.count)) }
            .joined(separator: "\n")
    }

    /// Paste distribution: when the clipboard has exactly as many lines as
    /// there are selections, line *i* goes into selection *i* (document order);
    /// otherwise every selection gets the whole clipboard. A trailing newline
    /// does not add a line.
    public static func pasteParts(_ clipboard: String, count: Int) -> [String] {
        guard count > 0 else { return [] }
        let normalized = clipboard.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var lines = normalized.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }
        if lines.count == count { return lines }
        return Array(repeating: clipboard, count: count)
    }
    /// The original one-based document line for every line of `joinedCopy`.
    /// A nil line is the separator inserted between selections; it is not Source.
    public static func joinedSourceLines(selections: [Range<Int>], in text: String) -> [Int?] {
        let ns = text as NSString
        var lines: [Int?] = []
        var first = true
        for range in selections.filter({ !$0.isEmpty }).sorted(by: { $0.lowerBound < $1.lowerBound }) {
            let firstLine = ns.substring(to: range.lowerBound).reduce(1) { $1.isNewline ? $0 + 1 : $0 }
            let copied = ns.substring(with: NSRange(location: range.lowerBound, length: range.count))
            let copiedLines = copied.split(separator: "\n", omittingEmptySubsequences: false)
            if !first { lines.append(nil) }
            lines.append(contentsOf: copiedLines.indices.map { firstLine + $0 })
            first = false
        }
        return lines
    }
}

extension CopyAsRichText {
    /// Copy as Rich Text / HTML for a Multi-Selection: the joined text renders
    /// as a document of its own, plus the whole document's link reference
    /// definitions so its reference links still resolve (Selection Copy).
    public static func payload(
        forJoined joined: String,
        in source: String,
        options: RenderOptions = .default,
        selections: [Range<Int>]? = nil
    ) -> CopyPayload {
        let output = CopyAsHTML.output(forJoined: joined, in: source, options: options, selections: selections)
        return CopyPayload(
            html: "<html><head><meta charset=\"utf-8\"></head><body>\n\(output.html)\n</body></html>",
            plainText: joined,
            omissions: output.omissions
        )
    }
}

extension CopyAsHTML {
    /// Copy as HTML for a Multi-Selection: the joined text as a document of
    /// its own, plus the whole document's link reference definitions.
    public static func text(
        forJoined joined: String,
        in source: String,
        options: RenderOptions = .default
    ) -> String {
        output(forJoined: joined, in: source, options: options).html
    }

    public static func output(
        forJoined joined: String,
        in source: String,
        options: RenderOptions = .default,
        selections: [Range<Int>]? = nil
    ) -> CopyHTMLOutput {
        var markdown = joined
        if markdown.contains("[") {
            let definitions = linkReferenceDefinitions(in: source)
            if !definitions.isEmpty {
                markdown += "\n\n" + definitions.joined(separator: "\n")
            }
        }
        let output = BareHTML.analyze(markdown, options: options)
        let lines = selections.map { MarkdownEditing.joinedSourceLines(selections: $0, in: source) }
            ?? Array(1...max(1, joined.reduce(1) { $1.isNewline ? $0 + 1 : $0 })).map { Optional($0) }
        return CopyHTMLOutput(
            html: output.html,
            omissions: output.omissions.compactMap { omission in
                guard omission.sourceLine > 0,
                      omission.sourceLine <= lines.count,
                      // An AST construct immediately after an inserted newline
                      // starts on that separator. Its Source line is the first
                      // line of the following selected fragment, never a repeated
                      // preceding line. Appended definitions have no such line.
                      let line = lines[omission.sourceLine - 1]
                        ?? lines[omission.sourceLine...].compactMap { $0 }.first
                else { return nil }
                return CopyOmission(kind: omission.kind, sourceLine: line)
            }
        )
    }
}
