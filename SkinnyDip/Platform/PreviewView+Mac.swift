#if os(macOS)
import AppKit
import MarkdownCore
import SwiftUI
import WebKit

/// Live Preview in its own `WKWebView` (ADR-0004). Loads `preview.html` once, then
/// pushes HTML via JS `render(html)` so scroll position is kept across updates.
struct PreviewView: NSViewRepresentable {
    let html: String
    let markdown: String
    var documentID: UUID
    var themeVars: [String: String]
    var zoom: Double
    var scrollSync: Bool
    var syncActive: Bool
    var viewport: EditorViewport
    /// The `data-source-line` of the block the Editor's caret is in, tinted in the Preview.
    var highlightLine: Int? = nil
    /// Nil while the Preview doesn't have focus, otherwise whether it has a selection.
    var onCopyStateChange: ((Bool?) -> Void)? = nil
    /// Commits a pending Editor edit, then returns its current Markdown binding.
    /// Every Preview copy route shares this, not only the Copy Split button.
    var prepareCopy: (() -> String)? = nil
    /// Native hosting inside WebKit keeps this overlay ahead in hit-test order.
    var copyNotice: AnyView? = nil
    /// Which copy kinds may present here changes when the Preview is hidden.
    var copyReceivers: Set<String> = ["Preview"]

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> PreviewWebView {
        let configuration = Self.configuration(for: context.coordinator)
        let webView = PreviewWebView(
            frame: NSRect(x: 0, y: 0, width: 640, height: 480),
            configuration: configuration
        )
        webView.autoresizingMask = [.width, .height]
        webView.navigationDelegate = context.coordinator
        webView.useTransparentPage()
        context.coordinator.webView = webView

        guard let page = WebBundleResources.page(named: "preview.html") else {
            return webView
        }
        webView.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
        return webView
    }

    /// The page's message handlers: `previewSelection` and `toggleTask`. Only
    /// this live Preview registers them; Print and Quick Look don't, so their
    /// boxes stay inert.
    static func configuration(for coordinator: Coordinator) -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.add(coordinator, name: "previewSelection")
        configuration.userContentController.add(coordinator, name: "toggleTask")
        return configuration
    }

    func updateNSView(_ webView: PreviewWebView, context: Context) {
        webView.markdown = markdown
        webView.documentID = documentID
        webView.prepareCopy = prepareCopy
        webView.copyReceivers = copyReceivers
        webView.copyNotice = copyNotice
        webView.onCopyStateChange = onCopyStateChange
        context.coordinator.parentHTML = html
        context.coordinator.themeVars = themeVars
        context.coordinator.zoom = zoom
        context.coordinator.scrollSync = scrollSync
        context.coordinator.syncActive = syncActive
        context.coordinator.viewport = viewport
        context.coordinator.highlightLine = highlightLine
        guard context.coordinator.isReady else { return }
        Task { @MainActor in
            await context.coordinator.pushChrome()
            if html != context.coordinator.lastHTML {
                await context.coordinator.pushHTML(html)
            } else if syncActive {
                await context.coordinator.syncViewport()
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        weak var webView: PreviewWebView?
        var isReady = false
        var lastHTML: String?
        var parentHTML = ""
        var themeVars: [String: String] = [:]
        var zoom = 1.0
        var scrollSync = true
        var syncActive = true
        var viewport = EditorViewport(topLine: 1, fraction: 0)
        var highlightLine: Int?
        private var appliedHighlight: Int??
        private var appliedTheme: [String: String] = [:]
        private var appliedZoom = -1.0
        private var appliedSync: Bool?
        private var syncInFlight = false
        private var pendingViewport: EditorViewport?
        private var queuedHTML: String?
        private var renderInFlight = false

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            isReady = true
            Task { @MainActor in
                await pushChrome()
                await pushHTML(parentHTML)
            }
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            switch message.name {
            case "previewSelection":
                guard let hasSelection = message.body as? Bool else { return }
                webView?.pageSelectionChanged(hasSelection)
            case "toggleTask":
                guard let body = message.body as? [String: Any],
                      let line = (body["line"] as? NSNumber)?.intValue,
                      let checked = body["checked"] as? Bool
                else { return }
                webView?.toggleTask(line: line, checked: checked)
            default:
                break
            }
        }

        func pushChrome() async {
            guard let webView else { return }
            if themeVars != appliedTheme {
                appliedTheme = themeVars
                _ = try? await webView.callAsyncJavaScript(
                    "setTheme(vars)",
                    arguments: ["vars": themeVars],
                    contentWorld: .page
                )
            }
            if zoom != appliedZoom {
                appliedZoom = zoom
                _ = try? await webView.callAsyncJavaScript(
                    "setZoom(zoom)",
                    arguments: ["zoom": zoom],
                    contentWorld: .page
                )
            }
            if appliedHighlight != .some(highlightLine) {
                appliedHighlight = .some(highlightLine)
                _ = try? await webView.callAsyncJavaScript(
                    "highlightBlock(line)",
                    arguments: ["line": highlightLine.map { $0 as Any } ?? NSNull()],
                    contentWorld: .page
                )
            }
            if appliedSync != scrollSync {
                appliedSync = scrollSync
                _ = try? await webView.callAsyncJavaScript(
                    "setScrollSync(on)",
                    arguments: ["on": scrollSync],
                    contentWorld: .page
                )
            }
        }

        func pushHTML(_ html: String) async {
            // Overlapping renders finish out of order: an older body can land
            // after the paste and leave the preview on the previous document.
            queuedHTML = html
            guard !renderInFlight else { return }
            renderInFlight = true
            defer { renderInFlight = false }
            while let next = queuedHTML {
                queuedHTML = nil
                guard let webView else { return }
                let line = viewport.topLine
                let fraction = Self.jsNumber(viewport.fraction)
                do {
                    _ = try await webView.callAsyncJavaScript(
                        "return render(html, \(line), \(fraction))",
                        arguments: ["html": next],
                        contentWorld: .page
                    )
                    lastHTML = next
                } catch {
                    // Leave lastHTML unchanged so the next update tries again.
                }
            }
        }

        func syncViewport() async {
            guard syncActive else { return }
            pendingViewport = viewport
            guard !syncInFlight else { return }
            syncInFlight = true
            defer { syncInFlight = false }
            while let next = pendingViewport {
                pendingViewport = nil
                guard let webView else { return }
                let line = next.topLine
                let fraction = Self.jsNumber(next.fraction)
                _ = try? await webView.callAsyncJavaScript(
                    "return syncToLine(\(line), \(fraction))",
                    contentWorld: .page
                )
            }
        }

        private static func jsNumber(_ value: Double) -> String {
            String(format: "%.4f", locale: Locale(identifier: "en_US_POSIX"), value)
        }
    }
}

