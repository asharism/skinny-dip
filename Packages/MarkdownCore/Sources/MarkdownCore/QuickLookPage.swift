import Foundation

/// The standalone HTML page the Quick Look extension shows for a Markdown file.
/// Same render as the Preview, in the default themes only.
public enum QuickLookPage {
    /// Render at most this many bytes. Anything past the cut is left out.
    public static let byteLimit = 512 * 1024

    /// Muted line under a preview that was cut. Static text; the page HTML-escapes it.
    public static let truncationNotice = "Preview truncated — open in Skinny to see the whole file."

    /// Bytes to Markdown Source, plus whether the file was cut to fit `limit`.
    /// Cuts back to the last newline, then to a UTF-8 character boundary.
    /// Invalid bytes decode lossily, so a preview never fails over encoding.
    public static func source(from data: Data, limit: Int = byteLimit) -> (text: String, truncated: Bool) {
        let kept: Data
        let truncated: Bool
        if data.count <= limit {
            kept = data
            truncated = false
        } else {
            var end = limit
            if let newline = data[..<end].lastIndex(of: 0x0A) {
                end = data.index(after: newline)
            }
            end = utf8Boundary(in: data, end: end)
            kept = data[..<end]
            truncated = true
        }
        return (String(decoding: kept, as: UTF8.self), truncated)
    }

    /// A standalone HTML document. `css` is followed by the light theme's variables
    /// on `:root` and the dark theme's variables inside `prefers-color-scheme: dark`.
    /// The body is `PreviewHTML.render` inside `<main id="content">`, plus the
    /// truncation notice when `truncated` is set. No script.
    public static func html(
        markdown: String,
        truncated: Bool,
        css: String,
        light: ResolvedTheme,
        dark: ResolvedTheme
    ) -> String {
        let rendered = PreviewHTML.render(markdown, options: .default)
        let notice = truncated
            ? "\n<p style=\"color: var(--muted)\">\(escape(truncationNotice))</p>"
            : ""
        return """
        <!doctype html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <style>
        \(css)
        :root {
        \(declarations(light))
        }
        @media (prefers-color-scheme: dark) {
          :root {
        \(declarations(dark))
          }
        }
        </style>
        </head>
        <body>
        <main id="content">
        \(rendered)\(notice)
        </main>
        </body>
        </html>
        """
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
    private static func utf8Boundary(in data: Data, end: Int) -> Int {
        guard end > 0 else { return 0 }
        var index = end
        while index > 0, isContinuation(data[index - 1]) {
            index -= 1
        }
        // `index` sits on the first continuation of the trailing sequence, or on
        // `end` when the previous byte is a lead or ASCII. The lead is one back.
        guard index > 0 else { return 0 }
        let leadIndex = index - 1
        let needed = sequenceLength(data[leadIndex])
        if leadIndex + needed <= end {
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
