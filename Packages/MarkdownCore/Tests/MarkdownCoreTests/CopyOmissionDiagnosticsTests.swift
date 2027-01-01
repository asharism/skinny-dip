import Foundation
import Testing
@testable import MarkdownCore

struct CopyOmissionDiagnosticsTests {
    @Test func localImageReportsItsLineWithoutChangingTheCopiedBytes() {
        let payload = CopyAsRichText.payload(for: "# Title\n\n![graph](image.png)\n")
        let output = CopyAsHTML.output(for: "# Title\n\n![graph](image.png)\n")
        #expect(output.html == BareHTML.render("# Title\n\n![graph](image.png)\n"))
        #expect(payload.html == "<html><head><meta charset=\"utf-8\"></head><body>\n\(output.html)\n</body></html>")
        #expect(payload.plainText == "# Title\n\n![graph](image.png)\n")
        #expect(payload.omissions == [CopyOmission(kind: .localImage, sourceLine: 3)])
    }

    @Test func joinedSelectionsMapDiagnosticsToTheirOriginalSourceLines() {
        let source = "![First](one.png)\nplain\n![Second](two.png)\n\n[one]: ftp://example.com"
        let joined = "![First](one.png)\n\n![Second](two.png)"
        // Select the two real constructs, not the diagnostic positions themselves.
        let selectionRanges = [(source as NSString).range(of: "![First](one.png)"), (source as NSString).range(of: "![Second](two.png)")]
        let output = CopyAsRichText.payload(forJoined: joined, in: source, selections: selectionRanges.map { $0.location..<NSMaxRange($0) })
        #expect(MarkdownEditing.joinedSourceLines(selections: selectionRanges.map { $0.location..<NSMaxRange($0) }, in: source) == [1, nil, 3])
        #expect(output.omissions.map(\.sourceLine) == [1, 3])
        #expect(output.html == CopyAsRichText.payload(forJoined: joined, in: source).html)
    }

    @Test func adjacentJoinedSelectionsMapToDifferentOriginalLines() throws {
        let source = "plain\nplain\n![First](one.png) and [link](ftp://example.com)"
        let ranges = [(source as NSString).range(of: "![First](one.png)"), (source as NSString).range(of: "[link](ftp://example.com)")]
            .map { $0.location..<NSMaxRange($0) }
        let joined = MarkdownEditing.joinedCopy(selections: ranges, in: source)
        let lines = MarkdownEditing.joinedSourceLines(selections: ranges, in: source)
        let output = CopyAsRichText.payload(forJoined: joined, in: source, selections: ranges)
        #expect(lines == [3, nil, 3])
        #expect(output.omissions == [CopyOmission(kind: .localImage, sourceLine: 3), CopyOmission(kind: .unsupportedLink, sourceLine: 3)])
    }

    @Test(arguments: [
        "![relative](image.png)",
        "![absolute](/tmp/image.png)",
        "![file](file:///tmp/image.png)",
        "![data](data:image/png;base64,AAAA)",
        "![ftp](ftp://example.com/image.png)",
    ]) func everyUnsupportedImageSourceIsExplained(source: String) {
        let output = CopyAsHTML.output(for: source)
        #expect(output.omissions == [CopyOmission(kind: .localImage, sourceLine: 1)])
        #expect(output.html == BareHTML.render(source))
    }

    @Test(arguments: [
        "[Plain](relative/path)",
        "[FTP](ftp://example.com)",
        "[File](file:///tmp/a.txt)",
        "[Data](data:text/plain,hello)",
        "[Blank]()",
    ]) func unsupportedLinksKeepTheirLabels(source: String) {
        let output = CopyAsHTML.output(for: source)
        #expect(output.omissions == [CopyOmission(kind: .unsupportedLink, sourceLine: 1)])
        #expect(output.html == BareHTML.render(source))
    }

    @Test func supportedRemoteDestinationsHaveNoOmissions() {
        let source = """
        [Web](https://example.com) [Mail](MAILTO:person@example.com)
        ![Remote](HTTPS://example.com/remote.png)

        ```markdown
        ![literal](image.png)
        [literal](ftp://example.com)
        ```

        `![literal](image.png)`
        """
        #expect(CopyAsRichText.payload(for: source).omissions.isEmpty)
        #expect(CopyAsRichText.payload(for: "").omissions == [])
        let emptySource = "![a](a.png)"
        let leading = emptySource.startIndex..<emptySource.startIndex
        #expect(CopyAsRichText.payload(for: emptySource, selection: leading).omissions == [CopyOmission(kind: .localImage, sourceLine: 1)])
        #expect(CopyAsRichText.payload(for: "[Unresolved][unknown]").omissions.isEmpty)
    }

