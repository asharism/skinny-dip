import Foundation

/// Sidecar for a Scratch Document: dates and window placement (ADR-0007).
/// Older sidecars may still hold `undoHistory` keys from the removed
/// CodeMirror editor; decoding ignores them.
public struct ScratchMeta: Codable, Equatable, Sendable {
    public var createdAt: Date
    public var updatedAt: Date
    public var closedAt: Date?
    public var windowIndex: Int
    public var tabIndex: Int
    /// Identifies the staged copy during the disk commit of Reopen. Ordinary
    /// saves clear it, so an unrelated same-ID document cannot finish old work.
    public var reopeningToken: UUID?

    public init(
        createdAt: Date,
        updatedAt: Date,
        closedAt: Date? = nil,
        windowIndex: Int,
        tabIndex: Int,
        reopeningToken: UUID? = nil
    ) {
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.closedAt = closedAt
        self.windowIndex = windowIndex
        self.tabIndex = tabIndex
        self.reopeningToken = reopeningToken
    }

    public static func recovered(now: Date) -> ScratchMeta {
        ScratchMeta(createdAt: now, updatedAt: now, windowIndex: 0, tabIndex: 0)
    }
}

public enum ScratchStoreError: Error, Equatable {
    case notFound
    case alreadyOpen
    case staleWrite
}

/// Scratch Documents on disk: `<root>/<uuid>.md` plus a JSON sidecar, and
/// Recently Closed under `<root>/Closed/`. The root and the clock are injected
/// so tests use a temporary directory. Writes are atomic.
public final class ScratchStore: @unchecked Sendable {
    public let root: URL
    private let now: @Sendable () -> Date
    private let lock = NSLock()
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private var move: @Sendable (_ source: URL, _ destination: URL) throws -> Void

    public init(root: URL, now: @escaping @Sendable () -> Date = Date.init) {
        self.root = root
        self.now = now
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        self.encoder = encoder
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        self.decoder = decoder
        move = ScratchStore.moveReplacing
    }

    /// A filesystem seam used only by exact interruption regressions.
    convenience init(
        root: URL,
        now: @escaping @Sendable () -> Date,
        move: @escaping @Sendable (_ source: URL, _ destination: URL) throws -> Void
    ) {
        self.init(root: root, now: now)
        self.move = move
    }

    public func save(id: UUID, text: String, meta: ScratchMeta) throws {
        try save(id: id, text: text, meta: meta, ifCurrent: { true })
    }

    /// Admission is evaluated before taking the Store lock: a synchronous close
    /// or quit can invalidate an already-admitted task while that task waits for
    /// disk. Once admitted, the write finishes under the lock; a following close
    /// therefore writes its newer checkpoint after it, not the other way around.
    public func save(
        id: UUID,
        text: String,
        meta: ScratchMeta,
        ifCurrent predicate: @Sendable () -> Bool
    ) throws {
        guard predicate() else { throw ScratchStoreError.staleWrite }
        try perform {
            try saveUnlocked(id: id, text: text, meta: meta)
        }
    }

