import Foundation
import Testing
@testable import MarkdownCore

struct QuickLookPageTests {
    @Test func testSourceUnderLimitIsWholeAndNotTruncated() {
        let text = "hello\nworld\n"
        let data = Data(text.utf8)
        #expect(QuickLookPage.byteLimit == 512 * 1024)
        #expect(QuickLookPage.source(from: data, limit: data.count) == (text: text, truncated: false))
        #expect(QuickLookPage.source(from: data, limit: data.count + 8) == (text: text, truncated: false))
    }

    @Test func testSourceOverLimitCutsAtLastNewlineAndIsTruncated() {
        let text = "alpha\nbeta\ngamma\n"
        let data = Data(text.utf8)
        // Lands inside "gamma", one byte past the newline that ends "beta".
        let limit = Data("alpha\nbeta\ng".utf8).count
        let result = QuickLookPage.source(from: data, limit: limit)
        #expect(result.truncated)
        #expect(result.text == "alpha\nbeta\n")
        #expect(result.text.utf8.count <= limit)
    }

    @Test func testSourceCutNeverSplitsAMultibyteCharacter() {
        let cafe = Data("café".utf8)
        // é is U+00E9 (C3 A9). The limit takes the lead byte and not the continuation.
        let splitE = cafe.count - 1
        let cutE = QuickLookPage.source(from: cafe, limit: splitE)
        #expect(cutE.truncated)
        #expect(cutE.text == "caf")
        #expect(!cutE.text.contains("\u{FFFD}"))

        let waved = Data("hi👋!".utf8)
        // 👋 is a 4-byte sequence starting at byte 2. Split it two bytes in.
        let splitWave = 4
        let cutWave = QuickLookPage.source(from: waved, limit: splitWave)
        #expect(cutWave.truncated)
        #expect(cutWave.text == "hi")
        #expect(!cutWave.text.contains("\u{FFFD}"))
    }

    @Test func testSourceInvalidUTF8DecodesLossily() {
        let data = Data([0x68, 0x69, 0xFF, 0x21])
        let result = QuickLookPage.source(from: data, limit: data.count)
        #expect(result.truncated == false)
        #expect(result.text == "hi\u{FFFD}!")

        // An invalid byte kept before the cut still decodes; the preview does not fail.
        let longer = Data([0x68, 0x69, 0xFF, 0x0A, 0x21, 0x21])
        let cut = QuickLookPage.source(from: longer, limit: 5)
        #expect(cut.truncated)
        #expect(cut.text == "hi\u{FFFD}\n")
    }

    @Test func testSourceOverLimitWorksOnDataSlice() {
        let text = "alpha\nbeta\ngamma\n"
        let limit = Data("alpha\nbeta\ng".utf8).count
        let padding = Data(repeating: 0x58, count: limit + 8)
        let slice = (padding + Data(text.utf8)).dropFirst(padding.count)
        #expect(slice.startIndex > limit)
        let result = QuickLookPage.source(from: slice, limit: limit)
        #expect(result.truncated)
        #expect(result.text == "alpha\nbeta\n")

        let cafe = Data("café".utf8)
        let waved = (Data(repeating: 0x59, count: 6) + cafe).dropFirst(6)
        #expect(waved.startIndex != 0)
        let cut = QuickLookPage.source(from: waved, limit: cafe.count - 1)
        #expect(cut.truncated)
        #expect(cut.text == "caf")
        #expect(!cut.text.contains("\u{FFFD}"))
    }

