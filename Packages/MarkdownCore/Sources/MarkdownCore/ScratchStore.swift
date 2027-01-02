import CryptoKit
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
    /// Set only after AppKit accepts a close and its durable archive begins.
    public var archivePending: Bool?
    /// SHA-256 of the exact staged UTF-8 bytes while archive authority is pending.
    /// This optional field decodes as nil from legacy Sidecars.
    public var archiveContentSHA256: String?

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
        self.archivePending = nil
        self.archiveContentSHA256 = nil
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

/// The identity which actually committed, not the caller's proposed dates or token.
/// Empty retirement has no Active checkpoint and cannot acknowledge a later close.
public struct ScratchStoreReceipt: Sendable, Equatable {
    public enum Disposition: Sendable { case active, archived, retired }
    public let id: UUID
    public let meta: ScratchMeta
    public let disposition: Disposition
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
    /// Exact pre-lock fault seam for the admitted-writer regression.
    var beforeSaveLock: (@Sendable () -> Void)?
    private var cleanup: (@Sendable (URL) throws -> Void)?
    // Protected by `lock`: any committed close rejects admitted older writers.

    private var saveEpochs: [UUID: Int] = [:]
    private var closeAdmission = Set<UUID>()
    /// Readable bytes actually returned by `open()` when their Sidecar was corrupt.
    /// This witness is never manufactured from the later save caller.
    private var recoveredSources: [UUID: Data] = [:]
    /// Exact injected failure for a named atomic checkpoint commit in tests.
    var atomicWriteHook: (@Sendable (Data, URL) throws -> Void)?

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

    convenience init(
        root: URL,
        now: @escaping @Sendable () -> Date,
        move: @escaping @Sendable (_ source: URL, _ destination: URL) throws -> Void,
        cleanup: @escaping @Sendable (_ url: URL) throws -> Void
    ) {
        self.init(root: root, now: now)
        self.move = move
        self.cleanup = cleanup
    }

    @discardableResult
    public func save(id: UUID, text: String, meta: ScratchMeta) throws -> ScratchStoreReceipt {
        try save(id: id, text: text, meta: meta, ifCurrent: { true })
    }

    /// Admission is evaluated once before waiting for the Store lock and then
    /// again under it. A close/quit can invalidate a writer that was already
    /// admitted but has not reached disk; it may synchronously overtake that
    /// writer without allowing the stale snapshot to overwrite the checkpoint.
    @discardableResult
    public func save(
        id: UUID,
        text: String,
        meta: ScratchMeta,
        ifCurrent predicate: @Sendable () -> Bool
    ) throws -> ScratchStoreReceipt {
        guard meta.reopeningToken == nil || hasReopenRecovery(id) else {
            throw ScratchStoreError.staleWrite
        }
        return try admittedSave(id: id) {
            guard predicate() else { throw ScratchStoreError.staleWrite }
            let admissionEpoch: Int = perform { saveEpoch(for: id) }
            beforeSaveLock?()
            return try perform {
                guard admissionEpoch == saveEpoch(for: id), predicate(),
                      meta.reopeningToken == nil || hasReopenRecovery(id) else { throw ScratchStoreError.staleWrite }
                return try saveUnlocked(id: id, text: text, meta: meta)
            }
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
                var meta: ScratchMeta
                if let stored = readMeta(id: id, in: root) {
                    // A pending Active pair still belongs to this close. Only
                    // Closed recovery may settle it, never enumeration as B.
                    guard stored.archivePending != true else { continue }
                    meta = stored
                } else {
                    // Never let a fresh recovery Date hide this archive's
                    // journal identity. Without an Active Sidecar, the
                    // token/final proof below restores it for finalization.
                    // Readable Markdown without its Active Sidecar is not owned
                    // by the Reopen token. Only a durable final with the exact
                    // Source and original provenance restores that checkpoint.
                    if let recovery = try? readRecovery(id), recovery.activeFinalSidecarCommitted,
                       let final = recovery.finalSidecar,
                       let committed = try? decoder.decode(ScratchMeta.self, from: final),
                       hasSource(recovery: recovery, id: id),
                       hasOriginalMetadata(recovery: recovery, id: id) {
                        meta = committed
                    } else {
                        // No Active metadata exists to associate with a Reopen.
                        // Its explicitly token-bound reconstruction belongs to
                        // `reopen`, not to an ordinary disk enumeration.
                        if FileManager.default.fileExists(atPath: reopenRecoveryURL(id).path) { continue }
                        // A replacement still requires the pending-archive
                        // authentication below; it never manufactures ownerless Source.
                        let modified = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
                        meta = ScratchMeta(createdAt: modified ?? now(), updatedAt: modified ?? now(), windowIndex: 0, tabIndex: 0)
                    }
                }
                guard let bytes = try? Data(contentsOf: url),
                      let text = String(data: bytes, encoding: .utf8) else { continue }
                if readMeta(id: id, in: root) == nil,
                   FileManager.default.fileExists(atPath: sidecarURL(id, in: root).path),
                   !FileManager.default.fileExists(atPath: reopenRecoveryURL(id).path) {
                    recoveredSources[id] = bytes
                }
                var reopened = false
                if FileManager.default.fileExists(atPath: reopenRecoveryURL(id).path),
                   let recovery = try? readRecovery(id) {
                    if let token = recovery.meta.reopeningToken {
                        if meta.reopeningToken == token, meta.createdAt == recovery.meta.createdAt {
                            meta.reopeningToken = token
                            reopened = true
                        } else if meta.reopeningToken == nil,
                                  meta.createdAt == recovery.meta.createdAt,
                                  (isFinalMeta(meta, recovery: recovery, id: id) ||
                                   (isCommittedFirstReopen(meta, recovery: recovery, id: id, source: bytes)) ||
                                   isInterruptedPreCommit(meta, recovery: recovery, id: id)) {
                            meta.reopeningToken = token
                            reopened = true
                        }
                    }
                }
                if let pending = readMeta(id: id, in: closedDirectory()),
                   pending.archivePending == true ||
                    FileManager.default.fileExists(atPath: pendingArchiveMarkdownURL(id).path) {
                    guard pendingArchiveMayExposeActive(id: id, accepted: pending, bytes: bytes)
                    else { continue }
                }
                documents.append((id: id, text: text, meta: meta, reopening: reopened))
            }
            // Empty Reopen checkpoints have a Sidecar but no Markdown. Only a
            // journal entry written by an explicit token save (or a committed
            // empty final) may restore them; an initial Reopen setup fault still
            // has to recover the original Closed bytes instead.
            for url in urls where url.pathExtension == "json" {
                guard let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent),
                      !FileManager.default.fileExists(atPath: markdownURL(id, in: root).path),
                      var meta = readMeta(id: id, in: root), meta.archivePending != true else { continue }
                guard let recovery = try? readRecovery(id),
                      let token = recovery.meta.reopeningToken,
                      meta.createdAt == recovery.meta.createdAt else { continue }
                let validEmpty = recovery.emptyCheckpoint && meta.reopeningToken == token
                guard validEmpty || isFinalMeta(meta, recovery: recovery, id: id) ||
                    isCommittedFirstReopen(meta, recovery: recovery, id: id, source: Data()) else { continue }
                meta.reopeningToken = token
                documents.append((id: id, text: "", meta: meta, reopening: true))
            }
            for name in try contentsOfDirectoryNames(at: closedDirectory()) where name.hasSuffix(".json.reopening") {
                guard let id = UUID(uuidString: String(name.dropLast(".json.reopening".count))),
                      !documents.contains(where: { $0.id == id }),
                      !FileManager.default.fileExists(atPath: markdownURL(id, in: root).path),
                      !FileManager.default.fileExists(atPath: sidecarURL(id, in: root).path),
                      let recovery = try? readRecovery(id),
                      recovery.activeFinalSidecarCommitted, recovery.closedSidecarCleanupCommitted,
                      let expected = recovery.finalSource,
                      expected.isEmpty, recovery.emptyCheckpoint,
                      let final = recovery.finalSidecar,
                      let committed = try? decoder.decode(ScratchMeta.self, from: final),
                      committed.reopeningToken == nil, isFinalMeta(committed, recovery: recovery, id: id),
                      hasOriginalMetadata(recovery: recovery, id: id),
                      let token = recovery.meta.reopeningToken else { continue }
                var meta = committed
                meta.reopeningToken = token
                documents.append((id: id, text: "", meta: meta, reopening: true))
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
        perform {
            invalidateSaveOwnership(id)
            _ = closeAdmission.insert(id)
        }
        defer { perform { _ = closeAdmission.remove(id) } }
        try perform {
            defer { invalidateSaveOwnership(id) }
            _ = try closeFromActive(id: id)
        }
    }

