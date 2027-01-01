#if os(macOS)
import AppKit
import PDFKit
import Testing
import WebKit
import MarkdownCore
@testable import SkinnyDip

/// Print (⌘P): the off-screen Preview page, its paper style and its pagination.
@MainActor
@Suite(.serialized) // PDF printing uses process-wide AppKit print state.
struct PreviewPrintTests {
    private static let longDocument = (1...120)
        .map { "## Section \($0)\n\nParagraph \($0) of the printed document." }
        .joined(separator: "\n\n") + "\n\nThe very last line."

    @Test func printStyleIgnoresThemeAndZoom() async throws {
        let printer = PreviewPrinter(pageWidth: 540)
        try await printer.load(html: PreviewHTML.render("# Title\n\nBody text."))
        // A dark Theme and 200% Zoom, the way the live Preview gets them.
        _ = try await printer.webView.callAsyncJavaScript(
            "setTheme(vars); setZoom(2);",
            arguments: ["vars": ["--fg": "#eeeeee", "--heading": "#ffcc88"]],
            contentWorld: .page
        )
        printer.webView.mediaType = "print"
        let style = try await printer.webView.callAsyncJavaScript(
            """
            const h = getComputedStyle(document.querySelector("h1, h2"));
            const p = getComputedStyle(document.querySelector("p"));
            const html = getComputedStyle(document.documentElement);
            const body = getComputedStyle(document.body);
            return [h.color, p.color, html.fontSize, body.overflowY, body.height === html.height ? "fixed" : "auto"];
            """,
            contentWorld: .page
        ) as? [String]
        let values = try #require(style)
        #expect(values[0] == "rgb(0, 0, 0)")
        #expect(values[1] == "rgb(0, 0, 0)")
        #expect(values[2].hasPrefix("14.66"))  // 11pt, not 13px × Zoom
        #expect(values[3] == "visible")
    }

    @Test func longDocumentPrintsEveryPage() async throws {
        let pdf = try await Self.printToPDF(Self.longDocument, title: "Long Notes.md")
        #expect(pdf.pageCount > 3)
        let text = pdf.string ?? ""
        #expect(text.contains("Section 1"))
        #expect(text.contains("The very last line."))
        #expect(!text.contains("Your formatted text appears here."))
        // Header (Tab title) and footer (page numbers) on every page.
        let second = pdf.page(at: 1)?.string ?? ""
        #expect(second.contains("Long Notes.md"))
        #expect(second.contains("2 of \(pdf.pageCount)"))
    }

    @Test func headerAndFooterCanBeTurnedOff() async throws {
        let pdf = try await Self.printToPDF(Self.longDocument, title: "Long Notes.md", headerAndFooter: false)
        let second = pdf.page(at: 1)?.string ?? ""
        #expect(!second.contains("Long Notes.md"))
        #expect(!second.contains("2 of \(pdf.pageCount)"))
    }

    private static func printToPDF(_ markdown: String, title: String, headerAndFooter: Bool = true) async throws -> PDFDocument {
        let info = PreviewPrinter.printInfo()
        info.dictionary()[NSPrintInfo.AttributeKey.headerAndFooter] = headerAndFooter
        let printer = PreviewPrinter(pageWidth: info.imageablePageBounds.width)
        try await printer.load(html: PreviewHTML.render(markdown))

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("skinny-print-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        info.jobDisposition = .save
        info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = url

        let operation = printer.operation(printInfo: info, title: title)
        operation.showsPrintPanel = false
        operation.showsProgressPanel = false
        let window = NSWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: 600, height: 400),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        defer { window.close() }
        let done = PrintDone(printer: printer, operation: operation)
        operation.runModal(
            for: window,
            delegate: done,
            didRun: #selector(PrintDone.didRun(_:success:contextInfo:)),
            contextInfo: nil
        )
        #expect(PrintWait.wait(for: done, seconds: 10))
        let data = try Data(contentsOf: url)
        return try #require(PDFDocument(data: data))
    }

