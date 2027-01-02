import CryptoKit
import Foundation
import Testing
@testable import MarkdownCore

struct ScratchStoreTests {
    @Test func roundTripSortsByWindowThenTab() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let (store, _) = try makeStore(now: now)
        let first = UUID()
        let second = UUID()
        let third = UUID()
        try store.save(id: second, text: "second", meta: meta(now, window: 1, tab: 0))
        try store.save(id: third, text: "third", meta: meta(now, window: 0, tab: 1))
        try store.save(id: first, text: "first", meta: meta(now, window: 0, tab: 0))
        let opened = try store.open()
        #expect(opened.map(\.id) == [first, third, second])
        #expect(opened.map(\.text) == ["first", "third", "second"])
        #expect(opened[0].meta == meta(now, window: 0, tab: 0))
    }

    @Test func emptyTextDeletesTheDocument() throws {
        let (store, _) = try makeStore()
        let id = UUID()
        try store.save(id: id, text: "hello", meta: meta(Date(timeIntervalSince1970: 10), window: 0, tab: 0))
        try store.save(id: id, text: "", meta: meta(Date(timeIntervalSince1970: 10), window: 0, tab: 0))
        #expect(try store.open().isEmpty)
    }

    @Test func writesAreAtomicAndStaleTemporaryFilesAreIgnored() throws {
        let (store, root) = try makeStore()
        let id = UUID()
        try store.save(id: id, text: "kept", meta: meta(Date(timeIntervalSince1970: 10), window: 0, tab: 0))
        let stale = root.appendingPathComponent("\(UUID().uuidString).md.tmp")
        try Data("nope".utf8).write(to: stale)
        let names = try FileManager.default.contentsOfDirectory(atPath: root.path)
        #expect(names.allSatisfy { !$0.hasSuffix(".tmp") || $0 == stale.lastPathComponent })
        #expect(!names.contains { $0.hasSuffix(".md.tmp") && $0 != stale.lastPathComponent })
        let opened = try store.open()
        #expect(opened.map(\.text) == ["kept"])
    }

    @Test func closeMovesIntoRecentlyClosedNewestFirst() throws {
        let clock = TestClock(date: Date(timeIntervalSince1970: 1_700_000_000))
        let (store, root) = try makeStore(now: clock.date, clock: { clock.date })
        let older = UUID()
        let newer = UUID()
        try store.save(id: older, text: "# Weekly status — Payments", meta: meta(clock.date, window: 0, tab: 0))
        try store.close(id: older)
        clock.date = clock.date.addingTimeInterval(60)
        try store.save(id: newer, text: "Shipped", meta: meta(clock.date, window: 0, tab: 1))
        try store.close(id: newer)
        #expect(try store.open().isEmpty)
        let closed = root.appendingPathComponent("Closed")
        #expect(FileManager.default.fileExists(atPath: closed.appendingPathComponent("\(older.uuidString).md").path))
        let recent = try store.recentlyClosed(limit: 20)
        #expect(recent.map(\.id) == [newer, older])
        #expect(recent.map(\.title) == ["Shipped", "Weekly status — Payments"])
        #expect(recent[0].closedAt == clock.date)
        let limited = try store.recentlyClosed(limit: 1)
        #expect(limited.map(\.id) == [newer])
    }

    @Test func closeOfEmptyOrMissingIsANoOp() throws {
        let (store, _) = try makeStore()
        try store.close(id: UUID())
        let empty = UUID()
        try store.save(id: empty, text: "", meta: meta(Date(timeIntervalSince1970: 10), window: 0, tab: 0))
        try store.close(id: empty)
        #expect(try store.recentlyClosed().isEmpty)
    }

    @Test func newerCheckpointCanFinishAfterTheOriginalMarkdownCommit() throws {
        let id = UUID()
        let (store, root) = try makeStore()
        let createdAt = Date(timeIntervalSince1970: 10)
        try store.save(id: id, text: "Original", meta: meta(createdAt, window: 0, tab: 0))
        try store.close(id: id)
        let staged = try store.reopen(id: id)
        let closedMarkdown = root.appendingPathComponent("Closed/\(id.uuidString).md")
        let reached = TestFlag()
        let interrupted = ScratchStore(root: root, now: Date.init) { source, destination in
            try moveReplacing(source: source, destination: destination)
            if source == closedMarkdown { reached.value = true; throw CocoaError(.fileWriteUnknown) }
        }
        #expect(throws: CocoaError(.fileWriteUnknown)) {
            try interrupted.finishReopen(id: id, text: staged.text, committedMeta: staged.meta)
        }
        #expect(reached.value, "The original Markdown committed before the interruption")
        var newerMeta = staged.meta
        newerMeta.updatedAt = Date(timeIntervalSince1970: 100)
        newerMeta.windowIndex = 3
        newerMeta.tabIndex = 4
        try store.save(id: id, text: "Newer durable Source", meta: newerMeta)
        let active = try #require(ScratchStore(root: root).open().first)
        #expect(active.meta.createdAt == createdAt)
        #expect(active.reopening)
        #expect(active.meta.reopeningToken == staged.meta.reopeningToken)
        try store.finishReopen(id: id, text: active.text, committedMeta: active.meta)
        let finished = try #require(store.open().first)
        #expect(finished.text == "Newer durable Source")
        #expect(!finished.reopening)
        #expect(finished.meta.windowIndex == 3 && finished.meta.tabIndex == 4)
        #expect(try store.recentlyClosed().isEmpty)
    }

    @Test func reopenFinalizerRejectsMissingOrWrongTokensAfterMarkdownCommit() throws {
        let id = UUID()
        let (store, root) = try makeStore()
        try store.save(id: id, text: "Original", meta: meta(Date(), window: 0, tab: 0))
        try store.close(id: id)
        let staged = try store.reopen(id: id)
        let closedMarkdown = root.appendingPathComponent("Closed/\(id.uuidString).md")
        let reached = TestFlag()
        let interrupted = ScratchStore(root: root, now: Date.init) { source, destination in
            try moveReplacing(source: source, destination: destination)
            if source == closedMarkdown { reached.value = true; throw CocoaError(.fileWriteUnknown) }
        }
        #expect(throws: CocoaError(.fileWriteUnknown)) {
            try interrupted.finishReopen(id: id, text: staged.text, committedMeta: staged.meta)
        }
        #expect(reached.value, "The original Markdown committed before the interruption")
        var newerMeta = staged.meta
        newerMeta.updatedAt = Date(timeIntervalSince1970: 100)
        newerMeta.windowIndex = 3
        newerMeta.tabIndex = 4
        try store.save(id: id, text: "Newer durable Source", meta: newerMeta)
        let active = try #require(ScratchStore(root: root).open().first)
        #expect(active.meta.createdAt == staged.meta.createdAt)
        #expect(active.reopening)
        #expect(active.meta.reopeningToken == staged.meta.reopeningToken)
        var missing = active.meta
        missing.reopeningToken = nil
        #expect(throws: ScratchStoreError.staleWrite) {
            try store.finishReopen(id: id, text: active.text, committedMeta: missing)
        }
        var wrong = active.meta
        wrong.reopeningToken = UUID()
        #expect(throws: ScratchStoreError.staleWrite) {
            try store.finishReopen(id: id, text: active.text, committedMeta: wrong)
        }
        try store.finishReopen(id: id, text: active.text, committedMeta: active.meta)
        #expect(try store.open().first?.text == "Newer durable Source")
        #expect(try store.open().first?.reopening == false)
    }

    @Test func corruptReopenProvenancePreventsClosedPurge() throws {
        let old = Date(timeIntervalSince1970: 10)
        let (store, root) = try makeStore(now: old)
        let id = UUID()
        try store.save(id: id, text: "Old but not authorized for deletion", meta: meta(old, window: 0, tab: 0))
        try store.close(id: id)
        let provenance = root.appendingPathComponent("Closed/\(id.uuidString).json.reopening")
        try Data("unreadable provenance".utf8).write(to: provenance)
        let purging = ScratchStore(root: root) { old.addingTimeInterval(40 * 24 * 60 * 60) }
        try purging.purgeClosed()
        #expect(try purging.recentlyClosed().map(\.id) == [id])
        #expect(try Data(contentsOf: provenance) == Data("unreadable provenance".utf8))
    }

    @Test func reopenClearsAnIncompleteAcceptedArchive() throws {
        let id = UUID()
        let (store, root) = try makeStore()
        try store.save(id: id, text: "Still an accepted close", meta: meta(Date(), window: 0, tab: 0))
        try store.close(id: id)
        let sidecar = root.appendingPathComponent("Closed/\(id.uuidString).json")
        var pending = try JSONDecoder.scratch.decode(ScratchMeta.self, from: Data(contentsOf: sidecar))
        pending.archivePending = true
        try JSONEncoder.scratch.encode(pending).write(to: sidecar)
        let reopened = try store.reopen(id: id)
        #expect(reopened.meta.archivePending == nil)
        #expect(reopened.meta.reopeningToken != nil)
        #expect(throws: ScratchStoreError.staleWrite) {
            try store.recoverAcceptedArchive(id: id)
        }
        #expect(try store.open().map(\.text) == ["Still an accepted close"])
    }

    @Test func emptyReopenCheckpointCanFinishFromANewStore() throws {
        let id = UUID()
        let (store, root) = try makeStore()
        try store.save(id: id, text: "Original empty Reopen Source", meta: meta(Date(timeIntervalSince1970: 10), window: 2, tab: 3))
        try store.close(id: id)
        let staged = try store.reopen(id: id)
        try store.save(id: id, text: "", meta: staged.meta)

        // Restoration must discover the empty transaction itself, not rely on
        // metadata retained by the test or by the old in-memory Session.
        let recoveredStore = ScratchStore(root: root)
        let recovered = try #require(recoveredStore.open().first)
        #expect(recovered.text.isEmpty)
        #expect(recovered.reopening)
        #expect(recovered.meta.reopeningToken == staged.meta.reopeningToken)
        #expect(recovered.meta.windowIndex == 2 && recovered.meta.tabIndex == 3)
        try recoveredStore.finishReopen(id: id, text: recovered.text, committedMeta: recovered.meta)
        #expect(try recoveredStore.open().isEmpty)
        #expect(try recoveredStore.recentlyClosed().isEmpty)
    }

    @Test func reopenMovesTheFileBackAndASecondReopenThrows() throws {
        let (store, root) = try makeStore()
        let id = UUID()
        try store.save(id: id, text: "back", meta: meta(Date(timeIntervalSince1970: 10), window: 2, tab: 3))
        try store.close(id: id)
        let restored = try store.reopen(id: id)
        #expect(restored.text == "back")
        #expect(restored.meta.closedAt == nil)
        #expect(restored.meta.windowIndex == 2)
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("\(id.uuidString).json").path))
        try store.finishReopen(id: id, text: restored.text, committedMeta: restored.meta)
        #expect(try store.recentlyClosed().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("Closed/\(id.uuidString).md").path))
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("\(id.uuidString).json").path))
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("\(id.uuidString).md").path))
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("\(id.uuidString).md").path))
        #expect(throws: ScratchStoreError.notFound) {
            try store.reopen(id: id)
        }
    }

    @Test func interruptedReopenKeepsRecentlyClosedReadableUntilRetry() throws {
        let (stagedStore, root) = try makeStore()
        let text = "# Keep this original\nBody\n"
        let original = meta(Date(timeIntervalSince1970: 10), window: 2, tab: 3)
        let id = UUID()
        try stagedStore.save(id: id, text: text, meta: original)
        try stagedStore.close(id: id)
        let closed = root.appendingPathComponent("Closed", isDirectory: true)
        let originalClosedSidecar = try Data(contentsOf: closed.appendingPathComponent("\(id.uuidString).json"))
        let blockedTemporarySidecar = root.appendingPathComponent("\(id.uuidString).json.tmp", isDirectory: true)
        try FileManager.default.createDirectory(at: blockedTemporarySidecar, withIntermediateDirectories: true)
        try Data("occupant".utf8).write(to: blockedTemporarySidecar.appendingPathComponent("occupant"))
        defer { _ = try? FileManager.default.removeItem(at: blockedTemporarySidecar) }

        #expect(throws: CocoaError.self) { try stagedStore.reopen(id: id) }
        #expect(try stagedStore.open().isEmpty)
        #expect(try String(contentsOf: closed.appendingPathComponent("\(id.uuidString).md"), encoding: .utf8) == text)
        #expect(try Data(contentsOf: closed.appendingPathComponent("\(id.uuidString).json")) == originalClosedSidecar)
        #expect(try stagedStore.recentlyClosed().map(\.id) == [id])

        try FileManager.default.removeItem(at: blockedTemporarySidecar)
        let failures = MoveFailures()
        let store = ScratchStore(root: root, now: Date.init) { source, destination in
            if source == closed.appendingPathComponent("\(id.uuidString).md"),
               failures.consumeFailure() {
                throw CocoaError(.fileWriteUnknown)
            }
            if FileManager.default.fileExists(atPath: destination.path) {
                _ = try FileManager.default.replaceItemAt(destination, withItemAt: source)
            } else {
                try FileManager.default.moveItem(at: source, to: destination)
            }
        }
        // The interrupted half-staged Reopen resumes its durable token.
        let restored = try store.reopen(id: id)
        #expect(restored.text == text)
        #expect(restored.meta.windowIndex == 2)
        #expect(restored.meta.tabIndex == 3)
        #expect(restored.meta.createdAt == original.createdAt)
        #expect(restored.meta.closedAt == nil)
        #expect(try store.recentlyClosed().map(\.id) == [id])

        #expect(throws: CocoaError(.fileWriteUnknown)) {
            try store.finishReopen(id: id, text: text, committedMeta: restored.meta)
        }
        #expect(try store.open().map(\.text) == [text])
        #expect(try store.open().first?.meta.createdAt == original.createdAt)
        #expect(try store.recentlyClosed().map(\.id) == [id])
        #expect(try Data(contentsOf: closed.appendingPathComponent("\(id.uuidString).json")) == originalClosedSidecar)
        #expect(try store.open().first?.reopening == true)

        // A new store models interrupted relaunch using only the persisted pair.
        let relaunched = ScratchStore(root: root)
        #expect(try relaunched.open().map(\.text) == [text])
        try relaunched.finishReopen(id: id, text: text, committedMeta: restored.meta)
        #expect(try relaunched.open().first?.reopening == false)
        #expect(try relaunched.recentlyClosed().isEmpty)
    }

    @Test func blockedMarkdownBeforeCommitSidecarRetainsClosedBytesAndCanFinishAfterRelaunch() throws {
        let id = UUID()
        let text = "# Preserve the original Reopen Source\nBody\n"
        let (store, root) = try makeStore()
        try store.save(id: id, text: text, meta: meta(Date(timeIntervalSince1970: 10), window: 2, tab: 3))
        try store.close(id: id)
        let closed = root.appendingPathComponent("Closed", isDirectory: true)
        let originalSidecar = try Data(contentsOf: closed.appendingPathComponent("\(id.uuidString).json"))
        let restored = try store.reopen(id: id)
        let interrupted = ScratchStore(root: root, now: Date.init) { source, destination in
            if source == closed.appendingPathComponent("\(id.uuidString).md") {
                throw CocoaError(.fileWriteUnknown)
            }
            try moveReplacing(source: source, destination: destination)
        }

        #expect(throws: CocoaError(.fileWriteUnknown)) {
            try interrupted.finishReopen(id: id, text: text, committedMeta: restored.meta)
        }
        #expect(try String(contentsOf: closed.appendingPathComponent("\(id.uuidString).md"), encoding: .utf8) == text)
        #expect(try Data(contentsOf: closed.appendingPathComponent("\(id.uuidString).json")) == originalSidecar)
        let opened = try interrupted.open()
        let active = try #require(opened.first)
        #expect(active.text == text)
        #expect(active.reopening)
        #expect(active.meta.createdAt == restored.meta.createdAt)
        #expect(try interrupted.recentlyClosed().map(\.id) == [id])

        // Relaunch finishes using the durable recovery identity, not in-memory state.
        let relaunched = ScratchStore(root: root)
        try relaunched.finishReopen(id: id, text: text, committedMeta: active.meta)
        #expect(try relaunched.open().first?.reopening == false)
        #expect(try relaunched.open().first?.text == text)
        #expect(try relaunched.recentlyClosed().isEmpty)
    }

    @Test func blockedMarkdownCommitRetainsClosedBytesUntilTheSameTokenRetries() throws {
        let id = UUID()
        let text = "Reopen must finish only after the Markdown commit"
        let (store, root) = try makeStore()
        try store.save(id: id, text: text, meta: meta(Date(timeIntervalSince1970: 10), window: 1, tab: 0))
        try store.close(id: id)
        let closed = root.appendingPathComponent("Closed", isDirectory: true)
        let originalSidecar = try Data(contentsOf: closed.appendingPathComponent("\(id.uuidString).json"))
        let restored = try store.reopen(id: id)
        let obstructed = root.appendingPathComponent("invalid-interruption", isDirectory: true)
        let committed = root.appendingPathComponent("\(id.uuidString).reopened")
        try FileManager.default.createDirectory(at: obstructed, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: obstructed, to: committed)
        try Data("occupant".utf8).write(to: committed.appendingPathComponent("occupant"))

        // Directory obstruction is a real failed Markdown destination on the filesystem.
        // The move seam pins that fault across Foundation's platform behavior.
        let interrupted = ScratchStore(root: root, now: Date.init) { source, destination in
            if source == closed.appendingPathComponent("\(id.uuidString).md") {
                throw CocoaError(.fileWriteUnknown)
            }
            try moveReplacing(source: source, destination: destination)
        }

        #expect(throws: CocoaError(.fileWriteUnknown)) {
            try interrupted.finishReopen(id: id, text: text, committedMeta: restored.meta)
        }
        #expect(try String(contentsOf: closed.appendingPathComponent("\(id.uuidString).md"), encoding: .utf8) == text)
        #expect(try Data(contentsOf: closed.appendingPathComponent("\(id.uuidString).json")) == originalSidecar)
        #expect(try interrupted.open().first?.reopening == true)
        #expect(try interrupted.recentlyClosed().map(\.id) == [id])

        try FileManager.default.removeItem(at: committed)
        try store.finishReopen(id: id, text: text, committedMeta: restored.meta)
        #expect(try store.open().first?.reopening == false)
        #expect(try store.recentlyClosed().isEmpty)
    }

    @Test func interruptionAfterMarkdownCommitCompletesFromItsOwnedCommittedCopy() throws {
        let id = UUID()
        let text = "Survives after the closed Markdown has committed"
        let (store, root) = try makeStore()
        try store.save(id: id, text: text, meta: meta(Date(timeIntervalSince1970: 10), window: 2, tab: 0))
        try store.close(id: id)
        let closed = root.appendingPathComponent("Closed", isDirectory: true)
        let closedMarkdown = closed.appendingPathComponent("\(id.uuidString).md")
        let committedMarkdown = root.appendingPathComponent("\(id.uuidString).reopened")
        let restored = try store.reopen(id: id)
        let interrupted = ScratchStore(root: root, now: Date.init) { source, destination in
            try moveReplacing(source: source, destination: destination)
            if source == closedMarkdown {
                // The commit has happened; simulate interruption before cleanup.
                throw CocoaError(.fileWriteUnknown)
            }
        }
        #expect(throws: CocoaError(.fileWriteUnknown)) {
            try interrupted.finishReopen(id: id, text: text, committedMeta: restored.meta)
        }
        #expect(!FileManager.default.fileExists(atPath: closedMarkdown.path))
        #expect(try String(contentsOf: committedMarkdown, encoding: .utf8) == text)
        let open = try relaunchedDocument(in: root, id: id)
        let active = try #require(open)
        #expect(active.text == text)
        #expect(active.reopening)

        // Exact Source and durable reopening token, not disk-path existence alone.
        #expect(throws: ScratchStoreError.staleWrite) {
            try interrupted.finishReopen(id: id, text: text + " edited", committedMeta: active.meta)
        }
        let relaunched = ScratchStore(root: root)
        try relaunched.finishReopen(id: id, text: text, committedMeta: active.meta)
        #expect(try relaunched.open().first?.reopening == false)
        #expect(try relaunched.open().first?.text == text)
        #expect(!FileManager.default.fileExists(atPath: committedMarkdown.path))
    }

    @Test func interruptionAtEachRealCommitBoundaryResumesWithOriginalIdentity() throws {
        for boundary in ["Markdown", "Active"] {
            let id = UUID()
            let text = "The exact Source across commit stages"
            let (store, root) = try makeStore()
            try store.save(id: id, text: text, meta: meta(Date(timeIntervalSince1970: 10), window: 2, tab: 1))
            try store.close(id: id)
            let closed = root.appendingPathComponent("Closed", isDirectory: true)
            let closedMarkdown = closed.appendingPathComponent("\(id.uuidString).md")
            let committedMarkdown = root.appendingPathComponent("\(id.uuidString).reopened")
            let activeSidecar = root.appendingPathComponent("\(id.uuidString).json")
            let restored = try store.reopen(id: id)
            let reachedCommit = TestFlag()
            let interrupted: ScratchStore
            if boundary == "Markdown" {
                interrupted = ScratchStore(root: root, now: Date.init, move: { source, destination in
                    try moveReplacing(source: source, destination: destination)
                    guard source == closedMarkdown && destination == committedMarkdown else { return }
                    reachedCommit.value = true
                    throw CocoaError(.fileWriteUnknown)
                })
            } else {
                interrupted = ScratchStore(root: root)
                interrupted.atomicWriteHook = { data, url in
                    let decoded = try? JSONDecoder.scratch.decode(ScratchMeta.self, from: data)
                    guard url == activeSidecar && decoded?.reopeningToken == nil && decoded != nil else {
                        try data.write(to: url, options: .atomic)
                        return
                    }
                    let temporary = url.appendingPathExtension("tmp")
                    try data.write(to: temporary, options: .atomic)
                    try moveReplacing(source: temporary, destination: url)
                    reachedCommit.value = true
                    throw CocoaError(.fileWriteUnknown)
                }
            }
            do {
                try interrupted.finishReopen(id: id, text: text, committedMeta: restored.meta)
                Issue.record("Expected an interruption after the named commit")
            } catch {
                // Foundation may report replacement-move uncertainty after
                // publishing the exact target bytes; the assertion below
                // refuses any fixture whose named write was never committed.
            }
            #expect(reachedCommit.value, "Reached the actual \(boundary) commit")
            #expect(try Data(contentsOf: committedMarkdown) == Data(text.utf8))
            #expect(!FileManager.default.fileExists(atPath: closedMarkdown.path))
            if boundary == "Active" {
                let final = try JSONDecoder.scratch.decode(ScratchMeta.self, from: Data(contentsOf: activeSidecar))
                #expect(final.reopeningToken == nil && final.closedAt == nil)
            }
            let journalURL = closed.appendingPathComponent("\(id.uuidString).json.reopening")
            let journal = try JSONDecoder().decode(RecoveryJournalProbe.self, from: Data(contentsOf: journalURL))
            #expect(journal.activeFinalSidecarCommitted == false,
                    "The injected interruption precedes the post-Active-commit journal write")
            #expect(journal.finalSource == Data(text.utf8))
            #expect(FileManager.default.fileExists(atPath: journalURL.path))

            let recovered = try #require(ScratchStore(root: root).open().first)
            #expect(recovered.text == text && recovered.reopening)
            #expect(recovered.meta.reopeningToken == restored.meta.reopeningToken)
            let relaunched = ScratchStore(root: root)
            try relaunched.finishReopen(id: id, text: text, committedMeta: recovered.meta)
            #expect(try relaunched.open().first?.reopening == false)
            #expect(try relaunched.open().first?.text == text)
            #expect(!FileManager.default.fileExists(atPath: journalURL.path))
            #expect(!FileManager.default.fileExists(atPath: committedMarkdown.path))
        }
    }

    @Test(arguments: [false, true]) func initialReopenCheckpointKeepsOriginalSidecarWithoutClosedMarkdown(retainOriginalSidecar: Bool) throws {
        let id = UUID()
        let text = "Original closed Source"
        let (store, root) = try makeStore()
        try store.save(id: id, text: text, meta: meta(Date(timeIntervalSince1970: 10), window: 2, tab: 0))
        try store.close(id: id)
        let closed = root.appendingPathComponent("Closed", isDirectory: true)
        let closedSidecar = closed.appendingPathComponent("\(id.uuidString).json")
        let originalSidecar = try Data(contentsOf: closedSidecar)
        let activeSidecar = root.appendingPathComponent("\(id.uuidString).json")
        let reached = TestFlag()
        let interrupted = ScratchStore(root: root)
        interrupted.atomicWriteHook = { data, url in
            let decoded = try? JSONDecoder.scratch.decode(ScratchMeta.self, from: data)
            if url == activeSidecar, decoded?.reopeningToken != nil, decoded != nil {
                let temporary = url.appendingPathExtension("tmp")
                try data.write(to: temporary, options: .atomic)
                try moveReplacing(source: temporary, destination: url)
                reached.value = true
                try FileManager.default.removeItem(at: closed.appendingPathComponent("\(id.uuidString).md"))
                throw CocoaError(.fileWriteUnknown)
            }
            try data.write(to: url, options: .atomic)
        }
        #expect(throws: CocoaError(.fileWriteUnknown)) { _ = try interrupted.reopen(id: id) }
        #expect(reached.value)
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("\(id.uuidString).md").path))

        let retainedActive = try Data(contentsOf: activeSidecar)
        #expect(try Data(contentsOf: closedSidecar) == originalSidecar)
        let journal = closed.appendingPathComponent("\(id.uuidString).json.reopening")
        let journalData = try Data(contentsOf: journal)
        #expect(try Data(contentsOf: journal) == journalData)
        if !retainOriginalSidecar {
            try FileManager.default.removeItem(at: closedSidecar)
            let rejected = ScratchStore(root: root)
            #expect(throws: ScratchStoreError.staleWrite) { _ = try rejected.reopen(id: id) }
            let proposed = try JSONDecoder.scratch.decode(ScratchMeta.self, from: retainedActive)
            #expect(throws: ScratchStoreError.staleWrite) {
                try rejected.finishReopen(id: id, text: text, committedMeta: proposed)
            }
            #expect(try Data(contentsOf: activeSidecar) == retainedActive)
            #expect(try Data(contentsOf: journal) == journalData)
            return
        }
        let resumed = ScratchStore(root: root)
        let restored = try resumed.reopen(id: id)
        #expect(restored.text == text)
        try resumed.finishReopen(id: id, text: text, committedMeta: restored.meta)
        #expect(!FileManager.default.fileExists(atPath: closedSidecar.path))
        #expect(try Data(contentsOf: activeSidecar) != retainedActive)
        #expect(try resumed.open().map(\.text) == [text])
        #expect(try resumed.open().first?.meta.createdAt == Date(timeIntervalSince1970: 10))
        #expect(try resumed.open().first?.reopening == false)
    }

    @Test func newerCheckpointRetainsItsRecoveryIdentityUntilFinalization() throws {
        let id = UUID()
        let (store, root) = try makeStore()
        let initial = Date(timeIntervalSince1970: 10)
        try store.save(id: id, text: "Original closed Source", meta: meta(initial, window: 1, tab: 1))
        try store.close(id: id)
        let reopened = try store.reopen(id: id)
        let recoveryFile = root.appendingPathComponent("Closed/\(id.uuidString).json.reopening")
        #expect(FileManager.default.fileExists(atPath: recoveryFile.path))
        let closedSidecar = root.appendingPathComponent("Closed/\(id.uuidString).json")
        let firstCommit = TestFlag()
        let writer = ScratchStore(root: root, now: Date.init,
            move: moveReplacing, cleanup: { url in
                if url == closedSidecar {
                    try FileManager.default.removeItem(at: url)
                    firstCommit.value = true
                    throw CocoaError(.fileWriteUnknown)
                }
                try FileManager.default.removeItem(at: url)
            })
        #expect(throws: CocoaError(.fileWriteUnknown)) {
            try writer.finishReopen(id: id, text: reopened.text, committedMeta: reopened.meta)
        }
        #expect(firstCommit.value, "Closed witness was actually removed")
        #expect(!FileManager.default.fileExists(atPath: closedSidecar.path))
        let afterCleanup = try #require(ScratchStore(root: root).open().first)
        #expect(afterCleanup.reopening)
        #expect(afterCleanup.meta.reopeningToken == reopened.meta.reopeningToken)
        let newer = Date(timeIntervalSince1970: 100)
        var newerCheckpoint = reopened.meta
        newerCheckpoint.updatedAt = newer
        newerCheckpoint.windowIndex = 3
        newerCheckpoint.tabIndex = 4
        try writer.save(id: id, text: "Newer persisted Source", meta: newerCheckpoint)
        #expect(FileManager.default.fileExists(atPath: recoveryFile.path), "Cleanup must retain recovery for the interrupted finalization")
        let activeSidecar = root.appendingPathComponent("\(id.uuidString).json")
        let secondCommit = TestFlag()
        let interrupted = ScratchStore(root: root)
        interrupted.atomicWriteHook = { data, url in
            let final = (try? JSONDecoder.scratch.decode(ScratchMeta.self, from: data))?.reopeningToken == nil
            if url == activeSidecar, final {
                let temporary = url.appendingPathExtension("tmp")
                try data.write(to: temporary)
                try moveReplacing(source: temporary, destination: url)
                secondCommit.value = true
                throw CocoaError(.fileWriteUnknown)
            }
            try data.write(to: url, options: .atomic)
        }
        #expect(throws: CocoaError(.fileWriteUnknown)) {
            let durable = try #require(writer.open().first(where: { $0.id == id }))
        try interrupted.finishReopen(id: id, text: durable.text, committedMeta: durable.meta)
        }
        #expect(secondCommit.value)
        let activeFinal = try Data(contentsOf: activeSidecar)
        #expect(!FileManager.default.fileExists(atPath: closedSidecar.path),
                "Active committed before its redundant Closed witness")
        #expect(try JSONDecoder.scratch.decode(ScratchMeta.self, from: activeFinal).reopeningToken == nil)
        #expect(try JSONDecoder.scratch.decode(ScratchMeta.self, from: activeFinal).updatedAt == newer)
        #expect(try Data(contentsOf: root.appendingPathComponent("\(id.uuidString).reopened")) == Data("Original closed Source".utf8),
                "The held original remains byte-identical until final settlement")
        let recovered = try #require(ScratchStore(root: root).open().first)
        #expect(recovered.text == "Newer persisted Source")
        #expect(recovered.meta.updatedAt == newer)
        #expect(recovered.meta.windowIndex == 3 && recovered.meta.tabIndex == 4)
        #expect(recovered.reopening)
        #expect(recovered.meta.reopeningToken == reopened.meta.reopeningToken)
        let resumed = ScratchStore(root: root)
        try resumed.finishReopen(id: id, text: recovered.text, committedMeta: recovered.meta)
        #expect(try resumed.open().first?.text == "Newer persisted Source")
        #expect(try resumed.open().first?.reopening == false)
    }

    @Test func newerSaveAdvancesCommittedFinalWithoutStrippingItsToken() throws {
        let id = UUID()
        let (store, root) = try makeStore()
        try store.save(id: id, text: "Original", meta: meta(Date(timeIntervalSince1970: 10), window: 1, tab: 2))
        try store.close(id: id)
        let staged = try store.reopen(id: id)
        var newer = staged.meta
        newer.updatedAt = Date(timeIntervalSince1970: 100)
        newer.windowIndex = 3
        newer.tabIndex = 4
        try store.save(id: id, text: "Newer durable checkpoint", meta: newer)
        let durable = try #require(store.open().first(where: { $0.id == id }))
        #expect(durable.text == "Newer durable checkpoint")
        let activeSidecar = root.appendingPathComponent("\(id.uuidString).json")
        let reached = TestFlag()
        let interrupted = ScratchStore(root: root)
        interrupted.atomicWriteHook = { data, url in
            let decoded = try? JSONDecoder.scratch.decode(ScratchMeta.self, from: data)
            if url == activeSidecar, decoded != nil, decoded?.reopeningToken == nil {
                let temporary = url.appendingPathExtension("tmp")
                try data.write(to: temporary, options: .atomic)
                try moveReplacing(source: temporary, destination: activeSidecar)
                reached.value = true
                throw CocoaError(.fileWriteUnknown)
            }
            try data.write(to: url, options: .atomic)
        }
        #expect(throws: CocoaError(.fileWriteUnknown)) {
            try interrupted.finishReopen(id: id, text: durable.text, committedMeta: durable.meta)
        }
        #expect(reached.value, "The nil-token Active Sidecar committed before the interruption")
        let activeAfterInterruption = try #require(ScratchStore(root: root).open().first)
        #expect(activeAfterInterruption.meta.reopeningToken == staged.meta.reopeningToken)
        #expect(activeAfterInterruption.reopening)
        #expect(activeAfterInterruption.text == "Newer durable checkpoint")
        #expect(activeAfterInterruption.meta.windowIndex == 3 && activeAfterInterruption.meta.tabIndex == 4)

        let relaunched = ScratchStore(root: root)
        var next = activeAfterInterruption.meta
        next.updatedAt = Date(timeIntervalSince1970: 200)
        next.windowIndex = 5
        next.tabIndex = 6
        try relaunched.save(id: id, text: "After the interruption", meta: next)
        let owned = try #require(relaunched.open().first)
        #expect(owned.reopening)
        #expect(owned.meta.reopeningToken == staged.meta.reopeningToken)
        try relaunched.finishReopen(id: id, text: "After the interruption", committedMeta: owned.meta)
        let finished = try #require(relaunched.open().first)
        #expect(!finished.reopening)
        #expect(finished.meta.reopeningToken == nil)
        #expect(finished.meta.windowIndex == 5 && finished.meta.tabIndex == 6)
        #expect(finished.text == "After the interruption")
    }

    @Test func ordinarySaveAfterCommittedFinalCannotStripRecoveredToken() throws {
        let id = UUID()
        let (store, root) = try makeStore()
        try store.save(id: id, text: "Exact Source", meta: meta(Date(timeIntervalSince1970: 10), window: 0, tab: 0))
        try store.close(id: id)
        let staged = try store.reopen(id: id)
        let activeSidecar = root.appendingPathComponent("\(id.uuidString).json")
        let reached = TestFlag()
        let interrupted = ScratchStore(root: root)
        interrupted.atomicWriteHook = { data, url in
            let decoded = try? JSONDecoder.scratch.decode(ScratchMeta.self, from: data)
            let isFinal = decoded?.reopeningToken == nil && decoded != nil
            if url == activeSidecar, isFinal {
                let commitProof = activeSidecar.appendingPathExtension("tmp")
                try data.write(to: commitProof)
                try moveReplacing(source: commitProof, destination: activeSidecar)
                reached.value = true
                throw CocoaError(.fileWriteUnknown)
            }
            try data.write(to: url, options: .atomic)
        }
        #expect(throws: CocoaError(.fileWriteUnknown)) {
            try interrupted.finishReopen(id: id, text: staged.text, committedMeta: staged.meta)
        }
        #expect(reached.value, "The nil-token Active Sidecar really committed")
        #expect(try JSONDecoder.scratch.decode(ScratchMeta.self, from: Data(contentsOf: activeSidecar)).reopeningToken == nil)
        let relaunched = ScratchStore(root: root)
        let recovered = try #require(relaunched.open().first)
        #expect(recovered.reopening)
        #expect(recovered.meta.reopeningToken == staged.meta.reopeningToken)
        var newer = recovered.meta
        newer.updatedAt = Date(timeIntervalSince1970: 200)
        newer.windowIndex = 5
        try relaunched.save(id: id, text: "Newer live edit", meta: newer)
        let retained = try #require(relaunched.open().first)
        #expect(retained.reopening)
        #expect(retained.meta.reopeningToken == staged.meta.reopeningToken)
        try relaunched.finishReopen(id: id, text: retained.text, committedMeta: retained.meta)
        #expect(try relaunched.open().first?.reopening == false)
        // Mismatched previous commit Sidecars are not ownership. Relaunching
        // again must not invent a reopening token and veto ordinary close.
        try ScratchStore(root: root).close(id: id)
        #expect(try ScratchStore(root: root).open().isEmpty)
    }

    @Test func uncommittedNilTokenReplacementCannotAuthorizeReopenCompletion() throws {
        let id = UUID()
        let (store, root) = try makeStore()
        try store.save(id: id, text: "Preserved Closed Source", meta: meta(Date(timeIntervalSince1970: 10), window: 0, tab: 0))
        try store.close(id: id)
        let staged = try store.reopen(id: id)
        var uncommitted = staged.meta
        uncommitted.reopeningToken = nil
        let activeSidecar = root.appendingPathComponent("\(id.uuidString).json")
        try JSONEncoder.scratch.encode(uncommitted).write(to: activeSidecar)
        #expect(throws: ScratchStoreError.staleWrite) {
            try store.finishReopen(id: id, text: staged.text, committedMeta: uncommitted)
        }
        var originalCallerWithNilToken = staged.meta
        originalCallerWithNilToken.reopeningToken = nil
        #expect(throws: ScratchStoreError.staleWrite) {
            try store.finishReopen(id: id, text: staged.text, committedMeta: originalCallerWithNilToken)
        }
        // No durable active-final commit has happened yet; even reattaching
        // the original caller token cannot bless this unmarked nil-token file.
        #expect(throws: ScratchStoreError.staleWrite) {
            try store.finishReopen(id: id, text: staged.text, committedMeta: staged.meta)
        }
        #expect(throws: ScratchStoreError.staleWrite) { _ = try store.reopen(id: id) }
        #expect(throws: ScratchStoreError.staleWrite) { _ = try store.reopen(id: id) }
    }

    @Test func unresolvedReopenVetoesRawArchiveInsteadOfDeletingOriginals() throws {
        let id = UUID()
        let (store, root) = try makeStore()
        try store.save(id: id, text: "Kept original", meta: meta(Date(timeIntervalSince1970: 10), window: 0, tab: 0))
        try store.close(id: id)
        _ = try store.reopen(id: id)
        let closed = root.appendingPathComponent("Closed/\(id.uuidString).md")
        let checkpoint = root.appendingPathComponent("Closed/\(id.uuidString).json.reopening")
        let original = try Data(contentsOf: closed)
        #expect(throws: ScratchStoreError.staleWrite) { try store.close(id: id) }
        #expect(try Data(contentsOf: closed) == original)
        #expect(FileManager.default.fileExists(atPath: checkpoint.path))
        #expect(try ScratchStore(root: root).recentlyClosed().map(\.id) == [id])
    }

    @Test func unreadableReopenRecordIsNotDiscardedByRestore() throws {
        let (store, root) = try makeStore()
        let id = UUID()
        try store.save(id: id, text: "Preserve both copies", meta: meta(Date(), window: 1, tab: 2))
        try store.close(id: id)
        _ = try store.reopen(id: id)
        let transaction = root.appendingPathComponent("Closed/\(id.uuidString).json.reopening")
        let before = try Data(contentsOf: root.appendingPathComponent("Closed/\(id.uuidString).md"))
        try Data("not a transaction".utf8).write(to: transaction)
        let restored = try #require(ScratchStore(root: root).open().first)
        #expect(restored.text == "Preserve both copies")
        #expect(FileManager.default.fileExists(atPath: transaction.path), "Unreadable provenance is not absence")
        #expect(try Data(contentsOf: root.appendingPathComponent("Closed/\(id.uuidString).md")) == before)
    }

    @Test func finalSidecarSurvivesCommittedCopyCleanupInterruption() throws {
        let id = UUID()
        let (store, root) = try makeStore()
        try store.save(id: id, text: "Final active Source", meta: meta(Date(), window: 0, tab: 0))
        try store.close(id: id)
        let reopened = try store.reopen(id: id)
        let committed = root.appendingPathComponent("\(id.uuidString).reopened")
        let reached = TestFlag()
        let interrupted = ScratchStore(root: root, now: Date.init, move: moveReplacing) { url in
            try FileManager.default.removeItem(at: url)
            if url == committed { reached.value = true; throw CocoaError(.fileWriteUnknown) }
        }
        #expect(throws: CocoaError(.fileWriteUnknown)) {
            try interrupted.finishReopen(id: id, text: reopened.text, committedMeta: reopened.meta)
        }
        #expect(reached.value)
        #expect(!FileManager.default.fileExists(atPath: committed.path))
        let recovered = try #require(ScratchStore(root: root).open().first)
        // The token retirement committed before the scratch copy cleanup failed.
        // Its active document is complete, not a new transaction to authorize.
        #expect(recovered.reopening, "Only the durable committed-final proof may recover its owner")
        #expect(recovered.meta.reopeningToken == reopened.meta.reopeningToken)
        #expect(recovered.meta.updatedAt == reopened.meta.updatedAt)
        #expect(reached.value)
        #expect(recovered.text == "Final active Source")
        // Cleanup can be retried, but a retired token cannot authorize another
        // finalizer or delete a Source committed under different ownership.
        let resumed = ScratchStore(root: root)
        try resumed.finishReopen(id: id, text: recovered.text, committedMeta: recovered.meta)
        #expect(!FileManager.default.fileExists(atPath: committed.path))
        #expect(throws: ScratchStoreError.staleWrite) {
            try resumed.finishReopen(id: id, text: reopened.text, committedMeta: reopened.meta)
        }
        #expect(try resumed.open().first?.text == "Final active Source")
    }

    @Test func missingClosedMetadataDoesNotHideReopenProvenance() throws {
        let id = UUID()
        let (store, root) = try makeStore()
        try store.save(id: id, text: "Exact Source", meta: meta(Date(), window: 2, tab: 3))
        try store.close(id: id)
        _ = try store.reopen(id: id)
        try FileManager.default.removeItem(at: root.appendingPathComponent("Closed/\(id.uuidString).json"))
        let recovered = try #require(ScratchStore(root: root).open().first)
        #expect(recovered.reopening)
        #expect(recovered.text == "Exact Source")
        let resumed = ScratchStore(root: root)
        try resumed.finishReopen(id: id, text: recovered.text, committedMeta: recovered.meta)
        #expect(try resumed.open().first?.reopening == false)
    }

    @Test func committedFinalizerRejectsMissingActiveProofWithoutWritingCallerText() throws {
        let id = UUID()
        let (store, root) = try makeStore()
        try store.save(id: id, text: "Original held Source", meta: meta(Date(timeIntervalSince1970: 10), window: 0, tab: 0))
        try store.close(id: id)
        let staged = try store.reopen(id: id)
        let activeSidecar = root.appendingPathComponent("\(id.uuidString).json")
        let activeMarkdown = root.appendingPathComponent("\(id.uuidString).md")
        let held = root.appendingPathComponent("\(id.uuidString).reopened")
        let interrupted = ScratchStore(root: root)
        interrupted.atomicWriteHook = { data, url in
            let final = (try? JSONDecoder.scratch.decode(ScratchMeta.self, from: data))?.reopeningToken == nil
            if url == activeSidecar, final {
                try data.write(to: activeSidecar, options: .atomic)
                throw CocoaError(.fileWriteUnknown)
            }
            try data.write(to: url, options: .atomic)
        }
        #expect(throws: CocoaError(.fileWriteUnknown)) {
            try interrupted.finishReopen(id: id, text: staged.text, committedMeta: staged.meta)
        }
        try FileManager.default.removeItem(at: activeSidecar)
        try FileManager.default.removeItem(at: activeMarkdown)
        let original = try Data(contentsOf: held)
        #expect(throws: ScratchStoreError.staleWrite) {
            try store.finishReopen(id: id, text: "Unproved caller Source", committedMeta: staged.meta)
        }
        #expect(!FileManager.default.fileExists(atPath: activeSidecar.path))
        #expect(!FileManager.default.fileExists(atPath: activeMarkdown.path))
        #expect(try Data(contentsOf: held) == original)
    }

    @Test func precommitFinalizerRejectsOrdinaryMarkdownAndIncompleteOriginalProvenance() throws {
        for damage in ["Markdown", "Original"] {
            let id = UUID()
            let (store, root) = try makeStore()
            try store.save(id: id, text: "Original", meta: meta(Date(timeIntervalSince1970: 10), window: 0, tab: 0))
            try store.close(id: id)
            let staged = try store.reopen(id: id)
            let sidecar = root.appendingPathComponent("\(id.uuidString).json")
            let markdown = root.appendingPathComponent("\(id.uuidString).md")
            let closed = root.appendingPathComponent("Closed/\(id.uuidString).md")
            let closedMetadata = root.appendingPathComponent("Closed/\(id.uuidString).json")
            if damage == "Original" {
                try FileManager.default.removeItem(at: closed)
            } else {
                try Data("not the authenticated original".utf8).write(to: closed)
            }
            try Data("ordinary Markdown is not Proof".utf8).write(to: markdown)
            try FileManager.default.removeItem(at: sidecar)
            // These substitutions must reach the finalizer's original-source
            // mutation refusal, not disappear inside a lenient read-back path.
            #expect(throws: ScratchStoreError.staleWrite) {
                try store.finishReopen(id: id, text: staged.text, committedMeta: staged.meta)
            }
            #expect(!FileManager.default.fileExists(atPath: sidecar.path))
            #expect(try Data(contentsOf: markdown) == Data("ordinary Markdown is not Proof".utf8))
            #expect(FileManager.default.fileExists(atPath: closedMetadata.path))
        }
    }

    @Test func reopenNeverOverwritesAnActiveScratchWithLaterEdits() throws {
        let (store, root) = try makeStore()
        let id = UUID()
        try store.save(id: id, text: "later active text", meta: meta(Date(), window: 4, tab: 5))
        let closed = root.appendingPathComponent("Closed", isDirectory: true)
        defer {
            for directory in [root, closed] where FileManager.default.fileExists(atPath: directory.path) {
                _ = try? FileManager.default.removeItem(at: directory.appendingPathComponent("\(id.uuidString).md"))
                _ = try? FileManager.default.removeItem(at: directory.appendingPathComponent("\(id.uuidString).json"))
            }
        }
        try FileManager.default.createDirectory(at: closed, withIntermediateDirectories: true)
        try Data("closed text".utf8).write(to: closed.appendingPathComponent("\(id.uuidString).md"))

        #expect(throws: ScratchStoreError.alreadyOpen) { _ = try store.reopen(id: id) }
        #expect(try store.open().map(\.text) == ["later active text"])
        #expect(try String(contentsOf: closed.appendingPathComponent("\(id.uuidString).md"), encoding: .utf8) == "closed text")
        for name in ["md", "json"] {
            try FileManager.default.removeItem(at: root.appendingPathComponent("\(id.uuidString).\(name)"))
        }
        #expect(try store.open().isEmpty)
        #expect(try store.reopen(id: id).text == "closed text")
    }

    @Test func acceptedArchiveRecoversEachCommittedBoundaryWithoutChangingSource() throws {
        for phase in ["beforeMove", "afterMove", "afterFinalSidecar"] {
            let id = UUID()
            let text = "Accepted close Source"
            let (store, root) = try makeStore()
            try store.save(id: id, text: text, meta: meta(Date(timeIntervalSince1970: 10), window: 2, tab: 3))
            let closed = root.appendingPathComponent("Closed/\(id.uuidString).md")
            let active = root.appendingPathComponent("\(id.uuidString).md")
            let staged = root.appendingPathComponent("Closed/\(id.uuidString).md.pending")
            let committed = TestFlag()
            let interrupted = ScratchStore(root: root, now: Date.init, move: { source, destination in
                let acceptedMove = source == active && destination == closed
                if phase == "beforeMove" && acceptedMove {
                    committed.value = true
                    throw CocoaError(.fileWriteUnknown)
                }
                try moveReplacing(source: source, destination: destination)
                if phase == "afterMove" && acceptedMove {
                    committed.value = true
                    throw CocoaError(.fileWriteUnknown)
                }
            }, cleanup: { url in
                try FileManager.default.removeItem(at: url)
            })
            interrupted.atomicWriteHook = { data, url in
                let decoded = try? JSONDecoder.scratch.decode(ScratchMeta.self, from: data)
                if phase == "afterFinalSidecar",
                    url == root.appendingPathComponent("Closed/\(id.uuidString).json"),
                    decoded?.archivePending != true, decoded?.closedAt != nil {
                    let temporary = url.appendingPathExtension("tmp")
                    try data.write(to: temporary, options: .atomic)
                    try moveReplacing(source: temporary, destination: url)
                    committed.value = true
                    throw CocoaError(.fileWriteUnknown)
                }
                try data.write(to: url, options: .atomic)
            }
            #expect(throws: CocoaError(.fileWriteUnknown)) {
                try interrupted.close(id: id)
            }
            #expect(committed.value)
            if phase == "afterMove" || phase == "afterFinalSidecar" {
                #expect(!FileManager.default.fileExists(atPath: active.path), "Phase \(phase) must have committed its Markdown move")
                #expect(try String(contentsOf: closed, encoding: .utf8) == text, "Phase \(phase) must retain its accepted bytes")
            } else {
                // The Closed pending Sidecar commits before the Markdown move.
                // Its committed staging copy, not arbitrary Active text, owns
                // recovery of this interruption.
                #expect(try String(contentsOf: active, encoding: .utf8) == text)
                #expect(try String(contentsOf: staged, encoding: .utf8) == text)
                #expect(!FileManager.default.fileExists(atPath: closed.path))
            }
            let relaunched = ScratchStore(root: root)
            try relaunched.recoverAcceptedArchives()
            #expect(try relaunched.open().isEmpty)
            #expect(try relaunched.recentlyClosed().map(\.title) == ["Accepted close Source"])
            #expect(try String(contentsOf: closed, encoding: .utf8) == text)
            #expect(try ScratchStore(root: root).recentlyClosed().count == 1)
        }
    }

    @Test func archiveRecoveryRetainsUnrelatedOwnerlessEmptyActive() throws {
        let id = UUID()
        let (store, root) = try makeStore()
        try store.save(id: id, text: "Accepted nonempty Source", meta: meta(Date(timeIntervalSince1970: 10), window: 0, tab: 0))
        let active = root.appendingPathComponent("\(id.uuidString).md")
        let closed = root.appendingPathComponent("Closed/\(id.uuidString).md", isDirectory: false)
        let moveReached = TestFlag()
        let interrupted = ScratchStore(root: root, now: Date.init) { source, destination in
            if source == active && destination == closed {
                moveReached.value = true
                throw CocoaError(.fileWriteUnknown)
            }
            try moveReplacing(source: source, destination: destination)
        }
        let acceptedMeta = try #require(store.open().first?.meta)
        let acceptedText = "Accepted nonempty Source"
        #expect(throws: CocoaError(.fileWriteUnknown)) {
            try interrupted.close(id: id, acceptedText: acceptedText, acceptedMeta: acceptedMeta)
        }
        #expect(moveReached.value)
        let originalActiveSidecar = try Data(contentsOf: root.appendingPathComponent("\(id.uuidString).json"))
        try Data().write(to: active)
        try FileManager.default.removeItem(at: root.appendingPathComponent("\(id.uuidString).json"))
        let accepted = try Data(contentsOf: root.appendingPathComponent("Closed/\(id.uuidString).md.pending"))
        let activeSidecar = root.appendingPathComponent("\(id.uuidString).json")

        for attempt in 0..<2 {
            #expect(throws: ScratchStoreError.staleWrite) {
                try ScratchStore(root: root).recoverAcceptedArchive(
                    id: id, acceptedText: acceptedText, acceptedMeta: acceptedMeta)
            }
            #expect(try Data(contentsOf: active).isEmpty, "Retry \(attempt) preserved unrelated Active bytes")
            #expect(try Data(contentsOf: root.appendingPathComponent("Closed/\(id.uuidString).md.pending")) == accepted)
            #expect(!FileManager.default.fileExists(atPath: activeSidecar.path))
            #expect(!FileManager.default.fileExists(atPath: closed.path))
        }
        #expect(try store.open().allSatisfy { $0.id != id })
        #expect(!FileManager.default.fileExists(atPath: closed.path))

        // Session Retry supplies the original accepted checkpoint, not the
        // unrelated ownerless bytes which stayed untouched above.
        try accepted.write(to: active)
        try originalActiveSidecar.write(to: activeSidecar)
        let resumed = ScratchStore(root: root)
        try resumed.recoverAcceptedArchive(id: id, acceptedText: acceptedText, acceptedMeta: acceptedMeta)
        try resumed.recoverAcceptedArchive(id: id, acceptedText: acceptedText, acceptedMeta: acceptedMeta)
        #expect(try Data(contentsOf: closed) == accepted)
        #expect(try resumed.recentlyClosed().map(\.id) == [id])
        #expect(try resumed.open().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: active.path))
        #expect(!FileManager.default.fileExists(atPath: activeSidecar.path))
    }

    @Test func acceptedEmptyRetirementRemainsRetryableWithoutManufacturingAnArchive() throws {
        let id = UUID()
        let (store, root) = try makeStore()
        let original = meta(Date(timeIntervalSince1970: 10), window: 0, tab: 0)
        try store.save(id: id, text: "Earlier persisted Source", meta: original)
        let accepted = try #require(store.open().first?.meta)
        let active = root.appendingPathComponent("\(id.uuidString).md")
        let sidecar = root.appendingPathComponent("\(id.uuidString).json")
        // The explicit accepted snapshot owns the empty Source at this epoch.
        // This is retirement, never a nonempty pending archive relabeled empty.
        try Data().write(to: active)
        let reached = TestFlag()
        let interrupted = ScratchStore(root: root, now: Date.init,
            move: moveReplacing, cleanup: { url in
                if url == active {
                    try FileManager.default.removeItem(at: url)
                    reached.value = true
                    throw CocoaError(.fileWriteUnknown)
                }
                try FileManager.default.removeItem(at: url)
            })
        #expect(throws: CocoaError(.fileWriteUnknown)) {
            try interrupted.close(id: id, acceptedText: "", acceptedMeta: accepted)
        }
        #expect(reached.value)
        #expect(!FileManager.default.fileExists(atPath: active.path))
        #expect(try JSONDecoder.scratch.decode(ScratchMeta.self, from: Data(contentsOf: sidecar)) == accepted)
        let resumed = ScratchStore(root: root)
        let receipt = try resumed.close(id: id, acceptedText: "", acceptedMeta: accepted)
        #expect(receipt.disposition == .retired)
        #expect(try resumed.close(id: id, acceptedText: "", acceptedMeta: accepted).disposition == .retired)
        #expect(try resumed.open().isEmpty)
        #expect(try resumed.recentlyClosed().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: active.path))
        #expect(!FileManager.default.fileExists(atPath: sidecar.path))
    }

    @Test func archiveRecoveryNeverOverwritesASurvivingDifferentActiveSource() throws {
        let id = UUID()
        let (store, root) = try makeStore()
        try store.save(id: id, text: "Closed checkpoint", meta: meta(Date(), window: 0, tab: 0))
        let active = root.appendingPathComponent("\(id.uuidString).md")
        let committed = TestFlag()
        let interrupted = ScratchStore(root: root, now: Date.init) { source, destination in
            try moveReplacing(source: source, destination: destination)
            if source == active { committed.value = true; throw CocoaError(.fileWriteUnknown) }
        }
        #expect(throws: CocoaError(.fileWriteUnknown)) { try interrupted.close(id: id) }
        #expect(committed.value)
        #expect(!FileManager.default.fileExists(atPath: active.path))
        // Model an unrelated replacement's files, not an ordinary Store save:
        // accepted-close ownership correctly refuses store.save at this boundary.
        var replacement = meta(Date(), window: 1, tab: 0)
        replacement.updatedAt = Date()
        try Data("New different active Source".utf8).write(to: active)
        try JSONEncoder.scratch.encode(replacement)
            .write(to: root.appendingPathComponent("\(id.uuidString).json"))
        #expect(throws: ScratchStoreError.staleWrite) {
            try ScratchStore(root: root).recoverAcceptedArchives()
        }
        #expect(try store.open().map(\.text) == ["New different active Source"])
        #expect(try store.recentlyClosed().isEmpty)
        #expect(try String(contentsOf: root.appendingPathComponent("Closed/\(id.uuidString).md"), encoding: .utf8) == "Closed checkpoint")
    }

    @Test func archiveRecoveryRequiresValidCurrentActiveIdentity() throws {
        for damage in ["newer", "laterSameIdentity", "corrupt", "missing"] {
            let id = UUID()
            let (store, root) = try makeStore()
            let original = meta(Date(timeIntervalSince1970: 10), window: 0, tab: 0)
            try store.save(id: id, text: "Same bytes", meta: original)
            let activeSidecar = root.appendingPathComponent("\(id.uuidString).json")
            let moveReached = TestFlag()
            let interrupted = ScratchStore(root: root, now: Date.init) { source, destination in
                if source == root.appendingPathComponent("\(id.uuidString).md") {
                    moveReached.value = true
                    throw CocoaError(.fileWriteUnknown)
                }
                try moveReplacing(source: source, destination: destination)
            }
            #expect(throws: CocoaError(.fileWriteUnknown)) { try interrupted.close(id: id) }
            #expect(moveReached.value)
            let pendingSidecar = try Data(contentsOf: root.appendingPathComponent("Closed/\(id.uuidString).json"))
            try Data("Current different Source".utf8).write(to: root.appendingPathComponent("\(id.uuidString).md"))
            switch damage {
            case "newer":
                let newer = meta(Date(timeIntervalSince1970: 100), window: 2, tab: 4)
                try JSONEncoder.scratch.encode(newer).write(to: activeSidecar)
            case "laterSameIdentity":
                var later = original
                later.updatedAt = Date(timeIntervalSince1970: 100)
                try JSONEncoder.scratch.encode(later).write(to: activeSidecar)
            case "corrupt":
                try Data("{".utf8).write(to: activeSidecar)
            default:
                try FileManager.default.removeItem(at: activeSidecar)
            }
            let relaunched = ScratchStore(root: root)
            if damage == "corrupt" {
                #expect(throws: ScratchStoreError.staleWrite) { try relaunched.recoverAcceptedArchives() }
            } else {
                #expect(throws: ScratchStoreError.staleWrite) { try relaunched.recoverAcceptedArchives() }
            }
            #expect(try relaunched.open().map(\.text) == ["Current different Source"])
            #expect(try relaunched.recentlyClosed().isEmpty)
            #expect(try String(contentsOf: root.appendingPathComponent("\(id.uuidString).md"), encoding: .utf8) == "Current different Source")
            // The durable pending checkpoint, not merely the old identity,
            // is the exact authority needed to resume this interrupted close.
            try pendingSidecar.write(to: activeSidecar)
            try Data(contentsOf: root.appendingPathComponent("Closed/\(id.uuidString).md.pending"))
                .write(to: root.appendingPathComponent("\(id.uuidString).md"))
            try relaunched.recoverAcceptedArchives()
            #expect(try relaunched.open().isEmpty)
            #expect(try relaunched.recentlyClosed().count == 1)
        }
    }

    @Test func oneDamagedArchiveDoesNotSuppressAnother() throws {
        let (store, root) = try makeStore()
        let damaged = UUID()
        let healthy = UUID()
        let original = meta(Date(timeIntervalSince1970: 10), window: 0, tab: 0)
        for id in [damaged, healthy] {
            try store.save(id: id, text: id == damaged ? "Damaged" : "Healthy", meta: original)
            let active = root.appendingPathComponent("\(id.uuidString).md")
            let failing = ScratchStore(root: root, now: Date.init) { source, destination in
                if source == active { throw CocoaError(.fileWriteUnknown) }
                try moveReplacing(source: source, destination: destination)
            }
            #expect(throws: CocoaError(.fileWriteUnknown)) { try failing.close(id: id) }
        }
        try Data("{".utf8).write(to: root.appendingPathComponent("\(damaged.uuidString).json"))
        let relaunched = ScratchStore(root: root)
        #expect(throws: ScratchStoreError.staleWrite) { try relaunched.recoverAcceptedArchives() }
        #expect(try relaunched.recentlyClosed().map(\.title) == ["Healthy"], "A corrupt peer cannot hide a healthy pending archive from bulk recovery")
        #expect(try relaunched.open().map(\.text) == ["Damaged"])
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("\(healthy.uuidString).md").path))
        try Data(contentsOf: root.appendingPathComponent("Closed/\(damaged.uuidString).json"))
            .write(to: root.appendingPathComponent("\(damaged.uuidString).json"))
        try relaunched.recoverAcceptedArchives()
        #expect(try relaunched.open().isEmpty)
    }

    private func originalSidecar(in root: URL, id: UUID, base: ScratchMeta) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return try encoder.encode(base)
    }

    @Test func closeInvalidatesAnActuallyAdmittedStaleWriter() throws {
        let (store, _) = try makeStore()
        let id = UUID()
        let gate = TestFlag()
        gate.value = true
        let admitted = DispatchSemaphore(value: 0)
        let proceed = DispatchSemaphore(value: 0)
        let writerFinished = DispatchSemaphore(value: 0)
        let closerFinished = DispatchSemaphore(value: 0)
        let writerError = TestError()
        let writer = Thread {
            do {
                try store.save(id: id, text: "older Source", meta: meta(Date(), window: 0, tab: 0)) {
                    // Admission is deliberately outside the Store lock. Close
                    // can now invalidate this admitted writer before it reaches disk.
                    admitted.signal()
                    proceed.wait()
                    return gate.value
                }
            } catch {
                writerError.error = error
            }
            writerFinished.signal()
        }
        writer.start()
        #expect(admitted.wait(timeout: .now() + 5) == .success)
        let closeError = TestError()
        let invalidated = DispatchSemaphore(value: 0)
        let closer = Thread {
            do {
                try store.close(id: id, text: "newest Source", meta: meta(Date(), window: 0, tab: 0)) {
                    gate.value = false
                    invalidated.signal()
                    return true
                }
            } catch {
                closeError.error = error
            }
            closerFinished.signal()
        }
        closer.start()
        #expect(invalidated.wait(timeout: .now() + 5) == .success)
        proceed.signal()
        #expect(writerFinished.wait(timeout: .now() + 5) == .success)
        #expect(closerFinished.wait(timeout: .now() + 5) == .success)
        #expect(closeError.error == nil)
        let error = try #require(writerError.error)
        #expect(throws: ScratchStoreError.staleWrite) { throw error }
        #expect(try store.open().isEmpty)
        #expect(try store.recentlyClosed().map(\.title) == ["newest Source"])
    }

    @Test func closeInvalidatesAnAlreadyAdmittedWriterThatHasNotTakenTheStoreLock() throws {
        let (store, _) = try makeStore()
        let id = UUID()
        try store.save(id: id, text: "newest checkpoint", meta: meta(Date(), window: 1, tab: 1))
        let current = TestFlag()
        current.value = true
        let admitted = DispatchSemaphore(value: 0)
        let proceed = DispatchSemaphore(value: 0)
        store.beforeSaveLock = {
            admitted.signal()
            proceed.wait()
        }
        let finished = DispatchSemaphore(value: 0)
        let writerError = TestError()
        let writer = Thread {
            do {
                try store.save(id: id, text: "stale admitted writer", meta: meta(Date(), window: 4, tab: 4)) {
                    current.value
                }
            } catch { writerError.error = error }
            finished.signal()
        }
        writer.start()
        #expect(admitted.wait(timeout: .now() + 5) == .success)

        // This is exactly the production close path, not an epoch-advancing
        // test-only overload. The writer already passed admission before waiting.
        try store.close(id: id)
        store.beforeSaveLock = nil
        proceed.signal()
        #expect(finished.wait(timeout: .now() + 5) == .success)
        let error = try #require(writerError.error)
        #expect(throws: ScratchStoreError.staleWrite) { throw error }
        #expect(current.value, "The Store's admitted epoch, not a short-circuited predicate, rejects this write")
        #expect(try store.open().isEmpty)
        #expect(try store.recentlyClosed().map(\.title) == ["newest checkpoint"])
    }

    @Test func checkpointCloseExpiresOlderWritersAndAFailedCloseKeepsTheNewestActive() throws {
        let (store, root) = try makeStore()
        let id = UUID()
        let closed = root.appendingPathComponent("Closed", isDirectory: true)
        let reached = TestFlag()
        try store.save(id: id, text: "old checkpoint", meta: meta(Date(), window: 0, tab: 0))
        let failing = ScratchStore(root: root, now: Date.init) { source, destination in
            guard destination == closed.appendingPathComponent("\(id.uuidString).json") else {
                try moveReplacing(source: source, destination: destination)
                return
            }
            reached.value = true
            throw CocoaError(.fileWriteUnknown)
        }

        #expect(throws: CocoaError(.fileWriteUnknown)) {
            try failing.close(id: id, text: "newest source", meta: meta(Date(), window: 2, tab: 3)) { true }
        }
        #expect(reached.value, "Reached the accepted Closed Sidecar commit")
        // Preserve the authenticated pending checkpoint, not an open document.
        #expect(try ScratchStore(root: root).open().isEmpty)
        #expect(try ScratchStore(root: root).open().first?.meta.windowIndex == nil)
        #expect(try ScratchStore(root: root).open().first?.meta.tabIndex == nil)
        #expect(try store.recentlyClosed().isEmpty)

        try store.close(id: id, text: "newest source", meta: meta(Date(), window: 2, tab: 3)) { true }
        #expect(throws: ScratchStoreError.staleWrite) {
            try store.save(id: id, text: "stale write", meta: meta(Date(), window: 2, tab: 3)) { false }
        }
        #expect(try store.open().isEmpty)
        #expect(try store.recentlyClosed().map(\.title) == ["newest source"])
    }

    @Test func orphanArchiveStagingCannotVetoAProductionClose() throws {
        let id = UUID()
        let (store, root) = try makeStore()
        let activeSidecar = root.appendingPathComponent("\(id.uuidString).json")
        let staged = root.appendingPathComponent("Closed/\(id.uuidString).md.pending")
        try store.save(id: id, text: "Accepted Source", meta: meta(Date(timeIntervalSince1970: 10), window: 0, tab: 0))
        let interrupted = ScratchStore(root: root)
        interrupted.atomicWriteHook = { data, url in
            let decoded = try? JSONDecoder.scratch.decode(ScratchMeta.self, from: data)
            if url == activeSidecar, decoded?.archivePending == true {
                throw CocoaError(.fileWriteUnknown)
            }
            try data.write(to: url, options: .atomic)
        }
        #expect(throws: CocoaError(.fileWriteUnknown)) { try interrupted.close(id: id) }
        #expect(try Data(contentsOf: staged) == Data("Accepted Source".utf8))
        #expect(try Data(contentsOf: root.appendingPathComponent("\(id.uuidString).md")) == Data("Accepted Source".utf8))
        // No marker gives this staging copy ownership. The production close path
        // must clear the redundant copy instead of refusing forever.
        try store.close(id: id)
        #expect(!FileManager.default.fileExists(atPath: staged.path))
        #expect(try store.open().isEmpty)
        #expect(try store.recentlyClosed().map(\.title) == ["Accepted Source"])
    }

    @Test func completedArchiveWithOrphanStagingFinishesFromTheProductionPath() throws {
        let id = UUID()
        let (store, root) = try makeStore()
        let staged = root.appendingPathComponent("Closed/\(id.uuidString).md.pending")
        try store.save(id: id, text: "Exact accepted Source", meta: meta(Date(timeIntervalSince1970: 10), window: 1, tab: 0))
        let reached = TestFlag()
        let interrupted = ScratchStore(root: root, now: Date.init,
            move: moveReplacing, cleanup: { url in
                if url == root.appendingPathComponent("\(id.uuidString).json") {
                    try FileManager.default.removeItem(at: url)
                    reached.value = true
                    throw CocoaError(.fileWriteUnknown)
                }
                try FileManager.default.removeItem(at: url)
            })
        #expect(throws: CocoaError(.fileWriteUnknown)) { try interrupted.close(id: id) }
        #expect(reached.value, "Active Sidecar removal and final Closed commit already happened")
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("\(id.uuidString).json").path))
        #expect(try Data(contentsOf: staged) == Data("Exact accepted Source".utf8))
        // An exact redundant Active copy can exist before post-commit cleanup.
        try Data("Exact accepted Source".utf8).write(to: root.appendingPathComponent("\(id.uuidString).md"))
        let relaunched = ScratchStore(root: root)
        try relaunched.recoverAcceptedArchives()
        #expect(try relaunched.open().isEmpty)
        #expect(try relaunched.recentlyClosed().map(\.title) == ["Exact accepted Source"])
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("\(id.uuidString).md").path))
        #expect(!FileManager.default.fileExists(atPath: staged.path))
        let reopened = try relaunched.reopen(id: id)
        try relaunched.finishReopen(id: id, text: reopened.text, committedMeta: reopened.meta)
        try relaunched.close(id: id)
        #expect(try relaunched.recentlyClosed().map(\.title) == ["Exact accepted Source"])
    }

    @Test func archiveRecoveryRejectsCanonicallyEquivalentButDifferentSourceBytes() throws {
        let id = UUID()
        let (store, root) = try makeStore()
        let canonical = "Caf\u{00e9}"
        let decomposed = "Cafe\u{0301}"
        #expect(canonical == decomposed, "The fixture must distinguish Swift canonical equality from byte identity")
        #expect(Data(canonical.utf8) != Data(decomposed.utf8))
        try store.save(id: id, text: canonical, meta: meta(Date(timeIntervalSince1970: 10), window: 0, tab: 0))
        let active = root.appendingPathComponent("\(id.uuidString).md")
        let failing = ScratchStore(root: root, now: Date.init) { source, destination in
            if source == active { throw CocoaError(.fileWriteUnknown) }
            try moveReplacing(source: source, destination: destination)
        }
        #expect(throws: CocoaError(.fileWriteUnknown)) { try failing.close(id: id) }
        let staged = root.appendingPathComponent("Closed/\(id.uuidString).md.pending")
        try Data(decomposed.utf8).write(to: staged)
        #expect(throws: ScratchStoreError.staleWrite) {
            try ScratchStore(root: root).recoverAcceptedArchives()
        }
        #expect(try Data(contentsOf: active) == Data(canonical.utf8))
        #expect(try Data(contentsOf: staged) == Data(decomposed.utf8))
    }

    @Test func committedNilTokenReplacementNeedsExactSourceWitness() throws {
        let id = UUID()
        let (store, root) = try makeStore()
        try store.save(id: id, text: "Original Source", meta: meta(Date(timeIntervalSince1970: 10), window: 0, tab: 0))
        try store.close(id: id)
        let staged = try store.reopen(id: id)
        let activeSidecar = root.appendingPathComponent("\(id.uuidString).json")
        let interrupted = ScratchStore(root: root)
        interrupted.atomicWriteHook = { data, url in
            let final = (try? JSONDecoder.scratch.decode(ScratchMeta.self, from: data))?.reopeningToken == nil
            if url == activeSidecar, final {
                let temporary = url.appendingPathExtension("tmp")
                try data.write(to: temporary)
                try moveReplacing(source: temporary, destination: url)
                throw CocoaError(.fileWriteUnknown)
            }
            try data.write(to: url, options: .atomic)
        }
        #expect(throws: CocoaError(.fileWriteUnknown)) {
            try interrupted.finishReopen(id: id, text: staged.text, committedMeta: staged.meta)
        }
        let closedFinal = root.appendingPathComponent("Closed/\(id.uuidString).json")
        try Data(contentsOf: closedFinal).write(to: activeSidecar)
        try Data("Unrelated replacement".utf8).write(to: root.appendingPathComponent("\(id.uuidString).md"))
        let relaunched = ScratchStore(root: root)
        let active = try #require(relaunched.open().first)
        #expect(!active.reopening, "Matching metadata and a Closed witness cannot bless unrelated Source")
        #expect(throws: ScratchStoreError.staleWrite) {
            try relaunched.finishReopen(id: id, text: "Original Source", committedMeta: staged.meta)
        }
        #expect(try Data(contentsOf: root.appendingPathComponent("\(id.uuidString).md")) == Data("Unrelated replacement".utf8))
        #expect(try Data(contentsOf: root.appendingPathComponent("\(id.uuidString).reopened")) == Data("Original Source".utf8))
    }

    @Test(arguments: ["missingOriginal", "substitutedOriginal", "missingCleanupReceipt"])
    func committedEmptyEnumerationRequiresOriginalProvenanceAndCleanupReceipt(defect: String) throws {
        let id = UUID()
        let (store, root) = try makeStore()
        try store.save(id: id, text: "Original", meta: meta(Date(timeIntervalSince1970: 10), window: 0, tab: 0))
        try store.close(id: id)
        let staged = try store.reopen(id: id)
        try store.save(id: id, text: "", meta: staged.meta)
        let journal = root.appendingPathComponent("Closed/\(id.uuidString).json.reopening")
        let activeSidecar = root.appendingPathComponent("\(id.uuidString).json")
        let closed = root.appendingPathComponent("Closed", isDirectory: true)
        let closedSidecar = closed.appendingPathComponent("\(id.uuidString).json")
        let heldOriginal = root.appendingPathComponent("\(id.uuidString).reopened")
        let reached = TestFlag()
        let interrupted = ScratchStore(root: root)
        interrupted.atomicWriteHook = { data, url in
            let final = (try? JSONDecoder.scratch.decode(ScratchMeta.self, from: data))?.reopeningToken == nil
            if url == activeSidecar, final {
                let temporary = url.appendingPathExtension("tmp")
                try data.write(to: temporary, options: .atomic)
                try moveReplacing(source: temporary, destination: url)
                reached.value = true
                throw CocoaError(.fileWriteUnknown)
            }
            try data.write(to: url, options: .atomic)
        }
        #expect(throws: CocoaError(.fileWriteUnknown)) {
            try interrupted.finishReopen(id: id, text: "", committedMeta: staged.meta)
        }
        #expect(reached.value)
        #expect(try Data(contentsOf: heldOriginal) == Data("Original".utf8))
        try FileManager.default.removeItem(at: activeSidecar)
        var recovery = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: journal)) as? [String: Any])
        recovery["activeFinalSidecarCommitted"] = true
        recovery["closedSidecarCleanupCommitted"] = defect == "missingOriginal"
        if defect == "substitutedOriginal" { try Data("Unowned original".utf8).write(to: heldOriginal) }
        if defect == "missingCleanupReceipt" { try FileManager.default.removeItem(at: heldOriginal) }
        if defect == "missingOriginal" { recovery.removeValue(forKey: "originalSource") }
        if defect == "missingOriginal" { try FileManager.default.removeItem(at: heldOriginal) }
        try FileManager.default.removeItem(at: closedSidecar)
        #expect(!FileManager.default.fileExists(atPath: closed.appendingPathComponent("\(id.uuidString).md").path))
        try JSONSerialization.data(withJSONObject: recovery).write(to: journal)
        let preserved = try Data(contentsOf: journal)

        let relaunched = ScratchStore(root: root)
        #expect(try relaunched.open().isEmpty)
        #expect(try relaunched.hasUnresolvedReopen(id: id))
        #expect(throws: ScratchStoreError.staleWrite) { _ = try relaunched.reopen(id: id) }
        #expect(try Data(contentsOf: journal) == preserved)
    }

    @Test(arguments: ["activeSidecar", "heldOriginal"])
    func committedEmptyReopenResumesAfterCleanup(boundary: String) throws {
        let id = UUID()
        let (store, root) = try makeStore()
        try store.save(id: id, text: "Original", meta: meta(Date(timeIntervalSince1970: 10), window: 0, tab: 0))
        try store.close(id: id)
        let staged = try store.reopen(id: id)
        try store.save(id: id, text: "", meta: staged.meta)
        let activeSidecar = root.appendingPathComponent("\(id.uuidString).json")
        let heldOriginal = root.appendingPathComponent("\(id.uuidString).reopened")
        let reached = TestFlag()
        let interrupted = ScratchStore(root: root, now: Date.init,
            move: moveReplacing, cleanup: { url in
                if (boundary == "activeSidecar" && url == activeSidecar) ||
                    (boundary == "heldOriginal" && url == heldOriginal) {
                    try FileManager.default.removeItem(at: url)
                    reached.value = true
                    throw CocoaError(.fileWriteUnknown)
                }
                try FileManager.default.removeItem(at: url)
            })
        #expect(throws: CocoaError(.fileWriteUnknown)) {
            try interrupted.finishReopen(id: id, text: "", committedMeta: staged.meta)
        }
        #expect(reached.value)
        let relaunched = ScratchStore(root: root)
        let restored = try #require(relaunched.open().first)
        #expect(restored.text.isEmpty && restored.reopening)
        #expect(restored.meta.reopeningToken == staged.meta.reopeningToken)
        if boundary == "heldOriginal" {
            #expect(!FileManager.default.fileExists(atPath: heldOriginal.path))
            #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("Closed/\(id.uuidString).json").path))
        }
        let retry = try relaunched.reopen(id: id)
        #expect(retry.text.isEmpty && retry.meta == restored.meta)
        try relaunched.finishReopen(id: id, text: "", committedMeta: retry.meta)
        #expect(try relaunched.open().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("Closed/\(id.uuidString).json.reopening").path))

        // Retirement belongs only to this exact finalized Reopen: this same
        // placement admits later Source instead of suppressing its save or close.
        let next = UUID()
        try relaunched.save(id: next, text: "Later genuine edit\n", meta: meta(Date(timeIntervalSince1970: 20), window: 0, tab: 0))
        try relaunched.close(id: next)
        #expect(try relaunched.recentlyClosed().first?.id == next)
        try relaunched.discard(id: next)
        #expect(try relaunched.recentlyClosed().isEmpty)
    }

    @Test func purgeClosedRemovesOnlyOldEntries() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let clock = TestClock(date: now)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("scratch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = ScratchStore(root: root, now: { clock.date })
        let stale = UUID()
        let fresh = UUID()
        clock.date = now.addingTimeInterval(-31 * 86_400)
        try store.save(id: stale, text: "old", meta: meta(clock.date, window: 0, tab: 0))
        try store.close(id: stale)
        clock.date = now
        try store.save(id: fresh, text: "new", meta: meta(now, window: 0, tab: 1))
        try store.close(id: fresh)
        try store.purgeClosed(olderThan: 30)
        #expect(try store.recentlyClosed().map(\.id) == [fresh])
    }

    @Test func discardRemovesOpenAndClosedCopies() throws {
        let (store, root) = try makeStore()
        let id = UUID()
        try store.save(id: id, text: "gone", meta: meta(Date(timeIntervalSince1970: 10), window: 0, tab: 0))
        try store.discard(id: id)
        #expect(try store.open().isEmpty)
        #expect(try store.recentlyClosed().isEmpty)
        try store.save(id: id, text: "gone", meta: meta(Date(timeIntervalSince1970: 10), window: 0, tab: 0))
        try store.close(id: id)
        _ = try store.reopen(id: id)
        try store.discard(id: id)
        #expect(try store.recentlyClosed().isEmpty)
        let remaining = try FileManager.default.contentsOfDirectory(atPath: root.path)
        #expect(remaining.allSatisfy { !$0.contains(id.uuidString) })
    }

    @Test func corruptSidecarStillReturnsTheText() throws {
        let clock = Date(timeIntervalSince1970: 1_700_000_000)
        let (store, root) = try makeStore(now: clock)
        let id = UUID()
        try store.save(id: id, text: "readable", meta: meta(clock, window: 4, tab: 5))
        try Data("{".utf8).write(to: root.appendingPathComponent("\(id.uuidString).json"))
        let opened = try store.open()
        #expect(opened.count == 1)
        #expect(opened[0].text == "readable")
        #expect(opened[0].meta.windowIndex == 0)
        #expect(opened[0].meta.tabIndex == 0)
        let modified = try FileManager.default.attributesOfItem(
            atPath: root.appendingPathComponent("\(id.uuidString).md").path
        )[.modificationDate] as? Date
        #expect(opened[0].meta.createdAt == modified)
        var repaired = opened[0].meta
        repaired.updatedAt = modified?.addingTimeInterval(1) ?? clock
        try store.save(id: id, text: "readable edited", meta: repaired)
        let reread = try #require(store.open().first)
        #expect(reread.text == "readable edited")
        #expect(reread.meta.windowIndex == 0)
    }

    @Test func corruptSidecarRepairCannotDisplaceNewSourceOrAcceptedArchive() throws {
        let (store, root) = try makeStore()
        let id = UUID()
        let markdown = root.appendingPathComponent("\(id.uuidString).md")
        try store.save(id: id, text: "recovered A", meta: meta(Date(), window: 2, tab: 1))
        let damagedSidecar = root.appendingPathComponent("\(id.uuidString).json")
        try Data("{".utf8).write(to: damagedSidecar)
        let opened = try #require(store.open().first)
        try Data("other B".utf8).write(to: markdown)
        #expect(throws: ScratchStoreError.staleWrite) {
            try store.save(id: id, text: "edit A", meta: opened.meta)
        }
        #expect(try String(contentsOf: markdown, encoding: .utf8) == "other B")
        #expect(try Data(contentsOf: damagedSidecar) == Data("{".utf8))

        try Data(opened.text.utf8).write(to: markdown)
        var pending = opened.meta
        pending.archivePending = true
        let closed = root.appendingPathComponent("Closed", isDirectory: true)
        try FileManager.default.createDirectory(at: closed, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(pending).write(to: closed.appendingPathComponent("\(id.uuidString).json"))
        try Data(opened.text.utf8).write(to: closed.appendingPathComponent("\(id.uuidString).md.pending"))
        // Active metadata remains corrupt; the durable pending Closed identity
        // and its exact staging still prevent an unowned recovery from saving.
        #expect(throws: ScratchStoreError.staleWrite) {
            try store.save(id: id, text: "edit A", meta: opened.meta)
        }
        #expect(try Data(contentsOf: root.appendingPathComponent("Closed/\(id.uuidString).md.pending")) == Data(opened.text.utf8))
    }

    @Test func missingMarkdownIsSkipped() throws {
        let (store, root) = try makeStore()
        let id = UUID()
        try Data("{}".utf8).write(to: root.appendingPathComponent("\(id.uuidString).json"))
        #expect(try store.open().isEmpty)
    }

    /// Older sidecars carry the removed CodeMirror editor's undo
    /// history. They must still open, or those Scratch Documents lose their placement.
    @Test func legacySidecarWithUndoHistoryStillDecodes() throws {
        let legacy = #"{"createdAt":0,"updatedAt":0,"windowIndex":2,"tabIndex":3,"undoHistory":"h","undoHistoryBackend":"codeMirror"}"#
        let meta = try JSONDecoder().decode(ScratchMeta.self, from: Data(legacy.utf8))
        #expect(meta.windowIndex == 2)
        #expect(meta.tabIndex == 3)
    }

    @Test func acceptedCloseRequiresExactSourceAndMetadataIncludingMissingMarkdown() throws {
        let (store, root) = try makeStore()
        let id = UUID()
        let md = root.appendingPathComponent("\(id.uuidString).md")
        let sidecar = root.appendingPathComponent("\(id.uuidString).json")
        let proposed = meta(Date(), window: 1, tab: 2)
        try store.save(id: id, text: "exact A", meta: proposed)
        // Production closes the exact decoded checkpoint, not the caller's
        // pre-serialization subsecond Date (persisted dates use seconds).
        let accepted = try #require(store.open().first?.meta)
        try Data("replacement B".utf8).write(to: md)
        #expect(throws: ScratchStoreError.staleWrite) {
            try store.close(id: id, acceptedText: "exact A", acceptedMeta: accepted)
        }
        #expect(try Data(contentsOf: md) == Data("replacement B".utf8))
        #expect(try store.recentlyClosed().isEmpty)
        var other = accepted
        other.updatedAt = accepted.updatedAt.addingTimeInterval(30)
        other.tabIndex += 1
        try JSONEncoder.scratch.encode(other).write(to: sidecar)
        try Data("exact A".utf8).write(to: md)
        #expect(throws: ScratchStoreError.staleWrite) {
            try store.close(id: id, acceptedText: "exact A", acceptedMeta: accepted)
        }
        try FileManager.default.removeItem(at: md)
        #expect(throws: ScratchStoreError.staleWrite) {
            try store.close(id: id, acceptedText: "exact A", acceptedMeta: accepted)
        }
        #expect(try store.recentlyClosed().isEmpty)
        try store.save(id: id, text: "exact A", meta: accepted)
        try store.close(id: id, acceptedText: "exact A", acceptedMeta: accepted)
        #expect(try store.recentlyClosed().map(\.id) == [id])
    }

    @Test func acceptedRetryCannotSettleAnotherFinalArchive() throws {
        let (store, _) = try makeStore()
        let id = UUID()
        let accepted = meta(Date(), window: 1, tab: 1)
        try store.save(id: id, text: "accepted A", meta: accepted)
        var other = accepted
        other.updatedAt = accepted.updatedAt.addingTimeInterval(30)
        other.windowIndex = 6
        try store.save(id: id, text: "closed B", meta: other)
        try store.close(id: id)
        #expect(throws: ScratchStoreError.staleWrite) {
            try store.recoverAcceptedArchive(id: id, acceptedText: "accepted A", acceptedMeta: accepted)
        }
        #expect(try store.recentlyClosed().map(\.title) == ["closed B"])
    }

    @Test func intactOriginalDoesNotOverwriteDifferentActiveWithoutMetadata() throws {
        let (store, root) = try makeStore()
        let id = UUID()
        try store.save(id: id, text: "owned original", meta: meta(Date(), window: 2, tab: 0))
        try store.close(id: id)
        _ = try store.reopen(id: id)
        let active = root.appendingPathComponent("\(id.uuidString).md")
        try FileManager.default.removeItem(at: root.appendingPathComponent("\(id.uuidString).json"))
        try Data("unrelated surviving B".utf8).write(to: active)
        #expect(throws: ScratchStoreError.staleWrite) { try store.reopen(id: id) }
        #expect(try Data(contentsOf: active) == Data("unrelated surviving B".utf8))
        #expect(try Data(contentsOf: root.appendingPathComponent("Closed/\(id.uuidString).md")) == Data("owned original".utf8))
    }

    @Test func initialActiveMarkdownFailureCanRetryTheSameReopen() throws {
        let (store, root) = try makeStore()
        let id = UUID()
        let source = root.appendingPathComponent("\(id.uuidString).md")
        try store.save(id: id, text: "original nonempty", meta: meta(Date(), window: 0, tab: 0))
        try store.close(id: id)
        let failing = ScratchStore(root: root)
        let committedSidecar = TestFlag()
        failing.atomicWriteHook = { data, url in
            if url == root.appendingPathComponent("\(id.uuidString).json") { committedSidecar.value = true }
            if url == source {
                #expect(committedSidecar.value)
                throw CocoaError(.fileWriteUnknown)
            }
            try data.write(to: url, options: .atomic)
        }
        #expect(throws: CocoaError.self) { try failing.reopen(id: id) }
        #expect(committedSidecar.value)
        #expect(!FileManager.default.fileExists(atPath: source.path))
        let retry = ScratchStore(root: root)
        let initial = try retry.reopen(id: id)
        #expect(initial.text == "original nonempty")
        try retry.finishReopen(id: id, text: initial.text, committedMeta: initial.meta)
        #expect(try retry.open().first?.reopening == false)
    }

    @Test func genuineLegacyJournalAdoptsOnlyTheCompleteOriginalPair() throws {
        let (store, root) = try makeStore()
        let id = UUID()
        try store.save(id: id, text: "legacy original", meta: meta(Date(), window: 0, tab: 0))
        try store.close(id: id)
        _ = try store.reopen(id: id)
        let transaction = root.appendingPathComponent("Closed/\(id.uuidString).json.reopening")
        var journal = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: transaction)) as? [String: Any])
        for field in ["originalSource", "activeFinalSidecarCommitted", "closedSidecarCleanupCommitted", "emptyCheckpoint"] {
            journal.removeValue(forKey: field)
        }
        try JSONSerialization.data(withJSONObject: journal).write(to: transaction)
        let legacy = ScratchStore(root: root)
        let staged = try #require(legacy.open().first)
        #expect(staged.reopening)
        try legacy.finishReopen(id: id, text: staged.text, committedMeta: staged.meta)
        #expect(try legacy.open().first?.reopening == false)
        #expect(try legacy.open().first?.text == "legacy original")
    }

    @Test func acceptedRecoverySettlementInvalidatesAnActuallyAdmittedWriter() throws {
        let (store, _) = try makeStore()
        let id = UUID()
        let proposed = meta(Date(), window: 0, tab: 0)
        try store.save(id: id, text: "newest", meta: proposed)
        let accepted = try #require(store.open().first?.meta)
        try store.markArchivePending(id: id)
        let entered = DispatchSemaphore(value: 0)
        let proceed = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        let failure = TestError()
        let predicate = TestFlag()
        predicate.value = true
        store.beforeSaveLock = {
            entered.signal()
            proceed.wait()
            predicate.value = false
        }
        Thread {
            do { try store.save(id: id, text: "stale", meta: accepted) { predicate.value } }
            catch { failure.error = error }
            finished.signal()
        }.start()
        #expect(entered.wait(timeout: .now() + 5) == .success)
        try store.recoverAcceptedArchive(id: id, acceptedText: "newest", acceptedMeta: accepted)
        store.beforeSaveLock = nil
        proceed.signal()
        #expect(finished.wait(timeout: .now() + 5) == .success)
        #expect(throws: ScratchStoreError.staleWrite) { throw try #require(failure.error) }
        #expect(try store.open().isEmpty)
        #expect(try store.recentlyClosed().map(\.title) == ["newest"])
    }

    func makeStore(
        now: Date = Date(timeIntervalSince1970: 1_700_000_000),
        clock: (@Sendable () -> Date)? = nil
    ) throws -> (ScratchStore, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("scratch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = ScratchStore(root: root, now: clock ?? { now })
        return (store, root)
    }

    private func relaunchedDocument(in root: URL, id: UUID) throws -> (id: UUID, text: String, meta: ScratchMeta, reopening: Bool)? {
        try ScratchStore(root: root).open().first { $0.id == id }
    }

    func meta(_ date: Date, window: Int, tab: Int) -> ScratchMeta {
        ScratchMeta(createdAt: date, updatedAt: date, windowIndex: window, tabIndex: tab)
    }

}

