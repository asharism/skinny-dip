import Foundation

/// Detects cloud-sync (or similar) writes that put an older autosaved revision
/// back on disk while the user has already moved on (#142).
public struct SaveEchoHistory: Sendable {
    /// Exact UTF-16 source, not a hash: canonical String equality and arbitrary
    /// hash collisions must never discard bytes that were never saved (ADR-0002).
    /// Entries are bounded to keep the effect of every lookup deterministic,
    /// without changing the existing echo window or latest-save exemption.
    private static let maxEntries = 256
    /// Measured from the latest save. A typing burst postpones the next save,
    /// and a slow sync can replay the one before it well after it was written.
    private static let echoWindow: TimeInterval = 120

    private var saves: [(date: Date, source: [UTF16.CodeUnit])]

    public init() {
        saves = []
    }

    /// Call after a successful autosave with the bytes that were written.
    public mutating func recordSaved(_ text: String, at date: Date) {
        saves.append((date, Array(text.utf16)))
        if saves.count > Self.maxEntries {
            saves.removeFirst(saves.count - Self.maxEntries)
        }
    }

    /// True when `incoming` is an older autosave replay, not a legitimate reload.
    public func isStaleEcho(_ incoming: String, now: Date) -> Bool {
        guard let latest = saves.last else { return false }
        guard saves.count >= 2 else { return false }
        let source = Array(incoming.utf16)
        guard source != latest.source else { return false }
        guard now.timeIntervalSince(latest.date) <= Self.echoWindow else { return false }
        return saves.dropLast().contains { $0.source == source }
    }
}
