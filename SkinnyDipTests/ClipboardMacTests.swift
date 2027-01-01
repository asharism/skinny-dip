#if os(macOS)
import AppKit
import Testing
import WebKit
import MarkdownCore
@testable import SkinnyDip

/// Writes to a private pasteboard and reads every flavor back, the closest a
/// test gets to a paste. The paste matrix checks what destinations do with it.
@MainActor
struct ClipboardMacTests {
    private let pasteboard = NSPasteboard(name: .init("SkinnyDipTests.\(UUID().uuidString)"))

    @Test func previewCopyCommitsAndUsesTheCurrentMarkdown() async throws {
        let preview = PreviewWebView(frame: .zero, configuration: WKWebViewConfiguration())
        preview.markdown = "![Old](image.png)"
        var current = "[Safe](https://example.com)"
        var prepareCount = 0
        preview.prepareCopy = { prepareCount += 1; return current }
        preview.pasteboard = pasteboard
        defer { pasteboard.releaseGlobally() }

        await preview.copySelection(.richText).value
        #expect(prepareCount == 1)
        #expect(pasteboard.string(forType: .string) == current)
        let html = try #require(pasteboard.string(forType: .html))
        #expect(html.contains("<a href=\"https://example.com\">Safe</a>"))
        #expect(!html.contains("alt=\"Old\""))
    }

    @Test func richTextWritesHTMLAndMarkdownButNoRTF() throws {
        let payload = CopyAsRichText.payload(for: "# Notes\n\n- [x] done ☑\n")
        MacClipboard(pasteboard: pasteboard).write(payload)
        defer { pasteboard.releaseGlobally() }

        let html = try #require(pasteboard.data(forType: .html))
        #expect(String(decoding: html, as: UTF8.self) == payload.html)
        #expect(pasteboard.string(forType: .string) == "# Notes\n\n- [x] done ☑\n")
        #expect(pasteboard.string(forType: .skinnyDipMarkdown) == "# Notes\n\n- [x] done ☑\n")
        #expect(pasteboard.types?.contains(.rtf) == false)
        #expect(pasteboard.pasteboardItems?.count == 1)
    }

    @Test func plainTextWritesOnlyText() {
        MacClipboard(pasteboard: pasteboard).write(plainText: "<h2>Notes</h2>")
        defer { pasteboard.releaseGlobally() }

        #expect(pasteboard.string(forType: .string) == "<h2>Notes</h2>")
        #expect(pasteboard.data(forType: .html) == nil)
        #expect(pasteboard.data(forType: .skinnyDipMarkdown) == nil)
    }

    @Test func aNewCopyReplacesTheOldFlavors() {
        let clipboard = MacClipboard(pasteboard: pasteboard)
        clipboard.write(CopyAsRichText.payload(for: "Hello"))
        clipboard.write(plainText: "Hello")
        defer { pasteboard.releaseGlobally() }

        #expect(pasteboard.data(forType: .html) == nil)
    }
    @Test func advertisedButUndecodablePasteLeavesTextUnchangedAndExplainsFailure() {
        let item = NSPasteboardItem()
        item.setData(Data([0, 159, 146, 150]), forType: .webArchive)
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
        defer { pasteboard.releaseGlobally() }
        let harness = NativeEditorHarness(text: "unchanged")
        defer { harness.teardown() }
        harness.textView.pasteboard = pasteboard
        var failures: [String] = []
        let token = NotificationCenter.default.addObserver(forName: .skinnyDipPasteFailed, object: nil, queue: .main) { note in
            if let message = note.userInfo?["message"] as? String,
               note.object as? UUID == harness.coordinator.parent.documentID { failures.append(message) }
        }
        defer { NotificationCenter.default.removeObserver(token) }

        // The menu still offers an advertised HTML conversion; conversion failing
        // is a different state from there being nothing the app can paste at all.
        harness.textView.selectAll(nil)
        #expect(harness.textView.selectedRange().length == 9)
        #expect(harness.textView.validateUserInterfaceItem(NSMenuItem(title: "Paste", action: #selector(NSTextView.paste(_:)), keyEquivalent: "v")))
        harness.event { harness.textView.insertMarkdownFromPasteboard(plain: false) }

        #expect(harness.textView.string == "unchanged")
        #expect(harness.textView.selectedRange() == NSRange(location: 0, length: 9))
        #expect(failures == [PasteFailureStatus.message])
    }

    @Test func unavailablePasteNeedsNoFailureFeedback() {
        pasteboard.clearContents()
        defer { pasteboard.releaseGlobally() }
        let harness = NativeEditorHarness(text: "unchanged")
        defer { harness.teardown() }
        harness.textView.pasteboard = pasteboard
        var failures: [String] = []
        let token = NotificationCenter.default.addObserver(forName: .skinnyDipPasteFailed, object: nil, queue: .main) { note in
            if let message = note.userInfo?["message"] as? String,
               note.object as? UUID == harness.coordinator.parent.documentID { failures.append(message) }
        }
        defer { NotificationCenter.default.removeObserver(token) }
        #expect(!pasteboard.canPasteFromPasteboard)
        harness.textView.insertMarkdownFromPasteboard(plain: false)
        #expect(harness.textView.string == "unchanged")
        #expect(failures.isEmpty)
    }

    @Test func emptyConversionDoesNotEraseSelection() {
        let item = NSPasteboardItem()
        item.setData(Data(), forType: .html)
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
        defer { pasteboard.releaseGlobally() }
        let harness = NativeEditorHarness(text: "keep me")
        defer { harness.teardown() }
        harness.textView.pasteboard = pasteboard
        var failures: [String] = []
        let token = NotificationCenter.default.addObserver(forName: .skinnyDipPasteFailed, object: nil, queue: .main) { note in
            if let message = note.userInfo?["message"] as? String,
               note.object as? UUID == harness.coordinator.parent.documentID { failures.append(message) }
        }
        defer { NotificationCenter.default.removeObserver(token) }
        harness.textView.selectAll(nil)
        harness.event { harness.textView.insertMarkdownFromPasteboard(plain: false) }
        #expect(harness.textView.string == "keep me")
        #expect(failures == [PasteFailureStatus.message])

        pasteboard.clearContents()
        pasteboard.setString("Plain from the Editor", forType: .string)
        harness.event { harness.textView.paste(nil) }
        #expect(harness.textView.string == "Plain from the Editor")
        #expect(failures == [PasteFailureStatus.message])
    }

    @Test func rtfFallbackRetainsItsPlainText() {
        pasteboard.clearContents()
        pasteboard.setData(NSAttributedString(string: "Plain from rich text").rtf(from: NSRange(location: 0, length: 20), documentAttributes: [:])!, forType: .rtf)
        defer { pasteboard.releaseGlobally() }
        #expect(pasteboard.pasteContents.plainText == "Plain from rich text")
    }
}
#endif
