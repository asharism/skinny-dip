#if os(macOS) && DEBUG
import AppKit
import SwiftUI
import Testing
@testable import SkinnyDip

extension ScratchSessionIsolation {
/// Document windows configure themselves from `WindowChrome.updateNSView`.
/// Publishing `WindowTabModel.items` or mutating the window there is the
/// "Publishing changes from within view updates" / reentrant-layout warning (#128).
/// The scratch-close test writes `isTerminating`, so it stays under `ScratchSessionIsolation`.
@MainActor
struct WindowChromeUpdateTests {
    @Test func openingDoesNotPublishOrMutateDuringTheViewUpdate() async throws {
        let model = WindowTabModel()
        let window = NSWindow(
            contentRect: NSRect(x: 240, y: 240, width: 640, height: 420),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }

        window.title = "Before"
        window.isOpaque = true
        window.backgroundColor = .white
        window.appearance = NSAppearance(named: .aqua)
        let hosting = NSHostingView(rootView: ChromeHost(model: model, title: "Notes.md", appearance: NSAppearance(named: .darkAqua)))
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(model.items.isEmpty)
        #expect(window.title == "Before")
        #expect(window.isOpaque)
        #expect(window.backgroundColor == .white)
        #expect(window.appearance?.name == .aqua)
        await nextTurn()
        await nextTurn()

        #expect(model.itemAssignmentsDuringViewUpdate == 0)
        #expect(model.windowMutationsDuringViewUpdate == 0)
        #expect(window.title == "Notes.md")
        #expect(model.items.map(\.title) == ["Notes.md"])
        #expect(window.isOpaque == false)
        #expect(window.backgroundColor == .clear)
        #expect(window.appearance?.name == .darkAqua)

        hosting.rootView = ChromeHost(model: model, title: "Renamed.md")
        window.contentView?.layoutSubtreeIfNeeded()
        await nextTurn()
        await nextTurn()

        #expect(model.itemAssignmentsDuringViewUpdate == 0)
        #expect(model.windowMutationsDuringViewUpdate == 0)
        #expect(window.title == "Renamed.md")
    }

    /// Closing after the first layout, before the queued apply, must not order
    /// the window front. `view.window` still points at a closed window.
    @Test func closingBeforeTheDeferredApplyStaysClosed() async throws {
        let model = WindowTabModel()
        let window = NSWindow(
            contentRect: NSRect(x: 260, y: 260, width: 640, height: 420),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: ChromeHost(model: model, title: "Gone.md"))
        window.contentView?.layoutSubtreeIfNeeded()

        window.close()
        await nextTurn()
        await nextTurn()

        #expect(!window.isVisible)
        #expect(window.tabGroup?.windows.contains { $0 === window } != true)
    }