    /// AppKit has accepted this exact Source and metadata. The comparison and
    /// every archive mutation share the Store lock, so another document cannot
    /// interpose its bytes between the acceptance witness and the move.
    @discardableResult
    public func close(id: UUID, acceptedText: String, acceptedMeta: ScratchMeta) throws -> ScratchStoreReceipt {
        perform {
            invalidateSaveOwnership(id)
            _ = closeAdmission.insert(id)
        }
        defer { perform { _ = closeAdmission.remove(id) } }
        return try perform {
            defer { invalidateSaveOwnership(id) }
            return try closeFromActive(id: id, accepted: (acceptedText, acceptedMeta))
        }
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
    ) throws -> ScratchStoreReceipt {
        guard predicate() else { throw ScratchStoreError.staleWrite }
        perform {
            invalidateSaveOwnership(id)
            _ = closeAdmission.insert(id)
        }
        defer { perform { _ = closeAdmission.remove(id) } }
        // The checkpoint uses its own Store admission. Sample this ID's real
        // epoch only after it commits, so an admitted older writer cannot
        // overtake either the checkpoint or its archive.
        _ = try save(id: id, text: text, meta: meta, ifCurrent: predicate)
        let admissionEpoch: Int = perform { saveEpoch(for: id) }
        beforeSaveLock?()
        invalidateSaveOwnership(id)
        defer { invalidateSaveOwnership(id) }
        return try perform {
            guard admissionEpoch + 1 == saveEpoch(for: id), predicate() else { throw ScratchStoreError.staleWrite }
            if let current = readMeta(id: id, in: root), current.archivePending == true {
                // The durable staged bytes, not a detached retry's fresh Date or
                // Editor state, identify the already accepted transaction.
                guard (try? Data(contentsOf: pendingArchiveMarkdownURL(id))) == Data(text.utf8)
                else { throw ScratchStoreError.staleWrite }
            }
            return try closeFromActive(id: id)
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
                guard let text = try? String(contentsOf: url, encoding: .utf8),
                      let meta = readMeta(id: id, in: closed),
                      meta.archivePending != true else { continue }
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
        _ = perform { closeAdmission.insert(id) }
        defer {
            perform { _ = closeAdmission.remove(id) }
            perform { invalidateSaveOwnership(id) }
        }
        return try perform {
            let source = markdownURL(id, in: closedDirectory())
            let closedSidecar = sidecarURL(id, in: closedDirectory())
            let activeMarkdown = markdownURL(id, in: root)
            let activeSidecar = sidecarURL(id, in: root)
            if FileManager.default.fileExists(atPath: reopenRecoveryURL(id).path) {
                var recovery = try readRecovery(id)
                guard let token = recovery.meta.reopeningToken else { throw ScratchStoreError.staleWrite }
                try bindLegacyOriginal(&recovery, id: id)
                let activeExists = FileManager.default.fileExists(atPath: activeMarkdown.path)
                if FileManager.default.fileExists(atPath: activeSidecar.path) {
                    let current = try requireMeta(id: id, in: root)
                    if current.reopeningToken != token {
                        guard isFinalMeta(current, recovery: recovery, id: id) else { throw ScratchStoreError.staleWrite }
                        var retry = current
                        retry.reopeningToken = token
                        return (recovery.finalSource.map { String(decoding: $0, as: UTF8.self) } ?? "", retry)
                    }
                    if activeExists {
                        let text = try String(contentsOf: activeMarkdown, encoding: .utf8)
                        guard text.isEmpty == recovery.emptyCheckpoint else { throw ScratchStoreError.staleWrite }
                        return (text, current)
                    }
                    if recovery.emptyCheckpoint, current.reopeningToken == token {
                        // A successor's Active Markdown may not have committed.
                        // Return the retained empty checkpoint, never the original
                        // Closed text that this empty edit intentionally replaced.
                        return ("", current)
                    }
                    guard current == recovery.meta, !recovery.emptyCheckpoint,
                          let original = recovery.originalSource,
                          hasOriginalMetadata(recovery: recovery, id: id),
                          ((try? Data(contentsOf: source)) == original ||
                            (try? Data(contentsOf: closedSidecar)) == recovery.previousSidecar)
                    else { throw ScratchStoreError.staleWrite }
                    try atomicWrite(original, to: activeMarkdown)
                    return (String(decoding: original, as: UTF8.self), current)
                }
                // Markdown without metadata does not belong to this journal.
                // The sole exception is an exact committed-final source bound by
                // the journal's own final metadata, never recovery.meta.
                if activeExists {
                    guard recovery.activeFinalSidecarCommitted,
                          let encoded = recovery.finalSidecar,
                          let committed = try? decoder.decode(ScratchMeta.self, from: encoded),
                          let expected = recovery.finalSource,
                          (try? Data(contentsOf: activeMarkdown)) == expected,
                          hasOriginalMetadata(recovery: recovery, id: id)
                    else { throw ScratchStoreError.staleWrite }
                    var retry = committed
                    retry.reopeningToken = token
                    try atomicWrite(try encoder.encode(retry), to: activeSidecar)
                    return (String(decoding: expected, as: UTF8.self), retry)
                }
                // Sidecar and Markdown were both removed. Restore identity from
                // the intact original, unless the durable committed-empty final
                // and original-cleanup receipt have already superseded it.
                var retry = recovery.meta
                var restored: Data
                var omitCommittedEmptyMarkdown = false
                if let encoded = recovery.finalSidecar,
                   let committed = try? decoder.decode(ScratchMeta.self, from: encoded),
                   recovery.closedSidecarCleanupCommitted, recovery.emptyCheckpoint,
                   recovery.finalSource == Data(),
                   isFinalMeta(committed, recovery: recovery, id: id),
                   hasOriginalMetadata(recovery: recovery, id: id) {
                    // Every field was committed and journaled before either
                    // redundant Active Sidecar was removed. Missing originals
                    // alone cannot reach this acknowledgement.
                    restored = Data()
                    retry = committed
                    retry.reopeningToken = token
                    omitCommittedEmptyMarkdown = true
                } else {
                    if let previous = recovery.previousSidecar {
                        guard (try? Data(contentsOf: closedSidecar)) == previous else { throw ScratchStoreError.staleWrite }
                    } else if FileManager.default.fileExists(atPath: closedSidecar.path) {
                        throw ScratchStoreError.staleWrite
                    }
                    guard let original = try sourceURLForRecovery(id: id, recovery: recovery),
                          let bytes = try? Data(contentsOf: original), bytes == recovery.originalSource
                    else { throw ScratchStoreError.staleWrite }
                    restored = bytes
                    if recovery.activeFinalSidecarCommitted,
                       let encoded = recovery.finalSidecar,
                       let committed = try? decoder.decode(ScratchMeta.self, from: encoded),
                       let final = recovery.finalSource {
                        restored = final
                        retry = committed
                        retry.reopeningToken = token
                    }
                }
                guard !restored.isEmpty || recovery.emptyCheckpoint else { throw ScratchStoreError.staleWrite }
                try atomicWrite(try encoder.encode(retry), to: activeSidecar)
                if !omitCommittedEmptyMarkdown {
                    try atomicWrite(restored, to: activeMarkdown)
                }
                return (String(decoding: restored, as: UTF8.self), retry)
            }
            guard FileManager.default.fileExists(atPath: source.path) else { throw ScratchStoreError.notFound }
            guard let bytes = try? Data(contentsOf: source), let text = String(data: bytes, encoding: .utf8)
            else { throw ScratchStoreError.staleWrite }
            var meta: ScratchMeta
            if let stored = readMeta(id: id, in: closedDirectory()) {
                meta = stored
            } else {
                // A readable legacy Closed document may have no Sidecar. Its
                // original bytes remain a durable witness. Corrupt metadata
                // differs from absence and is never its own authority.
                guard !FileManager.default.fileExists(atPath: closedSidecar.path)
                else { throw ScratchStoreError.staleWrite }
                if let active = readMeta(id: id, in: root) {
                    guard active.reopeningToken != nil else {
                        throw ScratchStoreError.alreadyOpen
                    }
                    // Only an existing journal token and byte-identical Closed
                    // source can repair redundant missing Closed metadata.
                    guard (try? Data(contentsOf: activeMarkdown)) == bytes
                    else { throw ScratchStoreError.staleWrite }
                    let recovery = ReopenRecovery(previousSidecar: nil, meta: active, source: bytes)
                    try atomicWrite(try encoder.encode(recovery), to: reopenRecoveryURL(id))
                    return (text, active)
                }
                guard !FileManager.default.fileExists(atPath: activeMarkdown.path),
                      !FileManager.default.fileExists(atPath: activeSidecar.path)
                else { throw ScratchStoreError.alreadyOpen }
                meta = .recovered(now: now())
            }
            clearArchiveAuthority(&meta)
            if FileManager.default.fileExists(atPath: activeMarkdown.path) {
                let active = try requireMeta(id: id, in: root)
                var accepted = readMeta(id: id, in: closedDirectory())
                var liveCopy = active
                clearArchiveAuthority(&liveCopy)
                liveCopy.closedAt = nil
                if accepted?.archivePending == true {
                    accepted = accepted.map {
                        var original = $0
                        clearArchiveAuthority(&original)
                        original.closedAt = nil
                        return original
                    }
                }
                // A surviving pending marker is not permission to take over a
                // different document. Normalize timing on both sides only.
                guard accepted == liveCopy,
                      active.createdAt == meta.createdAt,
                      (try? Data(contentsOf: activeMarkdown)) == (try? Data(contentsOf: source))
                else { throw ScratchStoreError.alreadyOpen }
            }
            meta.closedAt = nil
            meta.reopeningToken = UUID()
            let previousSidecar = try? Data(contentsOf: closedSidecar)
            let recovery = ReopenRecovery(previousSidecar: previousSidecar, meta: meta, source: bytes)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try atomicWrite(try encoder.encode(recovery), to: reopenRecoveryURL(id))
            // Keep Closed's original metadata until finishReopen authenticates
            // and commits the exact original. Only the Active checkpoint advances.
            try atomicWrite(try encoder.encode(meta), to: activeSidecar)
            try atomicWrite(Data(text.utf8), to: activeMarkdown)
            return (text, meta)
        }
    }

    /// Commits Reopen only once the active checkpoint and its exact owner agree.
    /// Markdown moves before the nil-`closedAt` Sidecar commit. Recovery records
    /// cover both the move and later Sidecar cleanup, including idempotent retries.
    /// Commits Reopen only once its original token and exact live Source agree.
    /// Active metadata commits first; the following journal flag is the only
    /// nil-token recovery authority. A proposed or Closed witness cannot grant ownership.
    @discardableResult
    public func finishReopen(id: UUID, text: String, committedMeta: ScratchMeta) throws -> ScratchStoreReceipt {
        perform {
            invalidateSaveOwnership(id)
            _ = closeAdmission.insert(id)
        }
        defer { perform { _ = closeAdmission.remove(id) } }
        return try perform {
            let closed = closedDirectory()
            let journal = reopenRecoveryURL(id)
            guard FileManager.default.fileExists(atPath: journal.path) else {
                throw ScratchStoreError.staleWrite
            }
            var recovery = try readRecovery(id)
            guard let token = recovery.meta.reopeningToken,
                  committedMeta.reopeningToken == token,
                  committedMeta.createdAt == recovery.meta.createdAt else {
                throw ScratchStoreError.staleWrite
            }
            // A genuine HEAD journal lacks originalSource. Bind it only to the
            // complete intact original Closed pair, and durably record that
            // binding before any move. Nil bytes or absent files prove nothing.
            try bindLegacyOriginal(&recovery, id: id)
            let activeSidecar = sidecarURL(id, in: root)
            let activeMarkdown = markdownURL(id, in: root)
            let closedSidecar = sidecarURL(id, in: closed)
            let committedMarkdown = committedMarkdownURL(id)
            if !FileManager.default.fileExists(atPath: activeSidecar.path) {
                if recovery.activeFinalSidecarCommitted,
                   let final = recovery.finalSidecar,
                   let decodedFinal = try? decoder.decode(ScratchMeta.self, from: final),
                   let finalSource = recovery.finalSource {
                    var expected = committedMeta
                    expected.reopeningToken = nil
                    guard decodedFinal == expected,
                          finalSource == Data(text.utf8),
                          hasOriginalMetadata(recovery: recovery, id: id),
                          hasSource(recovery: recovery, id: id)
                    else { throw ScratchStoreError.staleWrite }
                    // Redundant Active identity may retire; the source and journal
                    // are not claimed until original ownership finishes below.
                    try atomicWrite(final, to: activeSidecar)
                } else if let final = recovery.finalSidecar,
                   let finalSource = recovery.finalSource,
                   try sourceURLForRecovery(id: id, recovery: recovery) != nil,
                   hasSource(recovery: recovery, id: id) {
                    var expected = committedMeta
                    expected.reopeningToken = nil
                    guard final == (try? encoder.encode(expected)),
                          finalSource == Data(text.utf8) else { throw ScratchStoreError.staleWrite }
                    try atomicWrite(try encoder.encode(committedMeta), to: activeSidecar)
                } else {
                    // Initial setup can fail before any Active checkpoint. The
                    // complete original Closed pair, not caller-only text,
                    // reconstructs the source owned by the original token.
                    guard committedMeta == recovery.meta,
                          !FileManager.default.fileExists(atPath: activeMarkdown.path),
                          let original = try sourceURLForRecovery(id: id, recovery: recovery),
                          let bytes = try? Data(contentsOf: original),
                          let originalText = String(data: bytes, encoding: .utf8),
                          Data(text.utf8) == bytes else {
                        throw ScratchStoreError.staleWrite
                    }
                    try atomicWrite(try encoder.encode(recovery.meta), to: activeSidecar)
                    try atomicWrite(bytes, to: activeMarkdown)
                    _ = originalText
                }
            }
            let current = try requireMeta(id: id, in: root)
            // Only fixture taps that delete identified markers are permitted.
            guard current.createdAt == recovery.meta.createdAt else { throw ScratchStoreError.staleWrite }
            if current.reopeningToken == token {
                guard current == committedMeta else { throw ScratchStoreError.staleWrite }
            } else {
                guard (isFinalMeta(current, recovery: recovery, id: id) ||
                       isInterruptedPreCommit(current, recovery: recovery, id: id)) else {
                    throw ScratchStoreError.staleWrite
                }
            }
            let actualSource = try? Data(contentsOf: activeMarkdown)
            guard actualSource == Data(text.utf8) ||
                 (actualSource == nil && recovery.emptyCheckpoint &&
                  (current.reopeningToken == token ||
                   isCommittedFirstReopen(current, recovery: recovery, id: id, source: Data()))) else {
                throw ScratchStoreError.staleWrite
            }
            var final = current
            final.closedAt = nil
            final.reopeningToken = nil
            clearArchiveAuthority(&final)
            let finalBytes = try encoder.encode(final)
            if recovery.finalSidecar != finalBytes || !recovery.activeFinalSidecarCommitted || recovery.finalSource != Data(text.utf8) {
                recovery.finalSidecar = finalBytes
                recovery.finalSource = Data(text.utf8)
                recovery.activeFinalSidecarCommitted = false
                try atomicWrite(try encoder.encode(recovery), to: journal)
            }
            if recovery.closedSidecarCleanupCommitted && recovery.activeFinalSidecarCommitted {
                // Run the shared durable cleanup below. In particular a surviving
                // held original and redundant empty Sidecar are not implicit proof
                // of a different transaction, nor may they poison the next Reopen.
            }
            guard hasOriginalMetadata(recovery: recovery, id: id) else {
                throw ScratchStoreError.staleWrite
            }
            let held = try? Data(contentsOf: committedMarkdown)
            if recovery.closedSidecarCleanupCommitted {
                // The durable receipt supersedes the removed original path, but
                // any surviving held bytes still have to be the admitted ones.
                guard held == nil || held == recovery.originalSource else {
                    throw ScratchStoreError.staleWrite
                }
            } else {
                let original = originalMarkdownURL(id: id, recovery: recovery)
                guard original != nil || recoverableJournalSource(recovery: recovery, id: id) != nil else {
                    throw ScratchStoreError.staleWrite
                }
                if let original, original == markdownURL(id, in: closed) {
                    if let held {
                        guard held == recovery.originalSource else { throw ScratchStoreError.staleWrite }
                    } else {
                        try move(original, committedMarkdown)
                    }
                } else if original == nil, let trusted = recoverableJournalSource(recovery: recovery, id: id) {
                    // The exact original Sidecar and token authenticate the
                    // original copy already recorded by this journal.
                    try atomicWrite(trusted, to: committedMarkdown)
                } else {
                    guard held == recovery.originalSource else { throw ScratchStoreError.staleWrite }
                }
            }
            guard (try? Data(contentsOf: activeMarkdown)) == Data(text.utf8) ||
                    (text.isEmpty && recovery.emptyCheckpoint &&
                     !FileManager.default.fileExists(atPath: activeMarkdown.path)),
                  (try? Data(contentsOf: committedMarkdown)) != nil ||
                    !FileManager.default.fileExists(atPath: markdownURL(id, in: closed).path) else {
                throw ScratchStoreError.staleWrite
            }
            try atomicWrite(finalBytes, to: activeSidecar)
            recovery.activeFinalSidecarCommitted = true
            try atomicWrite(try encoder.encode(recovery), to: journal)
            try cleanupItem(at: closedSidecar)
            if !FileManager.default.fileExists(atPath: closedSidecar.path) {
                recovery.closedSidecarCleanupCommitted = true
                try atomicWrite(try encoder.encode(recovery), to: journal)
            }
            // Empty finals intentionally have no Active Markdown. Retire the
            // redundant Sidecar only after the committed-final journal is durable.
            if text.isEmpty && recovery.emptyCheckpoint {
                try cleanupItem(at: activeSidecar)
            }
            try cleanupItem(at: committedMarkdown)
            try cleanupItem(at: pendingArchiveMarkdownURL(id))
            try cleanupItem(at: journal)
            // A committed empty final and its journal together are the durable
            // retirement. Do not leave a redundant no-token Active Sidecar
            // which `list()` could manufacture as a restored empty document.
            return ScratchStoreReceipt(id: id, meta: final,
                disposition: text.isEmpty && recovery.emptyCheckpoint ? .retired : .active)
        }
    }


    /// Finishes durable archive moves for closes which AppKit had accepted.
    /// A surviving active copy must be byte-identical before it is removed.
    /// Pending Sidecars enumerate the transaction even if its Markdown was
    /// never moved. Every atomic step is safely repeatable on the next launch.
    public func markArchivePending(id: UUID) throws {
        try perform { try markArchivePendingUnlocked(id: id) }
    }

    private func markArchivePendingUnlocked(id: UUID) throws {
        let closed = closedDirectory()
        let active = markdownURL(id, in: root)
        let staged = pendingArchiveMarkdownURL(id)
        if FileManager.default.fileExists(atPath: active.path),
           FileManager.default.fileExists(atPath: staged.path),
           (try? Data(contentsOf: active)) != (try? Data(contentsOf: staged)) {
            let activeHasMarker = readMeta(id: id, in: root)?.archivePending == true
            let closedHasMarker = readMeta(id: id, in: closed)?.archivePending == true
            guard activeHasMarker || closedHasMarker else {
                // No accepted marker binds these staged bytes. Preserve the
                // ambiguous copy separately; it cannot obstruct newer Source.
                try preserveUnownedArchiveStaging(id: id)
                return try markArchivePendingUnlocked(id: id)
            }
            // Never clean a half-written unowned staging copy here. The active
            // checkpoint below either authenticates it or preserves both.
            throw ScratchStoreError.staleWrite
        }
        guard FileManager.default.fileExists(atPath: active.path) else { return }
        guard !FileManager.default.fileExists(atPath: reopenRecoveryURL(id).path) else {
            _ = try readRecovery(id)
            throw ScratchStoreError.staleWrite
        }
        if FileManager.default.fileExists(atPath: sidecarURL(id, in: closed).path) {
            let accepted = try requireMeta(id: id, in: closed)
            guard accepted.archivePending == true else { return }
            // A retry can regenerate a missing staging copy only from the
            // authenticated pending checkpoint, never from arbitrary Source.
            let staged = pendingArchiveMarkdownURL(id)
            guard FileManager.default.fileExists(atPath: staged.path) ||
                FileManager.default.fileExists(atPath: markdownURL(id, in: closed).path) ||
                FileManager.default.fileExists(atPath: committedMarkdownURL(id).path) else {
                throw CocoaError(.fileReadNoSuchFile, userInfo: [NSFilePathErrorKey: staged.path])
            }
            return
        }
        if FileManager.default.fileExists(atPath: staged.path),
           readMeta(id: id, in: root)?.archivePending != true,
           !closeAdmission.contains(id) {
            // Without an accepted marker this redundant copy carries no close
            // authority. Active remains untouched; discard only its duplicate.
            try cleanupItem(at: staged)
        }
        var meta = try requireMeta(id: id, in: root)
        // A clean document never carries archive provenance. Reject leakage
        // before orphan cleanup or the first staging-byte write.
        guard meta.archivePending == true || meta.archiveContentSHA256 == nil else {
            throw ScratchStoreError.staleWrite
        }
        if meta.archivePending == true {
            // Active's pending marker committed but Closed's did not. Its exact
            // staged bytes permit the later Closed checkpoint to be synthesized.
            guard (try? Data(contentsOf: staged)) == (try? Data(contentsOf: active)) else {
                throw ScratchStoreError.staleWrite
            }
            return
        }
        guard meta.closedAt == nil else { throw ScratchStoreError.staleWrite }
        let bytes = try Data(contentsOf: active)
        try FileManager.default.createDirectory(at: closed, withIntermediateDirectories: true)
        // Exact accepted bytes precede the marker which can authorize deletion.
        // Neither generation lists this private staging copy.
        try atomicWrite(bytes, to: pendingArchiveMarkdownURL(id))
        meta.archivePending = true
        meta.archiveContentSHA256 = archiveContentDigest(bytes)
        try atomicWrite(try encoder.encode(meta), to: sidecarURL(id, in: root))
        meta.closedAt = now()
        try atomicWrite(try encoder.encode(meta), to: sidecarURL(id, in: closed))
    }

    public func recoverAcceptedArchives() throws {
        try perform {
            let closed = closedDirectory()
            var candidates = Set<UUID>()
            for name in try contentsOfDirectoryNames(at: root) where name.hasSuffix(".json") {
                guard let id = UUID(uuidString: String(name.dropLast(5))) else { continue }
                // An unrelated corrupt Active Sidecar cannot abort discovery of
                // another ID's already accepted archive transaction.
                if let stored = readMeta(id: id, in: root),
                   stored.archivePending == true || stored.archiveContentSHA256 != nil {
                    candidates.insert(id)
                }
            }
            for name in try contentsOfDirectoryNames(at: closed) {
                guard name.hasSuffix(".md") || name.hasSuffix(".json") else { continue }
                let extensionLength = name.hasSuffix(".md") ? 3 : 5
                guard let id = UUID(uuidString: String(name.dropLast(extensionLength))) else { continue }
                guard FileManager.default.fileExists(atPath: sidecarURL(id, in: closed).path) else { continue }
                guard let accepted = readMeta(id: id, in: closed) else { continue }
                guard accepted.archivePending == true ||
                        FileManager.default.fileExists(atPath: pendingArchiveMarkdownURL(id).path) ||
                        FileManager.default.fileExists(atPath: markdownURL(id, in: root).path) ||
                        (readMeta(id: id, in: root)?.archivePending == true &&
                         FileManager.default.fileExists(atPath: markdownURL(id, in: closed).path)) else { continue }
                if FileManager.default.fileExists(atPath: reopenRecoveryURL(id).path) {
                    _ = try? readRecovery(id)
                    continue
                }
                candidates.insert(id)
            }
            var firstError: (any Error)?
            for id in candidates.sorted(by: { $0.uuidString < $1.uuidString }) {
                do {
                    try recoverAcceptedArchiveUnlocked(id: id)
                    invalidateSaveOwnership(id)
                } catch {
                    // Each ID has its own retry. An unrelated damaged active
                    // checkpoint cannot undo this ID's successful recovery.
                    if firstError == nil { firstError = error }
                }
            }
            if let firstError { throw firstError }
        }
    }

    /// Completes one accepted close without letting another ID's ambiguity
    /// prevent this healthy archive from clearing its session state.
    public func recoverAcceptedArchive(id: UUID) throws {
        try perform {
            try recoverAcceptedArchiveUnlocked(id: id)
            invalidateSaveOwnership(id)
        }
    }

    /// An accepted retry supplies its persisted identity under this same lock.
    /// Merely finding a same-ID Closed pair is not proof that it owns A.
    public func recoverAcceptedArchive(id: UUID, acceptedText: String, acceptedMeta: ScratchMeta) throws {
        try perform {
            try recoverAcceptedArchiveUnlocked(id: id, accepted: (acceptedText, acceptedMeta))
            invalidateSaveOwnership(id)
        }
    }

    private func recoverAcceptedArchiveUnlocked(
        id: UUID,
        accepted: (text: String, meta: ScratchMeta)? = nil
    ) throws {
        let closed = closedDirectory()
        guard !FileManager.default.fileExists(atPath: reopenRecoveryURL(id).path) else {
            // The Session finalizes Reopen before this archive is retried.
            _ = try readRecovery(id)
            throw ScratchStoreError.staleWrite
        }
        let activeMarkdown = markdownURL(id, in: root)
        let activeSidecar = sidecarURL(id, in: root)
        let closedMarkdown = markdownURL(id, in: closed)
        let closedSidecar = sidecarURL(id, in: closed)
        let staged = pendingArchiveMarkdownURL(id)
        if let accepted,
           FileManager.default.fileExists(atPath: activeSidecar.path),
           !FileManager.default.fileExists(atPath: closedSidecar.path) {
            // Only the exact explicit checkpoint may create fresh authority.
            let current = try requireMeta(id: id, in: root)
            if current.archivePending != true {
                guard matchesAcceptedIdentity(current, expected: accepted.meta),
                      (try? Data(contentsOf: activeMarkdown)) == Data(accepted.text.utf8)
                else { throw ScratchStoreError.staleWrite }
                try markArchivePendingUnlocked(id: id)
            }
        }
        let plan: ArchiveRecoveryPlan
        do {
            plan = try archiveRecoveryPlan(
                id: id,
                accepted: accepted,
                activeSidecar: activeSidecar,
                activeMarkdown: activeMarkdown,
                closedSidecar: closedSidecar,
                closedMarkdown: closedMarkdown,
                staged: staged
            )
        } catch is DecodingError {
            throw ScratchStoreError.staleWrite
        }
        // All authority and bytes are validated before the first mutation.
        if plan.terminalNoMutation { return }
        if !plan.hasClosedSidecar {
            try atomicWrite(try encoder.encode(plan.checkpoint), to: closedSidecar)
        }
        if plan.pairedReplacement {
            // Preserve B exactly; Closed A and its terminal witness survive.
            if !plan.hasClosedMarkdown {
                try atomicWrite(plan.acceptedBytes, to: closedMarkdown)
            }
            var final = plan.checkpoint
            clearArchiveAuthority(&final)
            try atomicWrite(try encoder.encode(final), to: closedSidecar)
            return
        }
        if !plan.hasClosedMarkdown {
            let source = FileManager.default.fileExists(atPath: activeMarkdown.path) ?
                activeMarkdown : staged
            try move(source, closedMarkdown)
        }
        var final = plan.checkpoint
        clearArchiveAuthority(&final)
        try atomicWrite(try encoder.encode(final), to: closedSidecar)
        try cleanupItem(at: activeSidecar)
        if FileManager.default.fileExists(atPath: activeMarkdown.path) {
            try cleanupItem(at: activeMarkdown)
        }
        try cleanupItem(at: staged)
    }

    private func pendingArchiveMayExposeActive(id: UUID, accepted: ScratchMeta, bytes: Data) -> Bool {
        let archived = (try? Data(contentsOf: markdownURL(id, in: closedDirectory()))) ??
            (try? Data(contentsOf: pendingArchiveMarkdownURL(id)))
        if bytes == archived { return true }
        guard let stored = readMeta(id: id, in: root),
              FileManager.default.fileExists(atPath: sidecarURL(id, in: root).path) else {
            return !bytes.isEmpty
        }
        var current = stored
        clearArchiveAuthority(&current)
        current.closedAt = nil
        guard stored.archivePending != true else { return false }
        var original = accepted
        clearArchiveAuthority(&original)
        original.closedAt = nil
        return current != original && stored.archivePending != true
    }

    private func contentsOfDirectoryNames(at url: URL) throws -> [String] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(atPath: url.path)
    }