private extension JSONEncoder {
    static var scratch: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }
}

private extension JSONDecoder {
    static var scratch: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }
}

private func moveReplacing(source: URL, destination: URL) throws {
    let fileManager = FileManager.default
    if fileManager.fileExists(atPath: destination.path) {
        _ = try fileManager.replaceItemAt(destination, withItemAt: source)
    } else {
        try fileManager.moveItem(at: source, to: destination)
    }
}

private struct RecoveryJournalProbe: Decodable {
    let activeFinalSidecarCommitted: Bool
    let closedSidecarCleanupCommitted: Bool
    let finalSource: Data?

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        activeFinalSidecarCommitted = try container.decodeIfPresent(Bool.self, forKey: .activeFinalSidecarCommitted) ?? false
        closedSidecarCleanupCommitted = try container.decodeIfPresent(Bool.self, forKey: .closedSidecarCleanupCommitted) ?? false
        if let source = try container.decodeIfPresent(String.self, forKey: .finalSource) {
            finalSource = Data(base64Encoded: source)
        } else {
            finalSource = nil
        }
    }

    private enum CodingKeys: String, CodingKey {
        case activeFinalSidecarCommitted
        case closedSidecarCleanupCommitted
        case finalSource
    }
}

@Suite(.serialized)
struct ScratchTransitionRootTests {
    private func makeStore() throws -> (ScratchStore, URL) {
        try ScratchStoreTests().makeStore()
    }

