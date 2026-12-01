#if os(macOS) && DEBUG
import AppKit
import Testing
@testable import SkinnyDip

/// Quit and window-chrome tests both read and write `ScratchSession.shared.isTerminating`.
/// Suites otherwise run in parallel, and `@MainActor` does not hold that flag across
/// `await`, so a quit can hide a Scratch tab from Recently Closed (#128).
@Suite(.serialized)
enum ScratchSessionIsolation {}

extension ScratchSessionIsolation {
/// Quit writes edited documents before AppKit reviews them (ADR-0007).
/// These open a real document in the test host, the same `NSDocument` quit sees.
/// Serialized: every test mutates the shared quit flag, scratch store, and document controller.
@MainActor
@Suite(.serialized)
struct QuitSaveTests {
    @Test func terminationSavesEditedUserFileAndLeavesItClean() async throws {
        let edited = "before\nquit-save-marker\n"
        let url = try Self.makeFile("before\n")
        let document = try await Self.open(url)
        defer { Self.cleanup(document: document, url: url) }
        try await Self.replaceText(in: document, with: edited)

        let reply = ScratchSession.shared.terminate()

        #expect(reply == .terminateNow)
        #expect(try String(contentsOf: url, encoding: .utf8) == edited)
        #expect(!document.isDocumentEdited)
        #expect(!document.hasUnautosavedChanges)
        // The save goes through NSDocument, so its file presenter must not write
        // the previous checkpoint back on the next turn.
        try await Task.sleep(for: .milliseconds(300))
        #expect(try String(contentsOf: url, encoding: .utf8) == edited)
    }

    @Test func terminationLeavesAUserFileEditedWhenTheWriteFails() async throws {
        let url = try Self.makeFile("before\n")
        let document = try await Self.open(url)
        defer { Self.cleanup(document: document, url: url) }
        try await Self.replaceText(in: document, with: "before\ncannot save\n")
        try FileManager.default.removeItem(at: url)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)

        _ = ScratchSession.shared.terminate()

        #expect(document.isDocumentEdited)
    }

    @Test func terminationDoesNotOverwriteAnExternalChange() async throws {
        let url = try Self.makeFile("loaded\n")
        let document = try await Self.open(url)
        defer { Self.cleanup(document: document, url: url) }
        _ = try await Self.editor(in: document)
        let outside = "changed outside \(UUID().uuidString)\n"
        try Data(outside.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: url.path)

        _ = ScratchSession.shared.terminate()

        #expect(!document.isDocumentEdited)
        #expect(try String(contentsOf: url, encoding: .utf8) == outside)
    }

    @Test func terminateSavesBeforeAppKitReviewsDocuments() async throws {
        let edited = "before\nseam-quit\n"
        let url = try Self.makeFile("before\n")
        let document = try await Self.open(url)
        defer { Self.cleanup(document: document, url: url) }
        try await Self.replaceText(in: document, with: edited)
        let app = try #require(NSApp as? SkinnyDipApplication)
        SkinnyDipApplication.continuesTermination = false

        app.terminate(nil)

        #expect(NSApp.isRunning)
        #expect(try String(contentsOf: url, encoding: .utf8) == edited)
        #expect(!document.isDocumentEdited)
    }

    @Test func terminationSavesScratchTextBeforeTheFlushDelay() async throws {
        let (document, scratchID) = try await Self.openScratch()
        defer { Self.cleanupScratch(document, scratchID) }
        let marker = "scratch-quit-\(scratchID.uuidString)"
        try await Self.replaceText(in: document, with: marker)

        _ = ScratchSession.shared.terminate()

        let saved = try ScratchSession.shared.store.open().first { $0.id == scratchID }
        #expect(saved?.text == marker)
    }

