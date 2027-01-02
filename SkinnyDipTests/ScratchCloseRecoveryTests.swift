#if os(macOS) && DEBUG
import AppKit
import MarkdownCore
import Testing
@testable import SkinnyDip

extension ScratchSessionIsolation {
/// Exercises the real document-window close and store boundary, including the
/// accessible document-scoped recovery and Recently Closed reopen lifecycle.
@MainActor
@Suite(.serialized)
struct ScratchCloseRecoveryTests {
    @Test func failedCloseKeepsPendingNewestSourceInItsOriginalTab() async throws {
        try await withHostedDocumentFixture { fixture in
            let checkpoint = "Old checkpoint\n"
            let host = try await fixture.makeHost(text: checkpoint)
            let id = try #require(ScratchSession.shared.scratchID(for: host.document))
            try await Self.waitForStoredText(checkpoint, id: id)
            let latest = "# Latest pending edit\n\nThe old checkpoint is not this Source. Café 🟢\n"
            Self.setEditor(latest, on: host)
            let selection = NSRange(location: 4, length: 6)
            host.editor.setSelectedRange(selection)
            let undoManager = host.editor.undoManager
            try await Self.settleEditor(host)

            // Commissioned DEBUG failure at the real close-save seam. The
            // unchanged-production red proof uses a real ScratchStore failure
            // (`.build/logs/red-real-store-save-direct.log`); repeated accessible
            // retries use this exact per-document failure, never another file.
            let oldFailures = ScratchSession.shared.failingScratchSaves
            defer { ScratchSession.shared.failingScratchSaves = oldFailures }
            ScratchSession.shared.failingScratchSaves.insert(id)

            host.window.closeDocumentWindow()

            #expect(host.window.isVisible, "a failed final write must veto the actual close")
            #expect(host.window.tabGroup?.windows.contains { $0 === host.window } == true)
            #expect(host.editor.string == latest)
            #expect(host.editor.selectedRange() == selection)
            #expect(host.editor.undoManager === undoManager)
            #expect(ScratchSession.shared.closeRecovery(for: host.window) != nil, "the failed-close model must be attached to the surviving window")
            #expect(ScratchSession.shared.scratchID(for: host.document) == id)
            #expect(host.document.isDocumentEdited, "a failed final write must not clear dirty state")
            #expect((try ScratchSession.shared.store.open()).first { $0.id == id }?.text == checkpoint)
            #expect(!ScratchSession.shared.recentlyClosed.contains { $0.id == id })
        }
    }