    @Test func navigationWithoutDelegateCompletionTimesOut() async throws {
        let printer = PreviewPrinter(pageWidth: 540, startNavigation: { _, _, _ in })
        await #expect(throws: PreviewPrinter.Failure.readinessTimeout.self) {
            try await printer.load(html: PreviewHTML.render("Body"), readinessTimeout: 0.05)
        }
        // A late completion cannot resume the already completed continuation.
        printer.finishLoading()
    }

    @Test func renderingWithoutCompletionTimesOut() async throws {
        let printer = PreviewPrinter(pageWidth: 540, startNavigation: { webView, _, _ in
            webView.navigationDelegate?.webView?(webView, didFinish: nil)
        })
        printer.renderPreview = { _ in try await Task.never() }
        await #expect(throws: PreviewPrinter.Failure.readinessTimeout.self) {
            try await printer.load(html: PreviewHTML.render("Body"), readinessTimeout: 0.05)
        }
    }

    @Test func readinessContinuesWithinDeadline() async throws {
        let printer = PreviewPrinter(pageWidth: 540)
        try await printer.load(html: PreviewHTML.render("Body"), readinessTimeout: 1)
        let body = try await printer.webView.evaluateJavaScript("document.getElementById('content').textContent") as? String
        #expect(body == "Body")
    }

    @Test func readinessTimeoutRecoversForTheNextAttempt() async throws {
        let responds = PrintPreparationContinuation()
        let printer = PreviewPrinter(pageWidth: 540, startNavigation: { webView, page, access in
            if responds.completed {
                webView.loadFileURL(page, allowingReadAccessTo: access)
            }
        })
        await #expect(throws: PreviewPrinter.Failure.readinessTimeout.self) {
            try await printer.load(html: PreviewHTML.render("Body"), readinessTimeout: 0.01)
        }
        responds.markCompleted()
        try await printer.load(html: PreviewHTML.render("Body"), readinessTimeout: 1)
        let body = try await printer.webView.evaluateJavaScript("document.getElementById('content').textContent") as? String
        #expect(body == "Body")
    }

    @Test func duplicatePrintForOneWindowIsIgnored() async throws {
        let window = NSWindow()
        let ready = PrintPreparationContinuation()
        let finish = PrintPreparationContinuation()
        defer {
            PreviewPrinter.resetPrintHook()
            PreviewPrinter.cancelActivePrints()
        }
        var loadCount = 0
        PreviewPrinter.performPrint = { printer, _, _, _ in
            loadCount += 1
            ready.resume()
            await finish.wait()
            printer.completePrint()
        }
        let first = Task { PreviewPrinter.print(markdown: "First", title: "", window: window) }
        await ready.wait()
        PreviewPrinter.print(markdown: "Second", title: "", window: window)
        #expect(loadCount == 1)
        finish.resume()
        await first.value
        for _ in 0..<100 {
            if PreviewPrinter.performPrintIsUnclaimed(for: window) { break }
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(PreviewPrinter.performPrintIsUnclaimed(for: window))
    }

    @Test func differentWindowsCanPrintIndependently() async throws {
        defer {
            PreviewPrinter.resetPrintHook()
            PreviewPrinter.cancelActivePrints()
        }
        let firstWindow = NSWindow()
        let secondWindow = NSWindow()
        var calls: [ObjectIdentifier] = []
        PreviewPrinter.performPrint = { _, _, _, key in
            calls.append(key)
        }
        PreviewPrinter.print(markdown: "First", title: "", window: firstWindow)
        PreviewPrinter.print(markdown: "Second", title: "", window: secondWindow)
        await PrintWait.yieldUntil { calls.count >= 2 }
        #expect(Set(calls) == [ObjectIdentifier(firstWindow), ObjectIdentifier(secondWindow)])
        PreviewPrinter.cancelActivePrints()
        #expect(!PreviewPrinter.hasActivePrints)
    }

    @Test func closingDuringRenderingReleasesPrintOwnership() async throws {
        defer {
            PreviewPrinter.resetPrintHook()
            PreviewPrinter.cancelActivePrints()
        }
        var window: NSWindow? = NSWindow()
        // ARC owns this bare fixture window, not AppKit's legacy close release.
        window?.isReleasedWhenClosed = false
        weak var weakWindow = window
        let lifetime = PrintLifetime()
        let rendering = PrintPreparationContinuation()
        var cancelOnClose: (() -> Void)!
        cancelOnClose = { [weak window] in
            cancelOnClose = nil
            window?.close()
        }
        var printed = false
        PreviewPrinter.performPrint = { _, _, _, _ in printed = true }
        try #require(window != nil)
        PreviewPrinter.print(markdown: "Close during Rendering", title: "", window: window!)
        var printer: PreviewPrinter? = try #require(PreviewPrinter.printer(for: window!))
        lifetime.printer = printer
        printer?.renderPreview = { _ in
            cancelOnClose()
            rendering.resume()
            try await UncancellableWait().wait()
        }
        printer = nil
        await rendering.wait()
        await PrintWait.yieldUntil { lifetime.printer == nil }
        window = nil
        PrintWait.drainMainQueue()
        #expect(!PreviewPrinter.hasActivePrints)
        #expect(lifetime.printer == nil)
        #expect(!printed)
        #expect(weakWindow == nil)
    }

    @Test func lateCompletionAfterWindowCloseClearsOwnershipByTheStoredKey() async throws {
        defer {
            PreviewPrinter.resetPrintHook()
            PreviewPrinter.cancelActivePrints()
        }
        var window: NSWindow? = NSWindow()
        // ARC owns this bare fixture window, not AppKit's legacy close release.
        window?.isReleasedWhenClosed = false
        weak var weakWindow = window
        let lifetime = PrintLifetime()
        let callback = PrintPreparationContinuation()
        let entered = PrintPreparationContinuation()
        PreviewPrinter.performPrint = { printer, _, _, _ in
            lifetime.printer = printer
            entered.resume()
            await callback.wait()
            printer.completePrint()
        }
        PreviewPrinter.print(markdown: "Close before completion", title: "", window: window!)
        await entered.wait()
        window?.close()
        window = nil
        callback.resume()
        await PrintWait.yieldUntil { !PreviewPrinter.hasActivePrints }
        #expect(!PreviewPrinter.hasActivePrints)
        PrintWait.drainMainQueue()
        #expect(lifetime.printer?.hasOwner == false)
        // AppKit may keep a closed NSWindow alive for its own run loop work.
    }

    @Test func cancellationDuringAWebKitWaitReleasesAppOwnership() async throws {
        defer {
            PreviewPrinter.resetPrintHook()
            PreviewPrinter.cancelActivePrints()
        }
        let lifetime = PrintLifetime()
        let window = NSWindow()
        let rendering = PrintPreparationContinuation()
        var printed = false
        PreviewPrinter.performPrint = { _, _, _, _ in printed = true }
        PreviewPrinter.print(markdown: "Non-cancellable JavaScript", title: "", window: window)
        var printer: PreviewPrinter? = try #require(PreviewPrinter.printer(for: window))
        lifetime.printer = printer
        weak var webView = printer?.webView
        printer?.renderPreview = { [weak webView] html in
            _ = try await webView?.callAsyncJavaScript(
                "setScrollSync(false); render(html);",
                arguments: ["html": html], contentWorld: .page
            )
            rendering.resume()
            _ = try await webView?.callAsyncJavaScript(
                "return await new Promise(() => {});", arguments: [:], contentWorld: .page
            )
        }
        printer = nil
        await rendering.wait()
        PreviewPrinter.cancelActivePrints()
        await PrintWait.yieldUntil { lifetime.printer == nil && lifetime.webView == nil }
        #expect(lifetime.printer == nil)
        withKnownIssue("WebKit can retain an unfinished non-cooperative JavaScript call's WebView") {
            #expect(lifetime.webView == nil)
        }
        #expect(!printed)
    }

    @Test func cancellationDuringRenderingCannotReachThePrintPanel() async throws {
        defer {
            PreviewPrinter.cancelActivePrints()
        }
        let printer = PreviewPrinter(pageWidth: 540)
        let rendering = PrintPreparationContinuation()
        var printed = false
        // Cancellation after navigation must cancel rendering and image waits.
        printer.renderPreview = { _ in
            rendering.resume()
            try await UncancellableWait().wait()
        }
        let preparation = Task {
            try await printer.load(html: PreviewHTML.render("Cancel"), readinessTimeout: 0.25)
            printed = true
        }
        await rendering.wait()
        preparation.cancel()
        await #expect(throws: CancellationError.self) { try await preparation.value }
        #expect(!printed)
    }

    @Test func webContentTerminationShowsRetryableFailure() async throws {
        let window = PrintTestWindow()
        defer {
            window.close()
            PreviewPrinter.cancelActivePrints()
        }
        var didPrint = false
        PreviewPrinter.performPrint = { _, _, _, _ in didPrint = true }
        defer { PreviewPrinter.resetPrintHook() }

        PreviewPrinter.print(markdown: "# Process termination", title: "", window: window)
        let printer = try #require(PreviewPrinter.printer(for: window))
        await PrintWait.yieldUntil { printer.isWaitingForNavigation }
        printer.webViewWebContentProcessDidTerminate(printer.webView)
        await PrintWait.yieldUntil {
            window.attachedSheet != nil || PreviewPrinter.performPrintIsUnclaimed(for: window)
        }
        let sheet = try #require(window.attachedSheet, "WebContent termination is a failure, not a cancellation")
        func labels(in view: NSView) -> [String] {
            ([(view as? NSTextField)?.stringValue] + view.subviews.flatMap(labels(in:))).compactMap { $0 }
        }
        let text = sheet.contentView.map(labels(in:)) ?? []
        #expect(text.contains("Couldn’t Print"))
        #expect(text.contains("The Preview didn’t finish loading. Please try again."))
        #expect(PreviewPrinter.performPrintIsUnclaimed(for: window))
        #expect(!didPrint)
    }

    @Test func readinessFailureHasConciseRetryMessage() {
        let error = PreviewPrinter.printFailure().localizedDescription
        #expect(error == "Couldn’t Print")
        #expect(PreviewPrinter.printFailure().localizedRecoverySuggestion == "The Preview didn’t finish loading. Please try again.")
    }

    @Test func printDoesNotWaitForeverOnImages() async throws {
        let printer = PreviewPrinter(pageWidth: 540)
        let start = Date()
        // A non-routable address never answers, so only the timeout ends the wait.
        try await printer.load(
            html: PreviewHTML.render("![never](http://10.255.255.1/never.png)"),
            imageTimeout: 0.5
        )
        #expect(Date().timeIntervalSince(start) < 5)
    }

    @Test func fileMenuHasPrintOnCommandP() throws {
        let fileMenu = try #require(NSApp.mainMenu?.items.first { $0.title == "File" }?.submenu)
        let print = try #require(fileMenu.items.first { $0.title == "Print…" })
        #expect(print.keyEquivalent == "p")
        #expect(print.keyEquivalentModifierMask == .command)
        #expect(fileMenu.items.contains { $0.title == "Page Setup…" })
    }
}

