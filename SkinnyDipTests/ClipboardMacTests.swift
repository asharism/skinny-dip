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

        #expect(await preview.copySelection(.richText).value)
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
        let recorder = CopyFeedbackRecorder(documentID: id)
        let markdown = "# Cafe\u{0301}\n\n![Local](one.png) and [link](ftp://example.com)"
        let selection = markdown.startIndex..<markdown.endIndex
        let ns = markdown as NSString
        let multiRanges = [ns.range(of: "# Cafe\u{0301}"), ns.range(of: "[link](ftp://example.com)")].map {
            $0.location..<NSMaxRange($0)
        }
        let operations: [(name: String, kind: String, richPayload: Bool, write: (any Clipboard) -> Bool)] = [
            ("plain", "markdown", false, { CopyWriter.write(.plain, markdown: markdown, selection: selection, documentID: id, clipboard: $0) }),
            ("rich", "richText", true, { CopyWriter.write(.richText, markdown: markdown, selection: selection, documentID: id, clipboard: $0) }),
            ("HTML", "html", false, { CopyWriter.write(.html, markdown: markdown, selection: selection, documentID: id, clipboard: $0) }),
            ("rich convenience", "richText", true, { CopyWriter.writeRichText(markdown: markdown, selection: selection, documentID: id, clipboard: $0) }),
            ("split Markdown", "markdown", false, { CopyWriter.writeMarkdown(markdown: markdown, selection: selection, documentID: id, clipboard: $0) }),
            ("multi plain", "markdown", false, { CopyWriter.writeMultiSelection(.plain, ranges: multiRanges, in: markdown, documentID: id, clipboard: $0) }),
            ("multi rich", "richText", true, { CopyWriter.writeMultiSelection(.richText, ranges: multiRanges, in: markdown, documentID: id, clipboard: $0) }),
            ("multi HTML", "html", false, { CopyWriter.writeMultiSelection(.html, ranges: multiRanges, in: markdown, documentID: id, clipboard: $0) }),
        ]

        for operation in operations {
            let clipboard = RecordingClipboard()
            clipboard.writeResult = false
            let successCount = recorder.successKinds.count
            let failureCount = recorder.failureMessages.count

            #expect(!operation.write(clipboard), "\(operation.name)")
            #expect(clipboard.attempts == 1, "\(operation.name)")
            #expect(recorder.successKinds.count == successCount, "Failed \(operation.name) reported success")
            #expect(recorder.failureMessages.count == failureCount + 1, "Failed \(operation.name) must report exactly once")
            #expect(recorder.failureDocuments.last == id, "\(operation.name)")
            #expect(recorder.failureMessages.last == CopyFailureStatus.message, "\(operation.name)")
            let failedPayloadBytes = clipboard.payload.map { (html: Data($0.html.utf8), markdown: Data($0.plainText.utf8)) }
            let failedPlainTextBytes = clipboard.plainText.map { Data($0.utf8) }
            let copiedMarkdownBytes = failedPayloadBytes?.markdown ?? failedPlainTextBytes
            #expect(copiedMarkdownBytes?.range(of: Data("Cafe\u{0301}".utf8)) != nil,
                    "Decomposed UTF-8 must be present in the payload: \(operation.name)")
            if operation.richPayload {
                #expect(failedPayloadBytes?.html.isEmpty == false, "\(operation.name)")
                #expect(failedPayloadBytes?.markdown.isEmpty == false, "\(operation.name)")
                #expect(failedPlainTextBytes == nil, "\(operation.name)")
            } else {
                #expect(failedPayloadBytes == nil, "\(operation.name)")
                #expect(failedPlainTextBytes?.isEmpty == false, "\(operation.name)")
            }

            clipboard.writeResult = true
            #expect(operation.write(clipboard), "Retrying \(operation.name)")
            #expect(clipboard.attempts == 2, "\(operation.name)")
            #expect(recorder.successKinds.count == successCount + 1, "\(operation.name)")
            #expect(recorder.successKinds.last == operation.kind, "\(operation.name)")
            #expect(recorder.failureMessages.count == failureCount + 1, "A successful retry must not report failure: \(operation.name)")
            let retryPayloadBytes = clipboard.payload.map { (html: Data($0.html.utf8), markdown: Data($0.plainText.utf8)) }
            #expect(retryPayloadBytes?.html == failedPayloadBytes?.html, "HTML UTF-8 bytes changed on retry: \(operation.name)")
            #expect(retryPayloadBytes?.markdown == failedPayloadBytes?.markdown, "Markdown UTF-8 bytes changed on retry: \(operation.name)")
            #expect(clipboard.plainText.map { Data($0.utf8) } == failedPlainTextBytes, "Plain/HTML UTF-8 bytes changed on retry: \(operation.name)")
        }
        #expect(recorder.successKinds.count == operations.count)
        #expect(recorder.failureMessages == Array(repeating: Optional(CopyFailureStatus.message), count: operations.count))
        #expect(recorder.failureDocuments == Array(repeating: Optional(id), count: operations.count))
    }

    @Test func noSelectionCopyIsMuteAndNeverCallsTheClipboard() {
        let id = UUID()
        let recorder = CopyFeedbackRecorder(documentID: id)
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
        #expect(recorder.feedbackCount == 0)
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

/// Records the synchronous notifications sent by main-actor copy commands.
/// The explicit bridge avoids mutating captured locals in @Sendable observer blocks.
@MainActor
private final class CopyFeedbackRecorder {
    let documentID: UUID
    var successKinds: [String] = []
    var failureDocuments: [UUID?] = []
    var failureMessages: [String?] = []
    private var observers: [NSObjectProtocol] = []

    var feedbackCount: Int { successKinds.count + failureMessages.count }

    init(documentID: UUID) {
        self.documentID = documentID
        let documentID = self.documentID
        for name in [Notification.Name.skinnyDipDidCopy, .skinnyDipCopyFailed] {
            let observer = NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] note in
                let matches = note.name == .skinnyDipDidCopy
                    ? note.userInfo?["documentID"] as? String == documentID.uuidString
                    : note.object as? UUID == documentID
                guard matches else { return }
                let isSuccess = note.name == .skinnyDipDidCopy
                let kind = note.userInfo?["kind"] as? String
                let message = note.userInfo?["message"] as? String
                let document = note.object as? UUID
                // Copy commands post synchronously on the main actor; bridge
                // only these value types, not the non-Sendable Notification.
                MainActor.assumeIsolated { self?.record(isSuccess: isSuccess, kind: kind, document: document, message: message) }
            }
            observers.append(observer)
        }
    }

    isolated deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    private func record(isSuccess: Bool, kind: String?, document: UUID?, message: String?) {
        if isSuccess {
            if let kind { successKinds.append(kind) }
        } else {
            failureDocuments.append(document)
            failureMessages.append(message)
        }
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
