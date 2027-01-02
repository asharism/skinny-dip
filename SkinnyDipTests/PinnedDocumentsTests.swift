#if os(macOS) && DEBUG
import AppKit
import Testing
import MarkdownCore
@testable import SkinnyDip

extension ScratchSessionIsolation {
/// Pinned Documents (#136): closing a pinned Tab unpins it, quitting doesn't,
/// and Scratch Documents can't be pinned. These open real documents in the test
/// host and give `PinnedDocuments` a store of their own, so the app's pins are
/// never touched.
@MainActor
@Suite(.serialized)
struct PinnedDocumentsTests {
    @Test func closingAPinnedTabUnpinsIt() async throws {
        try await withPinnedFile { document, window, url, store in
            #expect(PinnedDocuments.shared.isPinned(window))
            ScratchSession.shared.isTerminating = false
            document.close()
            try await Task.sleep(for: .milliseconds(50))
            #expect(!store.isPinned(url))
        }
    }

    @Test func quittingKeepsThePin() async throws {
        try await withPinnedFile { document, _, url, store in
            ScratchSession.shared.isTerminating = true
            defer { ScratchSession.shared.isTerminating = false }
            document.close()
            try await Task.sleep(for: .milliseconds(50))
            #expect(store.isPinned(url))
        }
    }

