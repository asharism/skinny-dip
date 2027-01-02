import Foundation
import Testing
@testable import MarkdownCore

/// Pinned Documents: an ordered list of bookmarks in UserDefaults (#136).
struct PinStoreTests {
    @Test func pinAddsInOrderAndPersists() throws {
        let (defaults, fake) = Self.make()
        let store = PinStore(defaults: defaults, bookmarks: fake)
        let a = URL(fileURLWithPath: "/docs/a.md")
        let b = URL(fileURLWithPath: "/docs/b.md")
        try store.pin(a)
        try store.pin(b)
        try store.pin(a)
        #expect(store.urls == [a, b])
        #expect(store.isPinned(a))

        let reloaded = PinStore(defaults: defaults, bookmarks: fake)
        #expect(reloaded.resolveAll() == [a, b])
    }

    @Test func failedNewPinDoesNotAppendAndSameURLCanRetry() throws {
        let (defaults, fake) = Self.make()
        let store = PinStore(defaults: defaults, bookmarks: fake)
        let existing = URL(fileURLWithPath: "/docs/existing.md")
        let new = URL(fileURLWithPath: "/docs/new.md")
        try store.pin(existing)
        let storedBefore = defaults.array(forKey: PinStore.defaultsKey) as? [Data]

        fake.bookmarkError = CocoaError(.fileWriteNoPermission)
        #expect(throws: CocoaError.self) { try store.pin(new) }
        #expect(store.urls == [existing])
        #expect((defaults.array(forKey: PinStore.defaultsKey) as? [Data]) == storedBefore)

        fake.bookmarkError = nil
        try store.pin(new)
        #expect(store.urls == [existing, new])
        #expect(store.isPinned(new))
    }

    @Test func unpinRemovesOnlyThatFile() throws {
        let (defaults, fake) = Self.make()
        let store = PinStore(defaults: defaults, bookmarks: fake)
        let a = URL(fileURLWithPath: "/docs/a.md")
        let b = URL(fileURLWithPath: "/docs/b.md")
        try store.pin(a)
        try store.pin(b)
        store.unpin(a)
        #expect(store.urls == [b])
        #expect(!store.isPinned(a))
        #expect(PinStore(defaults: defaults, bookmarks: fake).resolveAll() == [b])
    }

    @Test func reorderFollowsTheTabs() throws {
        let (defaults, fake) = Self.make()
        let store = PinStore(defaults: defaults, bookmarks: fake)
        let a = URL(fileURLWithPath: "/docs/a.md")
        let b = URL(fileURLWithPath: "/docs/b.md")
        let c = URL(fileURLWithPath: "/docs/c.md")
        for url in [a, b, c] { try store.pin(url) }
        store.reorder([c, a])
        #expect(store.urls == [c, a, b])
        #expect(PinStore(defaults: defaults, bookmarks: fake).resolveAll() == [c, a, b])
    }

    @Test func closingUnpinsButQuittingDoesNot() throws {
        let (defaults, fake) = Self.make()
        let store = PinStore(defaults: defaults, bookmarks: fake)
        let a = URL(fileURLWithPath: "/docs/a.md")
        try store.pin(a)
        store.noteClosed(a, terminating: true)
        #expect(store.isPinned(a))
        store.noteClosed(a, terminating: false)
        #expect(!store.isPinned(a))
    }

    @Test func staleBookmarkIsMadeAgainAndKeepsItsPlace() throws {
        let (defaults, fake) = Self.make()
        let store = PinStore(defaults: defaults, bookmarks: fake)
        let a = URL(fileURLWithPath: "/docs/a.md")
        let b = URL(fileURLWithPath: "/docs/b.md")
        try store.pin(a)
        try store.pin(b)
        let moved = URL(fileURLWithPath: "/elsewhere/a renamed.md")
        fake.move(a, to: moved)

        let relaunched = PinStore(defaults: defaults, bookmarks: fake)
        #expect(relaunched.resolveAll() == [moved, b])
        #expect(relaunched.isPinned(moved))
        // The fresh bookmark no longer needs the move to resolve.
        let stored = defaults.array(forKey: PinStore.defaultsKey) as? [Data]
        #expect(stored?.first == fake.bookmarkData(for: moved))
    }