/// Copies through CopyWriter, never WebKit's themed HTML, with the Editor's keys
/// (ADR-0011). A selection maps back to the Markdown Source of the blocks it
/// touches (`PreviewSelection`). ⌘C copies that Markdown as plain text and does
/// nothing with no selection; ⌘⇧C copies it as rich text and ⌥⌘C as HTML, both
/// falling back to the whole document when nothing is selected.
/// SwiftUI disclosure changes this native host's intrinsic size. Propagate that
/// invalidation to its containing WKWebView before placing the floating Card.
@MainActor
private final class PreviewOmissionHost: NSHostingView<AnyView> {
    override func invalidateIntrinsicContentSize() {
        super.invalidateIntrinsicContentSize()
        superview?.needsLayout = true
    }
}

final class PreviewWebView: WKWebView {
    override var isOpaque: Bool { false }

    func useTransparentPage() {
        underPageBackgroundColor = .clear
        wantsLayer = true
        layer?.isOpaque = false
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    var markdown = ""
    var documentID: UUID?
    /// Tests point this at a private pasteboard.
    var pasteboard: NSPasteboard = .general
    /// Nil while the Preview doesn't have focus, otherwise whether the page has a
    /// selection. Feeds the Edit menu's Copy state.
    var onCopyStateChange: ((Bool?) -> Void)?
    var prepareCopy: (() -> String)?
    var copyReceivers: Set<String> = ["Preview"] { didSet { syncCopyNotice() } }
    var copyNotice: AnyView? { didSet { syncCopyNotice() } }
    private var copyNoticeHost: PreviewOmissionHost?

#if DEBUG
    /// Debug snapshots composite webpages separately from native children.
    var copyNoticeHostForSnapshot: NSView? { copyNoticeHost }
#endif

    private func syncCopyNotice() {
        if copyReceivers.contains("Preview"), let copyNotice {
            if copyNoticeHost == nil {
                let host = PreviewOmissionHost(rootView: copyNotice)
                host.wantsLayer = true
                addSubview(host)
                copyNoticeHost = host
            }
            // The same native hosting view retains button and disclosure identity.
            copyNoticeHost?.rootView = copyNotice
        } else {
            copyNoticeHost?.removeFromSuperview()
            copyNoticeHost = nil
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        guard let host = copyNoticeHost else { return }
        // Only the visible Preview contributes a receiver. Hidden Preview
        // controls must not steal Editor clicks or accessibility navigation.
        host.isHidden = bounds.width < 1 || bounds.height < 1
        guard !host.isHidden else { return }
        let size = host.fittingSize
        host.frame = NSRect(
            x: bounds.maxX - size.width - 8,
            y: bounds.maxY - size.height - 8,
            width: size.width,
            height: size.height
        )
        // AppKit orders genuine native subviews during hit testing. CALayer/SwiftUI
        // zIndex alone cannot move a control ahead of WKWebView in that traversal.
        if host.superview === self, subviews.last !== host {
            host.removeFromSuperviewWithoutNeedingDisplay()
            addSubview(host, positioned: .above, relativeTo: nil)
        }
    }

    private var pageHasSelection = false

    /// The Preview in the key window that has keyboard focus, if any.
    static func focused() -> PreviewWebView? {
        var view = NSApp.keyWindow?.firstResponder as? NSView
        while let current = view {
            if let preview = current as? PreviewWebView { return preview }
            view = current.superview
        }
        return nil
    }

    private var isFocused: Bool {
        guard let responder = window?.firstResponder as? NSView else { return false }
        return responder.isDescendant(of: self)
    }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { onCopyStateChange?(pageHasSelection) }
        return became
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { onCopyStateChange?(nil) }
        return resigned
    }

    /// Hiding the Preview Card takes it out of the window without resigning.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { onCopyStateChange?(nil) }
    }