    @Test func referenceAndNestedDefinitionsCountOnlyCopiedConstructs() {
        let source = """
        ![Outside](outside.png)
        A [nested **ref**][local] and ![inside][photo].
        [Valid ref][unknown]

        [local]: ftp://example.com

        [photo]: ./photo.png

        [remote]: https://example.com
        """
        let whole = CopyAsHTML.output(for: source)
        #expect(whole.omissions.map(\.kind) == [.localImage, .unsupportedLink, .localImage])
        #expect(whole.omissions.map(\.sourceLine) == [1, 2, 2])

        let range = try! #require(source.range(of: "A [nested **ref**][local] and ![inside][photo]."))
        let selected = CopyAsHTML.output(for: source, selection: range)
        #expect(selected.html == BareHTML.render(String(source[range]) + "\n\n[local]: ftp://example.com\n[photo]: ./photo.png"))
        #expect(selected.omissions.map(\.kind) == [.unsupportedLink, .localImage])
        #expect(selected.omissions.map(\.sourceLine) == [2, 2])
    }

    @Test func aSupportedReferenceDestinationStaysLinked() {
        let output = CopyAsHTML.output(for: "[Remote ref][remote]\n\n[remote]: https://example.com")
        #expect(output.omissions.isEmpty)
        #expect(output.html == "<p><a href=\"https://example.com\">Remote ref</a></p>")
    }

    @Test func joinedSourceLinesHandleCRLFUnicodeAndEmptyRanges() throws {
        let source = "before\r\n😀 ![one](local.png)\r\nplain\r\n[link](ftp://example.com)"
        let ns = source as NSString
        let image = NSRange(location: ns.range(of: "![one](local.png)").location, length: ns.range(of: "![one](local.png)").length + 2)
        let link = ns.range(of: "[link](ftp://example.com)")
        let ranges = [image, NSRange(location: 0, length: 0), link].map { $0.location..<NSMaxRange($0) }.shuffled()
        let joined = MarkdownEditing.joinedCopy(selections: ranges, in: source)
        let lines = MarkdownEditing.joinedSourceLines(selections: ranges, in: source)
        #expect(lines == [2, nil, 4])
        let output = CopyAsRichText.payload(forJoined: joined, in: source, selections: ranges)
        #expect(output.omissions == [CopyOmission(kind: .localImage, sourceLine: 2), CopyOmission(kind: .unsupportedLink, sourceLine: 4)])
        #expect(output.html == CopyAsRichText.payload(forJoined: joined, in: source).html)
        #expect(output.plainText == joined)
    }

    @Test func everyFullDocumentRefusesToAlterAnyCopiableBytes() throws {
        for name in try FileManager.default.contentsOfDirectory(
            at: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Golden/plain"),
            includingPropertiesForKeys: nil
        ) where name.pathExtension == "md" {
            let source = try String(contentsOf: name, encoding: .utf8)
            #expect(CopyAsHTML.output(for: source).html == BareHTML.render(source))
            #expect(CopyAsRichText.payload(for: source).plainText == source)
        }
    }

    @Test func inlineReferencesResolveAndPreserveTheirOneConstruct() {
        let output = CopyAsHTML.output(for: "Nested **[link](./target)** and ![local][image]\n\n[image]: image.png")
        #expect(output.omissions == [CopyOmission(kind: .unsupportedLink, sourceLine: 1), CopyOmission(kind: .localImage, sourceLine: 1)])
        #expect(output.html == BareHTML.render("Nested **[link](./target)** and ![local][image]\n\n[image]: image.png"))
    }

    @Test func duplicateConstructsAreCountedOnceEach() {
        let source = "![Same](a.png) and ![Same](a.png)\n\n[Same](ftp://same) and [Same](ftp://same)"
        let output = CopyAsHTML.output(for: source)
        #expect(output.omissions.map(\.kind) == [.localImage, .localImage, .unsupportedLink, .unsupportedLink])
        #expect(output.omissions.map(\.sourceLine) == [1, 1, 3, 3])
    }

    @Test func selectionLineMappingIncludesUnicodeAndSecondParagraphs() throws {
        let source = "😀 before\n\nEmoji ![é](local.png)\nNext [link](ftp://example.com).\n"
        let range = try #require(source.range(of: "Emoji ![é](local.png)\nNext [link](ftp://example.com)."))
        let output = CopyAsHTML.output(for: source, selection: range)
        #expect(output.omissions.map(\.kind) == [.localImage, .unsupportedLink])
        #expect(output.omissions.map(\.sourceLine) == [3, 4])
        #expect(CopyAsMarkdown.text(for: source, selection: range) == String(source[range]))
    }
}
