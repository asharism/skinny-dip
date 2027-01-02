#if os(macOS)
import AppKit
import Foundation
import MarkdownCore

/// App-scoped security-scoped bookmarks. The sandbox only lets a later launch
/// open a file the user picked through one of these. Resolving starts access
/// and holds it for the session: autosave writes to the file long after launch.
struct SecurityScopedBookmarks: PinBookmarking {
    func bookmark(for url: URL) throws -> Data {
        try url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    func resolve(_ bookmark: Data) throws -> (url: URL, isStale: Bool) {
        var stale = false
        let url = try URL(
            resolvingBookmarkData: bookmark,
            options: [.withSecurityScope, .withoutUI],
            relativeTo: nil,
            bookmarkDataIsStale: &stale
        )
        // Access first: a stale bookmark can only be made again, and the file
        // only checked, while the app may reach it.
        let accessing = url.startAccessingSecurityScopedResource()
        guard !PinStore.isInTrash(url), FileManager.default.fileExists(atPath: url.path) else {
            if accessing { url.stopAccessingSecurityScopedResource() }
            throw CocoaError(.fileNoSuchFile)
        }
        return (url, stale)
    }
}

/// Pinned Documents (#136): saved files whose Tabs reopen on every launch, at the
/// left of the first Window's strip. Closing a pinned Tab unpins it; quitting
/// doesn't. The list itself is `PinStore`.
@MainActor
final class PinnedDocuments: ObservableObject {
    static let shared = PinnedDocuments()

    struct FrontTab: Equatable {
        var canPin = false
        var isPinned = false
    }

    /// Tests swap in a store with its own defaults, so they never touch the
    /// app's real pins.
    var store: PinStore
    /// Tests replace the Window's sheet presenter so failure needs no AppKit dialog.
    var pinErrorPresenter: @MainActor (Error, NSWindow) -> Void = PinnedDocuments.presentPinFailure(_:on:)
    /// The front Tab, for File ▸ Pin Tab. Commands don't re-read the key window
    /// by themselves, so this publishes when it changes. `WindowTabModel.refresh`
    /// (key window, Tab, and document changes) asks for it.
    @Published private(set) var front = FrontTab()
    private var frontPending = false
    #if DEBUG
    /// Native tests distinguish a completed refresh from an unchanged published value.
    private(set) var frontRefreshCount = 0
    private(set) var refreshedFrontWindow: ObjectIdentifier?
    /// Observes completion work actually executing, even if focus no longer qualifies.
    private(set) var pinFailureFocusCompletionCount = 0
    private(set) var pinFailureFocusCompletionWindow: ObjectIdentifier?
    #endif

    private init() {
        store = PinStore(defaults: .standard, bookmarks: SecurityScopedBookmarks())
    }

    /// True when there are pins to open, before any is resolved.
    var hasPins: Bool { !store.urls.isEmpty }

    // MARK: Tabs

    /// The saved file a Tab shows, or nil for a Scratch Document or a draft.
    func fileURL(of window: NSWindow) -> URL? {
        guard let document = window.windowController?.document as? NSDocument,
              !document.isDraft,
              let url = document.fileURL,
              !ScratchSession.shared.isScratchFile(url) else { return nil }
        return url
    }

    func canPin(_ window: NSWindow) -> Bool { fileURL(of: window) != nil }

    func isPinned(_ window: NSWindow) -> Bool {
        guard let url = fileURL(of: window) else { return false }
        return store.isPinned(url)
    }

    /// Pins or unpins a Tab. A pinned Tab moves to the end of the pinned Tabs
    /// at the left of its strip; an unpinned one to just after them.
    func toggle(_ window: NSWindow) {
        guard let url = fileURL(of: window) else { return }
        // A repeated Pin Tab command cannot dismiss or bypass its error sheet.
        guard window.attachedSheet == nil else { return }
        if store.isPinned(url) {
            store.unpin(url)
        } else {
            do {
                try store.pin(url)
            } catch {
                // A failed new pin has not changed the store or Tab strip. The
                // sheet's dismissal path likewise performs no mutation.
                pinErrorPresenter(error, window)
                return
            }
        }
        if let group = window.tabGroup {
            arrange(group)
            group.selectedWindow = window
        }
        NotificationCenter.default.post(name: .tabsDidChange, object: nil)
    }

    func toggleFront() {
        guard let window = DocumentTabs.frontDocumentTab() else { return }
        toggle(window)
    }

