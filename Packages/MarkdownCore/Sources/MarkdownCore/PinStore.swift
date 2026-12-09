import Foundation

/// Makes and resolves the bookmarks a `PinStore` keeps. The app uses app-scoped
/// security-scoped bookmarks (the sandbox only lets it reopen a file through
/// one); tests use plain bookmarks or a fake.
public protocol PinBookmarking {
    func bookmark(for url: URL) throws -> Data
    /// The file the bookmark points at now, and whether the bookmark should be
    /// made again. Throws when the file is gone (deleted, trashed, unreachable).
    func resolve(_ bookmark: Data) throws -> (url: URL, isStale: Bool)
}

/// Pinned Documents (GLOSSARY): saved files whose Tabs reopen on every launch.
/// An ordered list of bookmarks in `UserDefaults`, never paths, so a moved or
/// renamed file stays pinned. Not thread-safe; the app uses it on the main actor.
public final class PinStore {
    public static let defaultsKey = "pinnedDocuments"

    private struct Pin {
        var bookmark: Data
        var url: URL
    }

    private let defaults: UserDefaults
    private let key: String
    private let bookmarks: PinBookmarking
    private var pins: [Pin] = []

    /// Reads the stored list. Nothing is resolved until `resolveAll`, so a pin
    /// whose bookmark was never resolved this session has no URL yet.
    public init(defaults: UserDefaults, key: String = PinStore.defaultsKey, bookmarks: PinBookmarking) {
        self.defaults = defaults
        self.key = key
        self.bookmarks = bookmarks
        let stored = defaults.array(forKey: key) as? [Data] ?? []
        pins = stored.map { Pin(bookmark: $0, url: URL(fileURLWithPath: "/dev/null/unresolved")) }
    }

    /// Pinned files in order, as last resolved or pinned this session.
    public var urls: [URL] { pins.map(\.url) }

    public func isPinned(_ url: URL) -> Bool {
        index(of: url) != nil
    }

    /// Adds `url` at the end of the list. Pinning a file already pinned does nothing.
    public func pin(_ url: URL) throws {
        guard index(of: url) == nil else { return }
        let bookmark = try bookmarks.bookmark(for: url)
        pins.append(Pin(bookmark: bookmark, url: url))
        save()
    }

    public func unpin(_ url: URL) {
        guard let index = index(of: url) else { return }
        pins.remove(at: index)
        save()
    }

    /// A pinned Tab closed. Quitting closes every window, so a close while the
    /// app terminates keeps the pin; any other close unpins.
    public func noteClosed(_ url: URL, terminating: Bool) {
        guard !terminating else { return }
        unpin(url)
    }

    /// An open pinned file moved or was renamed. The bookmark already follows
    /// it; this keeps `isPinned` matching the document's new URL.
    public func noteMoved(from old: URL, to new: URL) {
        guard let index = index(of: old) else { return }
        pins[index].url = new
        if let bookmark = try? bookmarks.bookmark(for: new) {
            pins[index].bookmark = bookmark
            save()
        }
    }

    /// Makes the bookmark of a pinned file again from its current URL. A save
    /// that replaces the file (NSDocument's safe save) gives it a new file ID,
    /// and a bookmark to the old one can't follow a later rename.
    public func refreshBookmark(for url: URL) {
        guard let index = index(of: url), let bookmark = try? bookmarks.bookmark(for: url) else { return }
        pins[index].url = url
        guard bookmark != pins[index].bookmark else { return }
        pins[index].bookmark = bookmark
        save()
    }

    /// Puts the pins in the order of `urls` (the Tabs left to right); pins not
    /// in `urls` keep their relative order after them.
    public func reorder(_ urls: [URL]) {
        var ordered: [Pin] = []
        for url in urls {
            if let index = pins.firstIndex(where: { Self.same($0.url, url) }),
               !ordered.contains(where: { Self.same($0.url, url) }) {
                ordered.append(pins[index])
            }
        }
        let rest = pins.filter { pin in !ordered.contains { Self.same($0.url, pin.url) } }
        let next = ordered + rest
        guard next.map(\.bookmark) != pins.map(\.bookmark) || next.map(\.url) != pins.map(\.url) else { return }
        pins = next
        save()
    }

    /// Resolves every pin, in order. A stale bookmark is made again; a pin whose
    /// file can't be found is dropped from the list. Returns the files to open.
    @discardableResult
    public func resolveAll() -> [URL] {
        var resolved: [Pin] = []
        for pin in pins {
            guard let (url, isStale) = try? bookmarks.resolve(pin.bookmark) else { continue }
            guard !resolved.contains(where: { Self.same($0.url, url) }) else { continue }
            var bookmark = pin.bookmark
            if isStale, let fresh = try? bookmarks.bookmark(for: url) {
                bookmark = fresh
            }
            resolved.append(Pin(bookmark: bookmark, url: url))
        }
        pins = resolved
        save()
        return urls
    }

    private func index(of url: URL) -> Int? {
        pins.firstIndex { Self.same($0.url, url) }
    }

    private func save() {
        defaults.set(pins.map(\.bookmark), forKey: key)
    }

    /// Two URLs name the same file once standardized and symlinks are resolved
    /// (`/var` and `/private/var` are the same folder).
    public static func same(_ a: URL, _ b: URL) -> Bool {
        a.standardizedFileURL.resolvingSymlinksInPath().path == b.standardizedFileURL.resolvingSymlinksInPath().path
    }

    /// True for a file in a Trash folder. A trashed file's bookmark still
    /// resolves, to the Trash; a pin treats it as deleted.
    public static func isInTrash(_ url: URL) -> Bool {
        url.standardizedFileURL.pathComponents.contains(".Trash")
    }
}

/// Plain bookmarks: no security scope. Tests and unsandboxed tools use this.
public struct PlainBookmarks: PinBookmarking {
    public init() {}

    public func bookmark(for url: URL) throws -> Data {
        try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    public func resolve(_ bookmark: Data) throws -> (url: URL, isStale: Bool) {
        var stale = false
        let url = try URL(resolvingBookmarkData: bookmark, options: [.withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale)
        guard !PinStore.isInTrash(url), FileManager.default.fileExists(atPath: url.path) else {
            throw CocoaError(.fileNoSuchFile)
        }
        return (url, stale)
    }
}