    @Test func scratchDocumentsCannotBePinned() async throws {
        let store = Self.isolatedStore()
        let previous = PinnedDocuments.shared.store
        PinnedDocuments.shared.store = store
        defer { PinnedDocuments.shared.store = previous }
        let before = Set(NSApp.windows.map(ObjectIdentifier.init))
        DocumentTabs.newDocument(in: nil)
        let window = try #require(NSApp.windows.first {
            !before.contains(ObjectIdentifier($0)) && $0.windowController?.document is NSDocument
        })
        let document = try #require(window.windowController?.document as? NSDocument)
        defer {
            if let id = ScratchSession.shared.scratchID(for: document) { ScratchSession.shared.discardScratch(id: id) }
            document.close()
        }
        #expect(!PinnedDocuments.shared.canPin(window))
        PinnedDocuments.shared.toggle(window)
        #expect(store.urls.isEmpty)
    }

    @Test func pinningMovesTheTabToTheLeft() async throws {
        let store = Self.isolatedStore()
        let previous = PinnedDocuments.shared.store
        PinnedDocuments.shared.store = store
        defer { PinnedDocuments.shared.store = previous }
        let first = try Self.makeFile("first\n")
        let second = try Self.makeFile("second\n")
        let host = try await Self.open(first)
        let hostWindow = try #require(host.windowControllers.first?.window)
        let tab = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<NSDocument, Error>) in
            DocumentTabs.open([second], in: hostWindow, at: nil) {
                if let document = NSDocumentController.shared.document(for: second) {
                    continuation.resume(returning: document)
                } else {
                    continuation.resume(throwing: CocoaError(.fileReadUnknown))
                }
            }
        }
        defer {
            tab.close()
            host.close()
            try? FileManager.default.removeItem(at: first)
            try? FileManager.default.removeItem(at: second)
        }
        let tabWindow = try #require(tab.windowControllers.first?.window)
        let group = try #require(hostWindow.tabGroup)
        // Other suites can leave Tabs in this group; the new one is not first.
        #expect(group.windows.first !== tabWindow)

        PinnedDocuments.shared.toggle(tabWindow)

        #expect(group.windows.firstIndex { $0 === tabWindow } == 0)
        #expect(store.isPinned(second))
        PinnedDocuments.shared.toggle(tabWindow)
        #expect(!store.isPinned(second))
    }

    @Test func failedNewPinPresentsErrorWithoutChangingTabStateAndCanRetry() async throws {
        let suiteName = "PinnedDocumentsTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let bookmarks = ThrowingPinBookmarks()
        let store = PinStore(defaults: defaults, bookmarks: bookmarks)
        let pins = PinnedDocuments.shared
        let previousStore = pins.store
        let previousPresenter = pins.pinErrorPresenter
        pins.store = store
        var presentations: [(error: NSError, window: ObjectIdentifier)] = []
        pins.pinErrorPresenter = { error, window in
            presentations.append((error as NSError, ObjectIdentifier(window)))
        }
        defer {
            pins.pinErrorPresenter = previousPresenter
            pins.store = previousStore
        }

        let first = try Self.makeFile("first\n")
        let second = try Self.makeFile("second\n")
        let host = try await Self.open(first)
        let hostWindow = try #require(host.windowControllers.first?.window)
        let tab = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<NSDocument, Error>) in
            DocumentTabs.open([second], in: hostWindow, at: 0) {
                if let document = NSDocumentController.shared.document(for: second) {
                    continuation.resume(returning: document)
                } else {
                    continuation.resume(throwing: CocoaError(.fileReadUnknown))
                }
            }
        }
        defer {
            tab.close()
            host.close()
            try? FileManager.default.removeItem(at: first)
            try? FileManager.default.removeItem(at: second)
        }
        let tabWindow = try #require(tab.windowControllers.first?.window)
        let group = try #require(hostWindow.tabGroup)
        try store.pin(first)
        group.selectedWindow = hostWindow
        hostWindow.makeKeyAndOrderFront(nil)
        pins.scheduleFrontRefresh()
        try await Task.sleep(for: .milliseconds(20))
        #expect(group.selectedWindow === hostWindow)
        #expect(pins.front.isPinned)

        let pinsBefore = store.urls
        let orderBefore = group.windows.map(ObjectIdentifier.init)
        #expect(orderBefore.first == ObjectIdentifier(tabWindow))
        let frontBefore = pins.front
        let selectedBefore = group.selectedWindow
        let documentURLBefore = tab.fileURL
        let failure = CocoaError(.fileWriteNoPermission)
        bookmarks.error = failure

        pins.toggle(tabWindow)

        #expect(presentations.count == 1)
        #expect(presentations.first?.error.domain == (failure as NSError).domain)
        #expect(presentations.first?.error.code == (failure as NSError).code)
        #expect(presentations.first?.window == ObjectIdentifier(tabWindow))
        // Returning from the seam exercises no dialog code; Captain verifies
        // actual presentation and dismissal. This branch itself changes no state.
        pins.scheduleFrontRefresh()
        try await Task.sleep(for: .milliseconds(20))
        #expect(store.urls == pinsBefore)
        #expect(group.windows.map(ObjectIdentifier.init) == orderBefore)
        #expect(group.selectedWindow === selectedBefore)
        #expect(pins.front == frontBefore)
        #expect(tab.fileURL == documentURLBefore)
        #expect(!store.isPinned(second))

        // Choosing the same existing Pin Tab command again reaches the same URL.
        bookmarks.error = nil
        pins.toggle(tabWindow)
        #expect(store.urls == pinsBefore + [second])
        #expect(store.isPinned(second))
        #expect(presentations.count == 1)
        let hostID = ObjectIdentifier(hostWindow)
        let expectedOrder = [hostID] + orderBefore.filter { $0 != hostID }
        #expect(group.windows.map(ObjectIdentifier.init) == expectedOrder)
        #expect(group.selectedWindow === tabWindow)
    }

    @Test func pinFailureProvidesLocalizedFallbackAndRetryGuidance() {
        let generic = NSError(domain: "PinStoreTests", code: 41)
        let fallback = PinnedDocuments.pinFailure(generic)
        #expect(fallback.domain == generic.domain)
        #expect(fallback.code == generic.code)
        #expect(fallback.localizedDescription == "Couldn’t Pin Tab")
        #expect(fallback.localizedRecoverySuggestion == "Choose Pin Tab again to retry.")

        let specific = NSError(
            domain: "PinStoreTests", code: 42,
            userInfo: [NSLocalizedDescriptionKey: "The bookmark could not be created."]
        )
        #expect(PinnedDocuments.pinFailure(specific).localizedDescription == "The bookmark could not be created.")
        #expect(PinnedDocuments.pinFailure(specific).localizedRecoverySuggestion == "Choose Pin Tab again to retry.")

        let reason = NSError(
            domain: "PinStoreTests", code: 43,
            userInfo: [NSLocalizedFailureReasonErrorKey: "The security scope was denied."]
        )
        #expect(PinnedDocuments.pinFailure(reason).localizedDescription == reason.localizedDescription)

        let cocoa = NSError(domain: NSCocoaErrorDomain, code: CocoaError.fileWriteNoPermission.rawValue)
        #expect(PinnedDocuments.pinFailure(cocoa).localizedDescription == cocoa.localizedDescription)

        let unknownCocoa = NSError(domain: NSCocoaErrorDomain, code: 999_999)
        #expect(PinnedDocuments.pinFailure(unknownCocoa).localizedDescription == "Couldn’t Pin Tab")
    }

    // MARK: Helpers

    private func withPinnedFile(
        _ body: @MainActor (NSDocument, NSWindow, URL, PinStore) async throws -> Void
    ) async throws {
        let store = Self.isolatedStore()
        let previous = PinnedDocuments.shared.store
        PinnedDocuments.shared.store = store
        defer { PinnedDocuments.shared.store = previous }
        let url = try Self.makeFile("pinned\n")
        defer { try? FileManager.default.removeItem(at: url) }
        let document = try await Self.open(url)
        let window = try #require(document.windowControllers.first?.window)
        // The shell's close observer is what unpins; wait until it is attached.
        for _ in 0..<100 where WindowTabModel.attached(to: window) == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(WindowTabModel.attached(to: window) != nil)
        PinnedDocuments.shared.toggle(window)
        #expect(store.isPinned(url))
        try await body(document, window, url, store)
        if !document.windowControllers.isEmpty { document.close() }
    }

    private static func isolatedStore() -> PinStore {
        PinStore(defaults: UserDefaults(suiteName: "PinnedDocumentsTests-\(UUID().uuidString)")!, bookmarks: PlainBookmarks())
    }

    private static func makeFile(_ text: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pin-\(UUID().uuidString).md")
        try Data(text.utf8).write(to: url)
        return url
    }

    private static func open(_ url: URL) async throws -> NSDocument {
        try await withCheckedThrowingContinuation { continuation in
            NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { document, _, error in
                if let document {
                    continuation.resume(returning: document)
                } else {
                    continuation.resume(throwing: error ?? CocoaError(.fileReadUnknown))
                }
            }
        }
    }
}
}

private final class ThrowingPinBookmarks: PinBookmarking {
    var error: Error?

    func bookmark(for url: URL) throws -> Data {
        if let error { throw error }
        return Data(url.path.utf8)
    }

    func resolve(_ bookmark: Data) throws -> (url: URL, isStale: Bool) {
        (URL(fileURLWithPath: String(decoding: bookmark, as: UTF8.self)), false)
    }
}
#endif