    static func pinFailure(_ error: Error) -> NSError {
        let source = error as NSError
        var userInfo = source.userInfo
        let description = source.localizedDescription
        let bareDescription = NSError(domain: source.domain, code: source.code).localizedDescription
        // Foundation domains can supply useful text outside userInfo. Replace
        // only NSError's generic "domain error code" fallback, not that text.
        let isGeneric = description == bareDescription
            && description.contains(String(source.code))
        if description.isEmpty || isGeneric {
            userInfo[NSLocalizedDescriptionKey] = NSLocalizedString(
                "Couldn’t Pin Tab",
                comment: "Pin Tab failure alert title when the bookmark error has no description"
            )
        } else {
            userInfo[NSLocalizedDescriptionKey] = description
        }
        userInfo[NSLocalizedRecoverySuggestionErrorKey] = NSLocalizedString(
            "Choose Pin Tab again to retry.",
            comment: "Pin Tab failure alert recovery suggestion"
        )
        return NSError(domain: source.domain, code: source.code, userInfo: userInfo)
    }

    private static func presentPinFailure(_ error: Error, on window: NSWindow) {
        let failure = pinFailure(error)
        // AppKit can select a background target's Tab when it begins a sheet.
        // Undo that synchronous selection before another user action can run.
        let group = window.tabGroup
        let selected = group?.selectedWindow ?? window
        let responder = selected.firstResponder
        let alert = NSAlert(error: failure)
        let alertWindow = alert.window
        alert.beginSheetModal(for: window) {
            [weak window, weak selected, weak group, weak responder, weak alertWindow] _ in
            // AppKit can finish key-window placement after this completion returns.
            // Re-check user intent at that boundary, never reselecting a Tab here.
            DispatchQueue.main.async { [window, selected, group, responder, alertWindow] in
                guard let window, let selected, let group else { return }
                restorePinFailureFocus(
                    on: window,
                    selected: selected,
                    group: group,
                    sheet: alertWindow,
                    responder: responder
                )
                #if DEBUG
                PinnedDocuments.shared.pinFailureFocusCompletionCount += 1
                PinnedDocuments.shared.pinFailureFocusCompletionWindow = ObjectIdentifier(window)
                #endif
            }
        }
        if let group,
           selected !== window, group.selectedWindow === window,
           group.windows.contains(where: { $0 === selected }) {
            group.selectedWindow = selected
        }
        let announcement = [failure.localizedDescription, failure.localizedRecoverySuggestion]
            .compactMap { $0 }
            .joined(separator: " ")
        NSAccessibility.post(
            element: NSApp as Any,
            notification: .announcementRequested,
            userInfo: [
                .announcement: announcement,
                .priority: NSAccessibilityPriorityLevel.high.rawValue,
            ]
        )
    }

    /// Dismissal restores focus only, not selection: a later target-Tab choice
    /// to reach this sheet is intentional and must not be undone. Never activate
    /// another app, restore into a different group, or steal another Window's key
    /// status. Validate the live responder before changing key-window placement.
    static func restorePinFailureFocus(
        on window: NSWindow,
        selected: NSWindow,
        group originalGroup: NSWindowTabGroup,
        sheet alertWindow: NSWindow?,
        responder: NSResponder?
    ) {
        guard NSApp.isActive,
              window.tabGroup === originalGroup,
              selected.tabGroup === originalGroup,
              originalGroup.selectedWindow === selected,
              originalGroup.windows.contains(where: { $0 === selected }),
              selected.firstResponder === responder,
              responder?.acceptsFirstResponder == true,
              let view = responder as? NSView,
              let content = selected.contentView,
              view.window === selected,
              view.isDescendant(of: content) else { return }
        // Only the alert's own dismissal transition may restore key placement.
        // An unrelated key Window is a later user choice that must remain intact.
        let key = NSApp.keyWindow
        guard key == nil || key === selected || key === window || key === alertWindow else { return }
        if key !== selected {
            selected.makeKeyAndOrderFront(nil)
        }
        guard NSApp.keyWindow === selected else { return }
        selected.makeFirstResponder(view)
    }

    /// A Tab is closing; its document is still attached. Quit closes every
    /// window, so the pin stays then.
    func windowClosing(_ window: NSWindow, terminating: Bool) {
        guard let url = fileURL(of: window), store.isPinned(url) else { return }
        store.noteClosed(url, terminating: terminating)
    }

    /// An open document's file moved, was renamed, or was saved elsewhere.
    func noteMoved(from old: URL, to new: URL) {
        guard store.isPinned(old) else { return }
        store.noteMoved(from: old, to: new)
        NotificationCenter.default.post(name: .tabsDidChange, object: nil)
    }

