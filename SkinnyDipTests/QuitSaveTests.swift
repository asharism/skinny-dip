#if os(macOS)
import AppKit
import Testing
@testable import SkinnyDip

/// Quit writes edited documents before AppKit reviews them (ADR-0007).
/// These open a real document in the test host, the same `NSDocument` quit sees.
@MainActor
struct QuitSaveTests {
    @Test func terminationSavesEditedUserFileAndLeavesItClean() async throws {
        let edited = "before\nquit-save-marker\n"
        let url = try Self.makeFile("before\n")
        let document = try await Self.open(url)
        defer { Self.cleanup(document: document, url: url) }
        let editor = try await Self.editor(in: document)
        editor.insertText(edited, replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))

        let reply = ScratchSession.shared.terminate()

        #expect(reply == .terminateNow)
        #expect(try String(contentsOf: url, encoding: .utf8) == edited)
        #expect(!document.isDocumentEdited)
        #expect(!document.hasUnautosavedChanges)
        // AppKit's file presenter can write the old checkpoint back on the next turn.
        try await Task.sleep(for: .milliseconds(300))
        #expect(try String(contentsOf: url, encoding: .utf8) == edited)
    }

    @Test func terminationLeavesAUserFileEditedWhenTheWriteFails() async throws {
        let url = try Self.makeFile("before\n")
        let document = try await Self.open(url)
        defer {
            document.close()
            ScratchSession.shared.isTerminating = false
            try? FileManager.default.removeItem(at: url)
        }
        let editor = try await Self.editor(in: document)
        editor.insertText("before\ncannot save\n", replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
        try FileManager.default.removeItem(at: url)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)

        _ = ScratchSession.shared.terminate()

        #expect(document.isDocumentEdited)
    }

    @Test func terminationSavesScratchTextBeforeTheFlushDelay() async throws {
        let marker = "scratch-quit-\(UUID().uuidString)"
        let beforeIDs = Set((try ScratchSession.shared.store.open()).map(\.id))
        let beforeWindows = Set(NSApp.windows.map(ObjectIdentifier.init))
        DocumentTabs.newDocument(in: nil)
        defer {
            // Still quitting, so close does not file the scratch under Recently Closed.
            for window in NSApp.windows where !beforeWindows.contains(ObjectIdentifier(window)) {
                (window.windowController?.document as? NSDocument)?.close()
            }
            Self.discardScratches(createdAfter: beforeIDs)
            ScratchSession.shared.isTerminating = false
        }
        var editor: NativeEditorTextView?
        for _ in 0..<50 {
            for window in NSApp.windows where !beforeWindows.contains(ObjectIdentifier(window)) {
                if let found = Self.findEditor(in: window), found.editorCoordinator != nil {
                    editor = found
                }
            }
            if editor != nil { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        let textView = try #require(editor)
        textView.insertText(marker, replacementRange: NSRange(location: 0, length: (textView.string as NSString).length))

        _ = ScratchSession.shared.terminate()

        let opened = try ScratchSession.shared.store.open()
        #expect(opened.contains { !beforeIDs.contains($0.id) && $0.text == marker })
    }

    @Test func terminationKeepsDraftTextAndClearsTheDraft() async throws {
        let edited = "before\ndraft-on-quit\n"
        let url = try Self.makeFile("before\n")
        let document = try await Self.open(url)
        let before = Set((try? ScratchSession.shared.store.open())?.map(\.id) ?? [])
        defer {
            Self.cleanup(document: document, url: url)
            Self.discardScratches(createdAfter: before)
        }
        let editor = try await Self.editor(in: document)
        editor.insertText(edited, replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
        document.isDraft = true

        _ = ScratchSession.shared.terminate()

        #expect(!document.isDraft)
        #expect(!document.isDocumentEdited)
        #expect(try String(contentsOf: url, encoding: .utf8) == edited)
    }

    private static func makeFile(_ text: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("quit-\(UUID().uuidString).md")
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

    private static func editor(in document: NSDocument) async throws -> NativeEditorTextView {
        for _ in 0..<50 {
            for window in document.windowControllers.compactMap(\.window) {
                if let editor = findEditor(in: window), editor.editorCoordinator != nil {
                    return editor
                }
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw CocoaError(.fileReadUnknown)
    }

    private static func findEditor(in window: NSWindow) -> NativeEditorTextView? {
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

    private static func cleanup(document: NSDocument, url: URL) {
        document.close()
        ScratchSession.shared.isTerminating = false
        try? FileManager.default.removeItem(at: url)
    }

    private static func discardScratches(createdAfter before: Set<UUID>) {
        let opened = (try? ScratchSession.shared.store.open()) ?? []
        for item in opened where !before.contains(item.id) {
            ScratchSession.shared.discardScratch(id: item.id)
        }
    }
}
#endif