    @Test func terminationKeepsAScratchDraftDirtyWhenItsSaveFails() async throws {
        let (document, scratchID) = try await Self.openScratch()
        defer { Self.cleanupScratch(document, scratchID) }
        let marker = "scratch-draft-\(scratchID.uuidString)"
        try await Self.replaceText(in: document, with: marker)
        document.isDraft = true
        ScratchSession.shared.failingScratchSaves = [scratchID]

        _ = ScratchSession.shared.terminate()

        #expect(document.isDraft)
        #expect(document.isDocumentEdited)
        let saved = try ScratchSession.shared.store.open().first { $0.id == scratchID }
        #expect(saved?.text != marker)
    }

    @Test func terminationKeepsDraftTextAndClearsTheDraft() async throws {
        let edited = "before\ndraft-on-quit\n"
        let url = try Self.makeFile("before\n")
        let document = try await Self.open(url)
        defer { Self.cleanup(document: document, url: url) }
        // A draft is already a draft when the user edits it. Flipping the flag
        // after an uncommitted keystroke rebuilds the editor and drops that keystroke.
        _ = try await Self.editor(in: document)
        document.isDraft = true
        try await Self.replaceText(in: document, with: edited)

        _ = ScratchSession.shared.terminate()

        #expect(!document.isDraft)
        #expect(!document.isDocumentEdited)
        let onDisk = try? String(contentsOf: url, encoding: .utf8)
        #expect(FileManager.default.fileExists(atPath: url.path))
        #expect(onDisk == edited)
    }

    @Test func terminationLeavesAnUnreadableDraftEdited() async throws {
        let document = UnreadableDocument()
        document.fileType = "net.daringfireball.markdown"
        document.isDraft = true
        NSDocumentController.shared.addDocument(document)
        let before = Set((try ScratchSession.shared.store.open()).map(\.id))
        defer {
            NSDocumentController.shared.removeDocument(document)
            Self.discardScratches(createdAfter: before)
            Self.endQuit()
        }

        _ = ScratchSession.shared.terminate()

        #expect(document.isDraft)
        #expect(document.isDocumentEdited)
        let opened = try ScratchSession.shared.store.open()
        let emptied = opened.contains { !before.contains($0.id) && $0.text.isEmpty }
        #expect(!emptied)
    }

