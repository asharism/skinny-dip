import Foundation
import Markdown
import MarkdownCore
import Testing

/// Format ▸ Insert Table: a fixed two-column, two-body-row Editing Command.
struct InsertTableTests {
    @Test func emptyDocumentInsertsTheSkeletonAndSelectsHeader1() throws {
        let state = EditorState(text: "", caret: 0)
        let edit = try #require(MarkdownEditing.insertTable(state))
        let table = "| Header 1 | Header 2 |\n| --- | --- |\n|  |  |\n|  |  |"

        #expect(edit.replacement == table)
        #expect(edit.range == 0..<0)
        #expect(edit.selection == 2..<10)
        #expect(edit.applied(to: state).text == table)
    }

    @Test func emptyLinesAtStartMiddleAndEndKeepTheirSurroundings() throws {
        for ending in ["\n", "\r\n"] {
            let table = [
                "| Header 1 | Header 2 |",
                "| --- | --- |",
                "|  |  |",
                "|  |  |",
            ].joined(separator: ending)
            let before = "  before \t"
            let after = "\tafter  "
            let middleCaret = (before as NSString).length + (ending as NSString).length
            let cases = [
                (source: ending + after, caret: 0, expected: table + ending + after),
                (source: before + ending + ending + after, caret: middleCaret, expected: before + ending + table + ending + after),
                (source: before + ending, caret: (before as NSString).length + (ending as NSString).length, expected: before + ending + table),
            ]

            for item in cases {
                let state = EditorState(text: item.source, caret: item.caret)
                let original = state
                let edit = try #require(MarkdownEditing.insertTable(state))
                let inserted = edit.applied(to: state)

                #expect(edit.replacement == table)
                #expect(!edit.replacement.starts(with: ending))
                #expect(!edit.replacement.hasSuffix(ending))
                #expect(inserted.text == item.expected, "line ending: \(ending.debugDescription)")
                #expect(inserted.selection == (item.caret + 2)..<(item.caret + 10))
                #expect(state == original)
                #expect(edit.inverse(from: state).applied(to: inserted) == original)
            }
        }
    }

    @Test func unicodeBeforeInsertionKeepsUTF16Offsets() throws {
        let before = "👋🏽 café"
        let source = before + "\n\nafter"
        let caret = (before as NSString).length + 1
        let state = EditorState(text: source, caret: caret)
        let edit = try #require(MarkdownEditing.insertTable(state))

        #expect(edit.selection == (caret + 2)..<(caret + 10))
        #expect(edit.inverse(from: state).applied(to: edit.applied(to: state)) == state)
        #expect(edit.applied(to: state).text.hasSuffix("\nafter"))
    }

    @Test func declinesNonemptyLinesSelectionsAndMultiSelections() {
        let cases: [(text: String, selection: NSRange)] = [
            ("paragraph", NSRange(location: 4, length: 0)),
            (" \t", NSRange(location: 1, length: 0)),
            ("    ", NSRange(location: 4, length: 0)),
            ("- ", NSRange(location: 2, length: 0)),
            ("1. ", NSRange(location: 3, length: 0)),
            ("> ", NSRange(location: 2, length: 0)),
            ("- outer\n  - ", NSRange(location: 11, length: 0)),
            ("`code`", NSRange(location: 3, length: 0)),
            ("```", NSRange(location: 2, length: 0)),
            ("---", NSRange(location: 1, length: 0)),
            ("| a | b |", NSRange(location: 2, length: 0)),
            ("| - | - |", NSRange(location: 2, length: 0)),
            ("| 1 | 2 |", NSRange(location: 2, length: 0)),
        ]
        for item in cases {
            let state = EditorState(
                text: item.text,
                selection: item.selection.location..<NSMaxRange(item.selection)
            )
            #expect(MarkdownEditing.insertTable(state) == nil, "\(item.text.debugDescription)")
        }

        let selected = EditorState(text: "one\n\ntwo", selection: 0..<3)
        #expect(MarkdownEditing.insertTable(selected) == nil)
        let multiple = EditorState(text: "\n", selections: [0..<0, 1..<1], primaryIndex: 1)
        #expect(MarkdownEditing.insertTable(multiple) == nil)

        let skeletal = "| a | b |\r\n| - | - |\r\n| 1 | 2 |"
        #expect(MarkdownEditing.insertTable(EditorState(text: skeletal, caret: 0)) == nil)
    }

    @Test func declinesBlankLinesInsideCodeAndListASTs() {
        let cases: [(text: String, caret: Int)] = [
            ("```\n\nlet x = 1\n```", 4),
            ("```\r\n\r\nlet x = 1\r\n```", 5),
            ("```\n", 4),
            ("    code\n\n    more", 9),
            ("- one\n\n  continued", 6),
            ("~~~\n\ncode", 4),
            ("- one\n\n  - two\n    - three\n\n      continued", 28),
        ]
        for item in cases {
            let state = EditorState(text: item.text, caret: item.caret)
            #expect(MarkdownEditing.insertTable(state) == nil, "\(item.text.debugDescription)")
        }
    }

    @Test func emptyLogicalLineAfterAParagraphIsNotPartOfIt() throws {
        let state = EditorState(text: "paragraph\n\nnext", caret: 10)
        let edit = try #require(MarkdownEditing.insertTable(state))
        #expect(edit.applied(to: state).text == "paragraph\n| Header 1 | Header 2 |\n| --- | --- |\n|  |  |\n|  |  |\nnext")
    }
}
