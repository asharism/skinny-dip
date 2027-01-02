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
        #expect(MacClipboard(pasteboard: pasteboard).write(payload))
        defer { pasteboard.releaseGlobally() }

        let html = try #require(pasteboard.data(forType: .html))
        #expect(String(decoding: html, as: UTF8.self) == payload.html)
        #expect(pasteboard.string(forType: .string) == "# Notes\n\n- [x] done ☑\n")
        #expect(pasteboard.string(forType: .skinnyDipMarkdown) == "# Notes\n\n- [x] done ☑\n")
        #expect(pasteboard.types?.contains(.rtf) == false)
        #expect(pasteboard.pasteboardItems?.count == 1)
    }

    @Test func plainTextWritesOnlyText() {
        #expect(MacClipboard(pasteboard: pasteboard).write(plainText: "<h2>Notes</h2>"))
        defer { pasteboard.releaseGlobally() }

        #expect(pasteboard.string(forType: .string) == "<h2>Notes</h2>")
        #expect(pasteboard.data(forType: .html) == nil)
        #expect(pasteboard.data(forType: .skinnyDipMarkdown) == nil)
    }

    @Test func aNewCopyReplacesTheOldFlavors() {
        let clipboard = MacClipboard(pasteboard: pasteboard)
        #expect(clipboard.write(CopyAsRichText.payload(for: "Hello")))
        #expect(clipboard.write(plainText: "Hello"))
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

    /// The exact implementation behind Copy as Rich Text / its shortcut and Copy
    /// as HTML. Neither the app nor these tests need a key window for this seam.
    @Test func focusedCopyCommandsCommitOnePendingNativeCharacter() async throws {
        let settled = "Safe\n\n![Local](missing.png)"
        let current = "Safex\n\n![Local](missing.png)"
        let body = "<p>Safex</p>\n<p>Local</p>"
        let routes = [("Rich Text menu", CopyCommand.richText), ("Rich Text shortcut", .richText), ("HTML menu", .html)]
        for (index, route) in routes.enumerated() {
            let harness = NativeEditorHarness(text: settled)
            defer { harness.teardown() }
            let clipboard = RecordingClipboard()
            let id = harness.documentID
            let status = EditorOnlyCopyStatusModel(documentID: { id }, acceptsHTML: true)
            var publishedSource = settled
            var prepareCount = 0
            var source = CopySource(markdown: settled, selection: nil, documentID: id)
            source.prepareForCopy = { _ in
                prepareCount += 1
                let prepared = harness.controller.preparedCopySource(
                    fallback: CopySource(markdown: publishedSource, selection: harness.model.selection, documentID: id)
                )
                publishedSource = prepared.markdown
                // This is ContentView's sourceDidChange invalidation, either
                // delivered during preparation or queued after the copy result.
                if index == 0 { status.sourceDidChange(publishedSource) }
                return status.preparedForCopy(prepared)
            }

            harness.event {
                harness.textView.setSelectedRange(NSRange(location: 4, length: 0))
                harness.textView.insertText("x", replacementRange: harness.textView.selectedRange())
            }
            #expect(publishedSource == settled, "Initial FocusedValue must be read-only: \(route.0)")
            CopyCommands.write(route.1, source: source, clipboard: clipboard)
            #expect(harness.textView.string == current, "Native insertion: \(route.0)")
            #expect(publishedSource == current, "Committed binding: \(route.0)")
            #expect(prepareCount == 1, "\(route.0) must use the prepared producer")
            if index > 0 {
                DispatchQueue.main.async { status.sourceDidChange(current) }
            }
            for _ in 0..<20 where status.omissions != [CopyOmission(kind: .localImage, sourceLine: 3)] {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(status.omissions == [CopyOmission(kind: .localImage, sourceLine: 3)], "\(route.0) notice and document identity")

            #expect((route.1 == .html ? clipboard.plainText : clipboard.payload?.plainText) == (route.1 == .html ? body : current), "Full pending Source: \(route.0)")
            let firstHTML = try #require(route.1 == .html ? clipboard.plainText : clipboard.payload?.html)
            if route.1 == .html {
                #expect(firstHTML == body, "HTML menu exact body, including blank line: \(route.0)")
            } else {
                let bare = try #require(firstHTML.components(separatedBy: "<body>\n").last)
                #expect(bare.hasPrefix(body), "Rich Text exact body, including blank line: \(route.0)")
                #expect(firstHTML.hasPrefix("<html><head><meta charset=\"utf-8\"></head><body>\n"), "Existing HTML wrapper: \(route.0)")
            }
            // A settled second copy takes the same production route and is byte-identical.
            harness.event { harness.update() }
            CopyCommands.write(route.1, source: source, clipboard: clipboard)
            #expect(try #require(route.1 == .html ? clipboard.plainText : clipboard.payload?.html) == firstHTML, "Settled bytes must not change: \(route.0)")
            #expect(harness.textView.string == current)

            status.sourceDidChange("Safey\n\n![Local](missing.png)")
            #expect(status.omissions == nil, "A later real Source edit still dismisses: \(route.0)")
        }
    }

    @Test func focusedCopyWithoutPendingEditKeepsExternalSourceAndCurrentNativeSelection() throws {
        let harness = NativeEditorHarness(text: "Old native text")
        defer { harness.teardown() }
        let clipboard = RecordingClipboard()
        harness.coordinator.replaceBindingFromOutside("Safe\n\n![Reloaded](external.png)")
        var source = CopySource(markdown: harness.model.text, selection: harness.model.selection, documentID: harness.documentID)
        source.prepareForCopy = { fallback in
            harness.controller.preparedCopySource(fallback: fallback)
        }
        CopyCommands.write(.html, source: source, clipboard: clipboard)
        #expect(clipboard.plainText == "<p>Safe</p>\n<p>Reloaded</p>", "No pending edit preserves external-reload authority")

        harness.event { harness.update() }
        harness.textView.setSelectedRange(NSRange(location: 0, length: 4))
        harness.event { harness.textView.insertText("x", replacementRange: NSRange(location: 4, length: 0)) }
        CopyCommands.write(.html, source: source, clipboard: clipboard)
        #expect(clipboard.plainText == "<p>Safe</p>", "A pending insertion preserves the live native selection")
    }

    @Test func copyFailuresAreDocumentScopedAndRetriesPreserveEveryByte() throws {
        let id = UUID()
        var successKinds: [String] = []
        var failureDocuments: [UUID?] = []
        var failureMessages: [String?] = []
        let successObserver = NotificationCenter.default.addObserver(forName: .skinnyDipDidCopy, object: nil, queue: nil) {
            guard $0.userInfo?["documentID"] as? String == id.uuidString else { return }
            if let kind = $0.userInfo?["kind"] as? String { successKinds.append(kind) }
        }
        let failureObserver = NotificationCenter.default.addObserver(forName: .skinnyDipCopyFailed, object: nil, queue: nil) {
            guard $0.object as? UUID == id else { return }
            failureDocuments.append($0.object as? UUID)
            failureMessages.append($0.userInfo?["message"] as? String)
        }
        defer {
            NotificationCenter.default.removeObserver(successObserver)
            NotificationCenter.default.removeObserver(failureObserver)
        }

        let markdown = "cat\n\n![Local](one.png) and [link](ftp://example.com)"
        let selection = try #require(markdown.range(of: "![Local](one.png)"))
        let ns = markdown as NSString
        let multiRanges = [ns.range(of: "cat"), ns.range(of: "[link](ftp://example.com)")].map {
            $0.location..<NSMaxRange($0)
        }
        let operations: [(name: String, kind: String, write: (any Clipboard) -> Bool)] = [
            ("plain", "markdown", { CopyWriter.write(.plain, markdown: markdown, selection: selection, documentID: id, clipboard: $0) }),
            ("rich", "richText", { CopyWriter.write(.richText, markdown: markdown, selection: selection, documentID: id, clipboard: $0) }),
            ("HTML", "html", { CopyWriter.write(.html, markdown: markdown, selection: selection, documentID: id, clipboard: $0) }),
            ("rich convenience", "richText", { CopyWriter.writeRichText(markdown: markdown, selection: selection, documentID: id, clipboard: $0) }),
            ("split Markdown", "markdown", { CopyWriter.writeMarkdown(markdown: markdown, selection: selection, documentID: id, clipboard: $0) }),
            ("multi plain", "markdown", { CopyWriter.writeMultiSelection(.plain, ranges: multiRanges, in: markdown, documentID: id, clipboard: $0) }),
            ("multi rich", "richText", { CopyWriter.writeMultiSelection(.richText, ranges: multiRanges, in: markdown, documentID: id, clipboard: $0) }),
            ("multi HTML", "html", { CopyWriter.writeMultiSelection(.html, ranges: multiRanges, in: markdown, documentID: id, clipboard: $0) }),
        ]

        for operation in operations {
            let clipboard = RecordingClipboard()
            clipboard.writeResult = false
            let successCount = successKinds.count
            let failureCount = failureMessages.count

            #expect(!operation.write(clipboard), operation.name)
            #expect(clipboard.attempts == 1, operation.name)
            #expect(successKinds.count == successCount, "Failed \(operation.name) reported success")
            #expect(failureMessages.count == failureCount + 1, "Failed \(operation.name) must report exactly once")
            #expect(failureDocuments.last == id, operation.name)
            #expect(failureMessages.last == CopyFailureStatus.message, operation.name)
            let failedPayload = clipboard.payload
            let failedPlainText = clipboard.plainText

            clipboard.writeResult = true
            #expect(operation.write(clipboard), "Retrying \(operation.name)")
            #expect(clipboard.attempts == 2, operation.name)
            #expect(successKinds.count == successCount + 1, operation.name)
            #expect(successKinds.last == operation.kind, operation.name)
            #expect(failureMessages.count == failureCount + 1, "A successful retry must not report failure: \(operation.name)")
            #expect(clipboard.payload?.html == failedPayload?.html, "HTML bytes changed on retry: \(operation.name)")
            #expect(clipboard.payload?.plainText == failedPayload?.plainText, "Markdown bytes changed on retry: \(operation.name)")
            #expect(clipboard.plainText == failedPlainText, "Plain/HTML bytes changed on retry: \(operation.name)")
        }
        #expect(successKinds.count == operations.count)
        #expect(failureMessages == Array(repeating: Optional(CopyFailureStatus.message), count: operations.count))
        #expect(failureDocuments == Array(repeating: Optional(id), count: operations.count))
    }

    @Test func noSelectionCopyIsMuteAndNeverCallsTheClipboard() {
        let id = UUID()
        var feedback = 0
        let successObserver = NotificationCenter.default.addObserver(forName: .skinnyDipDidCopy, object: nil, queue: nil) {
            if $0.userInfo?["documentID"] as? String == id.uuidString { feedback += 1 }
        }
        let failureObserver = NotificationCenter.default.addObserver(forName: .skinnyDipCopyFailed, object: nil, queue: nil) {
            if $0.object as? UUID == id { feedback += 1 }
        }
        defer {
            NotificationCenter.default.removeObserver(successObserver)
            NotificationCenter.default.removeObserver(failureObserver)
        }
        let markdown = "nothing selected"
        let selections: [Range<String.Index>?] = [nil, markdown.startIndex..<markdown.startIndex]
        for selection in selections {
            let clipboard = RecordingClipboard()
            clipboard.writeResult = false
            #expect(!CopyWriter.write(.plain, markdown: markdown, selection: selection, documentID: id, clipboard: clipboard))
            #expect(clipboard.attempts == 0)
        }
        let carets = RecordingClipboard()
        carets.writeResult = false
        #expect(!CopyWriter.writeMultiSelection(.plain, ranges: [0..<0, 4..<4], in: markdown, documentID: id, clipboard: carets))
        #expect(carets.attempts == 0)
        #expect(feedback == 0)
    }

    @Test func everyRichFlavorFailureAndObjectWriteFailureReturnsFalse() {
        for failedFlavor in 0..<3 {
            var flavorResults = [true, true, true]
            flavorResults[failedFlavor] = false
            var objectWrites = 0
            #expect(!MacClipboard.finishRichTextWrite(flavorResults: flavorResults) {
                objectWrites += 1
                return true
            })
            #expect(objectWrites == 0, "A partial rich payload must never be published")
        }
        #expect(!MacClipboard.finishRichTextWrite(flavorResults: [true, true, true]) { false })
        #expect(MacClipboard.finishRichTextWrite(flavorResults: [true, true, true]) { true })
    }

    @Test func rtfFallbackRetainsItsPlainText() {
        pasteboard.clearContents()
        pasteboard.setData(NSAttributedString(string: "Plain from rich text").rtf(from: NSRange(location: 0, length: 20), documentAttributes: [:])!, forType: .rtf)
        defer { pasteboard.releaseGlobally() }
        #expect(pasteboard.pasteContents.plainText == "Plain from rich text")
    }
}

private final class RecordingClipboard: Clipboard {
    var payload: CopyPayload?
    var plainText: String?
    var writeResult = true
    private(set) var attempts = 0

    func write(_ payload: CopyPayload) -> Bool {
        attempts += 1
        self.payload = payload
        plainText = nil
        return writeResult
    }

    func write(plainText: String) -> Bool {
        attempts += 1
        self.plainText = plainText
        payload = nil
        return writeResult
    }
}
#endif