    /// A pinned file was saved. A safe save gives the file a new file ID, so the
    /// bookmark is made again while its path is known.
    func noteSaved(_ document: NSDocument) {
        guard let url = document.fileURL, !document.isDraft, store.isPinned(url) else { return }
        store.refreshBookmark(for: url)
    }

    /// Quit, after the last saves: fresh bookmarks, and the next launch opens
    /// the pins in the order their Tabs have now.
    func prepareForQuit() {
        let urls = Self.documentGroups().flatMap { $0.windows.compactMap { fileURL(of: $0) } }
        let pinned = urls.filter { store.isPinned($0) }
        pinned.forEach(store.refreshBookmark)
        store.reorder(pinned)
    }

    /// Moves the pinned Tabs of `group` to its left, in pin order, keeping the
    /// rest in their order after them.
    func arrange(_ group: NSWindowTabGroup) {
        let order = store.urls
        func rank(_ window: NSWindow) -> Int? {
            guard let url = fileURL(of: window) else { return nil }
            return order.firstIndex { PinStore.same($0, url) }
        }
        let windows = group.windows
        let pinned = windows.filter { rank($0) != nil }.sorted { rank($0)! < rank($1)! }
        let wanted = pinned + windows.filter { rank($0) == nil }
        guard wanted.map(ObjectIdentifier.init) != windows.map(ObjectIdentifier.init) else { return }
        let selected = group.selectedWindow
        for (index, window) in wanted.enumerated() where group.windows.firstIndex(where: { $0 === window }) != index {
            group.removeWindow(window)
            group.insertWindow(window, at: min(index, group.windows.count))
        }
        if let selected { group.selectedWindow = selected }
    }

    // MARK: Launch

    /// Opens every pin as a Tab of the first Window, ahead of its other Tabs.
    /// A file already open (AppKit window restoration, a Finder open) keeps its
    /// Tab, which moves to the left. A file that can't be found is unpinned.
    /// `completion` says whether any pinned file is open.
    func openAtLaunch(completion: @escaping (Bool) -> Void) {
        let urls = store.resolveAll()
        guard !urls.isEmpty else {
            completion(false)
            return
        }
        let closed = urls.filter { NSDocumentController.shared.document(for: $0) == nil }
        let host = Self.documentGroups().first?.windows.first
        // Opening selects each new Tab. The Tab that was in front (a restored
        // Scratch Document, a file from Finder) stays in front.
        let selected = host?.tabGroup?.selectedWindow
        let finish: () -> Void = { [weak self] in
            guard let self else { return }
            for group in Self.documentGroups() { self.arrange(group) }
            if let selected, let group = selected.tabGroup {
                group.selectedWindow = selected
            } else if let first = Self.documentGroups().first?.windows.first {
                first.tabGroup?.selectedWindow = first
            }
            NotificationCenter.default.post(name: .tabsDidChange, object: nil)
            completion(urls.contains { NSDocumentController.shared.document(for: $0) != nil })
        }
        guard !closed.isEmpty else {
            finish()
            return
        }
        if let host {
            DocumentTabs.open(closed, in: host, at: 0, completion: finish)
            return
        }
        NSDocumentController.shared.openDocument(withContentsOf: closed[0], display: true) { document, _, _ in
            Task { @MainActor in
                let window = document?.windowControllers.first?.window
                guard let window else {
                    finish()
                    return
                }
                DocumentTabs.adoptIfNeeded(window)
                DocumentTabs.open(Array(closed.dropFirst()), in: window, at: 1, completion: finish)
            }
        }
    }

    // MARK: Helpers

    /// Document Windows' tab groups, first Window first (the order Scratch
    /// Documents use for placement).
    static func documentGroups() -> [NSWindowTabGroup] {
        let windows = NSApp.windows
            .filter { $0.tabbingIdentifier == "SkinnyDipDocument" && $0.windowController?.document is NSDocument }
            .sorted { $0.windowNumber < $1.windowNumber }
        var groups: [NSWindowTabGroup] = []
        for window in windows {
            guard let group = window.tabGroup else { continue }
            if !groups.contains(where: { $0 === group }) { groups.append(group) }
        }
        return groups
    }

    func scheduleFrontRefresh() {
        guard !frontPending else { return }
        frontPending = true
        // Never publish from inside the update that asked (#128).
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            frontPending = false
            let window = DocumentTabs.frontDocumentTab()
            let next = FrontTab(
                canPin: window.map(canPin) ?? false,
                isPinned: window.map(isPinned) ?? false
            )
            if next != front { front = next }
            #if DEBUG
            frontRefreshCount += 1
            refreshedFrontWindow = window.map(ObjectIdentifier.init)
            #endif
        }
    }
}
#endif