    @Test func movingToAnotherWindowThenClosingBeforeApplyStaysClosed() async {
        let model = WindowTabModel()
        let first = NSWindow(contentRect: NSRect(x: 260, y: 260, width: 640, height: 420),
                             styleMask: [.titled, .closable], backing: .buffered, defer: false)
        let second = NSWindow(contentRect: NSRect(x: 280, y: 280, width: 640, height: 420),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        first.isReleasedWhenClosed = false
        second.isReleasedWhenClosed = false
        defer { first.close(); second.close() }
        let hosting = NSHostingView(rootView: ChromeHost(model: model, title: "Moved.md"))
        first.contentView = hosting
        first.contentView?.layoutSubtreeIfNeeded()
        second.contentView = hosting
        second.contentView?.layoutSubtreeIfNeeded()
        second.close()
        await nextTurn()
        await nextTurn()
        #expect(!second.isVisible)
        #expect(second.tabGroup?.windows.contains { $0 === second } != true)
        #expect(model.items.isEmpty)
    }

    @Test func movingBackToAWindowClosedBeforeApplyStaysClosed() async {
        let model = WindowTabModel()
        let first = NSWindow(contentRect: NSRect(x: 260, y: 260, width: 640, height: 420),
                             styleMask: [.titled, .closable], backing: .buffered, defer: false)
        let second = NSWindow(contentRect: NSRect(x: 280, y: 280, width: 640, height: 420),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        first.isReleasedWhenClosed = false
        second.isReleasedWhenClosed = false
        defer { first.close(); second.close() }
        let hosting = NSHostingView(rootView: ChromeHost(model: model, title: "Moved back.md"))
        first.contentView = hosting
        first.contentView?.layoutSubtreeIfNeeded()
        second.contentView = hosting
        second.contentView?.layoutSubtreeIfNeeded()
        first.close()
        first.contentView = hosting
        first.contentView?.layoutSubtreeIfNeeded()
        await nextTurn()
        await nextTurn()
        #expect(!first.isVisible)
        #expect(first.tabGroup?.windows.contains { $0 === first } != true)
        #expect(model.items.isEmpty)
    }

    /// A nonempty Scratch tab closed beside another tab must not publish during
    /// the view update, and the surviving strip and Recently Closed catch up after.
    @Test func closingAScratchTabDoesNotPublishDuringTheViewUpdate() async throws {
        ScratchSession.shared.isTerminating = false
        var documents: [NSDocument] = []
        var scratchIDs: [UUID] = []
        defer {
            ScratchSession.shared.isTerminating = false
            for document in documents {
                if document.isDocumentEdited { document.updateChangeCount(.changeCleared) }
                document.close()
            }
            for id in scratchIDs {
                ScratchSession.shared.discardScratch(id: id)
            }
            ScratchSession.shared.refreshClosed()
        }

        let text = "Keep this note"
        let first = try await openScratch()
        documents.append(first.document)
        if let id = ScratchSession.shared.scratchID(for: first.document) { scratchIDs.append(id) }
        let editor = try await editor(in: first.document)
        editor.insertText(text, replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
        let host = try #require(first.document.windowControllers.compactMap(\.window).first)
        let scratchID = try await recordedScratch(first.document, window: host, containing: text)
        if !scratchIDs.contains(scratchID) { scratchIDs.append(scratchID) }

        let before = Set(NSDocumentController.shared.documents.map(ObjectIdentifier.init))
        DocumentTabs.newDocument(in: host)
        let second = try await document(excluding: before)
        documents.append(second)
        if let id = ScratchSession.shared.scratchID(for: second) { scratchIDs.append(id) }
        let survivor = try #require(second.windowControllers.compactMap(\.window).first)
        let survivorModel = try await model(on: survivor)
        let closingModel = try await model(on: host)
        #expect((host.tabGroup?.windows.count ?? 0) >= 2)

        let assignments = survivorModel.itemAssignmentsDuringViewUpdate + closingModel.itemAssignmentsDuringViewUpdate
        let mutations = survivorModel.windowMutationsDuringViewUpdate + closingModel.windowMutationsDuringViewUpdate
        let closedID = ObjectIdentifier(host)
        host.closeDocumentWindow()

        #expect(survivorModel.itemAssignmentsDuringViewUpdate + closingModel.itemAssignmentsDuringViewUpdate == assignments)
        #expect(survivorModel.windowMutationsDuringViewUpdate + closingModel.windowMutationsDuringViewUpdate == mutations)

        var settled = false
        for _ in 0..<40 {
            let strip = survivorModel.items
            let listed = ScratchSession.shared.recentlyClosed.contains { $0.id == scratchID }
            if listed, strip.contains(where: { $0.id == ObjectIdentifier(survivor) }), !strip.contains(where: { $0.id == closedID }) {
                settled = true
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(settled)
        #expect(survivorModel.itemAssignmentsDuringViewUpdate + closingModel.itemAssignmentsDuringViewUpdate == assignments)
        #expect(survivorModel.windowMutationsDuringViewUpdate + closingModel.windowMutationsDuringViewUpdate == mutations)
        #expect(!host.isVisible)
    }

    private func nextTurn() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    private func openScratch() async throws -> (document: NSDocument, id: UUID) {
        let before = Set(NSDocumentController.shared.documents.map(ObjectIdentifier.init))
        DocumentTabs.newDocument(in: nil)
        let document = try await document(excluding: before)
        let id = try await recordedScratch(document, window: nil, containing: nil)
        return (document, id)
    }

    private func document(excluding before: Set<ObjectIdentifier>) async throws -> NSDocument {
        for _ in 0..<50 {
            if let document = NSDocumentController.shared.documents.first(where: { !before.contains(ObjectIdentifier($0)) }),
               findEditor(in: document)?.editorCoordinator != nil {
                return document
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw CocoaError(.fileReadUnknown)
    }

    /// The session has the window, and the text when one was typed.
    private func recordedScratch(_ document: NSDocument, window: NSWindow?, containing text: String?) async throws -> UUID {
        for _ in 0..<40 {
            if let id = ScratchSession.shared.scratchID(for: document) {
                if text == nil { return id }
                if let window, ScratchSession.shared.isUnflushed(window), documentContains(document, text) {
                    return id
                }
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw CocoaError(.fileReadUnknown)
    }

    private func documentContains(_ document: NSDocument, _ text: String?) -> Bool {
        guard let text else { return true }
        if let markdown = document as? MarkdownDocument, markdown.source.contains(text) { return true }
        return findEditor(in: document)?.string.contains(text) == true
    }

    private func editor(in document: NSDocument) async throws -> NativeEditorTextView {
        for _ in 0..<50 {
            if let editor = findEditor(in: document), editor.editorCoordinator != nil { return editor }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw CocoaError(.fileReadUnknown)
    }

    private func findEditor(in document: NSDocument) -> NativeEditorTextView? {
        for window in document.windowControllers.compactMap(\.window) {
            if let editor = findEditor(in: window) { return editor }
        }
        return nil
    }

    private func findEditor(in window: NSWindow) -> NativeEditorTextView? {
        guard let content = window.contentView else { return nil }
        func find(_ view: NSView) -> NativeEditorTextView? {
            if let text = view as? NativeEditorTextView { return text }
            for child in view.subviews {
                if let found = find(child) { return found }
            }
            return nil
        }
        return find(content)
    }

    private func model(on window: NSWindow) async throws -> WindowTabModel {
        for _ in 0..<50 {
            if let model = WindowTabModel.attached(to: window) { return model }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw CocoaError(.fileReadUnknown)
    }
}
}

private struct ChromeHost: View {
    @ObservedObject var model: WindowTabModel
    var title: String
    var appearance: NSAppearance? = nil

    var body: some View {
        Color.clear
            .frame(width: 480, height: 320)
            .background {
                WindowChrome(title: title, appearance: appearance, model: model, onWindow: { _ in })
            }
    }
}
#endif
