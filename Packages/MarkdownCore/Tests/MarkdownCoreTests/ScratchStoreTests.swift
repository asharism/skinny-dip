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

    @Test func reopenMovesTheFileBackAndASecondReopenThrows() throws {
        let (store, root) = try makeStore()
        let id = UUID()
        try store.save(id: id, text: "back", meta: meta(Date(timeIntervalSince1970: 10), window: 2, tab: 3))
        try store.close(id: id)
        let restored = try store.reopen(id: id)
        #expect(restored.text == "back")
        #expect(restored.meta.closedAt == nil)
        #expect(restored.meta.windowIndex == 2)
        try store.finishReopen(id: id, text: restored.text, committedMeta: restored.meta)
        #expect(try store.recentlyClosed().isEmpty)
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

        #expect(throws: (any Error).self) { try stagedStore.reopen(id: id) }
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
        let restored = try store.reopen(id: id)
        #expect(restored.text == text)
        #expect(restored.meta.windowIndex == 2)
        #expect(restored.meta.tabIndex == 3)
        #expect(restored.meta.createdAt == original.createdAt)
        #expect(restored.meta.closedAt == nil)
        #expect(try store.recentlyClosed().map(\.id) == [id])

        #expect(throws: (any Error).self) {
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

    @Test func interruptedCommitSidecarRetainsClosedBytesAndCanFinishAfterRelaunch() throws {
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

        #expect(throws: (any Error).self) {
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

        #expect(throws: (any Error).self) {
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
        #expect(throws: (any Error).self) {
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

        #expect(throws: (any Error).self) { try store.reopen(id: id) }
        #expect(try store.open().map(\.text) == ["later active text"])
        #expect(try String(contentsOf: closed.appendingPathComponent("\(id.uuidString).md"), encoding: .utf8) == "closed text")
        for name in ["md", "json"] {
            try FileManager.default.removeItem(at: root.appendingPathComponent("\(id.uuidString).\(name)"))
        }
        #expect(try store.open().isEmpty)
        #expect(try store.reopen(id: id).text == "closed text")
    }

    @Test func closeInvalidatesAnActuallyAdmittedStaleWriter() throws {
        let (store, _) = try makeStore()
        let id = UUID()
        let gate = TestFlag()
        let admitted = DispatchSemaphore(value: 0)
        let proceed = DispatchSemaphore(value: 0)
        let writerFinished = DispatchSemaphore(value: 0)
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
        }
        closer.start()
        #expect(invalidated.wait(timeout: .now() + 5) == .success)
        proceed.signal()
        #expect(writerFinished.wait(timeout: .now() + 5) == .success)
        #expect(closeError.error == nil)
        let error = try #require(writerError.error)
        #expect(throws: ScratchStoreError.staleWrite) { throw error }
        #expect(try store.open().isEmpty)
        #expect(try store.recentlyClosed().map(\.title) == ["newest Source"])
    }

    @Test func checkpointCloseExpiresOlderWritersAndAFailedCloseKeepsTheNewestActive() throws {
        let (store, root) = try makeStore()
        let id = UUID()
        let closed = root.appendingPathComponent("Closed", isDirectory: true)
        let blocked = closed.appendingPathComponent("\(id.uuidString).json.tmp", isDirectory: true)
        try store.save(id: id, text: "old checkpoint", meta: meta(Date(), window: 0, tab: 0))
        try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: true)
        try Data("occupant".utf8).write(to: blocked.appendingPathComponent("occupant"))
        defer { _ = try? FileManager.default.removeItem(at: blocked) }

        #expect(throws: (any Error).self) {
            try store.close(id: id, text: "newest source", meta: meta(Date(), window: 2, tab: 3)) { true }
        }
        #expect(try store.open().map(\.text) == ["newest source"])
        #expect(try store.open().first?.meta.windowIndex == 2)
        #expect(try store.open().first?.meta.tabIndex == 3)
        #expect(try store.recentlyClosed().isEmpty)

        try FileManager.default.removeItem(at: blocked)
        try store.close(id: id, text: "newest source", meta: meta(Date(), window: 2, tab: 3)) { true }
        #expect(throws: ScratchStoreError.staleWrite) {
            try store.save(id: id, text: "stale write", meta: meta(Date(), window: 2, tab: 3)) { false }
        }
        #expect(try store.open().isEmpty)
        #expect(try store.recentlyClosed().map(\.title) == ["newest source"])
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
        let (store, _) = try makeStore()
        let id = UUID()
        try store.save(id: id, text: "gone", meta: meta(Date(timeIntervalSince1970: 10), window: 0, tab: 0))
        try store.discard(id: id)
        #expect(try store.open().isEmpty)
        #expect(try store.recentlyClosed().isEmpty)
        try store.save(id: id, text: "gone", meta: meta(Date(timeIntervalSince1970: 10), window: 0, tab: 0))
        try store.close(id: id)
        try store.discard(id: id)
        #expect(try store.recentlyClosed().isEmpty)
        #expect(try store.recentlyClosed().isEmpty)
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
        #expect(opened[0].meta.createdAt == clock)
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

    private func makeStore(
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

    private func meta(_ date: Date, window: Int, tab: Int) -> ScratchMeta {
        ScratchMeta(createdAt: date, updatedAt: date, windowIndex: window, tabIndex: tab)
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

private final class TestFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = true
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