    private func meta(_ date: Date) -> ScratchMeta {
        ScratchStoreTests().meta(date, window: 0, tab: 0)
    }

    @Test func ordinaryReaderPreservesIdentityThenAdmitsTheNextCheckpoint() throws {
        let (initial, root) = try makeStore()
        let id = UUID(), unrelated = UUID()
        let original = ScratchMeta(createdAt: Date(timeIntervalSince1970: 10.25),
            updatedAt: Date(timeIntervalSince1970: 11.75), windowIndex: 3, tabIndex: 2)
        try initial.save(id: unrelated, text: "Other placement", meta: ScratchMeta(
            createdAt: Date(timeIntervalSince1970: 8), updatedAt: Date(timeIntervalSince1970: 8),
            windowIndex: 3, tabIndex: 3))
        try initial.save(id: id, text: "e\u{65}\u{301} original A\n", meta: original)
        let committed = try JSONDecoder.scratch.decode(ScratchMeta.self,
            from: Data(contentsOf: root.appendingPathComponent("\(id.uuidString).json")))

        // A new Store is the process boundary. This is an ordinary active
        // document, not an incomplete Reopen or an archive identity witness.
        let reader = ScratchStore(root: root)
        let restored = try #require(reader.open().first { $0.id == id })
        #expect(Data(restored.text.utf8) == Data("e\u{65}\u{301} original A\n".utf8))
        #expect(restored.meta == committed)
        #expect(!restored.reopening)
        #expect(try reader.open().map(\.id) == [id, unrelated])
        var newer = restored.meta
        newer.updatedAt = Date(timeIntervalSince1970: 20)
        let receipt = try reader.save(id: id, text: "edited B", meta: newer)
        #expect(receipt.meta == newer)

        let finalReader = ScratchStore(root: root)
        let final = try #require(finalReader.open().first { $0.id == id })
        #expect(final.text == "edited B")
        #expect(final.meta == newer)
        #expect(!final.reopening)
        try finalReader.close(id: id, acceptedText: final.text, acceptedMeta: final.meta)
        #expect(try finalReader.recentlyClosed().map(\.id) == [id])
    }