    /// The page reports `selectionchange` through the `previewSelection` message handler.
    func pageSelectionChanged(_ hasSelection: Bool) {
        pageHasSelection = hasSelection
        if isFocused { onCopyStateChange?(hasSelection) }
    }

    /// A click on a Task's box (#135): the Editor in this window flips it in
    /// the Markdown Source, an ordinary undoable edit. The Editor stays in the
    /// window, at zero width, while the Preview is maximised.
    @discardableResult
    func toggleTask(line: Int, checked: Bool) -> Bool {
        guard let editor = window.flatMap(Self.editor(in:)) else { return false }
        return editor.toggleTaskBox(line: line, checked: checked)
    }

    /// Find is Editor-only (#118): every find action (⌘F, ⌥⌘F, ⌘G, ⌘E) moves
    /// focus to the Editor and opens its find bar there. Never WebKit's find.
    @objc func performFindPanelAction(_ sender: Any?) {
        guard let window, let editor = Self.editor(in: window) else { return }
        window.makeFirstResponder(editor)
        editor.performFindPanelAction(sender)
    }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(performFindPanelAction(_:)) {
            // Let the Editor validate against its own find-bar state, so Find
            // Next etc. disable when there is nothing to find.
            guard let editor = window.flatMap(Self.editor(in:)) else { return false }
            return editor.validateUserInterfaceItem(item)
        }
        return super.validateUserInterfaceItem(item)
    }

    /// The Editor in the same window, for handing find actions over.
    static func editor(in window: NSWindow) -> NativeEditorTextView? {
        func find(_ view: NSView) -> NativeEditorTextView? {
            if let editor = view as? NativeEditorTextView { return editor }
            for child in view.subviews { if let found = find(child) { return found } }
            return nil
        }
        return window.contentView.flatMap(find)
    }

    @objc func copy(_ sender: Any?) {
        copySelection(.plain)
    }

    @objc func skinnyDipCopyRichText(_ sender: Any?) {
        copySelection(.richText)
    }

    /// Reads the selection from the page, then writes with the Markdown and document
    /// captured now, so a render landing in between can't change what is copied.
    @discardableResult
    func copySelection(_ command: CopyCommand) -> Task<Bool, Never> {
        let documentID = documentID, pasteboard = pasteboard
        return Task { @MainActor in
            // This covers Preview menu/keyboard responders as well as the header.
            // A binding update must never let a delayed Editor edit clear the new
            // copy result or make the HTML describe different Markdown.
            let markdown = self.prepareCopy?() ?? markdown
            let selection = await selectedSourceRange(in: markdown)
            return CopyWriter.write(
                command,
                markdown: markdown,
                selection: selection,
                documentID: documentID,
                clipboard: MacClipboard(pasteboard: pasteboard)
            )
        }
    }

    /// Nil when nothing is selected or the page can't be read.
    func selectedSourceRange(in markdown: String) async -> Range<String.Index>? {
        guard let lines = try? await callAsyncJavaScript("return selectedSourceLines()", contentWorld: .page) as? [Int],
              lines.count == 2
        else { return nil }
        return PreviewSelection.range(in: markdown, firstBlockLine: lines[0], lastBlockLine: lines[1])
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if AppKeyboardShortcuts.performMainMenuShortcut(event) {
            return true
        }
        if AppKeyboardShortcuts.isHelpSearch(event) {
            return false
        }
        // Only the focused Preview answers ⌘C; otherwise the Editor's copy runs.
        guard isFocused, event.type == .keyDown, event.modifierFlags.contains(.command),
              event.charactersIgnoringModifiers?.lowercased() == "c"
        else {
            return super.performKeyEquivalent(with: event)
        }
        // Any other ⌘…C is swallowed so WebKit's styled copy never runs.
        if let command = AppKeyboardShortcuts.copyCommand(for: event) {
            copySelection(command)
        }
        return true
    }

    /// WebKit's Copy becomes the plain Copy, followed by Copy as Rich Text.
    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        guard !menu.items.contains(where: { $0.action == #selector(skinnyDipCopyRichText(_:)) }),
              let copyIndex = menu.items.firstIndex(where: { isCopyMenuItem($0) })
        else { return }
        let copyItem = menu.items[copyIndex]
        copyItem.title = "Copy"
        copyItem.target = self
        copyItem.action = #selector(copy(_:))

        let richItem = NSMenuItem(title: "Copy as Rich Text", action: #selector(skinnyDipCopyRichText(_:)), keyEquivalent: "")
        richItem.target = self
        menu.insertItem(richItem, at: copyIndex + 1)
    }

    private func isCopyMenuItem(_ item: NSMenuItem) -> Bool {
        item.action == #selector(copy(_:))
            || item.action == #selector(NSText.copy(_:))
            || item.title == "Copy"
    }
}
#endif
