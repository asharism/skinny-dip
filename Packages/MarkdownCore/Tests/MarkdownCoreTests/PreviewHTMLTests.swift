import Foundation
import Testing
@testable import MarkdownCore

@Test func previewCodeBlockGetsDataLangOnlyOnPreviewPath() {
    let source = """
    ```swift
    let x = 1
    ```
    """
    #expect(PreviewHTML.render(source).contains("data-lang=\"swift\""))
    #expect(!BareHTML.render(source).contains("data-lang"))
}

@Test func previewMatchesBareWhenNoLanguageFence() {
    let source = """
    ``` 
    plain
    ```
    """
    #expect(strippingPreviewAttributes(PreviewHTML.render(source)) == strippingPreviewAttributes(BareHTML.render(source)))
}

@Test func testSourceLineAnchors() {
    let lines = [
        "# Heading",
        "",
        "Paragraph",
        "continues",
        "",
        "- parent",
        "  - nested",
        "",
        "",
        "```",
        "code",
        "```",
        "",
        "",
        "| a | b |",
        "| --- | --- |",
        "| c | d |",
        "",
        "",
        "> quoted",
    ]
    let source = lines.joined(separator: "\n")
    let preview = PreviewHTML.render(source, options: .plain)
    #expect(preview.contains("<h1 data-source-line=\"1\">"))
    #expect(preview.contains("<p data-source-line=\"3\">"))
    #expect(preview.contains("<ul data-source-line=\"6\">"))
    #expect(preview.contains("<pre data-source-line=\"10\">"))
    #expect(preview.contains("<table data-source-line=\"15\">"))
    #expect(preview.contains("<blockquote data-source-line=\"20\" style="))
    let lists = preview.matches(of: /<ul\b[^>]*>/).map { String($0.output) }
    #expect(lists.count == 2)
    #expect(lists.filter { $0.contains("data-source-line") }.count == 1)

    let demoted = PreviewHTML.render(source, options: RenderOptions(demotesHeadings: true, bordersTables: false, newlinesAsBreaks: true))
    #expect(demoted.contains("<h2 data-source-line=\"1\">"))
    #expect(demoted.contains("<p data-source-line=\"3\">"))
    #expect(demoted.contains("<br>"))

    let raw = PreviewHTML.render("<div>raw</div>\n", options: .plain)
    #expect(raw.contains("<p data-source-line=\"1\">"))
}

@Test func testBareHTMLHasNoSourceLines() throws {
    let root = Bundle.module.resourceURL!.appending(path: "Golden")
    let folders = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
    var sawMarkdown = false
    for folder in folders where folder.hasDirectoryPath {
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        for file in files where file.pathExtension == "md" {
            sawMarkdown = true
            let source = try String(contentsOf: file, encoding: .utf8)
            #expect(!BareHTML.render(source).contains("data-source-line"))
            #expect(!BareHTML.render(source, options: .plain).contains("data-source-line"))
        }
    }
    #expect(sawMarkdown)
}

private func strippingPreviewAttributes(_ html: String) -> String {
    html
        .replacingOccurrences(of: #" data-lang="[^"]*""#, with: "", options: .regularExpression)
        .replacingOccurrences(of: #" data-source-line="\d+""#, with: "", options: .regularExpression)
        .replacingOccurrences(of: #"<span data-task-line="\d+" data-task-checked="(true|false)">([☐☑])</span>"#, with: "$2", options: .regularExpression)
        .replacingOccurrences(of: #"<span data-task-done>(.*?)</span>"#, with: "$1", options: .regularExpression)
}

// MARK: Tasks (#135)

@Test func previewTaskBoxesCarryTheirSourceLineAndState() {
    let source = "# List\n\n- [ ] todo\n- [x] done\n"
    let preview = PreviewHTML.render(source, options: .plain)
    #expect(preview.contains("<li><span data-task-line=\"3\" data-task-checked=\"false\">☐</span> todo</li>"))
    #expect(preview.contains("<li><span data-task-line=\"4\" data-task-checked=\"true\">☑</span> <span data-task-done>done</span></li>"))
}

@Test func previewDoneTaskWrapsOnlyItsOwnText() {
    let source = "- [x] parent\n  - [ ] child\n"
    let preview = PreviewHTML.render(source, options: .plain)
    #expect(preview.contains("<li><span data-task-line=\"1\" data-task-checked=\"true\">☑</span> <span data-task-done>parent</span>\n<ul>"))
    #expect(preview.contains("<li><span data-task-line=\"2\" data-task-checked=\"false\">☐</span> child</li>"))
}

@Test func previewTasksInLooseLists() {
    let loose = PreviewHTML.render("1. [ ] a\n\n2. [x] b\n", options: .plain)
    #expect(loose.contains("<p><span data-task-line=\"1\" data-task-checked=\"false\">☐</span> a</p>"))
    #expect(loose.contains("<p><span data-task-line=\"3\" data-task-checked=\"true\">☑</span> <span data-task-done>b</span></p>"))
    // swift-markdown's cmark-gfm doesn't see a box inside a blockquote, so
    // the Preview shows `[ ]` there as text with nothing to click, as Copy does.
    #expect(!PreviewHTML.render("> - [ ] a\n", options: .plain).contains("data-task"))
}

@Test func previewEmptyTaskEmitsAClickableBox() {
    // The GFM marker keeps the space after `]`; there is no task text.
    let source = "- [ ] \n- [x] \n"
    let preview = PreviewHTML.render(source, options: .plain)
    #expect(preview.contains("<li><span data-task-line=\"1\" data-task-checked=\"false\">☐</span></li>"))
    #expect(preview.contains("<li><span data-task-line=\"2\" data-task-checked=\"true\">☑</span></li>"))
    #expect(!preview.contains("data-task-done"))
}

@Test func previewEmptyTaskStripsToTheBareBox() {
    let source = "- [ ] \n- [x] \n"
    let bare = BareHTML.render(source, options: .plain)
    #expect(bare.contains("<li>☐</li>"))
    #expect(bare.contains("<li>☑</li>"))
    #expect(!bare.contains("data-task"))
    #expect(strippingPreviewAttributes(PreviewHTML.render(source, options: .plain)) == bare)
}

@Test func previewTasksStripToBareHTML() throws {
    let root = Bundle.module.resourceURL!.appending(path: "Golden")
    var checked = 0
    for folder in ["default", "plain"] {
        for name in ["task-list", "task-list-nested", "lists-mixed"] {
            let file = root.appending(path: "\(folder)/\(name).md")
            guard let source = try? String(contentsOf: file, encoding: .utf8) else { continue }
            let options: RenderOptions = folder == "plain" ? .plain : .default
            let bare = BareHTML.render(source, options: options)
            #expect(!bare.contains("data-task"))
            #expect(strippingPreviewAttributes(PreviewHTML.render(source, options: options)) == bare, "\(folder)/\(name)")
            checked += 1
        }
    }
    #expect(checked == 3)
}