    @Test func testSourceOverLimitCutsAtCarriageReturnOnlyLineEnding() {
        let text = "alpha\rbeta\rgamma\r"
        let data = Data(text.utf8)
        let limit = Data("alpha\rbeta\rg".utf8).count
        let result = QuickLookPage.source(from: data, limit: limit)
        #expect(result.truncated)
        #expect(result.text == "alpha\rbeta\r")
        #expect(result.text.utf8.count <= limit)

        let crlf = Data("alpha\r\nbeta\r\ngamma\r\n".utf8)
        let crlfLimit = Data("alpha\r\nbeta\r\ng".utf8).count
        let paired = QuickLookPage.source(from: crlf, limit: crlfLimit)
        #expect(paired.truncated)
        #expect(paired.text == "alpha\r\nbeta\r\n")

        // The CR is the last byte inside the limit; its LF is at the limit.
        // Don't take the LF. No earlier ending, so the cut is the limit itself.
        let split = Data("alpha\r\nbeta".utf8)
        let splitLimit = Data("alpha\r".utf8).count
        let between = QuickLookPage.source(from: split, limit: splitLimit)
        #expect(between.truncated == true)
        #expect(between.text.utf8.count <= splitLimit)
        #expect(between.text == "alpha\r")

        // Same boundary, with an earlier complete CRLF to fall back to.
        let earlier = Data("aa\r\nbb\r\ncc".utf8)
        let earlierLimit = Data("aa\r\nbb\r".utf8).count
        let fellBack = QuickLookPage.source(from: earlier, limit: earlierLimit)
        #expect(fellBack.truncated == true)
        #expect(fellBack.text.utf8.count <= earlierLimit)
        #expect(fellBack.text == "aa\r\n")

        // Taking the LF would consume the rest of the file. Still truncated.
        let exact = Data("alpha\r\n".utf8)
        let exactLimit = Data("alpha\r".utf8).count
        let exactCut = QuickLookPage.source(from: exact, limit: exactLimit)
        #expect(exactCut.truncated == true)
        #expect(exactCut.text.utf8.count <= exactLimit)
        #expect(exactCut.text == "alpha\r")
    }

    @Test func testHTMLContainsPreviewRenderOfMarkdown() throws {
        let markdown = "# Title\n\nHello **there**.\n"
        let html = QuickLookPage.html(
            markdown: markdown,
            truncated: false,
            css: "/* theme */",
            light: try theme("paper"),
            dark: try theme("ink")
        )
        let rendered = PreviewHTML.render(markdown, options: .default)
        #expect(!rendered.isEmpty)
        #expect(html.contains("<!doctype html>"))
        #expect(html.contains("<meta charset=\"utf-8\">"))
        #expect(html.contains("<main id=\"content\">"))
        #expect(html.contains(rendered))
    }

    @Test func testHTMLHasLightVarsInRootAndDarkVarsInMediaQuery() throws {
        let light = try theme("paper")
        let dark = try theme("ink")
        #expect(light.cssVariables()["--fg"] == "#2b2b2b")
        #expect(dark.cssVariables()["--fg"] == "#d3dae6")

        let html = QuickLookPage.html(
            markdown: "x",
            truncated: false,
            css: "/* theme */",
            light: light,
            dark: dark
        )
        let marker = "@media (prefers-color-scheme: dark)"
        let parts = html.components(separatedBy: marker)
        #expect(parts.count == 2)
        let outside = parts[0]
        let inside = parts[1]
        #expect(outside.contains("--fg: #2b2b2b"))
        #expect(!outside.contains("--fg: #d3dae6"))
        #expect(inside.contains(":root"))
        #expect(inside.contains("--fg: #d3dae6"))
        #expect(outside.contains("--zoom: 1"))
        #expect(inside.contains("--zoom: 1"))

        let lightKeys = variableKeys(in: outside)
        let darkKeys = variableKeys(in: inside)
        #expect(lightKeys == lightKeys.sorted())
        #expect(darkKeys == darkKeys.sorted())
        #expect(lightKeys.contains("--zoom"))
        #expect(darkKeys.contains("--zoom"))
    }

