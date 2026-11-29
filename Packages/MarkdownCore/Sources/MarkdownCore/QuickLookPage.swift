import Foundation

/// The standalone HTML page the Quick Look extension shows for a Markdown file.
/// Same render as the Preview, in the default themes only.
public enum QuickLookPage {
    /// Render at most this many bytes. Anything past the cut is left out.
    public static let byteLimit = 512 * 1024

    /// Muted line under a preview that was cut. Static text; the page HTML-escapes it.
    public static let truncationNotice = "Preview truncated — open in Skinny to see the whole file."

    /// Bytes to Markdown Source, plus whether the file was cut to fit `limit`.
    /// Cuts back to the last line ending, then to a UTF-8 character boundary.
    /// A line ending is LF, a standalone CR, or a CRLF whose LF is inside the
    /// limit (one ending, cut after the LF). A CR whose LF sits at or past the
    /// limit is not an ending. The kept range never grows past `limit`.
    /// Every index is relative to `data.startIndex`, so a slice does not trap.
    /// Invalid bytes decode lossily, so a preview never fails over encoding.
    /// A file longer than `limit` is always truncated.
    public static func source(from data: Data, limit: Int = byteLimit) -> (text: String, truncated: Bool) {
        guard data.count > limit else {
            return (String(decoding: data, as: UTF8.self), false)
        }
        var end = data.index(data.startIndex, offsetBy: limit)
        if let lineEnd = lastLineEnding(in: data, before: end) {
            end = lineEnd
        }
        end = utf8Boundary(in: data, end: end)
        let kept = data[data.startIndex..<end]
        return (String(decoding: kept, as: UTF8.self), true)
    }

    /// Index just after the last complete line ending in `data[startIndex..<limitEnd]`.
    /// A CRLF counts only when its LF is inside that range. When the CR is the
    /// last byte before the limit and the LF is at or past it, that pair is
    /// skipped and the previous complete ending stands.
    private static func lastLineEnding(in data: Data, before limitEnd: Data.Index) -> Data.Index? {
        var index = data.startIndex
        var cut: Data.Index?
        while index < limitEnd {
            let next = data.index(after: index)
            if data[index] == 0x0A {
                cut = next
            } else if data[index] == 0x0D {
                if next < limitEnd, next < data.endIndex, data[next] == 0x0A {
                    cut = data.index(after: next)
                } else if next >= data.endIndex || data[next] != 0x0A {
                    cut = next
                }
            }
            index = next
        }
        return cut
    }

    /// A standalone HTML document. `css` is followed by the light theme's variables
    /// on `:root` and the dark theme's variables inside `prefers-color-scheme: dark`.
    /// `html, body` then take that theme's card color, after `css`, so the page
    /// has a background where the app would have drawn a Card. The body is
    /// `PreviewHTML.render` inside `<main id="content">`, plus the truncation
    /// notice when `truncated` is set. `script`, when given, is inlined in
    /// `<head>` and each fenced code block is passed to `hljs.highlightElement`.
    /// With `script` nil the page has no script.
    public static func html(
        markdown: String,
        truncated: Bool,
        css: String,
        light: ResolvedTheme,
        dark: ResolvedTheme,
        script: String? = nil
    ) -> String {
        let rendered = PreviewHTML.render(markdown, options: .default)
        let notice = truncated
            ? "\n<p style=\"color: var(--muted)\">\(escape(truncationNotice))</p>"
            : ""
        let highlighter = script.map { "<script>\n\(escapeScript($0))\n</script>\n" } ?? ""
        let runner = script == nil ? "" : """

        <script>
        document.querySelectorAll("pre code[data-lang]").forEach((block) => {
          const lang = block.getAttribute("data-lang");
          if (lang) block.className = "language-" + lang;
          if (typeof hljs !== "undefined") hljs.highlightElement(block);
        });
        </script>
        """
        return """
        <!doctype html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta name="color-scheme" content="light dark">
        <style>
        \(css)
        :root {
        \(declarations(light))
        }
        html, body { background: \(light.card.css); }
        @media (prefers-color-scheme: dark) {
          :root {
        \(declarations(dark))
          }
          html, body { background: \(dark.card.css); }
        }
        </style>
        \(highlighter)</head>
        <body>
        <main id="content">
        \(rendered)\(notice)
        </main>\(runner)
        </body>
        </html>
        """
    }

    /// Keeps a `</script` sequence in inlined JavaScript from closing the element.
    private static func escapeScript(_ source: String) -> String {
        source.replacingOccurrences(of: "</script", with: "<\\/script", options: .caseInsensitive)
    }

    /// `--zoom: 1` plus the theme's variables, keys sorted so the page is deterministic.
    private static func declarations(_ theme: ResolvedTheme) -> String {
        var variables = theme.cssVariables()
        variables["--zoom"] = "1"
        return variables.keys.sorted().map { key in
            "  \(key): \(variables[key] ?? "");"
        }.joined(separator: "\n")
    }

    private static func escape(_ string: String) -> String {
        string
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// Largest index `<= end` that doesn't split a UTF-8 sequence.
    /// `end` is exclusive. The byte just before a cut is either ASCII, a
    /// complete sequence, or the lead of a sequence that runs past `end`.
    private static func utf8Boundary(in data: Data, end: Data.Index) -> Data.Index {
        guard end > data.startIndex else { return data.startIndex }
        var index = end
        while index > data.startIndex, isContinuation(data[data.index(before: index)]) {
            index = data.index(before: index)
        }
        // `index` sits on the first continuation of the trailing sequence, or on
        // `end` when the previous byte is a lead or ASCII. The lead is one back.
        guard index > data.startIndex else { return data.startIndex }
        let leadIndex = data.index(before: index)
        let needed = sequenceLength(data[leadIndex])
        let sequenceEnd = data.index(leadIndex, offsetBy: needed, limitedBy: data.endIndex) ?? data.endIndex
        if sequenceEnd <= end {
            return end
        }
        return leadIndex
    }

    private static func isContinuation(_ byte: UInt8) -> Bool {
        byte & 0xC0 == 0x80
    }

    private static func sequenceLength(_ lead: UInt8) -> Int {
        if lead & 0x80 == 0 { return 1 }
        if lead & 0xE0 == 0xC0 { return 2 }
        if lead & 0xF0 == 0xE0 { return 3 }
        if lead & 0xF8 == 0xF0 { return 4 }
        return 1
    }
}