    public func open() throws -> [(id: UUID, text: String, meta: ScratchMeta, reopening: Bool)] {
        try perform {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let urls = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            var documents: [(id: UUID, text: String, meta: ScratchMeta, reopening: Bool)] = []
            for url in urls {
                guard url.pathExtension == "md", let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent) else {
                    continue
                }
                guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
                var meta = readMeta(id: id, in: root) ?? .recovered(now: now())
                let backup = reopenRecoveryURL(id)
                let recovery = try? readRecovery(id)
                let transactionExists = recovery != nil
                let committed = FileManager.default.fileExists(atPath: committedMarkdownURL(id).path)
                let closedMeta = readMeta(id: id, in: closedDirectory())
                if !transactionExists && FileManager.default.fileExists(atPath: backup.path) {
                    try? FileManager.default.removeItem(at: backup)
                }
                var reopened = false
                if let recovery, committed || closedMeta?.closedAt != nil {
                    meta = recovery.meta
                    reopened = true
                }
                documents.append((id: id, text: text, meta: meta, reopening: reopened))
            }
            documents.sort { lhs, rhs in
                if lhs.meta.windowIndex != rhs.meta.windowIndex {
                    return lhs.meta.windowIndex < rhs.meta.windowIndex
                }
                return lhs.meta.tabIndex < rhs.meta.tabIndex
            }
            return documents
        }
    }

    /// Moves a non-empty scratch into `Closed/` and stamps `closedAt`. Missing or
    /// empty documents are left alone.
    public func close(id: UUID) throws {
        try perform { try closeFromActive(id: id) }
    }

    /// The final live checkpoint and the Recently Closed move are one ownership
    /// transition. An older admitted write either finishes before this lock or
    /// is refused by its snapshot predicate after the caller clears that snapshot.
    /// Invalidate ownership before taking the lock, for the same reason as `save`:
    /// a synchronous final checkpoint must not wait for an earlier disk write and
    /// then allow a waiting old task to overwrite it.
    public func close(
        id: UUID,
        text: String,
        meta: ScratchMeta,
        ifCurrent predicate: @Sendable () -> Bool
    ) throws {
        guard predicate() else { throw ScratchStoreError.staleWrite }
        try perform {
            try saveUnlocked(id: id, text: text, meta: meta)
            try closeFromActive(id: id)
        }
    }

    public func recentlyClosed(limit: Int = 20) throws -> [(id: UUID, title: String, closedAt: Date)] {
        try perform {
            let closed = closedDirectory()
            guard FileManager.default.fileExists(atPath: closed.path) else { return [] }
            let urls = try FileManager.default.contentsOfDirectory(at: closed, includingPropertiesForKeys: nil)
            var entries: [(id: UUID, title: String, closedAt: Date)] = []
            for url in urls {
                guard url.pathExtension == "md", let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent) else {
                    continue
                }
                guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
                let meta = readMeta(id: id, in: closed) ?? .recovered(now: now())
                let closedAt = meta.closedAt ?? now()
                entries.append((id: id, title: DocumentTitle.suggested(from: text), closedAt: closedAt))
            }
            entries.sort { $0.closedAt > $1.closedAt }
            return Array(entries.prefix(max(0, limit)))
        }
    }

    /// Reopens by copying into a complete active checkpoint. The original
    /// Recently Closed pair stays byte-identical until that commit succeeds.
    public func reopen(id: UUID) throws -> (text: String, meta: ScratchMeta) {
        try perform {
            let closed = closedDirectory()
            let source = markdownURL(id, in: closed)
            guard let text = try? String(contentsOf: source, encoding: .utf8) else { throw ScratchStoreError.notFound }
            var meta = readMeta(id: id, in: closed) ?? .recovered(now: now())
            let activeMarkdown = markdownURL(id, in: root)
            let activeSidecar = sidecarURL(id, in: root)
            guard !FileManager.default.fileExists(atPath: activeMarkdown.path) else {
                throw ScratchStoreError.alreadyOpen
            }
            meta.closedAt = nil
            meta.reopeningToken = UUID()
            let previousSidecar = try? Data(contentsOf: sidecarURL(id, in: closed))
            let backup = reopenRecoveryURL(id)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            do {
                // Original text and dates stay in Recently Closed until the
                // attach-time commit. This record also makes a half-staged
                // checkpoint recoverable, without confusing it with a new file.
                try atomicWrite(try encoder.encode(ReopenRecovery(previousSidecar: previousSidecar, meta: meta)), to: backup)
                try atomicWrite(try encoder.encode(meta), to: activeSidecar)
                try atomicWrite(Data(text.utf8), to: activeMarkdown)
            } catch {
                _ = try? FileManager.default.removeItem(at: activeMarkdown)
                _ = try? FileManager.default.removeItem(at: activeSidecar)
                _ = try? FileManager.default.removeItem(at: backup)
                throw error
            }
            return (text, meta)
        }
    }

    /// Commits Reopen only once the active checkpoint and its exact owner agree.
    /// Closed metadata is committed before the one Markdown move, with its
    /// original bytes available throughout. Active metadata is best effort after
    /// the commit: it must never turn a surviving Source into a lost document.
    public func finishReopen(id: UUID, text: String, committedMeta: ScratchMeta) throws {
        try perform {
            let closed = closedDirectory()
            let closedMarkdown = markdownURL(id, in: closed)
            let committedMarkdown = committedMarkdownURL(id)
            let committed = FileManager.default.fileExists(atPath: committedMarkdown.path)
            let originalClosed = FileManager.default.fileExists(atPath: closedMarkdown.path)
            guard committed || originalClosed else { throw ScratchStoreError.notFound }
            // After the Markdown commit but before cleanup, the only surviving
            // closed copy is the temporary committed file. It is still owned by
            // this transaction and must carry the exact Source before resuming.
            if committed,
               (try? String(contentsOf: committedMarkdown, encoding: .utf8)) != text {
                throw ScratchStoreError.staleWrite
            }
            guard let documentText = try? String(contentsOf: markdownURL(id, in: root), encoding: .utf8),
                  documentText == text,
                  let recovery = try? readRecovery(id),
                  recovery.meta.createdAt == committedMeta.createdAt else { throw ScratchStoreError.staleWrite }
            let activeSidecar = sidecarURL(id, in: root)
            if let current = readMeta(id: id, in: root) {
                guard current.reopeningToken != nil,
                      current.reopeningToken == committedMeta.reopeningToken,
                      current.reopeningToken == recovery.meta.reopeningToken else { throw ScratchStoreError.staleWrite }
            } else {
                // Only an already-moved Markdown may tolerate a missing or
                // corrupted active sidecar. The recovery record supplies identity.
                guard FileManager.default.fileExists(atPath: committedMarkdown.path) else { throw ScratchStoreError.staleWrite }
            }
            var final = committedMeta
            final.createdAt = recovery.meta.createdAt
            final.closedAt = nil
            final.reopeningToken = nil
            let bytes = try encoder.encode(final)
            if originalClosed {
                do {
                    try atomicWrite(bytes, to: sidecarURL(id, in: closed))
                    try move(closedMarkdown, committedMarkdown)
                } catch {
                    if let previous = recovery.previousSidecar {
                        try? atomicWrite(previous, to: sidecarURL(id, in: closed))
                    } else {
                        try? FileManager.default.removeItem(at: sidecarURL(id, in: closed))
                    }
                    throw error
                }
            }
            try? atomicWrite(bytes, to: activeSidecar)
            try? FileManager.default.removeItem(at: sidecarURL(id, in: closed))
            try? FileManager.default.removeItem(at: committedMarkdown)
            try? FileManager.default.removeItem(at: reopenRecoveryURL(id))
        }
    }

    public func discard(id: UUID) throws {
        try perform {
            try remove(id: id, in: root)
            try remove(id: id, in: closedDirectory())
        }
    }

    public func purgeClosed(olderThan days: Int = 30) throws {
        try perform {
            let closed = closedDirectory()
            guard FileManager.default.fileExists(atPath: closed.path) else { return }
            let cutoff = now().addingTimeInterval(-Double(days) * 24 * 60 * 60)
            let urls = try FileManager.default.contentsOfDirectory(at: closed, includingPropertiesForKeys: nil)
            for url in urls where url.pathExtension == "md" {
                guard let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent) else { continue }
                guard let closedAt = readMeta(id: id, in: closed)?.closedAt, closedAt < cutoff else { continue }
                try remove(id: id, in: closed)
            }
        }
    }

    private func saveUnlocked(id: UUID, text: String, meta: ScratchMeta) throws {
        var meta = meta
        meta.reopeningToken = nil
        if text.isEmpty {
            try remove(id: id, in: root)
            return
        }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try atomicWrite(try encoder.encode(meta), to: sidecarURL(id, in: root))
        try atomicWrite(Data(text.utf8), to: markdownURL(id, in: root))
    }

    private func closeFromActive(id: UUID) throws {
        let source = markdownURL(id, in: root)
        guard FileManager.default.fileExists(atPath: source.path) else { return }
        // A failed read is not an empty document. Keep the original bytes available
        // for a later restore rather than deleting them through `try? … ?? ""`.
        let text = try String(contentsOf: source, encoding: .utf8)
        if text.isEmpty {
            try remove(id: id, in: root)
            return
        }
        var meta = readMeta(id: id, in: root) ?? .recovered(now: now())
        meta.reopeningToken = nil
        meta.closedAt = now()
        let closed = closedDirectory()
        try FileManager.default.createDirectory(at: closed, withIntermediateDirectories: true)
        try atomicWrite(try encoder.encode(meta), to: sidecarURL(id, in: closed))
        try move(source, markdownURL(id, in: closed))
        try FileManager.default.removeItem(at: sidecarURL(id, in: root))
    }

    private func perform<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    private func closedDirectory() -> URL {
        root.appendingPathComponent("Closed", isDirectory: true)
    }

    private func markdownURL(_ id: UUID, in directory: URL) -> URL {
        directory.appendingPathComponent("\(id.uuidString).md")
    }

    private func sidecarURL(_ id: UUID, in directory: URL) -> URL {
        directory.appendingPathComponent("\(id.uuidString).json")
    }

    private struct ReopenRecovery: Codable {
        var previousSidecar: Data?
        var meta: ScratchMeta
    }

    private func committedMarkdownURL(_ id: UUID) -> URL {
        root.appendingPathComponent("\(id.uuidString).reopened")
    }

    private func reopenRecoveryURL(_ id: UUID) -> URL {
        sidecarURL(id, in: closedDirectory()).appendingPathExtension("reopening")
    }

    private func readRecovery(_ id: UUID) throws -> ReopenRecovery {
        try decoder.decode(ReopenRecovery.self, from: Data(contentsOf: reopenRecoveryURL(id)))
    }

    private func readMeta(id: UUID, in directory: URL) -> ScratchMeta? {
        let url = sidecarURL(id, in: directory)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? decoder.decode(ScratchMeta.self, from: data)
    }

    private func remove(id: UUID, in directory: URL) throws {
        let fileManager = FileManager.default
        for url in [markdownURL(id, in: directory), sidecarURL(id, in: directory)] {
            if fileManager.fileExists(atPath: url.path) {
                try fileManager.removeItem(at: url)
            }
        }
    }

    private func atomicWrite(_ data: Data, to url: URL) throws {
        let temporary = url.appendingPathExtension("tmp")
        try data.write(to: temporary, options: .atomic)
        try move(temporary, url)
    }

    private static func moveReplacing(source: URL, destination: URL) throws {
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: destination.path) {
            _ = try fileManager.replaceItemAt(destination, withItemAt: source)
        } else {
            try fileManager.moveItem(at: source, to: destination)
        }
    }
}