    @Test func testHTMLAppendsNoticeOnlyWhenTruncated() throws {
        let markdown = "Hello"
        let light = try theme("paper")
        let dark = try theme("ink")
        let whole = QuickLookPage.html(
            markdown: markdown, truncated: false, css: "p{}", light: light, dark: dark
        )
        let cut = QuickLookPage.html(
            markdown: markdown, truncated: true, css: "p{}", light: light, dark: dark
        )
        #expect(!whole.contains(QuickLookPage.truncationNotice))
        #expect(cut.contains(QuickLookPage.truncationNotice))
        #expect(cut.contains("color: var(--muted)"))
        #expect(cut.contains(PreviewHTML.render(markdown, options: .default)))
        #expect(cut.contains("<p style=\"color: var(--muted)\">\(QuickLookPage.truncationNotice)</p>"))
    }

    @Test func testHTMLSetsBackgroundForLightAndDark() throws {
        let light = try theme("paper")
        let dark = try theme("ink")
        let css = "html, body { background: transparent; }"
        let html = QuickLookPage.html(
            markdown: "x",
            truncated: false,
            css: css,
            light: light,
            dark: dark
        )
        #expect(html.contains("<meta name=\"color-scheme\" content=\"light dark\">"))

        let marker = "@media (prefers-color-scheme: dark)"
        let parts = html.components(separatedBy: marker)
        #expect(parts.count == 2)
        let outside = parts[0]
        let inside = parts[1]

        #expect(outside.contains("html, body { background: \(light.card.css); }"))
        #expect(!outside.contains(dark.card.css))
        #expect(inside.contains("html, body { background: \(dark.card.css); }"))

        let cssEnd = try #require(html.range(of: css)).upperBound
        let background = try #require(html.range(of: "background: \(light.card.css)")).lowerBound
        #expect(cssEnd < background)
    }

    @Test func testHTMLHasNoScriptWithoutHighlighter() throws {
        let markdown = "<script>alert(1)</script>\n\n```js\nconsole.log(1)\n```\n"
        let html = QuickLookPage.html(
            markdown: markdown,
            truncated: false,
            css: "body { color: var(--fg); }",
            light: try theme("paper"),
            dark: try theme("ink")
        )
        #expect(!html.lowercased().contains("<script"))
        #expect(!html.lowercased().contains("</script"))
    }

    @Test func testHTMLInlinesHighlighterAndRunsItOnCodeBlocks() throws {
        let markdown = "```js\nconsole.log(1)\n```\n"
        let highlighter = "function hljs(){}\n</script><script>alert(1)"
        let html = QuickLookPage.html(
            markdown: markdown,
            truncated: false,
            css: "p{}",
            light: try theme("paper"),
            dark: try theme("ink"),
            script: highlighter
        )
        let rendered = PreviewHTML.render(markdown, options: .default)
        #expect(rendered.contains("data-lang=\"js\""))
        #expect(html.contains(rendered))

        let head = html.components(separatedBy: "</head>")[0]
        #expect(head.contains("<script>"))
        #expect(head.contains("function hljs(){}"))
        #expect(head.contains(#"<\/script><script>alert(1)"#))
        #expect(!head.contains("</script><script>alert(1)"))

        let afterMain = html.components(separatedBy: "</main>")[1]
        #expect(afterMain.contains("<script>"))
        #expect(afterMain.contains("pre code[data-lang]"))
        #expect(afterMain.contains("\"language-\" + lang"))
        #expect(afterMain.contains("hljs.highlightElement(block)"))
        #expect(afterMain.contains("typeof hljs"))
    }

    private func theme(_ name: String) throws -> ResolvedTheme {
        let url = try #require(
            Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures/themes")
        )
        return try JSONDecoder().decode(ThemeFile.self, from: Data(contentsOf: url)).resolve()
    }

    private func variableKeys(in css: String) -> [String] {
        css.split(separator: "\n").compactMap { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("--"), let colon = trimmed.firstIndex(of: ":") else { return nil }
            return String(trimmed[..<colon])
        }
    }
}
