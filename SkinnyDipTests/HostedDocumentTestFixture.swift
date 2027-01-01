#if os(macOS) && DEBUG
import AppKit
import MarkdownCore
import Testing
@testable import SkinnyDip

/// A real document window and every document made beside it. The native tab
/// group is the ownership boundary; never discover another suite's newest tab.
@MainActor
final class HostedDocumentTestFixture {
    private var before = Set<ObjectIdentifier>()
    private var knownWindows = Set<ObjectIdentifier>()
    private(set) var documents: [ObjectIdentifier: NSDocument] = [:]
    private(set) var scratchIDs = Set<UUID>()
    private(set) var group: NSWindowTabGroup?
    private var pendingSources: [String] = []
    private var openedSources: [String: [NSDocument]] = [:]
    private var discoveredExpectedDocuments = Set<ObjectIdentifier>()
    private var deferredGuideAction: (() -> Void)?
    var pendingGuides: Int { pendingSources.filter { $0 == MarkdownQuickReferenceCommand.source }.count }

    func makeHost(text: String, in host: NSWindow? = nil, selected: NSRange = NSRange(location: 0, length: 0)) async throws -> HostedDocument {
        if let host {
            precondition(host.tabGroup === group)
            DocumentTabs.newDocument(in: host)
            let document = try #require(newDocuments(in: group).first)
            let result = try await bind(document)
            insert(text, selected: selected, into: result.editor)
            try await settle(result.editor)
            return result
        }

        precondition(group == nil, "a fixture has one initial document host")
        before = Set(NSApp.windows.map(ObjectIdentifier.init))
        // These are the synchronous creation deltas only. Once the real window
        // exists, every discovery belongs to its concrete native tab group.
        DocumentTabs.newDocument(in: nil)
        let document = try #require(newDocuments().first, "new document was not published synchronously")
        let host = try await bind(document)
        group = host.window.tabGroup
        #expect(group?.windows.contains { $0 === host.window } == true)
        group?.selectedWindow = host.window
        insert(text, selected: selected, into: host.editor)
        try await settle(host.editor)
        return host
    }

    func openGuide(in window: NSWindow, command: (() -> Bool)? = nil) -> Bool {
        openSource(MarkdownQuickReferenceCommand.source, in: window, command: command ?? {
            MarkdownQuickReferenceCommand.perform(in: window)
        })
    }

    /// Capture an expected document before any await can throw or return. This
    /// is the same lifecycle for Help and Clipboard, including its private board.
    func openSource(_ source: String, in window: NSWindow, command: () -> Bool) -> Bool {
        precondition(window.tabGroup === group)
        guard command() else { return false }
        pendingSources.append(source)
        captureExpectedDocuments()
        return true
    }

    func waitForGuide() async throws -> HostedDocument {
        try await waitForSource(MarkdownQuickReferenceCommand.source)
    }