    public func hasUnresolvedReopen(id: UUID) throws -> Bool {
        try perform {
            guard FileManager.default.fileExists(atPath: reopenRecoveryURL(id).path) else { return false }
            _ = try readRecovery(id)
            return true
        }
    }

    public func discard(id: UUID) throws {
        try perform {
            saveEpochs[id, default: 0] += 1
            defer { saveEpochs[id, default: 0] += 1 }
            try remove(id: id, in: root)
            try remove(id: id, in: closedDirectory())
            try cleanupItem(at: committedMarkdownURL(id))
            try cleanupItem(at: pendingArchiveMarkdownURL(id))
            try cleanupItem(at: reopenRecoveryURL(id))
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
                guard let closedAt = readMeta(id: id, in: closed)?.closedAt, closedAt < cutoff,
                      !FileManager.default.fileExists(atPath: reopenRecoveryURL(id).path),
                      readMeta(id: id, in: closed)?.archivePending != true else { continue }
                try remove(id: id, in: closed)
            }
        }
    }

    /// Verifies the checkpoint already persisted, rather than synthesizing an
    /// acknowledgement from recovered Markdown or an unreadable Sidecar.
    public func persistedReceipt(id: UUID, text: String, meta: ScratchMeta) -> ScratchStoreReceipt? {
        try? perform {
            guard !FileManager.default.fileExists(atPath: reopenRecoveryURL(id).path),
                  let actual = readMeta(id: id, in: root), actual == meta,
                  actual.archivePending != true, actual.closedAt == nil else { throw ScratchStoreError.staleWrite }
            let url = markdownURL(id, in: root)
            if text.isEmpty {
                guard !FileManager.default.fileExists(atPath: url.path) else { throw ScratchStoreError.staleWrite }
            } else {
                guard (try? Data(contentsOf: url)) == Data(text.utf8) else { throw ScratchStoreError.staleWrite }
            }
            return ScratchStoreReceipt(id: id, meta: actual, disposition: .active)
        }
    }

    private func hasReopenRecovery(_ id: UUID) -> Bool {
        FileManager.default.fileExists(atPath: reopenRecoveryURL(id).path)
    }

    private func saveUnlocked(id: UUID, text: String, meta requestedMeta: ScratchMeta) throws -> ScratchStoreReceipt {
        let rootSidecar = sidecarURL(id, in: root)
        var meta = requestedMeta
        let activeExists = FileManager.default.fileExists(atPath: rootSidecar.path)
        // An accepted close cannot be displaced by an ordinary same-clock save.
        // Reopen is the explicit take-over which retires this marker.
        if activeExists {
            if let active = readMeta(id: id, in: root) {
                if active.archivePending == true {
                    // This exact close already staged its Source. Coalesce its
                    // final save with the persisted checkpoint instead of
                    // treating its own marker as an unrelated writer.
                    let candidates = [markdownURL(id, in: root), pendingArchiveMarkdownURL(id), markdownURL(id, in: closedDirectory())]
                    guard candidates.contains(where: { (try? Data(contentsOf: $0)) == Data(text.utf8) }),
                          !FileManager.default.fileExists(atPath: markdownURL(id, in: root).path) ||
                            (try? Data(contentsOf: markdownURL(id, in: root))) == Data(text.utf8)
                    else { throw ScratchStoreError.staleWrite }
                    meta = active
                    clearArchiveAuthority(&meta)
                    meta.closedAt = nil
                    meta.reopeningToken = nil
                }
            } else {
                // Repair only the exact recovered bytes which `open()` returned.
                // A corrupt Sidecar is not permission to replace intervening B,
                // or to erase an already accepted archive with a missing marker.
                guard let recovered = recoveredSources[id],
                      (try? Data(contentsOf: markdownURL(id, in: root))) == recovered,
                      !FileManager.default.fileExists(atPath: pendingArchiveMarkdownURL(id).path),
                      readMeta(id: id, in: closedDirectory())?.archivePending != true,
                      !FileManager.default.fileExists(atPath: reopenRecoveryURL(id).path)
                else { throw ScratchStoreError.staleWrite }
            }
        }
        if FileManager.default.fileExists(atPath: reopenRecoveryURL(id).path) {
            let recovery = try readRecovery(id)
            guard activeExists, let active = readMeta(id: id, in: root) else {
                throw ScratchStoreError.staleWrite
            }
            guard let token = recovery.meta.reopeningToken,
                  meta.reopeningToken == token, meta.createdAt == recovery.meta.createdAt,
                  active.createdAt == recovery.meta.createdAt else {
                throw ScratchStoreError.staleWrite
            }
            // An ordinary caller cannot manufacture a token from matching dates.
            // Either the Active checkpoint agrees with this explicit token, or
            // this transaction's durable final commit retired it most recently.
            guard (active.reopeningToken == token && active.createdAt == recovery.meta.createdAt) ||
                (active.reopeningToken == nil &&
                 (isFinalMeta(active, recovery: recovery, id: id) ||
                  isInterruptedPreCommit(active, recovery: recovery, id: id))) else {
                throw ScratchStoreError.staleWrite
            }
            meta.reopeningToken = token
        }
        if text.isEmpty {
            // Retain the token-bearing Sidecar as an authenticated empty
            // checkpoint. finishReopen uses it before finally deleting the pair.
            if FileManager.default.fileExists(atPath: reopenRecoveryURL(id).path) {
                try atomicWrite(try encoder.encode(meta), to: rootSidecar)
                var recovery = try readRecovery(id)
                recovery.emptyCheckpoint = true
                try atomicWrite(try encoder.encode(recovery), to: reopenRecoveryURL(id))
                try cleanupItem(at: markdownURL(id, in: root))
                guard meta == (try requireMeta(id: id, in: root)) else { throw ScratchStoreError.staleWrite }
                return ScratchStoreReceipt(id: id, meta: meta, disposition: .active)
            } else {
                try remove(id: id, in: root)
                return ScratchStoreReceipt(id: id, meta: requestedMeta, disposition: .retired)
            }
        }
        if FileManager.default.fileExists(atPath: reopenRecoveryURL(id).path) {
            // An explicit nonempty checkpoint supersedes a previous empty one.
            // The last durable empty checkpoint survives an interruption of its
            // nonempty successor. Clear this receipt only after B is committed.
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        }
        // Ordinary saves do not retire `Closed/…json`'s archive provenance. Only
        // a successful archive or the explicit Reopen transition may clear it.
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let resumesEmptyReopen = FileManager.default.fileExists(atPath: reopenRecoveryURL(id).path) &&
            (try? readRecovery(id))?.emptyCheckpoint == true
        if resumesEmptyReopen {
            // The complete previous token-bearing Sidecar is the last durable
            // empty receipt. Commit B's Markdown first, then its metadata, and
            // only then clear that receipt. A failed Markdown write leaves no
            // authority to resurrect the original Closed text.
            try atomicWrite(Data(text.utf8), to: markdownURL(id, in: root))
            try atomicWrite(try encoder.encode(meta), to: rootSidecar)
        } else {
            try atomicWrite(try encoder.encode(meta), to: rootSidecar)
            try atomicWrite(Data(text.utf8), to: markdownURL(id, in: root))
        }
        if FileManager.default.fileExists(atPath: reopenRecoveryURL(id).path) {
            var recovery = try readRecovery(id)
            if recovery.emptyCheckpoint {
                recovery.emptyCheckpoint = false
                try atomicWrite(try encoder.encode(recovery), to: reopenRecoveryURL(id))
            }
        }
        // Decode the exact commit. Fractional encoder dates and retained Reopen
        // identity must never be reconstructed from the caller's values.
        let receipt = ScratchStoreReceipt(id: id, meta: try requireMeta(id: id, in: root), disposition: .active)
        recoveredSources[id] = nil
        return receipt
    }

    private func closeFromActive(id: UUID, accepted: (text: String, meta: ScratchMeta)? = nil) throws -> ScratchStoreReceipt {
        if FileManager.default.fileExists(atPath: reopenRecoveryURL(id).path) {
            throw ScratchStoreError.staleWrite
        }
        let source = markdownURL(id, in: root)
        let current = try readCheckpoint(id: id)
        if let accepted, accepted.text.isEmpty {
            // A committed nonempty pending archive cannot be reinterpreted as
            // intentional empty retirement, even if Active was overwritten.
            for url in [pendingArchiveMarkdownURL(id), markdownURL(id, in: closedDirectory()), source] {
                if let data = try? Data(contentsOf: url), !data.isEmpty { throw ScratchStoreError.staleWrite }
            }
            // A matching accepted checkpoint can retire even if an earlier
            // cleanup pass removed one of its ordinary paths.
            if let current {
                guard current == accepted.meta,
                      (try? Data(contentsOf: source)) == Data() || !FileManager.default.fileExists(atPath: source.path)
                else { throw ScratchStoreError.staleWrite }
            }
            try remove(id: id, in: root)
            try remove(id: id, in: closedDirectory())
            try cleanupItem(at: pendingArchiveMarkdownURL(id))
            return ScratchStoreReceipt(id: id, meta: accepted.meta, disposition: .retired)
        }
        if let accepted, let current,
           current.archivePending != true {
            // The final receipt authenticates idempotent completion even after
            // every Active trace was retired by the previous successful call.
            if matchesAcceptedIdentity(current, expected: accepted.meta),
               (try? Data(contentsOf: source)) == Data(accepted.text.utf8) ||
                !FileManager.default.fileExists(atPath: source.path),
               (try? Data(contentsOf: markdownURL(id, in: closedDirectory()))) == Data(accepted.text.utf8) {
                return ScratchStoreReceipt(id: id, meta: current, disposition: .archived)
            }
        }
        if accepted == nil, current == nil {
            // The legacy no-authority close is a no-op. An existing Sidecar
            // still requires its Markdown; explicit accepted retirement below
            // cannot infer success from a missing pair.
            return ScratchStoreReceipt(id: id, meta: .recovered(now: now()), disposition: .retired)
        }
        if current == nil {
            // Empty retirement is explicit, not a guess from two missing files.
            // The surviving empty bytes are the only Sidecar-less retry witness.
            guard let accepted, accepted.text.isEmpty,
                  (try? Data(contentsOf: source)) == Data(),
                  !FileManager.default.fileExists(atPath: sidecarURL(id, in: closedDirectory()).path)
            else { throw ScratchStoreError.staleWrite }
        }
        if let accepted, let current {
            if current.archivePending == true {
                guard matchesAcceptedIdentity(current, expected: accepted.meta) else {
                    throw ScratchStoreError.staleWrite
                }
                var stagedText: String?
                for url in [pendingArchiveMarkdownURL(id), markdownURL(id, in: closedDirectory()), source] {
                    guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
                    stagedText = text
                    break
                }
                guard stagedText?.utf8.elementsEqual(accepted.text.utf8) == true,
                      !FileManager.default.fileExists(atPath: source.path) ||
                      (try? Data(contentsOf: source)) == Data(accepted.text.utf8)
                else { throw ScratchStoreError.staleWrite }
            } else if current.closedAt != nil {
                guard matchesAcceptedIdentity(current, expected: accepted.meta) else {
                    throw ScratchStoreError.staleWrite
                }
            } else {
                guard current == accepted.meta,
                      (try? Data(contentsOf: source)) == Data(accepted.text.utf8)
                else { throw ScratchStoreError.staleWrite }
            }
        }
        if current?.archivePending != true, current?.closedAt == nil,
           FileManager.default.fileExists(atPath: source.path),
           try String(contentsOf: source, encoding: .utf8).isEmpty {
            guard accepted == nil || accepted?.text.isEmpty == true else { throw ScratchStoreError.staleWrite }
            try remove(id: id, in: root)
            return ScratchStoreReceipt(id: id, meta: accepted?.meta ?? current!, disposition: .retired)
        }
        if current?.archivePending != true, current?.closedAt == nil {
            guard FileManager.default.fileExists(atPath: source.path) else {
                throw ScratchStoreError.staleWrite
            }
            try markArchivePendingUnlocked(id: id)
        }
        try recoverAcceptedArchiveUnlocked(id: id, accepted: accepted)
        guard let meta = try requireMetaIfPresent(id: id, in: closedDirectory()) else {
            throw ScratchStoreError.staleWrite
        }
        return ScratchStoreReceipt(id: id, meta: meta, disposition: .archived)
    }

    private func requireMetaIfPresent(id: UUID, in directory: URL) throws -> ScratchMeta? {
        let url = sidecarURL(id, in: directory)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try decoder.decode(ScratchMeta.self, from: Data(contentsOf: url))
    }

    private struct ArchiveRecoveryPlan {
        var checkpoint: ScratchMeta
        var acceptedBytes: Data
        var hasClosedSidecar: Bool
        var hasClosedMarkdown: Bool
        var pairedReplacement: Bool
        var terminalNoMutation: Bool
    }

    private func archiveIdentity(_ meta: ScratchMeta) -> ScratchMeta {
        var identity = meta
        clearArchiveAuthority(&identity)
        identity.closedAt = nil
        return identity
    }

    private func archiveRecoveryPlan(
        id: UUID,
        accepted: (text: String, meta: ScratchMeta)?,
        activeSidecar: URL,
        activeMarkdown: URL,
        closedSidecar: URL,
        closedMarkdown: URL,
        staged: URL
    ) throws -> ArchiveRecoveryPlan {
        func present(_ url: URL) -> Bool {
            FileManager.default.fileExists(atPath: url.path)
        }
        func bytes(_ url: URL) throws -> Data? {
            present(url) ? try Data(contentsOf: url) : nil
        }
        func validDigest(_ bytes: Data) -> String {
            archiveContentDigest(bytes)
        }
        func rejectUnless(_ condition: Bool) throws {
            guard condition else { throw ScratchStoreError.staleWrite }
        }

        let hasClosedSidecar = present(closedSidecar)
        let hasClosedMarkdown = present(closedMarkdown)
        let hasActiveSidecar = present(activeSidecar)
        let closed = hasClosedSidecar ? try requireMeta(id: id, in: closedDirectory()) : nil
        let active = hasActiveSidecar ? try requireMeta(id: id, in: root) : nil
        let stagedBytes = try bytes(staged)
        let activeBytes = try bytes(activeMarkdown)
        let closedBytes = hasClosedMarkdown ? try Data(contentsOf: closedMarkdown) : nil
        guard let checkpoint = closed ?? active,
              let acceptedBytes = stagedBytes ?? closedBytes ?? activeBytes,
              stagedBytes != nil || closedBytes != nil
        else { throw ScratchStoreError.staleWrite }
        try rejectUnless(closedBytes == nil || closedBytes == acceptedBytes)
        // Staged and existing Closed bytes are read in full before every write.
        // Digest agreement never admits non-UTF-8 data as a recovered Source.
        try rejectUnless(String(data: acceptedBytes, encoding: .utf8) != nil &&
            (closedBytes == nil || String(data: closedBytes!, encoding: .utf8) != nil))

        // A clean Active B is never a second archive authority. In particular,
        // a surviving empty file does not prove that B is empty on every Store.
        try rejectUnless(active?.archivePending == true || active?.archiveContentSHA256 == nil)
        try rejectUnless(closed?.archivePending == true || closed?.archiveContentSHA256 == nil)
        if let accepted {
            try rejectUnless(acceptedBytes == Data(accepted.text.utf8) &&
                matchesAcceptedIdentity(checkpoint, expected: accepted.meta))
            if let active, active.archivePending == true {
                try rejectUnless(matchesAcceptedIdentity(active, expected: accepted.meta))
            }
        }
        var paired = false
        var terminal = false

        if active == nil, let activeBytes {
            // Post-final cleanup can leave a raw Active copy without any Sidecar.
            // Exact Accepted bytes are ordinary duplicate cleanup. Differing bytes
            // require a final Closed receipt and retained exact staging; preserve
            // those raw bytes as B instead of treating their Sidecar absence as A.
            try rejectUnless(closed != nil && stagedBytes != nil &&
                (activeBytes == acceptedBytes || closed!.archivePending != true))
            paired = activeBytes != acceptedBytes
            if closed!.archivePending == true {
                // A raw Active copy has no Sidecar to authenticate a legacy
                // pair. Its pending Closed witness must be present, well formed
                // and equal to the exact staged bytes before any move or cleanup.
                try rejectUnless(closed!.archiveContentSHA256 == validDigest(acceptedBytes))
            } else if paired {
                if let digest = closed!.archiveContentSHA256 {
                    try rejectUnless(digest == validDigest(acceptedBytes))
                }
                terminal = true
            }
        } else if active != nil || activeBytes != nil {
            try rejectUnless(active != nil)
            let sameIdentity = closed == nil || archiveIdentity(active!) == archiveIdentity(closed!)
            try rejectUnless(sameIdentity)
            try rejectUnless(present(activeSidecar))

            if active!.archivePending == true {
                // Two present pending markers are one mutually corroborating
                // transaction. A sole Active marker authenticates synthesis of
                // its missing Closed marker, but only from its exact staging.
                let stagingWitness = (stagedBytes ?? closedBytes ?? activeBytes).map(validDigest)
                if let witness = active!.archiveContentSHA256 {
                    try rejectUnless(stagingWitness != nil && witness == stagingWitness)
                    if let closed, closed.archivePending == true {
                        try rejectUnless(closed.archiveContentSHA256 == stagingWitness)
                    } else if let closed {
                        // A final Closed Sidecar after the Markdown move is its
                        // receipt; the still-pending Active witness authenticates
                        // post-final cleanup. Never restore its cleared digest.
                        try rejectUnless(closed.closedAt != nil &&
                            closed.archiveContentSHA256 == nil && closedBytes == acceptedBytes)
                    }
                } else {
                    // ff7ad4e did not yet have witness fields. Both pending
                    // markers must be genuinely legacy, identity-matched (above)
                    // and byte-identical to the staged accepted Source. Neither
                    // one nil field nor a replacement can opt into this upgrade.
                    try rejectUnless(closed?.archivePending == true &&
                        closed?.archiveContentSHA256 == nil &&
                        stagedBytes != nil && activeBytes == stagedBytes &&
                        (closedBytes == nil || closedBytes == activeBytes))
                }
            } else if let closed, closed.archivePending == true {
                // Exact same-source legacy recovery may have nil digests, but a
                // replacement needs an explicit witness on its Closed marker.
                if let digest = closed.archiveContentSHA256 {
                    try rejectUnless(digest == validDigest(acceptedBytes) && stagedBytes != nil)
                } else {
                    try rejectUnless(activeBytes == acceptedBytes)
                }
            }

            if activeBytes != acceptedBytes {
                // B is observable only through an Active Sidecar. Without its
                // replacement Sidecar the differing bytes are an interrupted A.
                try rejectUnless(stagedBytes != nil &&
                    (closed != nil || active!.archivePending == true) &&
                    (active!.archivePending == true || closed!.archivePending == true || closed!.closedAt != nil))
                paired = true
            }
            if closed != nil, closed?.archivePending != true, paired {
                // A paired terminal receipt requires exact Closed bytes and the
                // retained staged witness, not a normalize-and-delete retry.
                // Active B may be clean or still carry A's pending Marker.
                try rejectUnless(closedBytes == acceptedBytes && stagedBytes == acceptedBytes)
                terminal = true
            }
        } else {
            try rejectUnless(closed != nil)
            if closed!.archivePending == true {
                let stagingWitness = (stagedBytes ?? closedBytes).map(validDigest)
                if let digest = closed!.archiveContentSHA256 {
                    try rejectUnless(digest == stagingWitness)
                } else {
                    // Legacy no-Active recovery still owns its exact moved
                    // Source. Differing-source cases never reach this branch.
                    try rejectUnless(closedBytes != nil)
                }
            } else if let stagedBytes, let digest = closed!.archiveContentSHA256 {
                // Final Closed Metadata plus its retained exact staged witness
                // authenticates a no-mutation retry after Active cleanup, including
                // initially paired recovery. A staged file with stale bytes cannot
                // be converted into completion or normalize-and-delete B.
                try rejectUnless(stagedBytes == acceptedBytes && digest == validDigest(stagedBytes))
                terminal = true
            } else if accepted != nil {
                // Only the explicit in-memory checkpoint can finish a fully
                // settled retry after staging and Active have both been removed.
                terminal = true
            }
        }
        if !hasClosedSidecar {
            try rejectUnless(active?.archivePending == true && stagedBytes.map { validDigest($0) } == active?.archiveContentSHA256)
        }
        var finalCheckpoint = checkpoint
        if !hasClosedSidecar { finalCheckpoint.closedAt = now() }
        return ArchiveRecoveryPlan(
            checkpoint: finalCheckpoint, acceptedBytes: acceptedBytes,
            hasClosedSidecar: hasClosedSidecar, hasClosedMarkdown: hasClosedMarkdown,
            pairedReplacement: paired, terminalNoMutation: terminal)
    }

    private func matchesAcceptedIdentity(_ actual: ScratchMeta, expected: ScratchMeta) -> Bool {
        guard actual.reopeningToken == nil, expected.reopeningToken == nil,
              expected.archivePending != true, expected.closedAt == nil,
              expected.archiveContentSHA256 == nil,
              actual.archivePending == true || actual.archiveContentSHA256 == nil,
              actual.archivePending == true || actual.closedAt != nil || actual == expected else { return false }
        var normalized = actual
        var accepted = expected
        // Store-owned archive timing, authority and the staged-byte witness are
        // not the editor's durable document identity.
        clearArchiveAuthority(&normalized)
        clearArchiveAuthority(&accepted)
        normalized.closedAt = nil
        return normalized == accepted
    }

    private func clearArchiveAuthority(_ meta: inout ScratchMeta) {
        meta.archivePending = nil
        meta.archiveContentSHA256 = nil
    }

    private func archiveContentDigest(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    private func saveEpoch(for id: UUID) -> Int { saveEpochs[id, default: 0] }
    private func admittedSave<T>(id: UUID, body: () throws -> T) rethrows -> T {
        let inserted = perform { closeAdmission.insert(id).inserted }
        defer {
            if inserted { perform { _ = closeAdmission.remove(id) } }
        }
        return try body()
    }

    private func invalidateSaveOwnership(_ id: UUID) {
        // A completed or discarded identity expels already admitted writers
        // for this ID only. Other Scratch transactions remain independent.
        saveEpochs[id, default: 0] += 1
    }

    private func closeFromUncommittedActive(id: UUID) throws {
        try perform {
            invalidateSaveOwnership(id)
            defer { invalidateSaveOwnership(id) }
            _ = try closeFromActive(id: id)
        }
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
        /// Exact Closed bytes admitted before this token was published. Held
        /// provenance cannot be replaced by newer Active or caller-owned text.
        var originalSource: Data?
        var finalSidecar: Data?
        var finalSource: Data?
        var activeFinalSidecarCommitted = false
        var closedSidecarCleanupCommitted = false
        var emptyCheckpoint = false

        init(previousSidecar: Data?, meta: ScratchMeta, source: Data? = nil, finalSidecar: Data? = nil, finalSource: Data? = nil) {
            self.previousSidecar = previousSidecar
            self.meta = meta
            self.originalSource = source
            self.finalSidecar = finalSidecar
            self.finalSource = finalSource
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            previousSidecar = try values.decodeIfPresent(Data.self, forKey: .previousSidecar)
            meta = try values.decode(ScratchMeta.self, forKey: .meta)
            originalSource = try values.decodeIfPresent(Data.self, forKey: .originalSource)
            finalSidecar = try values.decodeIfPresent(Data.self, forKey: .finalSidecar)
            finalSource = try values.decodeIfPresent(Data.self, forKey: .finalSource)
            activeFinalSidecarCommitted = try values.decodeIfPresent(Bool.self, forKey: .activeFinalSidecarCommitted) ?? false
            closedSidecarCleanupCommitted = try values.decodeIfPresent(Bool.self, forKey: .closedSidecarCleanupCommitted) ?? false
            emptyCheckpoint = try values.decodeIfPresent(Bool.self, forKey: .emptyCheckpoint) ?? false
        }
    }

    private func committedMarkdownURL(_ id: UUID) -> URL {
        root.appendingPathComponent("\(id.uuidString).reopened")
    }

    private func pendingArchiveMarkdownURL(_ id: UUID) -> URL {
        markdownURL(id, in: closedDirectory()).appendingPathExtension("pending")
    }

    private func preserveUnownedArchiveStaging(id: UUID) throws {
        let pending = pendingArchiveMarkdownURL(id)
        guard FileManager.default.fileExists(atPath: pending.path) else { return }
        try FileManager.default.createDirectory(at: closedDirectory(), withIntermediateDirectories: true)
        let quarantined = closedDirectory().appendingPathComponent("\(id.uuidString)-\(UUID().uuidString).unowned")
        try move(pending, quarantined)
    }

    private func reopenRecoveryURL(_ id: UUID) -> URL {
        sidecarURL(id, in: closedDirectory()).appendingPathExtension("reopening")
    }

    private func requireMeta(id: UUID, in directory: URL) throws -> ScratchMeta {
        try decoder.decode(ScratchMeta.self, from: Data(contentsOf: sidecarURL(id, in: directory)))
    }

    private func readRecovery(_ id: UUID) throws -> ReopenRecovery {
        try decoder.decode(ReopenRecovery.self, from: Data(contentsOf: reopenRecoveryURL(id)))
    }

    /// The final metadata was durably written, its journal flag has survived,
    /// and the Active Markdown itself is still the checkpoint named by that
    /// journal. Deleted Markdown is evidence only for an authenticated empty
    /// Reopen checkpoint, never for an ordinary missing Active file.
    private func hasSource(recovery: ReopenRecovery, id: UUID) -> Bool {
        guard let expected = recovery.finalSource else { return false }
        let active = markdownURL(id, in: root)
        if expected.isEmpty && recovery.emptyCheckpoint {
            return (try? Data(contentsOf: active)) == Data() ||
                !FileManager.default.fileExists(atPath: active.path)
        }
        return (try? Data(contentsOf: active)) == expected
    }

    /// This exact Active final commit preceded the durable journal flag. Its
    /// authority still requires original Closed provenance: either the exact
    /// held original and Sidecar, or the receipt for their completed cleanup.
    /// No Closed timestamp, proposed final metadata, or nil token is a witness.
    private func isCommittedFirstReopen(_ current: ScratchMeta, recovery: ReopenRecovery, id: UUID, source: Data) -> Bool {
        if current.reopeningToken == nil, source.isEmpty,
           !FileManager.default.fileExists(atPath: sidecarURL(id, in: closedDirectory()).path) {
            // Once the original Sidecar is gone, a retained empty Active final
            // is not sufficient provenance. Only the durable cleanup receipt
            // authenticates it; never substitute a token-bearing empty receipt.
            guard recovery.closedSidecarCleanupCommitted else { return false }
        }
        guard let finalBytes = recovery.finalSidecar,
              let final = try? decoder.decode(ScratchMeta.self, from: finalBytes),
              final == current,
              recovery.finalSource == source,
              hasSource(recovery: recovery, id: id),
              hasOriginalMetadata(recovery: recovery, id: id) else { return false }
        // Before Closed cleanup the original Markdown must still exist at its
        // exact journal-bound location. Afterwards the cleanup receipt, not
        // file absence, carries the identity into the next checkpoint retry.
        return recovery.closedSidecarCleanupCommitted ||
            (try? Data(contentsOf: committedMarkdownURL(id))) == recovery.originalSource
    }

    private func isInterruptedPreCommit(_ current: ScratchMeta, recovery: ReopenRecovery, id: UUID) -> Bool {
        guard let final = recovery.finalSidecar, let decoded = try? decoder.decode(ScratchMeta.self, from: final), decoded == current else {
            return false
        }
        let source = (try? Data(contentsOf: markdownURL(id, in: root)))
            ?? (recovery.emptyCheckpoint ? Data() : nil)
        guard let source else { return false }
        return isCommittedFirstReopen(current, recovery: recovery, id: id, source: source)
    }

    private func bindLegacyOriginal(_ recovery: inout ReopenRecovery, id: UUID) throws {
        guard recovery.originalSource == nil else { return }
        let closedSidecar = sidecarURL(id, in: closedDirectory())
        let held = committedMarkdownURL(id)
        let source = FileManager.default.fileExists(atPath: markdownURL(id, in: closedDirectory()).path) ?
            markdownURL(id, in: closedDirectory()) : held
        guard let bytes = try? Data(contentsOf: source),
              String(data: bytes, encoding: .utf8) != nil else {
            throw ScratchStoreError.staleWrite
        }
        var admitted = recovery.meta
        admitted.reopeningToken = nil
        clearArchiveAuthority(&admitted)
        admitted.closedAt = nil
        var legacyFinal: Data?
        if let current = try? Data(contentsOf: closedSidecar),
           let previous = recovery.previousSidecar, current == previous {
            // Before HEAD's final Sidecar commit the intact original pair is
            // the only witness. Neither a missing nor a corrupt Sidecar can
            // corroborate itself by being copied into the journal.
            guard let original = try? decoder.decode(ScratchMeta.self, from: previous) else {
                throw ScratchStoreError.staleWrite
            }
            var originalMetadata = original
            originalMetadata.reopeningToken = nil
            originalMetadata.closedAt = nil
            clearArchiveAuthority(&originalMetadata)
            guard originalMetadata == admitted else { throw ScratchStoreError.staleWrite }
        } else if FileManager.default.fileExists(atPath: closedSidecar.path) {
            // HEAD committed the final nil-token Closed Sidecar before its
            // Markdown move. Authenticate that exact persisted identity and
            // retain its durable receipt across the subsequently bound Source.
            guard let expected = try? encoder.encode(admitted),
                  (try? Data(contentsOf: closedSidecar)) == expected else {
                throw ScratchStoreError.staleWrite
            }
            legacyFinal = expected
        } else {
            // The Sidecar's successful deletion is proved by the moved original;
            // missing bytes alone are not ownership. Pre-move genuine legacy
            // setup always retains the original Closed Sidecar.
            guard FileManager.default.fileExists(atPath: held.path),
                  recovery.closedSidecarCleanupCommitted || recovery.previousSidecar == nil
            else { throw ScratchStoreError.staleWrite }
        }
        // Unlike the new format a legacy journal has no finalSource. Its only
        // admitted Source is the intact original, so a substituted Active B
        // cannot become its own corroborating evidence.
        if FileManager.default.fileExists(atPath: markdownURL(id, in: root).path) {
            guard (try? Data(contentsOf: markdownURL(id, in: root))) == bytes else {
                throw ScratchStoreError.staleWrite
            }
        }
        recovery.originalSource = bytes
        recovery.finalSidecar = legacyFinal
        try atomicWrite(try encoder.encode(recovery), to: reopenRecoveryURL(id))
    }

    private func recoverableJournalSource(recovery: ReopenRecovery, id: UUID) -> Data? {
        guard let previous = recovery.previousSidecar,
              (try? Data(contentsOf: sidecarURL(id, in: closedDirectory()))) == previous,
              recovery.meta.reopeningToken != nil,
              (try? requireMeta(id: id, in: root)) == recovery.meta,
              let original = recovery.originalSource,
              !FileManager.default.fileExists(atPath: markdownURL(id, in: root).path) ||
                (try? Data(contentsOf: markdownURL(id, in: root))) == original
        else { return nil }
        return original
    }

    private func originalMarkdownURL(id: UUID, recovery: ReopenRecovery) -> URL? {
        guard let original = recovery.originalSource else { return nil }
        for url in [markdownURL(id, in: closedDirectory()), committedMarkdownURL(id)] {
            if FileManager.default.fileExists(atPath: url.path),
               (try? Data(contentsOf: url)) == original { return url }
        }
        return nil
    }

    private func hasOriginalMetadata(recovery: ReopenRecovery, id: UUID) -> Bool {
        // A legacy journal without an exact admitted Source must not turn two
        // failed file reads into an original-Source proof.
        guard recovery.originalSource != nil else { return false }
        let sidecar = sidecarURL(id, in: closedDirectory())
        if FileManager.default.fileExists(atPath: sidecar.path) {
            if let previous = recovery.previousSidecar,
               (try? Data(contentsOf: sidecar)) == previous {
                return originalMarkdownURL(id: id, recovery: recovery) != nil ||
                    recoverableJournalSource(recovery: recovery, id: id) != nil
            }
            // HEAD's authenticated final Sidecar can precede its Markdown move.
            // bindLegacyOriginal records this exact durable receipt only once
            // it agrees with the journal's original identity and intact Source.
            if let final = recovery.finalSidecar,
               (try? Data(contentsOf: sidecar)) == final {
                return originalMarkdownURL(id: id, recovery: recovery) != nil ||
                    recoverableJournalSource(recovery: recovery, id: id) != nil
            }
            return false
        }
        if recovery.previousSidecar == nil,
           originalMarkdownURL(id: id, recovery: recovery) == markdownURL(id, in: closedDirectory()) {
            // This journal was created when the original had no Sidecar; the
            // exact held Source remains physical evidence of that transaction.
            return true
        }
        // A Closed Sidecar can be absent because its deletion succeeded before
        // its receipt's journal write. The exact moved Markdown authenticates
        // that boundary. Once that has legitimately retired too, this durable
        // receipt remains authoritative; missing files alone never do.
        // Once a journal captured the original Sidecar, its exact original
        // bytes at either journal-bound Markdown location preserve ownership
        // if that redundant Sidecar was cleaned before the next journal write.
        return recovery.closedSidecarCleanupCommitted ||
            recovery.previousSidecar == nil ||
            originalMarkdownURL(id: id, recovery: recovery) != nil
    }

    private func sourceURLForRecovery(id: UUID, recovery: ReopenRecovery) throws -> URL? {
        guard hasOriginalMetadata(recovery: recovery, id: id) else { return nil }
        if let original = originalMarkdownURL(id: id, recovery: recovery) { return original }
        guard let original = recoverableJournalSource(recovery: recovery, id: id) else { return nil }
        let held = committedMarkdownURL(id)
        if FileManager.default.fileExists(atPath: held.path) {
            guard (try? Data(contentsOf: held)) == original else { return nil }
        } else {
            try atomicWrite(original, to: held)
        }
        return held
    }


    private func isFinalMeta(_ current: ScratchMeta, recovery: ReopenRecovery, id: UUID) -> Bool {
        // After Closed metadata is gone but before its durable cleanup receipt,
        // a retained empty final is only a staged checkpoint, not authority.
        if current.reopeningToken == nil, recovery.emptyCheckpoint,
           !FileManager.default.fileExists(atPath: sidecarURL(id, in: closedDirectory()).path),
           !recovery.closedSidecarCleanupCommitted {
            return false
        }
        let originalProof = hasOriginalMetadata(recovery: recovery, id: id)
        guard recovery.activeFinalSidecarCommitted, originalProof,
              let data = recovery.finalSidecar,
              let final = try? decoder.decode(ScratchMeta.self, from: data),
              current.reopeningToken == nil, current == final else { return false }
        return hasSource(recovery: recovery, id: id)
    }

    private func readCheckpoint(id: UUID) throws -> ScratchMeta? {
        if FileManager.default.fileExists(atPath: sidecarURL(id, in: root).path) {
            return try requireMeta(id: id, in: root)
        }
        if FileManager.default.fileExists(atPath: sidecarURL(id, in: closedDirectory()).path) {
            return try requireMeta(id: id, in: closedDirectory())
        }
        return nil
    }

    private func readMeta(id: UUID, in directory: URL) -> ScratchMeta? {
        let url = sidecarURL(id, in: directory)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? decoder.decode(ScratchMeta.self, from: data)
    }

    private func remove(id: UUID, in directory: URL) throws {
        let fileManager = FileManager.default
        for url in [markdownURL(id, in: directory), sidecarURL(id, in: directory)] {
            if fileManager.fileExists(atPath: url.path) { try cleanupItem(at: url) }
        }
    }

    private func atomicWrite(_ data: Data, to url: URL) throws {
        let temporary = url.appendingPathExtension("tmp")
        if let atomicWriteHook {
            try atomicWriteHook(data, url)
            return
        }
        try data.write(to: temporary, options: .atomic)
        try move(temporary, url)
    }

    private func cleanupItem(at url: URL) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        if let cleanup { try cleanup(url) }
        else { try FileManager.default.removeItem(at: url) }
    }

    private static func exactBytes(from text: String) -> Data {
        Data(text.utf8)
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