    @Test func exactAcceptedRetryResumesPreMarkerAndCompletedArchive() throws {
        let id = UUID()
        let (store, root) = try makeStore()
        try store.save(id: id, text: "Exact accepted A\n", meta: meta(Date(timeIntervalSince1970: 91)))
        let accepted = try #require(store.open().first)
        let gated = TestFlag()
        let pending = ScratchStore(root: root, now: Date.init)
        pending.atomicWriteHook = { data, url in
            if !gated.value { gated.value = true; throw CocoaError(.fileWriteUnknown) }
            try data.write(to: url, options: .atomic)
        }
        #expect(throws: CocoaError(.fileWriteUnknown)) {
            try pending.close(id: id, acceptedText: accepted.text, acceptedMeta: accepted.meta)
        }
        try store.recoverAcceptedArchive(id: id, acceptedText: accepted.text, acceptedMeta: accepted.meta)
        let closed = root.appendingPathComponent("Closed/\(id.uuidString).json")
        let first = try Data(contentsOf: closed)
        #expect(first.isEmpty == false)
        try store.recoverAcceptedArchive(id: id, acceptedText: accepted.text, acceptedMeta: accepted.meta)
        #expect(try Data(contentsOf: closed) == first)
        #expect(try String(contentsOf: root.appendingPathComponent("Closed/\(id.uuidString).md"), encoding: .utf8) == accepted.text)
    }

    @Test func pendingAcceptedArchiveRejectsAnEmptyReplacement() throws {
        let id = UUID()
        let (store, root) = try makeStore()
        try store.save(id: id, text: "Accepted nonempty A\n", meta: meta(Date(timeIntervalSince1970: 92)))
        let accepted = try #require(store.open().first)
        try store.markArchivePending(id: id)
        try Data().write(to: root.appendingPathComponent("\(id.uuidString).md"))
        let active = root.appendingPathComponent("\(id.uuidString).md")
        let sidecar = root.appendingPathComponent("\(id.uuidString).json")
        let activeBytes = try Data(contentsOf: active)
        let activeSidecar = try Data(contentsOf: sidecar)
        #expect(throws: ScratchStoreError.staleWrite) {
            try store.close(id: id, acceptedText: accepted.text, acceptedMeta: accepted.meta)
        }
        #expect(try Data(contentsOf: active) == activeBytes)
        #expect(try Data(contentsOf: sidecar) == activeSidecar)
        for attempt in 1...2 {
            try store.recoverAcceptedArchive(id: id, acceptedText: accepted.text, acceptedMeta: accepted.meta)
            #expect(try store.recentlyClosed().map(\.title) == ["Accepted nonempty A"])
            #expect(try store.open().isEmpty)
            #expect(try Data(contentsOf: active) == activeBytes, "Retry \(attempt) preserves unrelated Active Markdown")
            #expect(try Data(contentsOf: sidecar) == activeSidecar, "Retry \(attempt) preserves unrelated Active Sidecar")
        }
    }

    @Test(arguments: ["initial", "afterActiveMarker", "afterClosedMarkdown"])
    func archiveRecoveryOfPairedReplacementSurvivesRelaunch(boundary: String) throws {
        let id = UUID()
        let (store, root) = try makeStore()
        _ = try store.save(id: id, text: "Accepted A\n", meta: meta(Date(timeIntervalSince1970: 91)))
        let accepted = try #require(store.open().first)
        let active = root.appendingPathComponent("\(id.uuidString).md")
        let sidecar = root.appendingPathComponent("\(id.uuidString).json")
        let closedSidecar = root.appendingPathComponent("Closed/\(id.uuidString).json")
        let closedMarkdown = root.appendingPathComponent("Closed/\(id.uuidString).md")
        let staged = root.appendingPathComponent("Closed/\(id.uuidString).md.pending")
        if boundary == "afterActiveMarker" {
            let interrupted = ScratchStore(root: root)
            interrupted.atomicWriteHook = { data, url in
                if url == closedSidecar,
                   (try? JSONDecoder.scratch.decode(ScratchMeta.self, from: data))?.archiveContentSHA256 != nil {
                    throw CocoaError(.fileWriteUnknown)
                }
                try data.write(to: url, options: .atomic)
            }
            #expect(throws: CocoaError(.fileWriteUnknown)) { try interrupted.markArchivePending(id: id) }
            #expect(!FileManager.default.fileExists(atPath: closedSidecar.path))
        } else {
            try store.markArchivePending(id: id)
        }
        for url in [sidecar, closedSidecar] {
            guard FileManager.default.fileExists(atPath: url.path) else {
                #expect(boundary == "afterActiveMarker" && url == closedSidecar)
                continue
            }
            let pending = try #require(try readMeta(url))
            #expect(pending.archivePending == true)
            #expect(pending.archiveContentSHA256 == witnessDigest(Data(accepted.text.utf8)), "\(boundary) writes the witness to \(url.lastPathComponent)")
        }
        try Data("Unrelated B\n".utf8).write(to: active)
        // A replacement carries the original identity without A's pending
        // authority. Neither its Markdown nor its Sidecar can be rewritten.
        let activeReplacementSidecar = boundary == "afterActiveMarker" ? try Data(contentsOf: sidecar) : try JSONEncoder.scratch.encode(accepted.meta)
        try activeReplacementSidecar.write(to: sidecar)
        if boundary == "afterClosedMarkdown" {
            let interrupted = ScratchStore(root: root)
            interrupted.atomicWriteHook = { data, url in
                if url == closedSidecar { throw CocoaError(.fileWriteUnknown) }
                try data.write(to: url, options: .atomic)
            }
            #expect(throws: CocoaError(.fileWriteUnknown)) {
                try interrupted.recoverAcceptedArchive(id: id, acceptedText: accepted.text, acceptedMeta: accepted.meta)
            }
            #expect(try Data(contentsOf: closedMarkdown) == Data(accepted.text.utf8))
        }
        for attempt in 1...2 {
            // prepareLaunch supplies no accepted in-memory snapshot.
            try ScratchStore(root: root).recoverAcceptedArchives()
            #expect(try ScratchStore(root: root).open().isEmpty)
            let closed = try ScratchStore(root: root).recentlyClosed()
            #expect(closed.count == 1)
            #expect(closed.first?.id == id)
            #expect(closed.first?.title == "Accepted A")
            #expect(try Data(contentsOf: active) == Data("Unrelated B\n".utf8), "Retry \(attempt) preserves replacement Markdown")
            #expect(try Data(contentsOf: sidecar) == activeReplacementSidecar, "Retry \(attempt) preserves replacement Sidecar")
            #expect(try Data(contentsOf: closedMarkdown) == Data(accepted.text.utf8))
            #expect(try readMeta(closedSidecar)?.archivePending == nil)
            #expect(try readMeta(closedSidecar)?.archiveContentSHA256 == nil)
            #expect(FileManager.default.fileExists(atPath: staged.path), "The exact accepted bytes remain available for retry")
        }
    }

    @Test(arguments: ["missing", "missingActive", "mismatchedClosed", "mismatchedActive", "malformedClosed", "malformedActive", "decomposedStaging", "invalidStaging", "mismatchedClosedBytes", "invalidClosedBytes"])
    func pairedReplacementRelaunchRejectsUnauthenticatedSource(defect: String) throws {
        let id = UUID()
        let (store, root) = try makeStore()
        _ = try store.save(id: id, text: "Caf\u{00e9}\n", meta: meta(Date(timeIntervalSince1970: 91)))
        let accepted = try #require(store.open().first)
        try store.markArchivePending(id: id)
        let active = root.appendingPathComponent("\(id.uuidString).md")
        let sidecar = root.appendingPathComponent("\(id.uuidString).json")
        let closedSidecar = root.appendingPathComponent("Closed/\(id.uuidString).json")
        let staged = root.appendingPathComponent("Closed/\(id.uuidString).md.pending")
        if defect == "decomposedStaging" {
            try Data("Cafe\u{0301}\n".utf8).write(to: staged)
        } else if defect == "invalidStaging" {
            try Data([0xff]).write(to: staged)
        } else if defect == "mismatchedClosedBytes" || defect == "invalidClosedBytes" {
            try (defect == "invalidClosedBytes" ? Data([0xff]) : Data("Different Closed".utf8))
                .write(to: root.appendingPathComponent("Closed/\(id.uuidString).md"))
        } else {
            var closed = try #require(try readMeta(closedSidecar))
            var pendingActive = try #require(try readMeta(sidecar))
            if defect == "missing" { closed.archiveContentSHA256 = nil }
            if defect == "missingActive" { pendingActive.archiveContentSHA256 = nil }
            if defect == "mismatchedClosed" { closed.archiveContentSHA256 = String(repeating: "0", count: 64) }
            if defect == "mismatchedActive" { pendingActive.archiveContentSHA256 = String(repeating: "1", count: 64) }
            if defect == "malformedClosed" { closed.archiveContentSHA256 = "not-a-SHA-256" }
            if defect == "malformedActive" { pendingActive.archiveContentSHA256 = String(repeating: "A", count: 64) }
            try JSONEncoder.scratch.encode(closed).write(to: closedSidecar)
            try JSONEncoder.scratch.encode(pendingActive).write(to: sidecar)
            if defect != "mismatchedActive" && defect != "missingActive" && defect != "malformedActive" {
                try Data("Unrelated B\n".utf8).write(to: active)
                try JSONEncoder.scratch.encode(accepted.meta).write(to: sidecar)
            }
        }
        let before = try scratchTreeSnapshot(root)
        #expect(throws: ScratchStoreError.staleWrite) {
            try ScratchStore(root: root).recoverAcceptedArchives()
        }
        #expect(try scratchTreeSnapshot(root) == before)
        #expect(try ScratchStore(root: root).recentlyClosed().isEmpty)
    }

    @Test func archiveWitnessNeverEscapesIntoSaveOrReopenIdentity() throws {
        let id = UUID()
        let (store, root) = try makeStore()
        let original = meta(Date(timeIntervalSince1970: 93))
        _ = try store.save(id: id, text: "Original A\n", meta: original)
        try store.markArchivePending(id: id)
        try store.recoverAcceptedArchives()
        #expect(try readMeta(root.appendingPathComponent("Closed/\(id.uuidString).json"))?.archiveContentSHA256 == nil)
        #expect(try readMeta(root.appendingPathComponent("\(id.uuidString).json")) == nil)

        let staged = try store.reopen(id: id)
        #expect(staged.meta.archiveContentSHA256 == nil)
        #expect(try readMeta(root.appendingPathComponent("\(id.uuidString).json"))?.archiveContentSHA256 == nil)
        let finished = try store.finishReopen(id: id, text: staged.text, committedMeta: staged.meta).meta
        #expect(finished.archiveContentSHA256 == nil)
        #expect(try readMeta(root.appendingPathComponent("\(id.uuidString).json"))?.archiveContentSHA256 == nil)
        let saved = try store.save(id: id, text: "New checkpoint\n", meta: finished)
        #expect(saved.meta.archiveContentSHA256 == nil)
        #expect(try readMeta(root.appendingPathComponent("\(id.uuidString).json"))?.archiveContentSHA256 == nil)
        try store.close(id: id, acceptedText: "New checkpoint\n", acceptedMeta: saved.meta)
        let final = try #require(try readMeta(root.appendingPathComponent("Closed/\(id.uuidString).json")))
        #expect(final.archivePending == nil)
        #expect(final.archiveContentSHA256 == nil)
    }

    @Test func cleanSidecarDigestLeakageCannotStageAnArchive() throws {
        let id = UUID()
        let (store, root) = try makeStore()
        let original = meta(Date(timeIntervalSince1970: 93))
        _ = try store.save(id: id, text: "Active Source\n", meta: original)
        var leaked = original
        leaked.archiveContentSHA256 = witnessDigest(Data("Active Source\n".utf8))
        try JSONEncoder.scratch.encode(leaked).write(to: root.appendingPathComponent("\(id.uuidString).json"))
        let before = try scratchTreeSnapshot(root)
        #expect(throws: ScratchStoreError.staleWrite) { try store.markArchivePending(id: id) }
        #expect(throws: ScratchStoreError.staleWrite) { try store.recoverAcceptedArchives() }
        #expect(try scratchTreeSnapshot(root) == before)
        #expect(try store.open().map(\.text) == ["Active Source\n"])
    }

    /// Includes directory placement and every file's bytes, including internals
    /// which a public open/RecentlyClosed result cannot expose.
    private func scratchTreeSnapshot(_ root: URL) throws -> [String: Data] {
        let manager = FileManager.default
        let paths = try manager.subpathsOfDirectory(atPath: root.path).sorted()
        var result: [String: Data] = [:]
        for path in paths {
            let url = root.appendingPathComponent(path)
            var directory: ObjCBool = false
            #expect(manager.fileExists(atPath: url.path, isDirectory: &directory))
            // A trailing slash distinguishes a directory from a zero-byte file.
            result[directory.boolValue ? path + "/" : path] = directory.boolValue ? Data() : try Data(contentsOf: url)
        }
        return result
    }

    @Test(arguments: ["missing", "malformed", "mismatched"])
    func missingActiveSidecarCannotLaunderPendingClosedDigest(defect: String) throws {
        let id = UUID()
        let (store, root) = try makeStore()
        let original = meta(Date(timeIntervalSince1970: 91))
        _ = try store.save(id: id, text: "Accepted A\n", meta: original)
        let accepted = try #require(store.open().first)
        try store.markArchivePending(id: id)
        try FileManager.default.removeItem(at: root.appendingPathComponent("\(id.uuidString).json"))
        let closedSidecar = root.appendingPathComponent("Closed/\(id.uuidString).json")
        var pending = try #require(try readMeta(closedSidecar))
        switch defect {
        case "missing": pending.archiveContentSHA256 = nil
        case "malformed": pending.archiveContentSHA256 = "not-a-SHA-256"
        default: pending.archiveContentSHA256 = String(repeating: "0", count: 64)
        }
        try JSONEncoder.scratch.encode(pending).write(to: closedSidecar)
        let before = try scratchTreeSnapshot(root)
        #expect(throws: ScratchStoreError.staleWrite) { try ScratchStore(root: root).recoverAcceptedArchives() }
        // Session accepted in memory must not erase a corrupt pending witness.
        #expect(throws: ScratchStoreError.staleWrite) {
            try ScratchStore(root: root).recoverAcceptedArchive(id: id, acceptedText: accepted.text, acceptedMeta: accepted.meta)
        }
        #expect(try scratchTreeSnapshot(root) == before)
        #expect(try ScratchStore(root: root).recentlyClosed().isEmpty)
    }

    @Test func rawActiveDuplicateWithAnAuthenticatedPendingClosedCanRecover() throws {
        let id = UUID()
        let (store, root) = try makeStore()
        _ = try store.save(id: id, text: "Accepted A\n", meta: meta(Date(timeIntervalSince1970: 91)))
        try store.markArchivePending(id: id)
        try FileManager.default.removeItem(at: root.appendingPathComponent("\(id.uuidString).json"))
        let relaunched = ScratchStore(root: root)
        try relaunched.recoverAcceptedArchives()
        #expect(try relaunched.open().isEmpty)
        #expect(try relaunched.recentlyClosed().map(\.title) == ["Accepted A"])
        #expect(try Data(contentsOf: root.appendingPathComponent("Closed/\(id.uuidString).md")) == Data("Accepted A\n".utf8))
    }

    @Test func predecessorDualPendingWithoutDigestRecoversOnlyExactSource() throws {
        let id = UUID()
        let (store, root) = try makeStore()
        _ = try store.save(id: id, text: "Legacy A\n", meta: meta(Date(timeIntervalSince1970: 91)))
        try store.markArchivePending(id: id)
        for url in [root.appendingPathComponent("\(id.uuidString).json"),
                    root.appendingPathComponent("Closed/\(id.uuidString).json")] {
            var predecessor = try #require(try readMeta(url))
            predecessor.archiveContentSHA256 = nil
            #expect(predecessor.archivePending == true)
            try JSONEncoder.scratch.encode(predecessor).write(to: url)
        }
        let relaunched = ScratchStore(root: root)
        try relaunched.recoverAcceptedArchives()
        #expect(try relaunched.open().isEmpty)
        #expect(try relaunched.recentlyClosed().map(\.title) == ["Legacy A"])
        #expect(try Data(contentsOf: root.appendingPathComponent("Closed/\(id.uuidString).md")) == Data("Legacy A\n".utf8))
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("Closed/\(id.uuidString).md.pending").path))
    }

    @Test(arguments: ["source", "identity"])
    func predecessorDualPendingRejectsAReplacement(defect: String) throws {
        let id = UUID()
        let (store, root) = try makeStore()
        _ = try store.save(id: id, text: "Legacy A\n", meta: meta(Date(timeIntervalSince1970: 91)))
        try store.markArchivePending(id: id)
        let activeSidecar = root.appendingPathComponent("\(id.uuidString).json")
        for url in [activeSidecar, root.appendingPathComponent("Closed/\(id.uuidString).json")] {
            var predecessor = try #require(try readMeta(url))
            predecessor.archiveContentSHA256 = nil
            try JSONEncoder.scratch.encode(predecessor).write(to: url)
        }
        if defect == "source" {
            try Data("Replacement B\n".utf8).write(to: root.appendingPathComponent("\(id.uuidString).md"))
        } else {
            var replacement = try #require(try readMeta(activeSidecar))
            replacement.tabIndex += 1
            try JSONEncoder.scratch.encode(replacement).write(to: activeSidecar)
        }
        let before = try scratchTreeSnapshot(root)
        #expect(throws: ScratchStoreError.staleWrite) { try ScratchStore(root: root).recoverAcceptedArchives() }
        #expect(try scratchTreeSnapshot(root) == before)
        #expect(try ScratchStore(root: root).recentlyClosed().isEmpty)
    }

    @Test(arguments: ["active", "closed"])
    func pairedReplacementRelaunchRefusesAPartialDigestBearingMarker(marker: String) throws {
        let id = UUID()
        let (store, root) = try makeStore()
        _ = try store.save(id: id, text: "Accepted A\n", meta: meta(Date(timeIntervalSince1970: 91)))
        let accepted = try #require(store.open().first)
        try store.markArchivePending(id: id)
        let active = root.appendingPathComponent("\(id.uuidString).md")
        let sidecar = root.appendingPathComponent("\(id.uuidString).json")
        let closedSidecar = root.appendingPathComponent("Closed/\(id.uuidString).json")
        let staged = root.appendingPathComponent("Closed/\(id.uuidString).md.pending")
        var broken = try #require(try readMeta(marker == "active" ? sidecar : closedSidecar))
        broken.archiveContentSHA256 = nil
        try JSONEncoder.scratch.encode(broken).write(to: marker == "active" ? sidecar : closedSidecar)
        let protected = [active, sidecar, closedSidecar, staged]
        let before = try Dictionary(uniqueKeysWithValues: protected.map { ($0, try Data(contentsOf: $0)) })
        #expect(throws: ScratchStoreError.staleWrite) {
            try ScratchStore(root: root).recoverAcceptedArchives()
        }
        #expect(try Dictionary(uniqueKeysWithValues: protected.map { ($0, try Data(contentsOf: $0)) }) == before)
        #expect(try readMeta(sidecar)?.archivePending == true)
        #expect(try readMeta(closedSidecar)?.archiveContentSHA256 != nil || marker == "closed")
        #expect(try ScratchStore(root: root).recentlyClosed().isEmpty)
        _ = accepted
    }

    @Test func retainedEmptyFinalSidecarWithACommittedCleanupReceiptCanRecover() throws {
        let id = UUID()
        let (store, root) = try makeStore()
        try store.save(id: id, text: "Original A\n", meta: meta(Date(timeIntervalSince1970: 61)))
        try store.close(id: id)
        let staged = try store.reopen(id: id)
        let admitted = try store.save(id: id, text: "", meta: staged.meta).meta
        let activeSidecar = root.appendingPathComponent("\(id.uuidString).json")
        let interrupted = ScratchStore(root: root, now: Date.init, move: moveReplacing,
            cleanup: { url in
                if url == activeSidecar { throw CocoaError(.fileWriteUnknown) }
                try FileManager.default.removeItem(at: url)
            })
        #expect(throws: CocoaError(.fileWriteUnknown)) {
            try interrupted.finishReopen(id: id, text: "", committedMeta: admitted)
        }
        let activeData = try Data(contentsOf: activeSidecar)
        #expect(try JSONDecoder.scratch.decode(ScratchMeta.self, from: activeData).reopeningToken == nil)
        let journal = root.appendingPathComponent("Closed/\(id.uuidString).json.reopening")
        let object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: journal)) as? [String: Any])
        #expect(object["activeFinalSidecarCommitted"] as? Bool == true)
        #expect(object["closedSidecarCleanupCommitted"] as? Bool == true)
        let reopened = try #require(ScratchStore(root: root).open().first)
        #expect(reopened.id == id)
        #expect(reopened.text.isEmpty)
        #expect(reopened.reopening)
        #expect(try Data(contentsOf: activeSidecar) == activeData)
    }

    @Test(arguments: ["original", "cleanupReceipt"])
    func committedEmptyRetainedActiveSidecarRequiresOriginalAndCleanupReceipt(protection: String) throws {
        let id = UUID()
        let (store, root) = try makeStore()
        try store.save(id: id, text: "Original A\n", meta: meta(Date(timeIntervalSince1970: 61)))
        try store.close(id: id)
        let staged = try store.reopen(id: id)
        let admitted = try store.save(id: id, text: "", meta: staged.meta).meta
        let journal = root.appendingPathComponent("Closed/\(id.uuidString).json.reopening")
        let activeSidecar = root.appendingPathComponent("\(id.uuidString).json")
        let closedSidecar = root.appendingPathComponent("Closed/\(id.uuidString).json")
        let reached = TestFlag()
        let interrupted = ScratchStore(root: root, now: Date.init,
            move: moveReplacing,
            cleanup: { url in
                try FileManager.default.removeItem(at: url)
                if url == closedSidecar {
                    reached.value = true
                    throw CocoaError(.fileWriteUnknown)
                }
            })
        #expect(throws: CocoaError(.fileWriteUnknown)) {
            try interrupted.finishReopen(id: id, text: "", committedMeta: admitted)
        }
        #expect(reached.value)
        var object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: journal)) as? [String: Any])
        #expect(object["activeFinalSidecarCommitted"] as? Bool == true)
        #expect(object["closedSidecarCleanupCommitted"] as? Bool == false)
        let activeData = try Data(contentsOf: activeSidecar)
        #expect(try JSONDecoder.scratch.decode(ScratchMeta.self, from: activeData).reopeningToken == nil)
        if protection == "original" {
            object["originalSource"] = nil
        }
        try JSONSerialization.data(withJSONObject: object).write(to: journal)
        #expect(try ScratchStore(root: root).open().isEmpty)
        #expect(throws: ScratchStoreError.staleWrite) { try ScratchStore(root: root).reopen(id: id) }
        #expect(try Data(contentsOf: activeSidecar) == activeData)
    }

    @Test func legacyJournalDefaultsAndGenuineHalfStagedMenuRetry() throws {
        let id = UUID()
        let (store, root) = try makeStore()
        try store.save(id: id, text: "Legacy original\n", meta: meta(Date(timeIntervalSince1970: 93)))
        try store.close(id: id)
        _ = try store.reopen(id: id)
        let journal = root.appendingPathComponent("Closed/\(id.uuidString).json.reopening")
        var legacy = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: journal)) as? [String: Any])
        for field in ["originalSource", "finalSidecar", "finalSource", "activeFinalSidecarCommitted", "closedSidecarCleanupCommitted", "emptyCheckpoint", "failNextJournalWrite"] {
            legacy.removeValue(forKey: field)
        }
        try JSONSerialization.data(withJSONObject: legacy).write(to: journal)
        // The actual legacy setup stopped after its Active JSON commit.
        try FileManager.default.removeItem(at: root.appendingPathComponent("\(id.uuidString).md"))
        #expect(try ScratchStore(root: root).hasUnresolvedReopen(id: id))
        let retry = try ScratchStore(root: root).reopen(id: id)
        #expect(retry.text == "Legacy original\n")
        try ScratchStore(root: root).finishReopen(id: id, text: retry.text, committedMeta: retry.meta)
        #expect(try !store.hasUnresolvedReopen(id: id))
    }

    @Test(arguments: ["originalMove", "closedSidecarCleanup"])
    func genuineLegacyJournalRetryPreservesBoundOriginalAcrossCleanup(boundary: String) throws {
        let id = UUID()
        let (store, root) = try makeStore()
        let originalText = "Legacy original\n"
        try store.save(id: id, text: originalText, meta: meta(Date(timeIntervalSince1970: 93)))
        try store.close(id: id)
        _ = try store.reopen(id: id)
        let journal = root.appendingPathComponent("Closed/\(id.uuidString).json.reopening")
        var legacy = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: journal)) as? [String: Any])
        for field in ["originalSource", "finalSidecar", "finalSource", "activeFinalSidecarCommitted", "closedSidecarCleanupCommitted", "emptyCheckpoint", "failNextJournalWrite"] {
            legacy.removeValue(forKey: field)
        }
        try JSONSerialization.data(withJSONObject: legacy).write(to: journal)
        try FileManager.default.removeItem(at: root.appendingPathComponent("\(id.uuidString).md"))
        let relaunched = ScratchStore(root: root)
        let retry = try relaunched.reopen(id: id)
        #expect(retry.text == originalText)
        let originalClosed = root.appendingPathComponent("Closed/\(id.uuidString).md")
        let originalSidecar = try Data(contentsOf: root.appendingPathComponent("Closed/\(id.uuidString).json"))
        let held = root.appendingPathComponent("\(id.uuidString).reopened")
        let reached = TestFlag()
        let interrupted = ScratchStore(root: root, now: Date.init,
            move: { source, destination in
                try moveReplacing(source: source, destination: destination)
                if boundary == "originalMove", source == originalClosed, destination == held {
                    reached.value = true
                    throw CocoaError(.fileWriteUnknown)
                }
            }, cleanup: { url in
                try FileManager.default.removeItem(at: url)
                if boundary == "closedSidecarCleanup",
                    url == root.appendingPathComponent("Closed/\(id.uuidString).json") {
                    reached.value = true
                    throw CocoaError(.fileWriteUnknown)
                }
            })
        #expect(throws: CocoaError(.fileWriteUnknown)) {
            try interrupted.finishReopen(id: id, text: originalText, committedMeta: retry.meta)
        }
        #expect(reached.value)
        #expect(!FileManager.default.fileExists(atPath: originalClosed.path))
        #expect(try Data(contentsOf: held) == Data(originalText.utf8))
        #expect(try Data(contentsOf: root.appendingPathComponent("\(id.uuidString).md")) == Data(originalText.utf8))
        let checkpoint = try JSONDecoder().decode(RecoveryJournalProbe.self, from: Data(contentsOf: journal))
        #expect(checkpoint.closedSidecarCleanupCommitted == false)
        #expect(checkpoint.activeFinalSidecarCommitted == (boundary == "closedSidecarCleanup"))
        if boundary == "originalMove" {
            #expect(try Data(contentsOf: root.appendingPathComponent("Closed/\(id.uuidString).json")) == originalSidecar)
        } else {
            #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("Closed/\(id.uuidString).json").path))
        }

        // Binding legacy bytes is durable before cleanup. Missing cleanup
        // metadata is never a cleanup receipt: the exact held original remains
        // the ownership witness until this retry's complete final commit.
        let resumed = ScratchStore(root: root)
        let restored = try #require(resumed.open().first)
        #expect(restored.text == originalText && restored.reopening)
        try resumed.finishReopen(id: id, text: originalText, committedMeta: restored.meta)
        #expect(try resumed.open().first?.reopening == false)
        #expect(!FileManager.default.fileExists(atPath: journal.path))
        #expect(!FileManager.default.fileExists(atPath: held.path))
        #expect(try Data(contentsOf: root.appendingPathComponent("\(id.uuidString).md")) == Data(originalText.utf8))
    }

    @Test func recoveryEpochAloneRejectsAnAdmittedWriterButNotAnotherID() async throws {
        let id = UUID(), unrelated = UUID()
        let (store, _) = try makeStore()
        try store.save(id: id, text: "A", meta: meta(Date(timeIntervalSince1970: 94)))
        try store.save(id: unrelated, text: "B", meta: meta(Date(timeIntervalSince1970: 94)))
        let accepted = try #require(store.open().first { $0.id == id })
        let reached = TestFlag(), release = TestFlag()
        store.beforeSaveLock = {
            reached.value = true
            while !release.value { Thread.sleep(forTimeInterval: 0.001) }
        }
        let worker = Task<Error?, Never> {
            do {
                try store.save(id: id, text: "Admitted old A", meta: meta(Date(timeIntervalSince1970: 95))) { true }
                return nil
            } catch { return error }
        }
        while !reached.value { try await Task.sleep(nanoseconds: 1_000_000) }
        try store.recoverAcceptedArchive(id: id, acceptedText: accepted.text, acceptedMeta: accepted.meta)
        store.beforeSaveLock = nil
        release.value = true
        let failure = try #require(await worker.value)
        #expect(throws: ScratchStoreError.staleWrite) { throw failure }
        try store.save(id: unrelated, text: "Independent B", meta: meta(Date(timeIntervalSince1970: 96)))
        #expect(try store.open().first { $0.id == unrelated }?.text == "Independent B")
    }
    @Test func aPredicateChangedAfterAdmissionStillRejectsItsWriter() async throws {
        let (store, _) = try makeStore()
        let id = UUID()
        let accepted = meta(Date(timeIntervalSince1970: 94))
        try store.save(id: id, text: "A", meta: accepted)
        let reached = TestFlag(), release = TestFlag(), predicate = TestFlag()
        predicate.value = true
        store.beforeSaveLock = {
            reached.value = true
            while !release.value { Thread.sleep(forTimeInterval: 0.001) }
            // This is the same admitted Store epoch; only the owner changed.
            predicate.value = false
        }
        let worker = Task<Error?, Never> {
            do { try store.save(id: id, text: "B", meta: accepted) { predicate.value }; return nil }
            catch { return error }
        }
        while !reached.value { try await Task.sleep(nanoseconds: 1_000_000) }
        release.value = true
        let failure = try #require(await worker.value)
        #expect(throws: ScratchStoreError.staleWrite) { throw failure }
        #expect(try store.open().first?.text == "A")
    }

    @Test(arguments: ["beforeActiveMarkdown", "beforeFinalSidecar", "afterFinalSidecar", "afterMarkdownMove"])
    func genuineLegacyCommitBoundariesPreserveTheirOriginal(boundary: String) throws {
        do {
            let id = UUID()
            let (store, root) = try makeStore()
            try store.save(id: id, text: "Legacy original\n", meta: meta(Date(timeIntervalSince1970: 93)))
            try store.close(id: id)
            let staged = try store.reopen(id: id)
            let journal = root.appendingPathComponent("Closed/\(id.uuidString).json.reopening")
            let active = root.appendingPathComponent("\(id.uuidString).md")
            let closedMarkdown = root.appendingPathComponent("Closed/\(id.uuidString).md")
            let closedSidecar = root.appendingPathComponent("Closed/\(id.uuidString).json")
            if boundary == "beforeActiveMarkdown" { try FileManager.default.removeItem(at: active) }
            var legacy = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: journal)) as? [String: Any])
            for field in ["originalSource", "finalSidecar", "finalSource", "activeFinalSidecarCommitted", "closedSidecarCleanupCommitted", "emptyCheckpoint", "failNextJournalWrite"] {
                legacy.removeValue(forKey: field)
            }
            try JSONSerialization.data(withJSONObject: legacy).write(to: journal)
            if boundary == "afterFinalSidecar" || boundary == "afterMarkdownMove" {
                var final = staged.meta
                final.reopeningToken = nil
                try JSONEncoder.scratch.encode(final).write(to: closedSidecar)
            }
            if boundary == "afterMarkdownMove" {
                try moveReplacing(source: closedMarkdown, destination: root.appendingPathComponent("\(id.uuidString).reopened"))
            }
            let relaunched = ScratchStore(root: root)
            let retry = boundary == "beforeActiveMarkdown" ? try relaunched.reopen(id: id) :
                (try relaunched.open().first.map { ($0.text, $0.meta) })!
            #expect(retry.0 == "Legacy original\n")
            try relaunched.finishReopen(id: id, text: retry.0, committedMeta: retry.1)
            #expect(try relaunched.open().first?.reopening == false)
            #expect(!FileManager.default.fileExists(atPath: journal.path))
        }
    }

    @Test func genuineLegacyJournalCannotOwnSubstitutedOriginalBytes() throws {
        for finalSidecar in [false, true] {
            let id = UUID()
            let (store, root) = try makeStore()
            try store.save(id: id, text: "Legacy A\n", meta: meta(Date(timeIntervalSince1970: 93)))
            try store.close(id: id)
            let staged = try store.reopen(id: id)
            let journal = root.appendingPathComponent("Closed/\(id.uuidString).json.reopening")
            var legacy = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: journal)) as? [String: Any])
            for field in ["originalSource", "finalSidecar", "finalSource", "activeFinalSidecarCommitted", "closedSidecarCleanupCommitted", "emptyCheckpoint", "failNextJournalWrite"] {
                legacy.removeValue(forKey: field)
            }
            try JSONSerialization.data(withJSONObject: legacy).write(to: journal)
            if finalSidecar {
                var final = staged.meta
                final.reopeningToken = nil
                try JSONEncoder.scratch.encode(final).write(to: root.appendingPathComponent("Closed/\(id.uuidString).json"))
            }
            let source = root.appendingPathComponent("Closed/\(id.uuidString).md")
            try Data("Unowned substitution B".utf8).write(to: source)
            #expect(throws: ScratchStoreError.staleWrite) { _ = try ScratchStore(root: root).reopen(id: id) }
            #expect(try Data(contentsOf: source) == Data("Unowned substitution B".utf8))
        }
    }

    @Test func completedEmptyReopenRetiresPairOnlyAfterItsFinalCommits() throws {
        let id = UUID()
        let (store, root) = try makeStore()
        try store.save(id: id, text: "Original A\n", meta: meta(Date(timeIntervalSince1970: 110)))
        try store.close(id: id)
        let staged = try store.reopen(id: id)
        try store.save(id: id, text: "", meta: staged.meta)
        let interrupted = ScratchStore(root: root)
        let blocked = TestFlag()
        let committedFinal = TestFlag()
        interrupted.atomicWriteHook = { data, url in
            let isFinal = url == root.appendingPathComponent("\(id.uuidString).json") &&
                (try? JSONDecoder.scratch.decode(ScratchMeta.self, from: data).reopeningToken) == .some(nil)
            if isFinal && !blocked.value && !committedFinal.value {
                committedFinal.value = true
                try data.write(to: url, options: .atomic)
                throw CocoaError(.fileWriteUnknown)
            }
            try data.write(to: url, options: .atomic)
        }
        var newer = try #require(interrupted.open().first?.meta)
        newer.updatedAt = Date(timeIntervalSince1970: 111)
        newer = try interrupted.save(id: id, text: "", meta: newer).meta
        #expect(throws: CocoaError(.fileWriteUnknown)) {
            try interrupted.finishReopen(id: id, text: "", committedMeta: newer)
        }
        #expect(committedFinal.value)
        #expect(try ScratchStore(root: root).open().first?.text.isEmpty == true)
        #expect(try ScratchStore(root: root).hasUnresolvedReopen(id: id))
        blocked.value = true
        let receipt = try interrupted.finishReopen(id: id, text: "", committedMeta: newer)
        let retry = ScratchStore(root: root)
        #expect(receipt.disposition == .retired)
        #expect(try retry.open().isEmpty)
        #expect(try retry.recentlyClosed().isEmpty)
        #expect(try !retry.hasUnresolvedReopen(id: id))
    }

    @Test func survivingActiveReopenNeverOverwritesOriginalMetadataBeforeProof() throws {
        let id = UUID()
        let (store, root) = try makeStore()
        let original = meta(Date(timeIntervalSince1970: 110))
        try store.save(id: id, text: "Prefinish A\n", meta: original)
        try store.close(id: id)
        let staged = try store.reopen(id: id)
        let originalSidecar = root.appendingPathComponent("Closed/\(id.uuidString).json")
        let originalMetadata = try Data(contentsOf: originalSidecar)
        var admitted = staged.meta
        admitted.updatedAt = Date(timeIntervalSince1970: 115)
        try JSONEncoder.scratch.encode(admitted).write(to: root.appendingPathComponent("\(id.uuidString).json"))
        // This is an exact admitted Source with a successfully newer Active
        // checkpoint. The Closed Sidecar is still the original identity.
        try ScratchStore(root: root).save(id: id, text: staged.text, meta: admitted)
        #expect(try Data(contentsOf: originalSidecar) == originalMetadata)
        let retry = ScratchStore(root: root)
        let receipt = try retry.finishReopen(id: id, text: staged.text, committedMeta: admitted)
        #expect(receipt.disposition == .active)
        #expect(try retry.open().first?.text == staged.text)
        #expect(try !retry.hasUnresolvedReopen(id: id))
    }

    @Test(arguments: [false, true])
    func redundantClosedSidecarLossAfterAnExactFinalPreservesCompletion(held: Bool) throws {
        let id = UUID()
        let (store, root) = try makeStore()
        try store.save(id: id, text: "Committed final A\n", meta: meta(Date(timeIntervalSince1970: 110)))
        try store.close(id: id)
        var staged = try store.reopen(id: id)
        staged.meta.updatedAt = Date(timeIntervalSince1970: 115)
        staged.meta = try store.save(id: id, text: staged.text, meta: staged.meta).meta
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("Closed/\(id.uuidString).md").path), "saved Reopen original before final")
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("\(id.uuidString).reopened").path), "no held copy before final")
        let interrupted = ScratchStore(root: root, now: Date.init,
            move: { source, destination in
                try moveReplacing(source: source, destination: destination)
            }, cleanup: { url in
                try FileManager.default.removeItem(at: url)
                if url == root.appendingPathComponent("Closed/\(id.uuidString).json") {
                    throw CocoaError(.fileWriteUnknown)
                }
            })
        #expect(throws: CocoaError(.fileWriteUnknown)) {
            try interrupted.finishReopen(id: id, text: staged.text, committedMeta: staged.meta)
        }
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("Closed/\(id.uuidString).json").path), "the original Sidecar must have been removed")
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("Closed/\(id.uuidString).md").path), "this original Sidecar-retirement boundary holds the original")
        // The committed final is durable; only its redundant original Sidecar
        // was retired. The optional held Source must be the exact original.
        let retry = ScratchStore(root: root)
        let reopen = try retry.reopen(id: id)
        #expect(reopen.text == staged.text)
        let receipt = try retry.finishReopen(id: id, text: staged.text, committedMeta: reopen.meta)
        #expect(receipt.disposition == .active)
        #expect(try retry.open().first?.text == staged.text)
        #expect(try !retry.hasUnresolvedReopen(id: id))
    }

    @Test func interruptedNonemptySaveRetainsAnAuthenticatedEmptyCheckpoint() throws {
        let id = UUID()
        let (store, root) = try makeStore()
        try store.save(id: id, text: "Original A", meta: meta(Date(timeIntervalSince1970: 10)))
        try store.close(id: id)
        let staged = try store.reopen(id: id)
        try store.save(id: id, text: "", meta: staged.meta)
        let interrupted = ScratchStore(root: root)
        interrupted.atomicWriteHook = { data, url in
            if url == root.appendingPathComponent("\(id.uuidString).md"),
               data == Data("Uncommitted B".utf8) { throw CocoaError(.fileWriteUnknown) }
            try data.write(to: url, options: .atomic)
        }
        var newer = staged.meta
        newer.updatedAt = Date(timeIntervalSince1970: 100)
        #expect(throws: CocoaError(.fileWriteUnknown)) {
            try interrupted.save(id: id, text: "Uncommitted B", meta: newer)
        }
        let restored = try #require(ScratchStore(root: root).open().first)
        #expect(restored.text.isEmpty && restored.reopening)
        let relaunched = ScratchStore(root: root)
        let retry = try relaunched.reopen(id: id)
        #expect(retry.text.isEmpty)
        try relaunched.finishReopen(id: id, text: retry.text, committedMeta: retry.meta)
        #expect(try relaunched.open().isEmpty)
    }
}

private func readMeta(_ url: URL) throws -> ScratchMeta? {
    guard FileManager.default.fileExists(atPath: url.path) else { return nil }
    return try JSONDecoder.scratch.decode(ScratchMeta.self, from: Data(contentsOf: url))
}

private func witnessDigest(_ bytes: Data) -> String {
    SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
}

private final class TestFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = false
    var value: Bool {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); stored = newValue; lock.unlock() }
    }
}

private final class TestError: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: (any Error)?
    var error: (any Error)? {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); stored = newValue; lock.unlock() }
    }
}

private final class TestClock: @unchecked Sendable {
    var date: Date
    init(date: Date) { self.date = date }
}

private final class MoveFailures: @unchecked Sendable {
    private let lock = NSLock()
    private var remaining = 1
    func consumeFailure() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard remaining > 0 else { return false }
        remaining -= 1
        return true
    }
}
