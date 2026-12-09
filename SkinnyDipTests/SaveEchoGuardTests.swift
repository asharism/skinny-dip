#if os(macOS) && DEBUG
import AppKit
import Testing
@testable import SkinnyDip

extension ScratchSessionIsolation {
/// OneDrive-style sync echo and autosave conflict handling (#142).
@MainActor
@Suite(.serialized)
struct SaveEchoGuardTests {
    @Test func coordinatedWriteOfAnOlderRevisionDoesNotReplaceNewerEdits() async throws {
        let loaded = "A\n"
        let b = "B\n"
        let c = "C\n"
        let url = try Self.makeFile(loaded)
        let document = try await Self.open(url)
        defer { Self.cleanup(document: document, url: url) }
        try await Self.replaceText(in: document, with: b)
        try await Self.waitUntilAutosaved(url: url, document: document, expected: b)
        try await Self.replaceText(in: document, with: c)
        try await Self.waitUntilAutosaved(url: url, document: document, expected: c)

        try Self.coordinatedWrite(b, to: url)
        try await Self.expectEditorKeeps(c, in: document, url: url)
    }

    /// The first echo replays the text the file had when it opened, which this
    /// session never autosaved itself.
    @Test func coordinatedWriteOfTheOpenedTextDoesNotReplaceTheFirstEdit() async throws {
        let loaded = "A\n"
        let b = "B\n"
        let url = try Self.makeFile(loaded)
        let document = try await Self.open(url)
        defer { Self.cleanup(document: document, url: url) }
        try await Self.replaceText(in: document, with: b)
        try await Self.waitUntilAutosaved(url: url, document: document, expected: b)

        try Self.coordinatedWrite(loaded, to: url)
        try await Self.expectEditorKeeps(b, in: document, url: url)
    }

    /// A real outside edit (VS Code) after several autosaves is text this
    /// session never saved: it still replaces the editor.
    @Test func coordinatedWriteOfNeverSavedTextStillReloads() async throws {
        let url = try Self.makeFile("A\n")
        let document = try await Self.open(url)
        defer { Self.cleanup(document: document, url: url) }
        try await Self.replaceText(in: document, with: "B\n")
        try await Self.waitUntilAutosaved(url: url, document: document, expected: "B\n")
        try await Self.replaceText(in: document, with: "C\n")
        try await Self.waitUntilAutosaved(url: url, document: document, expected: "C\n")

        let outside = "vscode \(UUID().uuidString)\n"
        try Self.coordinatedWrite(outside, to: url)
        let editor = try await Self.editor(in: document)
        var reloaded = false
        for _ in 0..<40 {
            if editor.string == outside {
                reloaded = true
                break
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(reloaded)
    }

    /// A sync client's write as NSDocument sees it: coordinated, so the open
    /// document hears about it and reverts unless something stops it.
    private static func coordinatedWrite(_ text: String, to url: URL) throws {
        var coordinationError: NSError?
        var writeError: Error?
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { replaced in
            do { try Data(text.utf8).write(to: replaced) } catch { writeError = error }
        }
        if let coordinationError { throw coordinationError }
        if let writeError { throw writeError }
    }

    /// The revert lands a few hundred ms after the write, so every sample over
    /// 1.5 s must still show `text`; then the re-save puts it back on disk.
    private static func expectEditorKeeps(_ text: String, in document: NSDocument, url: URL) async throws {
        let editor = try await editor(in: document)
        var seen: Set<String> = []
        for _ in 0..<15 {
            seen.insert(editor.string)
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(seen == [text])

        var diskMatches = false
        for _ in 0..<50 {
            if (try? String(contentsOf: url, encoding: .utf8)) == text {
                diskMatches = true
                break
            }
            try await Task.sleep(for: .milliseconds(200))
        }
        #expect(diskMatches)
    }

    @Test func autosaveRetriesAfterAnUncoordinatedTouch() async throws {
        let original = "original\n"
        let first = "first-edit\n"
        let second = "second-edit\n"
        let url = try Self.makeFile(original)
        let document = try await Self.open(url)
        defer { Self.cleanup(document: document, url: url) }
        try await Self.replaceText(in: document, with: first)
        try await Self.waitUntilAutosaved(url: url, document: document, expected: first)

        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(5)],
            ofItemAtPath: url.path
        )

        try await Self.replaceText(in: document, with: second)
        var saved = false
        for _ in 0..<50 {
            if (try? String(contentsOf: url, encoding: .utf8)) == second {
                saved = true
                break
            }
            try await Task.sleep(for: .milliseconds(200))
        }
        #expect(saved)
    }

    @Test func legitimateOutsideReloadUpdatesEditorAndClampsCaret() async throws {
        let url = try Self.makeFile("0123456789abcdef\n")
        let document = try await Self.open(url)
        defer { Self.cleanup(document: document, url: url) }
        let editor = try await Self.editor(in: document)
        let coordinator = try #require(editor.editorCoordinator)
        let caret = 12
        editor.setSelectedRange(NSRange(location: caret, length: 0))

        let outside = "short reload \(UUID().uuidString)\n"
        coordinator.replaceBindingFromOutside(outside)
        var reached = false
        for _ in 0..<40 {
            if editor.string == outside {
                reached = true
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        try #require(reached)
        let expectedCaret = min(caret, (outside as NSString).length)
        #expect(editor.selectedRange() == NSRange(location: expectedCaret, length: 0))
        #expect(expectedCaret != 0)
    }

    private static func makeFile(_ text: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("echo-\(UUID().uuidString).md")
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

    private static func replaceText(in document: NSDocument, with text: String) async throws {
        let editor = try await editor(in: document)
        editor.insertText(text, replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
        let coordinator = try #require(editor.editorCoordinator)
        coordinator.flushPendingEdit()
    }

    private static func editor(in document: NSDocument) async throws -> NativeEditorTextView {
        for _ in 0..<50 {
            if let editor = findEditor(in: document), editor.editorCoordinator != nil { return editor }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw CocoaError(.fileReadUnknown)
    }

    private static func findEditor(in document: NSDocument) -> NativeEditorTextView? {
        for window in document.windowControllers.compactMap(\.window) {
            if let editor = findEditor(in: window) { return editor }
        }
        return nil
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

    private static func waitUntilAutosaved(url: URL, document: NSDocument, expected: String) async throws {
        for _ in 0..<40 {
            if (try? String(contentsOf: url, encoding: .utf8)) == expected,
               !document.isDocumentEdited, !document.hasUnautosavedChanges {
                return
            }
            try await Task.sleep(for: .milliseconds(200))
        }
        throw CocoaError(.fileWriteUnknown)
    }

    private static func cleanup(document: NSDocument, url: URL) {
        if document.isDocumentEdited { document.updateChangeCount(.changeCleared) }
        document.close()
        ScratchSession.shared.isTerminating = false
        ScratchSession.shared.failingScratchSaves = []
        SkinnyDipApplication.continuesTermination = true
        try? FileManager.default.removeItem(at: url)
    }
}
}
#endif