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
}

extension CopyAsRichText {
    /// Copy as Rich Text / HTML for a Multi-Selection: the joined text renders
    /// as a document of its own, plus the whole document's link reference
    /// definitions so its reference links still resolve (Selection Copy).
    public static func payload(
        forJoined joined: String,
        in source: String,
        options: RenderOptions = .default
    ) -> CopyPayload {
        var markdown = joined
        if markdown.contains("[") {
            let definitions = CopyAsHTML.linkReferenceDefinitions(in: source)
            if !definitions.isEmpty {
                markdown += "\n\n" + definitions.joined(separator: "\n")
            }
        }
        return CopyPayload(
            html: "<html><head><meta charset=\"utf-8\"></head><body>\n\(BareHTML.render(markdown, options: options))\n</body></html>",
            plainText: joined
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
        var markdown = joined
        if markdown.contains("[") {
            let definitions = linkReferenceDefinitions(in: source)
            if !definitions.isEmpty {
                markdown += "\n\n" + definitions.joined(separator: "\n")
            }
        }
        return BareHTML.render(markdown, options: options)
    }
}