@MainActor private final class PrintTestWindow: NSWindow {
    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 500, height: 300), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
    }
}

@MainActor private final class PrintLifetime {
    weak var printer: PreviewPrinter? {
        didSet { webView = printer?.webView }
    }
    weak var webView: WKWebView?
}

/// A stored, deliberately unresolved continuation reproduces a JavaScript
/// promise which ignores Swift task cancellation.
private actor UncancellableWait {
    nonisolated(unsafe) private static var pending: [CheckedContinuation<Void, Never>] = []

    func wait() async throws {
        try Task.checkCancellation()
        await withCheckedContinuation { Self.pending.append($0) }
    }
}

@MainActor private final class PrintPreparationContinuation {
    private var continuation: CheckedContinuation<Void, Never>?
    private(set) var completed = false
    func markCompleted() { completed = true }
    func wait() async {
        guard !completed else { return }
        await withCheckedContinuation { continuation = $0 }
    }
    func resume() {
        continuation?.resume()
        continuation = nil
        completed = true
    }
}
extension Task where Success == Never, Failure == Never {
    static func never() async throws {
        try await sleep(nanoseconds: .max)
    }
}

/// A synchronous wrapper keeps AppKit's wait primitives out of an async context.
private enum PrintWait {
    static func drainMainQueue() {
        _ = CFRunLoopRunInMode(.defaultMode, 0.15, false)
    }

    @MainActor
    static func yieldUntil(_ condition: () -> Bool) async {
        for _ in 0..<200 where !condition() {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(1))
        }
    }

    static func wait(for done: PrintDone, seconds: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while !done.completed && Date() < deadline {
            // The test is main-actor isolated; AppKit's callback uses this run loop.
            _ = CFRunLoopRunInMode(.defaultMode, 0.01, false)
        }
        return done.completed
    }
}

/// AppKit can call back on its own thread, so access is locked and no Swift
/// continuation crosses the WebKit/AppKit printing boundary.
private final class PrintDone: NSObject, @unchecked Sendable {
    private let lock = NSLock()
    private var finished = false
    private let printer: PreviewPrinter
    // Retain the operation and its off-screen web view through AppKit's callback.
    private let operation: NSPrintOperation
    var completed: Bool { lock.withLock { finished } }

    init(printer: PreviewPrinter, operation: NSPrintOperation) {
        self.printer = printer
        self.operation = operation
    }

    @objc func didRun(_ operation: NSPrintOperation, success: Bool, contextInfo: UnsafeMutableRawPointer?) {
        lock.withLock { finished = true }
    }
}
#endif
