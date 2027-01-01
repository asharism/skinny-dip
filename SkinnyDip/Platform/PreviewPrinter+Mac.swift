#if os(macOS)
import AppKit
import MarkdownCore
import WebKit

/// Print (⌘P): renders the whole document into an off-screen copy of the
/// Preview page and hands it to the system print panel. The live Preview is
/// never touched, so a hidden Preview Card, its scroll, Theme and Zoom don't
/// matter; `theme.css` gives the page its paper style under `@media print`.
@MainActor
final class PreviewPrinter: NSObject, WKNavigationDelegate, WKUIDelegate {
    enum Failure: Error { case missingPage, readinessTimeout, cancelled }

    /// Readiness covers navigation and rendering, including remote images.
    static let readinessTimeout: TimeInterval = 15
    static let imageTimeout: TimeInterval = 3

    /// One in-flight request per document Window. The printer owns itself here until
    /// its panel closes (or loading fails), so Print cannot deallocate its web view.
    private static var active: [ObjectIdentifier: PreviewPrinter] = [:]
    static var performPrint: (PreviewPrinter, String, String, NSWindow) async throws -> Void = runPrint

    let webView: WKWebView
    var title = ""
    private weak var ownerWindow: NSWindow?
    private var navigationContinuation: CheckedContinuation<Void, Error>?
    private let startNavigation: (WKWebView, URL, URL) -> Void
    /// Injected only by deterministic readiness tests; normal printing calls the
    /// live page directly, without keeping another reference to this printer.
    var renderPreview: ((String) async throws -> Void)?

    init(pageWidth: CGFloat, startNavigation: ((WKWebView, URL, URL) -> Void)? = nil) {
        webView = WKWebView(
            frame: NSRect(x: 0, y: 0, width: max(pageWidth, 320), height: 800),
            configuration: WKWebViewConfiguration()
        )
        self.startNavigation = startNavigation ?? { webView, page, access in
            webView.loadFileURL(page, allowingReadAccessTo: access)
        }
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
    }

    static func printInfo() -> NSPrintInfo {
        let info = (NSPrintInfo.shared.copy() as? NSPrintInfo) ?? NSPrintInfo()
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.isHorizontallyCentered = true
        info.isVerticallyCentered = false
        if info.dictionary()[NSPrintInfo.AttributeKey.headerAndFooter] == nil {
            info.dictionary()[NSPrintInfo.AttributeKey.headerAndFooter] = true
        }
        return info
    }

    /// Prints through one window-scoped session. Duplicate ⌘P requests while loading
    /// or while the panel is open are intentional no-ops, not another system sheet.
    static func print(markdown: String, options: RenderOptions = .default, title: String, window: NSWindow) {
        let key = ObjectIdentifier(window)
        guard active[key] == nil else { return }
        let info = printInfo()
        let printer = PreviewPrinter(pageWidth: info.imageablePageBounds.width)
        printer.ownerWindow = window
        active[key] = printer
        let html = PreviewHTML.render(markdown, options: options)
        Task { @MainActor in
            do {
                guard printer.ownerWindow === window else { throw Failure.cancelled }
                try await performPrint(printer, html, title, window)
            } catch is CancellationError {
                if active[key] === printer { active[key] = nil }
            } catch {
                if active[key] === printer { active[key] = nil }
                if printer.ownerWindow === window {
                    presentPrintFailure(on: window)
                }
            }
        }
    }

    static func runPrint(printer: PreviewPrinter, html: String, title: String, window: NSWindow) async throws {
        try await printer.load(html: html)
        let operation = printer.operation(printInfo: printInfo(), title: title)
        // Retain the operation until AppKit has delivered its completion callback.
        // `runModal` does not itself keep a Swift printed operation alive.
        printer.operation = operation
        operation.runModal(
            for: window,
            delegate: printer,
            didRun: #selector(PreviewPrinter.printOperationDidRun(_:success:contextInfo:)),
            contextInfo: nil
        )
    }

    static func printFailure() -> NSError {
        NSError(
            domain: "Skinny.Print", code: 1,
            userInfo: [
                NSLocalizedDescriptionKey: "Couldn’t Print",
                NSLocalizedRecoverySuggestionErrorKey: "The Preview didn’t finish loading. Please try again.",
            ]
        )
    }

    private static func presentPrintFailure(on window: NSWindow) {
        NSAlert(error: printFailure()).beginSheetModal(for: window)
    }