    @Test func unresolvableBookmarkIsDroppedSilently() throws {
        let (defaults, fake) = Self.make()
        let store = PinStore(defaults: defaults, bookmarks: fake)
        let a = URL(fileURLWithPath: "/docs/a.md")
        let b = URL(fileURLWithPath: "/docs/b.md")
        try store.pin(a)
        try store.pin(b)
        fake.delete(a)

        let relaunched = PinStore(defaults: defaults, bookmarks: fake)
        #expect(relaunched.resolveAll() == [b])
        #expect((defaults.array(forKey: PinStore.defaultsKey) as? [Data])?.count == 1)
    }

    @Test func noteMovedKeepsAnOpenRenamedFilePinned() throws {
        let (defaults, fake) = Self.make()
        let store = PinStore(defaults: defaults, bookmarks: fake)
        let a = URL(fileURLWithPath: "/docs/a.md")
        try store.pin(a)
        let renamed = URL(fileURLWithPath: "/docs/b.md")
        fake.move(a, to: renamed)
        store.noteMoved(from: a, to: renamed)
        #expect(store.isPinned(renamed))
        #expect(!store.isPinned(a))
    }

    /// A safe save replaces the file; the bookmark is made again from the
    /// current path, so a rename after it still resolves.
    @Test func refreshBookmarkFollowsAReplacedFile() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("PinStoreTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let a = folder.appendingPathComponent("a.md")
        try Data("a".utf8).write(to: a)
        let defaults = UserDefaults(suiteName: "PinStoreTests-\(UUID().uuidString)")!
        let store = PinStore(defaults: defaults, bookmarks: PlainBookmarks())
        try store.pin(a)

        // Replace the file the way a safe save does: a new file moved over it.
        let temp = folder.appendingPathComponent("temp.md")
        try Data("saved".utf8).write(to: temp)
        _ = try FileManager.default.replaceItemAt(a, withItemAt: temp)
        store.refreshBookmark(for: a)
        let renamed = folder.appendingPathComponent("renamed.md")
        try FileManager.default.moveItem(at: a, to: renamed)

        let resolved = PinStore(defaults: defaults, bookmarks: PlainBookmarks()).resolveAll()
        #expect(resolved.count == 1)
        #expect(resolved.first.map { PinStore.same($0, renamed) } == true)
    }

    /// Real bookmarks on disk: a renamed file still resolves; a deleted or
    /// trashed one doesn't.
    @Test func plainBookmarksFollowARenameAndSkipADeletedFile() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("PinStoreTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let a = folder.appendingPathComponent("a.md")
        let b = folder.appendingPathComponent("b.md")
        try Data("a".utf8).write(to: a)
        try Data("b".utf8).write(to: b)
        let defaults = UserDefaults(suiteName: "PinStoreTests-\(UUID().uuidString)")!
        let store = PinStore(defaults: defaults, bookmarks: PlainBookmarks())
        try store.pin(a)
        try store.pin(b)

        let renamed = folder.appendingPathComponent("a renamed.md")
        try FileManager.default.moveItem(at: a, to: renamed)
        try FileManager.default.removeItem(at: b)

        let resolved = PinStore(defaults: defaults, bookmarks: PlainBookmarks()).resolveAll()
        #expect(resolved.count == 1)
        #expect(resolved.first.map { PinStore.same($0, renamed) } == true)
    }

    @Test func trashedFileCountsAsDeleted() {
        #expect(PinStore.isInTrash(URL(fileURLWithPath: "/Users/me/.Trash/a.md")))
        #expect(!PinStore.isInTrash(URL(fileURLWithPath: "/Users/me/Documents/a.md")))
    }

    private static func make() -> (UserDefaults, FakeBookmarks) {
        (UserDefaults(suiteName: "PinStoreTests-\(UUID().uuidString)")!, FakeBookmarks())
    }
}

/// A bookmark is the path it was made for; `move` and `delete` change what it resolves to.
private final class FakeBookmarks: PinBookmarking {
    private var moves: [String: String] = [:]
    private var deleted: Set<String> = []
    var bookmarkError: Error?

    func bookmarkData(for url: URL) -> Data { Data(url.path.utf8) }

    func bookmark(for url: URL) throws -> Data {
        if let bookmarkError { throw bookmarkError }
        return bookmarkData(for: url)
    }

    func resolve(_ bookmark: Data) throws -> (url: URL, isStale: Bool) {
        let path = String(decoding: bookmark, as: UTF8.self)
        guard !deleted.contains(path) else { throw CocoaError(.fileNoSuchFile) }
        if let moved = moves[path] { return (URL(fileURLWithPath: moved), true) }
        return (URL(fileURLWithPath: path), false)
    }

    func move(_ url: URL, to new: URL) { moves[url.path] = new.path }
    func delete(_ url: URL) { deleted.insert(url.path) }
}