    @Test func terminationRecoversADraftAtItsWindowPlacement() async throws {
        let hostURL = try Self.makeFile("host\n")
        let draftURL = try Self.makeFile("draft-body\n")
        let host = try await Self.open(hostURL)
        let draft = try await Self.openTab(draftURL, on: host)
        let before = Set((try ScratchSession.shared.store.open()).map(\.id))
        defer {
            Self.discardScratches(createdAfter: before)
            Self.close(host)
            Self.close(draft)
            Self.cleanupFiles([hostURL, draftURL])
            Self.endQuit()
        }
        let window = try #require(draft.windowControllers.compactMap(\.window).first)
        let hostWindow = try #require(host.windowControllers.compactMap(\.window).first)
        if window.tabGroup !== hostWindow.tabGroup || (window.tabGroup?.windows.count ?? 0) < 2 {
            hostWindow.addTabbedWindow(window, ordered: .above)
        }
        if let group = window.tabGroup,
           (group.windows.firstIndex(where: { $0 === window }) ?? 0) == 0,
           group.windows.count > 1 {
            group.removeWindow(window)
            group.insertWindow(window, at: group.windows.count)
        }
        let tabIndex = window.tabGroup?.windows.firstIndex(where: { $0 === window }) ?? 0
        try #require(tabIndex > 0)
        try FileManager.default.removeItem(at: draftURL)
        draft.isDraft = true

        _ = ScratchSession.shared.terminate()

        let recovered = try #require(
            ScratchSession.shared.store.open().first { !before.contains($0.id) && $0.text == "draft-body\n" }
        )
        #expect(recovered.meta.tabIndex == tabIndex)
        ScratchSession.shared.discardScratch(id: recovered.id)
    }

    @Test func editingASavedFileMarksItEditedAndAutosaves() async throws {
        let edited = "before\nautosaved\n"
        let url = try Self.makeFile("before\n")
        let document = try await Self.open(url)
        defer { Self.cleanup(document: document, url: url) }
        try await Self.replaceText(in: document, with: edited)

        var marked = false
        for _ in 0..<25 {
            if document.isDocumentEdited || document.hasUnautosavedChanges {
                marked = true
                break
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(marked)

        var saved = false
        for _ in 0..<40 {
            if (try? String(contentsOf: url, encoding: .utf8)) == edited {
                saved = true
                break
            }
            try await Task.sleep(for: .milliseconds(200))
        }
        #expect(saved)
    }

    @Test func terminationDoesNotRewriteAFileChangedOutsideAfterAutosave() async throws {
        let edited = "before\nautosaved-then-outside\n"
        let url = try Self.makeFile("before\n")
        let document = try await Self.open(url)
        defer { Self.cleanup(document: document, url: url) }
        try await Self.replaceText(in: document, with: edited)
        var autosaved = false
        for _ in 0..<40 {
            if (try? String(contentsOf: url, encoding: .utf8)) == edited,
               !document.isDocumentEdited, !document.hasUnautosavedChanges {
                autosaved = true
                break
            }
            try await Task.sleep(for: .milliseconds(200))
        }
        try #require(autosaved)
        let outside = "vscode \(UUID().uuidString)\n"
        try Data(outside.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: url.path)

        _ = ScratchSession.shared.terminate()

        #expect(!document.isDocumentEdited)
        #expect(try String(contentsOf: url, encoding: .utf8) == outside)
    }

    /// Open A, edit to B, let autosave write B, edit back to A, quit before the
    /// next autosave. The file must end as A. The baseline has to move to B when
    /// that autosave lands, or quit treats A as already saved and leaves B on disk.
    @Test func terminationWritesARevertToTheLoadedTextAfterAutosave() async throws {
        let loaded = "A\n"
        let edited = "B\n"
        let url = try Self.makeFile(loaded)
        let document = try await Self.open(url)
        defer { Self.cleanup(document: document, url: url) }
        try await Self.replaceText(in: document, with: edited)
        var autosaved = false
        for _ in 0..<40 {
            if (try? String(contentsOf: url, encoding: .utf8)) == edited,
               !document.isDocumentEdited, !document.hasUnautosavedChanges {
                autosaved = true
                break
            }
            try await Task.sleep(for: .milliseconds(200))
        }
        try #require(autosaved)

        try await Self.replaceText(in: document, with: loaded)
        _ = ScratchSession.shared.terminate()

        #expect(try String(contentsOf: url, encoding: .utf8) == loaded)
    }

    /// An external reload updates the binding before the text view redraws.
    /// Flushing must not copy the stale view back over that reload.
    @Test func flushDoesNotPushAStaleTextViewOverAnExternalReload() async throws {
        let url = try Self.makeFile("loaded\n")
        let document = try await Self.open(url)
        defer { Self.cleanup(document: document, url: url) }
        let editor = try await Self.editor(in: document)
        let coordinator = try #require(editor.editorCoordinator)
        coordinator.replaceBindingFromOutside("reloaded\n")
        document.updateChangeCount(.changeCleared)

        coordinator.flushPendingEdit()

        #expect(coordinator.parent.text == "reloaded\n")
        #expect(editor.string == "loaded\n")
        #expect(!document.isDocumentEdited)
        _ = ScratchSession.shared.terminate()
        #expect(try String(contentsOf: url, encoding: .utf8) == "loaded\n")
    }

    /// A recovered draft with no file is registered on its window. Cancelling
    /// quit and editing again still writes that same scratch.
    @Test func terminationLinksARecoveredDraftSoLaterEditsStayWithIt() async throws {
        let url = try Self.makeFile("draft-body\n")
        let document = try await Self.open(url)
        _ = try await Self.editor(in: document)
        let before = Set((try? ScratchSession.shared.store.open())?.map(\.id) ?? [])
        defer {
            Self.discardScratches(createdAfter: before)
            Self.cleanup(document: document, url: url)
        }
        try FileManager.default.removeItem(at: url)
        document.isDraft = true

        _ = ScratchSession.shared.terminate()

        let id = try #require(ScratchSession.shared.scratchID(for: document))
        #expect(!document.isDraft)
        ScratchSession.shared.isTerminating = false
        try await Self.replaceText(in: document, with: "kept-editing\n")
        _ = ScratchSession.shared.terminate()

        let saved = (try? ScratchSession.shared.store.open())?.first { $0.id == id }
        #expect(saved?.text == "kept-editing\n")
    }

    /// A new Scratch Document saved with ⌘S, then changed by another app, with no
    /// further edit. Quit must leave that external change on disk.
    @Test func terminationLeavesAnExternalChangeAfterSavingAScratch() async throws {
        let (document, scratchID) = try await Self.openScratch()
        let url = try Self.makeFile("scratch-saved\n")
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
            Self.cleanupScratch(document, scratchID)
            Self.cleanupFiles([url])
        }
        try await Self.replaceText(in: document, with: "scratch-saved\n")
        // The edit commits on the debounce. Save after that, the way ⌘S does,
        // and wait until AppKit has the file clean before the other app writes.
        try await Task.sleep(for: .milliseconds(300))
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            document.save(to: url, ofType: "net.daringfireball.markdown", for: .saveOperation) { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            }
        }
        var clean = false
        for _ in 0..<30 {
            if !document.isDocumentEdited, !document.hasUnautosavedChanges {
                clean = true
                break
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        try #require(clean)
        let outside = "external-after-save \(UUID().uuidString)\n"
        try Data(outside.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: url.path)

        _ = ScratchSession.shared.terminate()

        #expect(!document.isDocumentEdited)
        #expect(try String(contentsOf: url, encoding: .utf8) == outside)
    }

    /// Open A, an external reload to B reaches the editor, then the file becomes C.
    /// Quit must leave C. The reload is not an edit Skinny decided to write back.
    @Test func terminationLeavesALaterExternalChangeAfterAReload() async throws {
        let url = try Self.makeFile("A\n")
        let document = try await Self.open(url)
        defer { Self.cleanup(document: document, url: url) }
        let editor = try await Self.editor(in: document)
        let coordinator = try #require(editor.editorCoordinator)
        coordinator.replaceBindingFromOutside("B\n")
        var reached = false
        for _ in 0..<30 {
            if editor.string == "B\n" {
                reached = true
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        try #require(reached)
        try Data("C\n".utf8).write(to: url)

        _ = ScratchSession.shared.terminate()

        #expect(try String(contentsOf: url, encoding: .utf8) == "C\n")
    }

    /// `~/Projects/Scratch/notes.md` is the user's file. Only the scratch store's
    /// own root is excluded.
    @Test func terminationSavesAUserFileInsideADirectoryNamedScratch() async throws {
        let tree = FileManager.default.temporaryDirectory
            .appendingPathComponent("quit-\(UUID().uuidString)", isDirectory: true)
        let directory = tree
            .appendingPathComponent("Projects", isDirectory: true)
            .appendingPathComponent("Scratch", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("notes.md")
        try Data("A\n".utf8).write(to: url)
        defer {
            try? FileManager.default.removeItem(at: tree)
        }
        #expect(url.path.contains("/Scratch/"))
        #expect(!ScratchSession.shared.isScratchFile(url))
        #expect(ScratchSession.shared.isScratchFile(
            ScratchSession.shared.store.root.appendingPathComponent("notes.md")
        ))
        let document = try await Self.open(url)
        defer { Self.cleanup(document: document, url: url) }
        let edited = "A\nedited\n"
        try await Self.replaceText(in: document, with: edited)

        _ = ScratchSession.shared.terminate()

        #expect(try String(contentsOf: url, encoding: .utf8) == edited)
    }

    /// A second binding change while AppKit is still writing the first. Autosave
    /// captured its change-count token before that edit; finishing the save with
    /// the token must not drop the newer text.
    @Test func anEditDuringAnInFlightAutosaveIsStillSaved() async throws {
        let url = try Self.makeFile("A\n")
        let document = try await Self.open(url)
        defer { Self.cleanup(document: document, url: url) }
        try await Self.replaceText(in: document, with: "B\n")
        var marked = false
        for _ in 0..<25 {
            if document.isDocumentEdited || document.hasUnautosavedChanges {
                marked = true
                break
            }
            try await Task.sleep(for: .milliseconds(40))
        }
        try #require(marked)
        let token = document.changeCountToken(for: .autosaveInPlaceOperation)
        let editor = try await Self.editor(in: document)
        let coordinator = try #require(editor.editorCoordinator)
        editor.insertText("C\n", replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
        coordinator.flushPendingEdit()
        document.updateChangeCount(withToken: token, for: .autosaveInPlaceOperation)
        #expect(document.isDocumentEdited || document.hasUnautosavedChanges)
        _ = ScratchSession.shared.terminate()
        #expect(try String(contentsOf: url, encoding: .utf8) == "C\n")
    }

    /// `saveAll` failed, then the scratch debounce's clear runs (the nested
    /// autosave run loop delivers it). The failed document stays dirty.
    @Test func aFailedScratchSaveStaysDirtyWhenAClearArrivesDuringQuit() async throws {
        let (document, scratchID) = try await Self.openScratch()
        defer { Self.cleanupScratch(document, scratchID) }
        try await Self.replaceText(in: document, with: "latest-scratch\n")
        ScratchSession.shared.failingScratchSaves = [scratchID]

        _ = ScratchSession.shared.terminate()

        #expect(document.isDocumentEdited)
        ScratchSession.shared.clearUntitledEdits(of: document)
        try await Task.sleep(for: .milliseconds(50))
        #expect(document.isDocumentEdited)
        let saved = try ScratchSession.shared.store.open().first { $0.id == scratchID }
        #expect(saved?.text != "latest-scratch\n")
    }

    /// A draft whose file is gone is adopted as a Scratch Document and loses the
    /// temporary URL, so a cancelled quit does not autosave or ⌘S into it.
    @Test func terminationDetachesARecoveredDraftFromItsFile() async throws {
        let url = try Self.makeFile("draft-body\n")
        let document = try await Self.open(url)
        let before = Set((try? ScratchSession.shared.store.open())?.map(\.id) ?? [])
        defer {
            Self.discardScratches(createdAfter: before)
            Self.cleanup(document: document, url: url)
        }
        _ = try await Self.editor(in: document)
        try #require(document.fileURL != nil)
        try FileManager.default.removeItem(at: url)
        document.isDraft = true

        _ = ScratchSession.shared.terminate()

        #expect(document.fileURL == nil)
        #expect(!document.isDraft)
        #expect(ScratchSession.shared.scratchID(for: document) != nil)
    }

    /// A failed scratch save cancels the review. Edits after that still flush,
    /// and closing the Tab moves it to Recently Closed.
    @Test func aCancelledQuitResumesScratchAutosaveAndRecentlyClosed() async throws {
        let (document, scratchID) = try await Self.openScratch()
        defer { Self.cleanupScratch(document, scratchID) }
        try await Self.replaceText(in: document, with: "before-cancel\n")
        ScratchSession.shared.failingScratchSaves = [scratchID]
        let app = try #require(NSApp as? SkinnyDipApplication)
        SkinnyDipApplication.continuesTermination = false

        app.terminate(nil)

        #expect(!ScratchSession.shared.isTerminating)
        ScratchSession.shared.failingScratchSaves = []
        try await Self.replaceText(in: document, with: "after-cancel\n")
        var flushed = false
        for _ in 0..<40 {
            if (try? ScratchSession.shared.store.open())?.first(where: { $0.id == scratchID })?.text == "after-cancel\n" {
                flushed = true
                break
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(flushed)
        let window = try #require(document.windowControllers.compactMap(\.window).first)
        ScratchSession.shared.windowWillClose(window)
        // Recently Closed publishes on the next turn, so a close inside a view
        // update does not re-enter SwiftUI (#123).
        var moved = false
        for _ in 0..<20 {
            if ScratchSession.shared.recentlyClosed.contains(where: { $0.id == scratchID }) {
                moved = true
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(moved)
    }

    /// An empty recovered draft is registered in memory and not written. Typing
    /// after a cancelled quit flushes that same scratch.
    @Test func terminationRegistersAnEmptyRecoveredDraftForLaterEdits() async throws {
        let url = try Self.makeFile("")
        let document = try await Self.open(url)
        let before = Set((try? ScratchSession.shared.store.open())?.map(\.id) ?? [])
        defer {
            Self.discardScratches(createdAfter: before)
            Self.cleanup(document: document, url: url)
        }
        _ = try await Self.editor(in: document)
        try FileManager.default.removeItem(at: url)
        document.isDraft = true

        _ = ScratchSession.shared.terminate()

        let id = try #require(ScratchSession.shared.scratchID(for: document))
        #expect(document.fileURL == nil)
        #expect(!document.isDraft)
        let created = (try? ScratchSession.shared.store.open())?.filter { !before.contains($0.id) } ?? []
        #expect(created.isEmpty)
        ScratchSession.shared.isTerminating = false
        try await Self.replaceText(in: document, with: "typed-after\n")
        var saved = false
        for _ in 0..<40 {
            if (try? ScratchSession.shared.store.open())?.first(where: { $0.id == id })?.text == "typed-after\n" {
                saved = true
                break
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(saved)
    }

    /// Typing and undoing before the binding updates must not mark the file or
    /// send it through autosave. Covers the flush path and the debounce path.
    @Test func anUndoneEditDoesNotMarkOrAutosaveTheFile() async throws {
        let original = "original\n"
        let url = try Self.makeFile(original)
        let document = try await Self.open(url)
        defer { Self.cleanup(document: document, url: url) }
        let editor = try await Self.editor(in: document)
        let coordinator = try #require(editor.editorCoordinator)
        let whole = NSRange(location: 0, length: (editor.string as NSString).length)

        editor.insertText("changed\n", replacementRange: whole)
        editor.undoManager?.undo()
        #expect(editor.string == original)
        coordinator.flushPendingEdit()
        #expect(!document.isDocumentEdited)
        #expect(!document.hasUnautosavedChanges)

        let again = NSRange(location: 0, length: (editor.string as NSString).length)
        editor.insertText("changed-again\n", replacementRange: again)
        editor.undoManager?.undo()
        #expect(editor.string == original)
        try await Task.sleep(for: .milliseconds(400))
        #expect(!document.isDocumentEdited)
        #expect(!document.hasUnautosavedChanges)
        try await Task.sleep(for: .milliseconds(1200))
        #expect(try String(contentsOf: url, encoding: .utf8) == original)
        #expect(!document.isDocumentEdited)
    }

    /// After an idle autosave the Tab model drops the edited dot without another edit.
    @Test func autosaveClearsTheTabEditedIndicator() async throws {
        let edited = "before\nindicator\n"
        let url = try Self.makeFile("before\n")
        let document = try await Self.open(url)
        defer { Self.cleanup(document: document, url: url) }
        let window = try #require(document.windowControllers.compactMap(\.window).first)
        let model = WindowTabModel()
        model.attach(window)
        try await Self.replaceText(in: document, with: edited)
        var marked = false
        for _ in 0..<25 {
            if document.isDocumentEdited || document.hasUnautosavedChanges {
                marked = true
                break
            }
            try await Task.sleep(for: .milliseconds(40))
        }
        try #require(marked)
        model.refresh()
        let id = ObjectIdentifier(window)
        #expect(model.items.first { $0.id == id }?.isEdited == true)

        var cleared = false
        for _ in 0..<50 {
            if !document.isDocumentEdited, !document.hasUnautosavedChanges,
               (try? String(contentsOf: url, encoding: .utf8)) == edited,
               model.items.first { $0.id == id }?.isEdited == false {
                cleared = true
                break
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(cleared)
    }

    /// Quit starts from a main-queue callback while the edit is still in the
    /// debounce. The file has to receive that text, not the previous snapshot.
    @Test func quitFromAMainQueueCallbackSavesTheDebouncedEdit() async throws {
        let url = try Self.makeFile("A\n")
        let document = try await Self.open(url)
        defer { Self.cleanup(document: document, url: url) }
        let editor = try await Self.editor(in: document)
        editor.insertText(
            "B-from-async\n",
            replacementRange: NSRange(location: 0, length: (editor.string as NSString).length)
        )
        let probe = QuitProbe()
        DispatchQueue.main.async {
            _ = ScratchSession.shared.terminate()
            probe.done = true
        }
        for _ in 0..<50 where !probe.done {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(probe.done)
        #expect(try String(contentsOf: url, encoding: .utf8) == "B-from-async\n")
        #expect(!document.isDocumentEdited)
    }

    /// A Scratch Document that is also an AppKit draft keeps a temporary URL.
    /// Once its scratch copy is current, quit drops that URL.
    @Test func terminationDetachesATemporaryURLFromARegisteredScratch() async throws {
        let (document, scratchID) = try await Self.openScratch()
        defer { Self.cleanupScratch(document, scratchID) }
        try await Self.replaceText(in: document, with: "scratch-body\n")
        var stored = false
        for _ in 0..<40 {
            if (try? ScratchSession.shared.store.open())?.first(where: { $0.id == scratchID })?.text == "scratch-body\n" {
                stored = true
                break
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        try #require(stored)
        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("draft-\(UUID().uuidString).md")
        document.fileURL = temp
        document.isDraft = true

        _ = ScratchSession.shared.terminate()

        #expect(document.fileURL == nil)
        #expect(!document.isDraft)
        #expect(!FileManager.default.fileExists(atPath: temp.path))
    }

    /// Closing a saved file whose write cannot finish has to leave it edited,
    /// so AppKit can still ask about that document.
    @Test func closingASavedFileLeavesItEditedWhenTheWriteCannotFinish() async throws {
        let url = try Self.makeFile("before\n")
        let document = try await Self.open(url)
        defer { Self.cleanup(document: document, url: url) }
        try await Self.replaceText(in: document, with: "cannot-close\n")
        var marked = false
        for _ in 0..<25 {
            if document.isDocumentEdited || document.hasUnautosavedChanges {
                marked = true
                break
            }
            try await Task.sleep(for: .milliseconds(40))
        }
        try #require(marked)
        try FileManager.default.removeItem(at: url)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let window = try #require(document.windowControllers.compactMap(\.window).first)
        ScratchSession.shared.prepareForClose(window: window)
        #expect(document.isDocumentEdited)
    }

    /// The scratch debounce that expired during quit is retried when the user
    /// cancels, without another keystroke.
    @Test func aCancelledQuitRetriesTheScratchWriteQuitSkipped() async throws {
        let (document, scratchID) = try await Self.openScratch()
        defer { Self.cleanupScratch(document, scratchID) }
        let window = try #require(document.windowControllers.compactMap(\.window).first)
        try await Self.replaceText(in: document, with: "skipped-scratch\n")
        var noted = false
        for _ in 0..<20 {
            if ScratchSession.shared.isUnflushed(window) {
                noted = true
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        try #require(noted)
        ScratchSession.shared.isTerminating = true
        try await Task.sleep(for: .milliseconds(1200))
        #expect((try? ScratchSession.shared.store.open())?.first { $0.id == scratchID }?.text != "skipped-scratch\n")

        ScratchSession.shared.resumeAfterCancelledQuit()

        var saved = false
        for _ in 0..<20 {
            if (try? ScratchSession.shared.store.open())?.first(where: { $0.id == scratchID })?.text == "skipped-scratch\n" {
                saved = true
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(saved)
        #expect(!ScratchSession.shared.isTerminating)
    }

    /// A user file inside a folder named like AppKit's autosave directory is
    /// still that file. Quit autosaves it in place.
    @Test func aDraftBesideAFolderNamedAutosaveInformationStaysTheUserFile() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("quit-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("Autosave Information", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("notes.md")
        try Data("notes\n".utf8).write(to: url)
        let document = try await Self.open(url)
        let before = Set((try? ScratchSession.shared.store.open())?.map(\.id) ?? [])
        defer {
            Self.discardScratches(createdAfter: before)
            Self.cleanup(document: document, url: url)
            try? FileManager.default.removeItem(at: folder.deletingLastPathComponent())
        }
        _ = try await Self.editor(in: document)
        document.isDraft = true
        try await Self.replaceText(in: document, with: "notes-edited\n")

        _ = ScratchSession.shared.terminate()

        #expect(document.fileURL == url)
        #expect(!document.isDraft)
        #expect(ScratchSession.shared.scratchID(for: document) == nil)
        #expect(try String(contentsOf: url, encoding: .utf8) == "notes-edited\n")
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

    /// The document `DocumentTabs` opens as a tab of `host`. Identified once, here.
    private static func openTab(_ url: URL, on host: NSDocument) async throws -> NSDocument {
        let hostWindow = try #require(host.windowControllers.compactMap(\.window).first)
        let before = Set(NSDocumentController.shared.documents.map(ObjectIdentifier.init))
        DocumentTabs.open([url], in: hostWindow, at: 1)
        for _ in 0..<50 {
            if let document = NSDocumentController.shared.documents.first(where: {
                !before.contains(ObjectIdentifier($0))
            }) {
                _ = try await editor(in: document)
                return document
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw CocoaError(.fileReadUnknown)
    }

    /// A new Scratch Document, identified by the id ScratchSession assigned it.
    private static func openScratch() async throws -> (NSDocument, UUID) {
        let before = Set(NSDocumentController.shared.documents.map(ObjectIdentifier.init))
        DocumentTabs.newDocument(in: nil)
        for _ in 0..<50 {
            for document in NSDocumentController.shared.documents where !before.contains(ObjectIdentifier(document)) {
                guard findEditor(in: document)?.editorCoordinator != nil,
                      let id = ScratchSession.shared.scratchID(for: document) else { continue }
                return (document, id)
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw CocoaError(.fileReadUnknown)
    }

    private static func replaceText(in document: NSDocument, with text: String) async throws {
        let editor = try await editor(in: document)
        editor.insertText(text, replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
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

    private static func cleanup(document: NSDocument, url: URL) {
        close(document)
        endQuit()
        try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        try? FileManager.default.removeItem(at: url)
    }

    private static func cleanupScratch(_ document: NSDocument, _ scratchID: UUID) {
        close(document)
        ScratchSession.shared.discardScratch(id: scratchID)
        endQuit()
    }

    private static func cleanupFiles(_ urls: [URL]) {
        for url in urls {
            try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
            try? FileManager.default.removeItem(at: url)
        }
    }

    private static func close(_ document: NSDocument) {
        if document.isDocumentEdited { document.updateChangeCount(.changeCleared) }
        document.close()
    }

    private static func endQuit() {
        ScratchSession.shared.isTerminating = false
        ScratchSession.shared.failingScratchSaves = []
        SkinnyDipApplication.continuesTermination = true
    }

    private static func discardScratches(createdAfter before: Set<UUID>) {
        let opened = (try? ScratchSession.shared.store.open()) ?? []
        for item in opened where !before.contains(item.id) {
            ScratchSession.shared.discardScratch(id: item.id)
        }
    }
}
}

private final class QuitProbe: @unchecked Sendable {
    var done = false
}

private final class UnreadableDocument: NSDocument {
    override func data(ofType typeName: String) throws -> Data {
        throw CocoaError(.fileReadCorruptFile)
    }
}
#endif