    static var hasActivePrints: Bool { !active.isEmpty }
    static func performPrintIsUnclaimed(for window: NSWindow) -> Bool { active[ObjectIdentifier(window)] == nil }
    static func cancelActivePrints() {
        let pending = active.values
        active.removeAll()
        for printer in pending { printer.failLoading(with: CancellationError()) }
    }

    /// Waits at most one bounded interval for navigation and rendering together.
    func load(
        html: String,
        imageTimeout: TimeInterval = PreviewPrinter.imageTimeout,
        readinessTimeout: TimeInterval = PreviewPrinter.readinessTimeout
    ) async throws {
        guard let page = WebBundleResources.page(named: "preview.html") else { throw Failure.missingPage }
        let access = WebBundleResources.readAccessRoot() ?? page.deletingLastPathComponent()
        let loadTask = Task { @MainActor [weak self] in
            guard let self else { throw CancellationError() }
            try await self.waitForNavigation(page, access: access)
            // Some WebKit versions don't propagate cancellation to pending async
            // JavaScript. The race below discards its result after the deadline.
            if let renderPreview {
                try await renderPreview(html)
            } else {
                _ = try await self.webView.callAsyncJavaScript(
                    "setScrollSync(false); render(html);",
                    arguments: ["html": html], contentWorld: .page
                )
            }
            _ = try await self.webView.callAsyncJavaScript(
                "return await whenImagesLoaded(ms);",
                arguments: ["ms": imageTimeout * 1000], contentWorld: .page
            )
        }
        let race = ReadyRace()
        let timeoutTask = Task {
            try? await Task.sleep(for: .seconds(readinessTimeout))
            if Task.isCancelled { return }
            await race.finish(with: .failure(Failure.readinessTimeout))
        }
        defer {
            loadTask.cancel()
            timeoutTask.cancel()
        }
        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                Task { await race.install(continuation) }
                Task {
                    do {
                        try await loadTask.value
                        await race.finish(with: .success(()))
                    } catch {
                        await race.finish(with: .failure(error))
                    }
                }
                // Check only in this operation closure: a later parent-task
                // cancellation means the current Print was intentionally dismissed.
                if Task.isCancelled {
                    Task { await race.finish(with: .failure(CancellationError())) }
                }
            }
        } catch {
            if ownerWindow == nil, Self.active.values.contains(where: { $0 === self }) { throw Failure.cancelled }
            throw error
        }
    }

    private actor ReadyRace {
        private var continuation: CheckedContinuation<Void, Error>?
        private var result: Result<Void, Error>?

        func install(_ continuation: CheckedContinuation<Void, Error>) {
            guard self.continuation == nil else { return continuation.resume(throwing: Failure.cancelled) }
            // Keep a delivered result recorded: it is the once-only winner,
            // including when preparation finishes before this installation.
            guard let result else { return self.continuation = continuation }
            continuation.resume(with: result)
        }

        func finish(with result: Result<Void, Error>) {
            guard self.result == nil else { return }
            self.result = result
            if let continuation {
                self.continuation = nil
                continuation.resume(with: result)
            }
        }
    }

    private func waitForNavigation(_ page: URL, access: URL) async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                guard navigationContinuation == nil else { return continuation.resume(throwing: Failure.cancelled) }
                navigationContinuation = continuation
                startNavigation(webView, page, access)
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.failLoading(with: CancellationError()) }
        }
    }

    func finishLoading() {
        guard let continuation = navigationContinuation else { return }
        navigationContinuation = nil
        continuation.resume()
    }

    func failLoading(with error: Error) {
        guard let continuation = navigationContinuation else { return }
        navigationContinuation = nil
        continuation.resume(throwing: error)
    }

    func operation(printInfo: NSPrintInfo, title: String) -> NSPrintOperation {
        self.title = title
        let operation = webView.printOperation(with: printInfo)
        operation.jobTitle = title
        operation.showsPrintPanel = true
        operation.showsProgressPanel = true
        operation.printPanel.addAccessoryController(HeaderFooterAccessory())
        // WKWebView's print view starts at zero size and prints blank pages otherwise.
        operation.view?.frame = webView.bounds
        return operation
    }

    private var operation: NSPrintOperation?

    /// AppKit can finish the operation on its own print thread, not main.
    @objc nonisolated private func printOperationDidRun(
        _ operation: NSPrintOperation,
        success: Bool,
        contextInfo: UnsafeMutableRawPointer?
    ) {
        Task { @MainActor in self.completePrint() }
    }

    func completePrint() {
        operation = nil
        guard let key = ownerWindow.map(ObjectIdentifier.init), Self.active[key] === self else { return }
        Self.active[key] = nil
    }

    // MARK: Header and footer
    //
    // WKWebView ignores AppKit's `headerAndFooter` print setting. These are
    // WebKit's private WKUIDelegate print callbacks (what Safari uses): if a
    // future WebKit drops them, pages simply print without header and footer.

    private static let marginTextHeight: CGFloat = 24
    private static var marginAttributes: [NSAttributedString.Key: Any] {
        [.font: NSFont.systemFont(ofSize: 9), .foregroundColor: NSColor(white: 0.35, alpha: 1)]
    }

    /// The panel's "Print header and footer" checkbox, or on by default.
    private var showsHeaderAndFooter: Bool {
        let info = NSPrintOperation.current?.printInfo
        return (info?.dictionary()[NSPrintInfo.AttributeKey.headerAndFooter] as? Bool) ?? true
    }

    @objc(_webViewHeaderHeight:)
    func printHeaderHeight(_ webView: WKWebView) -> CGFloat {
        showsHeaderAndFooter ? Self.marginTextHeight : 0
    }

    @objc(_webViewFooterHeight:)
    func printFooterHeight(_ webView: WKWebView) -> CGFloat {
        showsHeaderAndFooter ? Self.marginTextHeight : 0
    }

    @objc(_webView:drawHeaderInRect:forPageWithTitle:URL:)
    func drawPrintHeader(_ webView: WKWebView, rect: NSRect, pageTitle: String?, url: URL?) {
        guard showsHeaderAndFooter else { return }
        Self.draw(title, centeredIn: rect)
    }

    @objc(_webView:drawFooterInRect:forPageWithTitle:URL:)
    func drawPrintFooter(_ webView: WKWebView, rect: NSRect, pageTitle: String?, url: URL?) {
        guard showsHeaderAndFooter, let operation = NSPrintOperation.current else { return }
        let page = operation.currentPage
        let total = operation.pageRange.length
        Self.draw(total > 0 ? "\(page) of \(total)" : "\(page)", centeredIn: rect)
    }

    private static func draw(_ text: String, centeredIn rect: NSRect) {
        let string = NSAttributedString(string: text, attributes: marginAttributes)
        let size = string.size()
        let origin = NSPoint(
            x: rect.midX - min(size.width, rect.width) / 2,
            y: rect.midY - size.height / 2
        )
        string.draw(with: NSRect(origin: origin, size: NSSize(width: min(size.width, rect.width), height: size.height)),
                    options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finishLoading()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        failLoading(with: error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        failLoading(with: error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        failLoading(with: Failure.cancelled)
    }
}
/// The "Print header and footer" checkbox in the print panel; WKWebView's
/// print view doesn't get AppKit's own one.
final class HeaderFooterAccessory: NSViewController, NSPrintPanelAccessorizing {
    private let checkbox = NSButton(checkboxWithTitle: "Print header and footer", target: nil, action: nil)

    override func loadView() {
        checkbox.target = self
        checkbox.action = #selector(toggle(_:))
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 32))
        checkbox.frame = NSRect(x: 0, y: 6, width: 260, height: 20)
        container.addSubview(checkbox)
        view = container
    }

    override var representedObject: Any? {
        didSet { checkbox.state = isOn ? .on : .off }
    }

    private var info: NSPrintInfo? { representedObject as? NSPrintInfo }

    @objc dynamic var isOn: Bool {
        get { (info?.dictionary()[NSPrintInfo.AttributeKey.headerAndFooter] as? Bool) ?? true }
        set { info?.dictionary()[NSPrintInfo.AttributeKey.headerAndFooter] = newValue }
    }

    @objc private func toggle(_ sender: NSButton) {
        isOn = sender.state == .on
    }

    func localizedSummaryItems() -> [[NSPrintPanel.AccessorySummaryKey: String]] {
        [[.itemName: "Header and Footer", .itemDescription: isOn ? "On" : "Off"]]
    }

    func keyPathsForValuesAffectingPreview() -> Set<String> {
        ["isOn"]
    }
}
#endif