    @Test func recoveryCopiesExactMarkdownAndExplicitRetryMovesTheNewestToRecentlyClosed() async throws {
        try await withHostedDocumentFixture { fixture in
            let session = ScratchSession.shared
            let oldFailures = session.failingScratchSaves
            defer { session.failingScratchSaves = oldFailures }
            let pasteboard = NSPasteboard.general
            let oldPasteboard = pasteboard.string(forType: .string)
            defer {
                pasteboard.clearContents()
                if let oldPasteboard { pasteboard.setString(oldPasteboard, forType: .string) }
            }

            let checkpoint = "The committed checkpoint\n"
            let host = try await fixture.makeHost(text: checkpoint)
            let id = try #require(session.scratchID(for: host.document))
            try await Self.waitForStoredText(checkpoint, id: id)
            let latest = "# Newest Source 🟢\n\n- café\n- 東京\n\nExact Markdown, not a preview.\n"
            Self.setEditor(latest, on: host)
            host.editor.setSelectedRange(NSRange(location: 3, length: 4))
            let selection = host.editor.selectedRange()
            session.failingScratchSaves.insert(id)

            // The real performClose hook, as used by the native window close.
            host.window.performClose(host.window.standardWindowButton(.closeButton))
            #expect(session.scratchID(for: host.document) == id)
            #expect(host.editor.string == latest)
            #expect(host.document.isDocumentEdited)
            #expect(session.closeRecovery(for: host.window) != nil, "the failing save needs recovery for the same exact window")
            try await Self.waitForRecovery(true, in: host.window)
            try await Self.settleEditor(host)
            #expect(host.document.isDocumentEdited, "the delayed binding commit must not clear failed-close dirty state")
            #expect(!session.recentlyClosed.contains { $0.id == id })
            #expect(session.scratchID(for: host.document) == id)

            try Self.pressRecoveryButton("Copy a Copy", in: host.window)
            #expect(pasteboard.string(forType: .string) == latest)
            #expect(pasteboard.data(forType: .string) == latest.data(using: .utf8))
            #expect(pasteboard.data(forType: .html) == nil, "Copy a Copy is local plain text only")
            #expect(host.editor.string == latest)
            #expect(host.editor.selectedRange() == selection)
            #expect(host.document.isDocumentEdited)

            // Copying and normal editing do not dismiss or silently retry recovery.
            Self.setEditor(latest + "Still the live Editor.\n", on: host)
            let finalSource = host.editor.string
            let oldUndo = host.editor.undoManager
            host.editor.undoManager?.undo()
            #expect(host.editor.string != finalSource, "the kept Editor retains working undo history")
            host.editor.undoManager?.redo()
            #expect(host.editor.string == finalSource)
            #expect(host.editor.undoManager === oldUndo)
            Self.setEditor(latest, on: host)
            try await Self.settleEditor(host)

            try Self.pressRecoveryButton("Retry Close", in: host.window)
            #expect(host.window.tabGroup?.windows.contains { $0 === host.window } == true)
            #expect(host.editor.string == latest)

            let survivor = try await fixture.makeHost(text: "An ordinary surviving Scratch\n", in: host.window)
            fixture.select(host)
            session.failingScratchSaves.remove(id)
            try Self.pressRecoveryButton("Retry Close", in: host.window)
            #expect(host.document.windowControllers.isEmpty)
            #expect(session.scratchID(for: host.document) == nil)
            #expect(!host.document.isDocumentEdited)
            #expect((try? session.store.open())?.contains { $0.id == id } == false)
            try await Self.waitForRecentlyClosed(id)

            fixture.select(survivor)
            // Name this fixture's real surviving native host. A background test
            // process cannot rely on NSApp.keyWindow for an otherwise new window.
            try #require(fixture.openSource(latest, in: survivor.window, command: {
                ScratchSession.shared.reopen(id: id, in: survivor.window)
                return true
            }))
            let reopened = try await fixture.waitForSource(latest)
            #expect(reopened.editor.string == latest)
            #expect(reopened.window.tabGroup === survivor.window.tabGroup)
            #expect(reopened.window !== host.window)
            #expect(session.scratchID(for: reopened.document) == id, "the reopened Tab remains registered as a Scratch; its fileURL is intentionally nil")
            #expect(session.closeRecovery(for: reopened.window) == nil, "successful stores need no recovery UI")
            #expect(session.recentlyClosed.first?.id != id)
            #expect((try? session.store.recentlyClosed(limit: .max))?.contains { $0.id == id } == false)
        }
    }

    @Test func failedPerformCloseWithoutCheckpointAndFileCloseAndTabCloseAllKeepSource() async throws {
        try await withHostedDocumentFixture { fixture in
            let session = ScratchSession.shared
            let oldFailures = session.failingScratchSaves
            defer { session.failingScratchSaves = oldFailures }
            let host = try await fixture.makeHost(text: "")
            let id = try #require(session.scratchID(for: host.document))
            #expect((try session.store.open()).contains { $0.id == id } == false)
            let latest = "The first and only Markdown Snapshot\n"
            Self.setEditor(latest, on: host)
            let editor = host.editor
            let undo = editor.undoManager
            session.failingScratchSaves.insert(id)

            host.window.closeDocumentWindow()
            #expect(host.editor.string == latest)
            try await Self.waitForRecovery(true, in: host.window)
            #expect(session.recentlyClosed.contains { $0.id == id } == false)
            #expect((try session.store.open()).contains { $0.id == id } == false)

            let model = try #require(WindowTabModel.attached(to: host.window))
            model.close(ObjectIdentifier(host.window))
            #expect(host.editor.string == latest)
            #expect(host.editor.undoManager === undo)
            #expect(host.editor === editor)
            #expect(host.document.isDocumentEdited)
            #expect(session.scratchID(for: host.document) == id)
            try await Self.waitForRecovery(true, in: host.window)

            session.failingScratchSaves.remove(id)
            host.window.closeDocumentWindow()
            #expect(host.document.windowControllers.isEmpty)
            try await Self.waitForRecentlyClosed(id)
            #expect((try session.store.recentlyClosed(limit: .max)).first?.id == id)
        }
    }

    @Test func anotherScratchClosesWhileFailedRecoveryRemainsAndLastTabRuleIsUnchanged() async throws {
        try await withHostedDocumentFixture { fixture in
            let session = ScratchSession.shared
            let oldFailures = session.failingScratchSaves
            defer { session.failingScratchSaves = oldFailures }
            let first = try await fixture.makeHost(text: "First checkpoint\n")
            let firstID = try #require(session.scratchID(for: first.document))
            let second = try await fixture.makeHost(text: "Second checkpoint\n", in: first.window)
            let secondID = try #require(session.scratchID(for: second.document))
            try await Self.waitForStoredText("First checkpoint\n", id: firstID)
            try await Self.waitForStoredText("Second checkpoint\n", id: secondID)
            let newest = "First has a newer pending Source\n"
            Self.setEditor(newest, on: first)
            session.failingScratchSaves.insert(firstID)

            first.window.closeDocumentWindow()
            try await Self.waitForRecovery(true, in: first.window)
            second.window.closeDocumentWindow()
            #expect(second.document.windowControllers.isEmpty)
            #expect(first.document.windowControllers.isEmpty == false)
            #expect(first.editor.string == newest)
            #expect(session.closeRecovery(for: first.window) != nil)
            try await Self.waitForRecentlyClosed(secondID)
            #expect(!session.recentlyClosed.contains { $0.id == firstID })

            // A single remaining Scratch closes without entering Recently Closed,
            // even with a fault; its successful final write leaves no recovery.
            session.failingScratchSaves.remove(firstID)
            first.window.closeDocumentWindow()
            #expect(first.document.windowControllers.isEmpty)
            #expect(!session.recentlyClosed.contains { $0.id == firstID })
            #expect(session.closeRecovery(for: first.window) == nil)
        }
    }

    @Test func successfulCloseReopensLatestSourceAndEmptyScratchStillLeavesNoRecovery() async throws {
        try await withHostedDocumentFixture { fixture in
            let session = ScratchSession.shared
            let host = try await fixture.makeHost(text: "A checkpoint\n")
            let id = try #require(session.scratchID(for: host.document))
            try await Self.waitForStoredText("A checkpoint\n", id: id)
            let latest = "# Latest success\n\nNot the older checkpoint.\n"
            Self.setEditor(latest, on: host)
            let survivor = try await fixture.makeHost(text: "An ordinary surviving Scratch\n", in: host.window)
            fixture.select(host)

            host.window.performClose(host.window.standardWindowButton(.closeButton))
            #expect(host.document.windowControllers.isEmpty)
            try await Self.waitForRecentlyClosed(id)
            #expect((try? session.store.open())?.contains { $0.id == id } == false)
            #expect(session.closeRecovery(for: host.window) == nil)
            fixture.select(survivor)
            // Name this fixture's real surviving native host. A background test
            // process cannot rely on NSApp.keyWindow for an otherwise new window.
            try #require(fixture.openSource(latest, in: survivor.window, command: {
                ScratchSession.shared.reopen(id: id, in: survivor.window)
                return true
            }))
            let reopened = try await fixture.waitForSource(latest)
            #expect(reopened.editor.string == latest)
            #expect(reopened.window.tabGroup === survivor.window.tabGroup)
            try await Self.waitForRecovery(false, in: reopened.window)

            let empty = try await fixture.makeHost(text: "", in: reopened.window)
            let emptyID = try #require(session.scratchID(for: empty.document))
            empty.window.closeDocumentWindow()
            #expect(empty.document.windowControllers.isEmpty)
            #expect(session.closeRecovery(for: empty.window) == nil)
            #expect(!session.recentlyClosed.contains { $0.id == emptyID })
            #expect(!(try session.store.open()).contains { $0.id == emptyID })
        }
    }


    @Test func refusedSelectedTabCloseCannotClearUnflushedLatestSource() async throws {
        try await withHostedDocumentFixture { fixture in
            let session = ScratchSession.shared
            let oldFailures = session.failingScratchSaves
            defer { session.failingScratchSaves = oldFailures }
            let host = try await fixture.makeHost(text: "Selected tab A\n")
            let survivor = try await fixture.makeHost(text: "Surviving other Scratch\n", in: host.window)
            fixture.select(host)
            let id = try #require(session.scratchID(for: host.document))
            Self.setEditor("Selected tab B, newer than A\n", on: host)
            #expect(session.prepareForClose(window: host.window))
            let tab = try #require(WindowTabModel.attached(to: host.window))

            session.failingScratchSaves.insert(id)
            tab.close(ObjectIdentifier(host.window))

            #expect(host.document.windowControllers.isEmpty == false)
            #expect(host.editor.string == "Selected tab B, newer than A\n")
            #expect(session.closeRecovery(for: host.window) != nil)
            fixture.select(survivor)
            try await Self.waitForRecovery(true, in: host.window)
            session.failingScratchSaves.remove(id)
            fixture.select(host)
            try Self.pressRecoveryButton("Retry Close", in: host.window)
            #expect(host.document.windowControllers.isEmpty)
            #expect(try Data(contentsOf: session.store.root.appendingPathComponent("Closed/\(id.uuidString).md")) == Data("Selected tab B, newer than A\n".utf8))
        }
    }

    @Test func replacementNativeBindingPublishesPreservedBBeforeRetry() async throws {
        try await withHostedDocumentFixture { fixture in
            let session = ScratchSession.shared
            let oldFailures = session.failingScratchSaves
            defer { session.failingScratchSaves = oldFailures }
            let checkpoint = "Preserved binding A\n"
            let latest = "Preserved binding B Cafe\u{0301}\n"
            let host = try await fixture.makeHost(text: checkpoint)
            let id = try #require(session.scratchID(for: host.document))
            _ = try await fixture.makeHost(text: "Survives replacement retry\n", in: host.window)
            try await Self.waitForStoredText(checkpoint, id: id)
            Self.setEditor(latest, on: host)
            session.failingScratchSaves.insert(id)
            host.window.closeDocumentWindow()
            try await Self.waitForRecovery(true, in: host.window)
            let recovery = try #require(session.closeRecovery(for: host.window))
            host.window.orderOut(nil)

            // A vacant real Native host still has the older saved Binding. Its
            // real controller and coordinator must receive failed-close B,
            // not accept that binding replay as a newer user edit.
            let replacement = NativeEditorHarness(text: checkpoint)
            defer { replacement.teardown() }
            let stored = try #require(session.store.open().first { $0.id == id })
            session.attach(scratchID: id, text: checkpoint, createdAt: Date(),
                storedMeta: stored.meta, storedText: stored.text,
                controller: replacement.controller, source: replacement.source,
                window: replacement.hostWindow,
                fileName: nil, suggested: "")
            // This is the existing Native→Scratch association which ContentView
            // performs immediately before its Editor body can be constructed.
            replacement.textView.editorCoordinator?.publishPreservedSource(checkpoint)
            // Same ordinary Native→Session→Source path, now with the installed
            // replacement controller rather than an old detached owner.
            _ = session.noteCommittedEdit(for: replacement.controller, in: replacement.hostWindow, text: checkpoint)
            for _ in 0..<80 where replacement.model.text != latest {
                try await Task.sleep(for: .milliseconds(25))
            }
            #expect(replacement.model.text == latest)
            #expect(replacement.textView.string == latest)
            replacement.textView.insertText("C", replacementRange: NSRange(location: (latest as NSString).length, length: 0))
            for _ in 0..<80 where replacement.model.text == latest {
                try await Task.sleep(for: .milliseconds(25))
            }
            session.failingScratchSaves.remove(id)
            for _ in 0..<80 where replacement.model.text != latest + "C" {
                try await Task.sleep(for: .milliseconds(25))
            }
            #expect(replacement.model.text == latest + "C")
            #expect(replacement.textView.string == latest + "C")
            for _ in 0..<80 {
                let stored = try session.store.open().first(where: { $0.id == id })
                let complete = stored.map { Data($0.text.utf8) == Data((latest + "C").utf8) } == true &&
                    !session.isUnflushed(replacement.hostWindow)
                if complete { break }
                try await Task.sleep(for: .milliseconds(25))
            }
            session.retryClose(recovery)
            #expect(try Data(contentsOf: session.store.root
                .appendingPathComponent("Closed/\(id.uuidString).md")) == Data((latest + "C").utf8))
        }
    }

    @Test func exactCommittedEmptyHostedReopenDoesNotRestoreAnotherActivePair() async throws {
        try await withHostedDocumentFixture { fixture in
            let session = ScratchSession.shared
            let host = try await fixture.makeHost(text: "Exact original hosted Reopen A\n")
            let survivor = try await fixture.makeHost(text: "Host for empty Reopen\n", in: host.window)
            let id = try #require(session.scratchID(for: host.document))
            #expect(session.prepareForClose(window: host.window))
            session.windowWillClose(host.window)
            try await Self.waitForRecentlyClosed(id)
            fixture.select(survivor)
            #expect(fixture.openSource("", in: survivor.window, command: {
                session.reopen(id: id, in: survivor.window)
                return true
            }))
            let reopened = try await fixture.waitForSource("")
            Self.setEditor("Temporary Reopen B\n", on: reopened)
            try await Self.settleEditor(reopened)
            Self.setEditor("", on: reopened)
            session.flush(id: id)
            try await Self.settleEditor(reopened)
            // Disposal is still on the real deferred publication frontier.
            for _ in 0..<80 where session.isUnflushed(reopened.window) {
                try await Task.sleep(for: .milliseconds(25))
            }
            #expect(session.prepareForClose(window: reopened.window))
            session.windowWillClose(reopened.window)
            #expect(try session.store.open().contains { $0.id == id } == false)
            #expect(try session.store.recentlyClosed().contains { $0.id == id } == false)
            #expect(try session.store.hasUnresolvedReopen(id: id) == false)
        }
    }

    private static func setEditor(_ text: String, on host: HostedDocument) {
        host.editor.insertText(
            text,
            replacementRange: NSRange(location: 0, length: (host.editor.string as NSString).length)
        )
    }

    private static func settleEditor(_ host: HostedDocument) async throws {
        for _ in 0..<10 {
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private static func waitForStoredText(_ text: String, id: UUID) async throws {
        for _ in 0..<60 {
            if (try ScratchSession.shared.store.open()).first(where: { $0.id == id })?.text == text { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        Issue.record("the older checkpoint was not stored before close")
        throw CancellationError()
    }

    private static func waitForRecentlyClosed(_ id: UUID) async throws {
        for _ in 0..<60 {
            if ScratchSession.shared.recentlyClosed.contains(where: { $0.id == id }) { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        Issue.record("the successfully stored Scratch did not enter Recently Closed")
        throw CancellationError()
    }

    private static func waitForRecovery(_ visible: Bool, in window: NSWindow) async throws {
        for _ in 0..<60 {
            window.contentView?.layoutSubtreeIfNeeded()
            if let content = window.contentView {
                let found = !DriveExecutor.accessibleElements(identifier: "SkinnyScratchCloseRecovery", in: content).isEmpty
                if found == visible { return }
            }
            try await Task.sleep(for: .milliseconds(30))
        }
        Issue.record("recovery visibility did not become \(visible)")
        throw CancellationError()
    }

    private static func pressRecoveryButton(_ title: String, in window: NSWindow) throws {
        let content = try #require(window.contentView)
        guard let button = DriveExecutor.accessibleButton(named: title, in: content) else {
            Issue.record("missing native recovery control: \(title)")
            throw CancellationError()
        }
        #expect(button.accessibilityPerformPress(), "press the actual \(title) recovery control")
    }
}
}
#endif
