import Foundation
import Testing
@testable import MarkdownCore

struct DocumentOutlineTests {
    @Test func atxAndSetextKeepHierarchyAndUTF16SourceStarts() throws {
        let source = "# 👋🏽 Plan *today*\r\n\r\nIntro\r\n\r\nSetext e\u{301}\r\n---\r\n### Install\r\n\r\nSetext e\u{301}\r\n---\r\n"
        let outline = DocumentOutline(markdown: source)
        #expect(outline.headings.map(\.title) == ["👋🏽 Plan today", "Setext é", "Install", "Setext é"])
        #expect(outline.headings.map(\.level) == [1, 2, 3, 2])
        #expect(outline.headings.map(\.hierarchy) == [[], ["👋🏽 Plan today"], ["👋🏽 Plan today", "Setext é"], ["👋🏽 Plan today"]])
        #expect(outline.headings.map(\.sourceLine) == [1, 5, 7, 9])
        #expect(outline.headings.map(\.id) == [0, 1, 2, 3])
        // swift-markdown columns are UTF-8 bytes, whereas the Editor is UTF-16.
        #expect(outline.headings[0].headingRange == NSRange(location: 0, length: "# 👋🏽 Plan *today*".utf16.count))

        for heading in outline.headings {
            let range = try #require(UTF16Selection.range(in: source, from: heading.utf16Offset, to: heading.utf16Offset))
            #expect(source.suffix(from: range.lowerBound).hasPrefix(heading.sourceLine == 1 ? "# " : heading.title == "Install" ? "### " : "Setext"))
            #expect(heading.utf16Length > 0)
            #expect((source as NSString).substring(with: heading.headingRange).hasPrefix(source.suffix(from: range.lowerBound).hasPrefix("# ") ? "# 👋🏽 Plan *today*" : heading.title == "Install" ? "### Install" : "Setext e\u{301}"))
        }
    }

    @Test func excludesFencedIndentedHTMLAndEscapedLiteralHeadingsAndDisambiguatesDuplicates() throws {
        let source = """
        ```markdown
        # fenced
        ---
        ```
            # indented
        \\# escaped
        <h1>raw HTML</h1>

        # Alpha
        ## Repeat
        # Beta
        ## Repeat
        """
        let outline = DocumentOutline(markdown: source)
        try #require(outline.headings.count == 4)
        #expect(outline.headings.map(\.title) == ["Alpha", "Repeat", "Beta", "Repeat"])
        #expect(outline.headings.map(\.path) == ["Alpha", "Alpha › Repeat", "Beta", "Beta › Repeat"])
        #expect(outline.headings[1].id != outline.headings[3].id)
        #expect(outline.headings[1].sourceLine != outline.headings[3].sourceLine)
    }

    @Test func missingEmptyAndOnlyLiteralContentHaveNoHeadings() {
        for source in ["", "A paragraph", "\n```\n# literal\n---\n```", "<h2>literal</h2>"] {
            #expect(DocumentOutline(markdown: source).headings.isEmpty)
        }
    }

    @Test func caretNormalizationMovesToValidUTF16Boundaries() throws {
        let source = "👋🏽e\u{301}\n# Next\n"
        let outline = DocumentOutline(markdown: source)
        let start = try #require(outline.headings.first?.utf16Offset)
        #expect(start == 7)
        #expect(DocumentOutline.normalizedCaret(in: source, utf16Offset: 1) == 4)
        #expect(DocumentOutline.normalizedCaret(in: source, utf16Offset: 5) == 6)
        #expect(DocumentOutline.normalizedCaret(in: source, utf16Offset: -3) == 0)
        #expect(DocumentOutline.normalizedCaret(in: source, utf16Offset: 9_999) == source.utf16.count)
        #expect(DocumentOutline.normalizedCaret(in: source, utf16Offset: start) == start)
        #expect(UTF16Selection.range(in: source, from: start, to: start) != nil)
    }
}

struct HeadingPickerStateTests {
    let outline = DocumentOutline(markdown: "# Alpha\nbody\n## Beta\n\n## Alpha\n\n## Gamma\n")

    @Test func initialSelectionIsViewportRelativeAndArrowsClamp() {
        var state = HeadingPickerState(outline: outline, viewportTopLine: 3)
        #expect(state.selectedHeading?.title == "Beta")
        state.moveSelection(by: 1)
        #expect(state.selectedHeading?.utf16Offset == outline.headings[2].utf16Offset)
        state.moveSelection(by: 1)
        #expect(state.selectedHeading?.title == "Gamma")
        state.moveSelection(by: 1)
        #expect(state.selectedHeading?.title == "Gamma")
        state.moveSelection(by: -1)
        #expect(state.selectedHeading?.utf16Offset == outline.headings[2].utf16Offset)
    }

    @Test func afterViewportPassSelectsLastHeading() {
        let state = HeadingPickerState(outline: outline, viewportTopLine: 100)
        #expect(state.selectedHeading?.title == "Gamma")
    }

    @Test func liveFilterMatchesTitlesAndHierarchyAndHandlesNoResults() {
        var state = HeadingPickerState(outline: outline, viewportTopLine: 1)
        state.updateQuery("ALPHA")
        #expect(state.filteredHeadings.map(\.title) == ["Alpha", "Beta", "Alpha", "Gamma"])
        #expect(state.selectedHeading?.title == "Alpha")
        state.updateQuery("Beta")
        #expect(state.filteredHeadings.map(\.title) == ["Beta"])
        state.updateQuery("Alpha › Gamma")
        #expect(state.filteredHeadings.map(\.title) == ["Gamma"])
        state.updateQuery("Missing")
        #expect(state.filteredHeadings.isEmpty)
        #expect(state.selectedHeading == nil)
        state.moveSelection(by: 1)
        #expect(state.selectedHeading == nil)
    }

    @Test func anEmptyDocumentHasNothingToNavigate() {
        var state = HeadingPickerState(outline: DocumentOutline(markdown: ""), viewportTopLine: 1)
        #expect(state.selectedHeading == nil)
        state.updateQuery("anything")
        #expect(state.filteredHeadings.isEmpty)
    }
}
