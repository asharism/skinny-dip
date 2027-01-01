/// What Copy as Rich Text puts on the clipboard. Platform code writes `html` as
/// `public.html` and `plainText` as `public.utf8-plain-text`; the only thing it
/// adds is a private flavor that other apps ignore.
public struct CopyPayload: Sendable, Equatable {
    /// Bare HTML in a minimal UTF-8 document wrapper.
    public let html: String
    /// The copied Markdown Source, exactly as typed.
    public let plainText: String
    /// Source constructs that this read-only copy analysis simplifies.
    public let omissions: [CopyOmission]

    public init(html: String, plainText: String, omissions: [CopyOmission] = []) {
        self.html = html
        self.plainText = plainText
        self.omissions = omissions
    }
}

public enum CopyAsRichText {
    /// The payload for a whole document, or for a Selection Copy when `selection`
    /// is non-empty.
    public static func payload(for source: String, selection: Range<String.Index>? = nil, options: RenderOptions = .default) -> CopyPayload {
        let html = CopyAsHTML.output(for: source, selection: selection, options: options)
        return CopyPayload(
            html: wrapped(html.html),
            plainText: CopyAsMarkdown.text(for: source, selection: selection),
            omissions: html.omissions
        )
    }

    /// The `meta charset` keeps ☐/☑ and other non-ASCII text intact in Word and Outlook.
    private static func wrapped(_ body: String) -> String {
        "<html><head><meta charset=\"utf-8\"></head><body>\n\(body)\n</body></html>"
    }
}

public enum CopyAsMarkdown {
    /// The selected Markdown Source exactly as typed, or the whole document when
    /// `selection` is empty.
    public static func text(for source: String, selection: Range<String.Index>? = nil) -> String {
        guard let selection, !selection.isEmpty else { return source }
        return String(source[selection])
    }
}

public enum CopyAsHTML {
    /// The Bare HTML that Copy as Rich Text would paste, without its document
    /// wrapper, for pasting as HTML source.
    public static func text(for source: String, selection: Range<String.Index>? = nil, options: RenderOptions = .default) -> String {
        output(for: source, selection: selection, options: options).html
    }

    /// Bare HTML and the omissions found during the same AST render. The addition
    /// of reference definitions is line-accounted for, never shown as a copied omission.
    public static func output(for source: String, selection: Range<String.Index>? = nil, options: RenderOptions = .default) -> CopyHTMLOutput {
        guard let selection, !selection.isEmpty else {
            let analysis = BareHTML.analyze(source, options: options)
            return .init(html: analysis.html, omissions: analysis.omissions)
        }

        // Selection Copy: the selection renders as a document of its own, plus the
        // whole document's link definitions so its reference links still resolve.
        // Count each construct in the selected Source once. Appended definitions
        // affect the copied HTML but do not add another omission at an invented line.
        var markdown = String(source[selection])
        let lineOffset = source[..<selection.lowerBound].reduce(0) { $1.isNewline ? $0 + 1 : $0 }
        let lastSelectedLine = markdown.reduce(1) { $1.isNewline ? $0 + 1 : $0 }
        if markdown.contains("[") {
            let definitions = linkReferenceDefinitions(in: source)
            if !definitions.isEmpty {
                markdown += "\n\n" + definitions.joined(separator: "\n")
            }
        }
        let output = BareHTML.analyze(markdown, options: options)
        return CopyHTMLOutput(
            html: output.html,
            omissions: output.omissions.compactMap {
                $0.sourceLine <= lastSelectedLine
                    ? CopyOmission(kind: $0.kind, sourceLine: $0.sourceLine + lineOffset)
                    : nil
            }
        )
    }

    /// Lines like `[docs]: https://example.com`. cmark resolves and drops these
    /// while parsing, so they're found in the source text instead.
    static func linkReferenceDefinitions(in source: String) -> [String] {
        source.split(separator: "\n", omittingEmptySubsequences: true)
            .filter { $0.wholeMatch(of: /\ {0,3}\[[^\]]+\]:\s*\S+.*/) != nil }
            .map(String.init)
    }
}