    func waitForSource(_ source: String) async throws -> HostedDocument {
        for _ in 0..<60 {
            captureExpectedDocuments()
            if var opened = openedSources[source], !opened.isEmpty {
                let document = opened.removeFirst()
                openedSources[source] = opened
                let host = try await bind(document, expectedSource: source)
                try await settle(host.editor)
                return host
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        Issue.record("the expected Source did not open in this fixture's tab group")
        throw CancellationError()
    }

    /// Defers only native replacement publication by one main-queue turn. This
    /// is the real `DocumentTabs.newDocument` timing in an ordinary SwiftUI open.
    func queueGuide(in window: NSWindow) -> Bool {
        precondition(window.tabGroup === group)
        pendingSources.append(MarkdownQuickReferenceCommand.source)
        return ScratchSession.shared.newTabFromClipboard(
            contents: PasteboardContents(skinnyDipMarkdown: MarkdownQuickReferenceCommand.source),
            in: window
        ) { _, _ in
            // No synthetic makeDocument consumes the queued Source. Teardown
            // asks the ordinary lifecycle for its one real document window.
            self.deferredGuideAction = { DocumentTabs.newDocument(in: window) }
        }
    }

    /// Resolve an intentionally deferred native open, wait for its real Scratch
    /// registration, and close every document and window in this fixture.
    func tearDown() async -> Bool {
        for _ in 0..<80 {
            if let action = deferredGuideAction {
                deferredGuideAction = nil
                action()
            }
            captureExpectedDocuments()
            captureAllOwnedDocuments()
            if pendingSources.isEmpty,
               documents.values.allSatisfy({ $0.windowControllers.isEmpty || ScratchSession.shared.scratchID(for: $0) != nil }) {
                return closeOwnedDocuments()
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
        Issue.record("the fixture's native replacements did not publish their Source and Scratch identity before cleanup")
        return closeOwnedDocuments()
    }

    /// The immediate fallback for a thrown test body or an incomplete native
    /// replacement. Awaiting normal teardown also works at this point.
    @discardableResult
    func closeOwnedDocuments() -> Bool {
        captureAllOwnedDocuments()
        for window in group?.windows ?? [] { window.closeDocumentWindow() }
        for document in documents.values {
            if document.isDocumentEdited { document.updateChangeCount(.changeCleared) }
            document.close()
        }
        for id in scratchIDs { ScratchSession.shared.discardScratch(id: id) }
        ScratchSession.shared.refreshClosed()
        let stored = (try? ScratchSession.shared.store.open()) ?? []
        let recentlyClosed = (try? ScratchSession.shared.store.recentlyClosed(limit: .max)) ?? []
        let storedIDs = Set(stored.map(\.id))
        let closedIDs = Set(recentlyClosed.map(\.id))
        let discarded = scratchIDs.allSatisfy { !storedIDs.contains($0) && !closedIDs.contains($0) && !ScratchSession.shared.unflushed.contains($0) }
        let closed = documents.values.allSatisfy { $0.windowControllers.isEmpty }
        #expect(discarded, "every owned Scratch ID must be absent from saved and Recently Closed records")
        #expect(closed, "every owned document must be closed")
        return discarded && closed
    }

    func contains(_ document: NSDocument) -> Bool {
        document.windowControllers.compactMap(\.window).contains { $0.tabGroup === group }
    }

    @discardableResult
    private func newDocuments(in group: NSWindowTabGroup? = nil, source: String? = nil) -> [NSDocument] {
        // Only the initial detached creation samples synchronous window deltas.
        // It cannot consume an unrelated suite's asynchronously created window.
        let candidates = group?.windows ?? NSApp.windows
        let windows = candidates.filter { window in
            knownWindows.contains(ObjectIdentifier(window)) || !before.contains(ObjectIdentifier(window))
        }
        let fresh = windows.compactMap { window -> NSDocument? in
            guard let document = window.windowController?.document as? NSDocument else { return nil }
            if let source {
                // Source alone is not ownership. It must be the exact, not yet
                // claimed replacement of a concrete window inside this group.
                let editor: NativeEditorTextView? = firstHostedView(in: window)
                guard editor?.string == source,
                      !discoveredExpectedDocuments.contains(ObjectIdentifier(document)) else { return nil }
            } else if documents[ObjectIdentifier(document)] != nil {
                return nil
            }
            track(document, window: window)
            return document
        }
        return fresh
    }

    private func captureExpectedDocuments() {
        guard let group else { return }
        for source in Set(pendingSources) {
            for document in newDocuments(in: group, source: source) {
                discoveredExpectedDocuments.insert(ObjectIdentifier(document))
                openedSources[source, default: []].append(document)
                if let index = pendingSources.firstIndex(of: source) {
                    pendingSources.remove(at: index)
                } else {
                    Issue.record("the captured Source lost its pending registration")
                }
                break
            }
        }
    }

    private func captureAllOwnedDocuments() {
        guard let group else { return }
        for window in group.windows {
            guard let document = window.windowController?.document as? NSDocument else { continue }
            track(document, window: window)
        }
    }

    private func track(_ document: NSDocument, window: NSWindow? = nil) {
        let identity = ObjectIdentifier(document)
        documents[identity] = document
        if let window { knownWindows.insert(ObjectIdentifier(window)) }
        if let id = ScratchSession.shared.scratchID(for: document) { scratchIDs.insert(id) }
    }

    private func bind(_ document: NSDocument, expectedSource: String? = nil) async throws -> HostedDocument {
        track(document)
        for _ in 0..<60 {
            let windows = document.windowControllers.compactMap(\.window).filter { group == nil || $0.tabGroup === group }
            if let window = windows.first,
               let editor: NativeEditorTextView = firstHostedView(in: window),
               editor.editorCoordinator != nil, ScratchSession.shared.scratchID(for: document) != nil {
                editor.editorCoordinator?.flushPendingEdit()
                if expectedSource == nil || editor.string == expectedSource {
                    track(document, window: window)
                    return HostedDocument(document: document, window: window, editor: editor)
                }
            }
            track(document)
            try await Task.sleep(for: .milliseconds(20))
        }
        Issue.record("this fixture's document did not publish its native Editor and Scratch identity")
        throw CancellationError()
    }

    /// Select this fixture's tab without changing global app activation.
    func select(_ host: HostedDocument) {
        guard let group = host.window.tabGroup, group === self.group else {
            Issue.record("the fixture host no longer belongs to its tab group")
            return
        }
        group.selectedWindow = host.window
        #expect(group.selectedWindow === host.window)
    }

    private func insert(_ text: String, selected: NSRange, into editor: NativeEditorTextView) {
        if !text.isEmpty {
            editor.insertText(text, replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
            editor.setSelectedRange(selected)
        }
        editor.editorCoordinator?.flushPendingEdit()
    }

    private func settle(_ editor: NativeEditorTextView) async throws {
        try await Task.sleep(for: .milliseconds(30))
        editor.editorCoordinator?.flushPendingEdit()
        captureAllOwnedDocuments()
    }
}

struct HostedDocument {
    let document: NSDocument
    let window: NSWindow
    let editor: NativeEditorTextView
}

/// Async normal teardown and the same complete teardown when the body throws.
@MainActor
func withHostedDocumentFixture(_ body: (HostedDocumentTestFixture) async throws -> Void) async rethrows {
    let fixture = HostedDocumentTestFixture()
    do {
        try await body(fixture)
    } catch {
        #expect(await fixture.tearDown())
        throw error
    }
    #expect(await fixture.tearDown())
}

@MainActor
func firstHostedView<T: NSView>(in window: NSWindow?) -> T? {
    func find(_ view: NSView?) -> T? {
        guard let view else { return nil }
        if let found = view as? T { return found }
        for child in view.subviews { if let found: T = find(child) { return found } }
        return nil
    }
    return find(window?.contentView)
}
#endif
