#if os(macOS)
import AppKit
import Foundation
import MarkdownCore

extension Notification.Name {
    static let tabsDidChange = Notification.Name("skinnyDipTabsDidChange")
    static let duplicateDocument = Notification.Name("skinnyDipDuplicateDocument")
    static let selectTab = Notification.Name("skinnyDipSelectTab")
    /// A recovered draft was stored as a Scratch Document for this window.
    static let adoptScratchDocument = Notification.Name("skinnyDipAdoptScratchDocument")
}

@MainActor
final class ScratchSession: ObservableObject {
    static let shared = ScratchSession()

    let store: ScratchStore
    @Published private(set) var recentlyClosed: [(id: UUID, title: String, closedAt: Date)] = []
    @Published private(set) var unflushed: Set<UUID> = []

    private var queue: [Queued] = []
    private var pendingRestore = false
    var isTerminating = false
    #if DEBUG
    /// Scratch ids whose saves should fail for a deterministic quit or close.
    /// Only DEBUG tests can nominate a failure; no other disk failures are injected.
    var failingScratchSaves: Set<UUID> = []
    #endif
    /// Scratch ids `saveAll` could not write on this quit.
    private var failedScratchSaves: Set<UUID> = []
    /// One AppKit autosave per saved file, cancelled when the next edit arrives.
    /// `autosavingDelay` stays 0: that timer covers every edited document, and an
    /// untitled Scratch Document has no file, so it fails and asks to save.
    private var autosaveTasks: [ObjectIdentifier: Task<Void, Never>] = [:]
    private var saveEchoHistories: [ObjectIdentifier: SaveEchoHistory] = [:]
    /// Editor text at the last `noteCommittedEdit`, used when an autosave finishes.
    private var latestCommittedText: [ObjectIdentifier: String] = [:]
    private var lives: [UUID: Live] = [:]
    private var scratchByWindow: [ObjectIdentifier: UUID] = [:]
    private var openDocuments: [ObjectIdentifier: OpenDocument] = [:]
    struct Snapshot: Equatable, Sendable {
        let text: String
        let meta: ScratchMeta
        let generation: Int
        let owner: ObjectIdentifier
        let admission = ScratchAdmission()

        static func == (lhs: Snapshot, rhs: Snapshot) -> Bool {
            lhs.text == rhs.text && lhs.meta == rhs.meta && lhs.generation == rhs.generation &&
                lhs.owner == rhs.owner && lhs.admission === rhs.admission
        }
    }
    private var acknowledged: [UUID: Snapshot] = [:]
    private var activeWrites: [UUID: Snapshot] = [:]
    private var coalescedEdits: [UUID: Snapshot] = [:]
    private var retryTasks: [UUID: Task<Void, Never>] = [:]
    private var attemptedRetries: [UUID: Int] = [:]
    private var pendingReopenFinalization = Set<UUID>()
    private var disposed = Set<UUID>()
    private var preparedCloses = Set<ObjectIdentifier>()
    private var refusedCloses = Set<ObjectIdentifier>()
    /// Recovery belongs to this failed document; another Scratch's close cannot
    /// overwrite it. The models hold no Markdown or live document.
    @Published private(set) var closeRecoveries: [ObjectIdentifier: ScratchCloseRecovery] = [:]
    private var didInstallHook = false

    struct Queued {
        var id: UUID
        var text: String
        var meta: ScratchMeta
        var storedMeta: ScratchMeta?
        var storedText: String?
        var reopenedFromClosed = false
        var pinnedTitle: String?
    }

    struct Live {
        var text: String
        var createdAt: Date
        var controller: EditorController?
        weak var window: NSWindow?
        var generation = 0
        /// Last Source and transaction identity actually read from the Store.
        var storedText: String?
        var storedMeta: ScratchMeta?
    }

    struct OpenDocument {
        var text: String
        var fileName: String?
        var suggested: String
        var scratchID: UUID?
    }

    private init() {
        let base = (try? FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )) ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let root = base
            .appendingPathComponent("Skinny Dip", isDirectory: true)
            .appendingPathComponent("Scratch", isDirectory: true)
        store = ScratchStore(root: root)
    }

    /// Saves a scratch before AppKit closes the window. A failed final store
    /// vetoes the original close, preserving its exact Source, Editor and dirty state.
    func installCloseHook() {
        guard !didInstallHook else { return }
        didInstallHook = true
        guard let method = class_getInstanceMethod(NSWindow.self, #selector(NSWindow.performClose(_:))) else { return }
        let original = method_getImplementation(method)
        typealias PerformClose = @convention(c) (AnyObject, Selector, Any?) -> Void
        let perform = unsafeBitCast(original, to: PerformClose.self)
        let block: @convention(block) (NSWindow, Any?) -> Void = { window, sender in
            // `performClose` autoreleases the window onto the caller's pool. Drain
            // that here so a close from outside the event loop does not leave those
            // autoreleases in the thread's root pool (#123).
            autoreleasepool {
                if window.tabbingIdentifier == "SkinnyDipDocument",
                   !ScratchSession.shared.prepareForClose(window: window) {
                    NSSound.beep()
                    return
                }
                perform(window, #selector(NSWindow.performClose(_:)), sender)
            }
        }
        method_setImplementation(method, imp_implementationWithBlock(block))
    }

    func prepareLaunch() {
        // 0 is the default, and it means NSDocument does no periodic autosave.
        // That timer applies to every edited document. An untitled Scratch
        // Document has no file, so the timer fails and asks to save. A saved
        // file is marked edited on each commit and autosaved from there.
        NSDocumentController.shared.autosavingDelay = 0
        try? store.purgeClosed(olderThan: 30)
        let documents = (try? store.open()) ?? []
        pendingRestore = !documents.isEmpty
        // File commands already observe this session. Assigning `recentlyClosed`
        // here publishes inside the launch view update (#128).
        DispatchQueue.main.async { [weak self] in
            self?.refreshClosed()
        }
    }

    /// Pinned Documents open after launch and take the place of an Untitled.
    var shouldOpenUntitled: Bool { !pendingRestore && !PinnedDocuments.shared.hasPins }

    func openRestoredDocuments() {
        // Restore pending Reopens through their actual window and persisted
        // provenance. Calling finish/save here would race the later attachment.
        let documents = (try? store.open()) ?? []
        pendingRestore = false
        guard !documents.isEmpty else { return }
        let groups = Dictionary(grouping: documents, by: \.meta.windowIndex)
        let previous = NSWindow.allowsAutomaticWindowTabbing
        for key in groups.keys.sorted() {
            let tabs = groups[key, default: []].sorted { $0.meta.tabIndex < $1.meta.tabIndex }
            // At launch the first window is not key yet, so `NSApp.keyWindow` is nil and
            // every later tab opened as a window of its own. Hold on to the new window.
            var host: NSWindow?
            for (index, tab) in tabs.enumerated() {
                queue = [Queued(id: tab.id, text: tab.text, meta: tab.meta, storedMeta: tab.meta,
                    storedText: tab.text, reopenedFromClosed: tab.reopening, pinnedTitle: nil)]
                let before = Set(NSApp.windows.map(ObjectIdentifier.init))
                NSWindow.allowsAutomaticWindowTabbing = index != 0
                DocumentTabs.newDocument(in: index == 0 ? nil : host)
                if host == nil {
                    host = NSApp.windows.first {
                        !before.contains(ObjectIdentifier($0)) && $0.windowController?.document is NSDocument
                    }
                }
            }
            if let first = host?.tabGroup?.windows.first {
                first.tabGroup?.selectedWindow = first
            }
        }
        NSWindow.allowsAutomaticWindowTabbing = previous
        NotificationCenter.default.post(name: .tabsDidChange, object: nil)
    }

    /// `DocumentGroup`'s new-document closure. AppKit opens existing files on
    /// its "NSDocumentController Opening" queue and SwiftUI still asks for a new
    /// document there; that placeholder is replaced by the file's contents, so
    /// off main it must not touch the Scratch queue (or assume the main actor).
    nonisolated static func makeDocumentForGroup() -> MarkdownDocument {
        guard Thread.isMainThread else { return MarkdownDocument() }
        return MainActor.assumeIsolated { shared.makeNewDocument() }
    }

    func makeNewDocument() -> MarkdownDocument {
        if !queue.isEmpty {
            let next = queue.removeFirst()
            return MarkdownDocument(
                source: next.text,
                scratchID: next.id,
                pinnedTitle: next.pinnedTitle,
                createdAt: next.meta.createdAt,
                storedMeta: next.storedMeta,
                storedText: next.storedText,
                reopenedFromClosed: next.reopenedFromClosed
            )
        }
        return MarkdownDocument(source: "", scratchID: UUID(), createdAt: Date())
    }

    func attach(
        scratchID: UUID?,
        text: String,
        createdAt: Date,
        storedMeta: ScratchMeta? = nil,
        storedText: String? = nil,
        reopenedFromClosed: Bool = false,
        controller: EditorController,
        window: NSWindow,
        fileName: String?,
        suggested: String
    ) {
        let key = ObjectIdentifier(window)
        openDocuments[key] = OpenDocument(text: text, fileName: fileName, suggested: suggested, scratchID: scratchID)
        guard let scratchID else {
            window.isRestorable = true
            return
        }
        let sameOwner = lives[scratchID]?.window.map(ObjectIdentifier.init) == key
        if !sameOwner {
            // Do not let an old attachment move its replacement on close.
            scratchByWindow = scratchByWindow.filter { $0.value != scratchID }
            invalidate(scratchID)
            disposed.remove(scratchID)
            acknowledged[scratchID] = nil
        }
        var live = lives[scratchID] ?? Live(text: text, createdAt: createdAt, controller: controller, window: window)
        if !sameOwner {
            live.storedText = storedText
            live.storedMeta = storedMeta
        }
        let generation = live.generation
        if let storedMeta, let storedText, !sameOwner {
            // Acknowledge the bytes read from Disk, not a newer UI value whose
            // attachment did not happen until after its binding changed.
            acknowledged[scratchID] = Snapshot(text: storedText, meta: storedMeta, generation: generation, owner: key)
        }
        live.text = text
        live.controller = controller
        live.window = window
        lives[scratchID] = live
        scratchByWindow[key] = scratchID
        window.isRestorable = false
        if reopenedFromClosed, !sameOwner {
            pendingReopenFinalization.insert(scratchID)
            Task { @MainActor [weak self] in
                self?.finishReopenIfOwned(scratchID, owner: key, text: text)
            }
        }
        if !sameOwner, !text.isEmpty {
            // Supplied Source and a moved restore both need a genuine disk write.
            let placement = placement(of: window)
            let needsInitialSave = storedText != text ||
                storedMeta?.windowIndex != placement.window || storedMeta?.tabIndex != placement.tab
            if needsInitialSave {
                unflushed.insert(scratchID)
                Task { @MainActor [weak self] in self?.flush(id: scratchID) }
            }
        }
    }

    func noteText(scratchID: UUID?, window: NSWindow?, text: String, suggested: String, fileName: String?) {
        if let window {
            openDocuments[ObjectIdentifier(window)] = OpenDocument(
                text: text, fileName: fileName, suggested: suggested, scratchID: scratchID
            )
        }
        guard let scratchID, var live = lives[scratchID] else { return }
        if let window {
            let key = ObjectIdentifier(window)
            guard live.window.map(ObjectIdentifier.init) == key else { return }
            if live.text != text {
                // A replayed binding notification is not a new close attempt.
                preparedCloses.remove(key)
                refusedCloses.remove(key)
            }
        }
        guard live.text != text else { return }
        live.text = text
        live.generation += 1
        lives[scratchID] = live
        unflushed.insert(scratchID)
    }

    private func snapshot(id: UUID, text: String? = nil) -> Snapshot? {
        guard let live = lives[id], let window = live.window else { return nil }
        let placement = placement(of: window)
        return Snapshot(text: text ?? live.text, meta: ScratchMeta(createdAt: live.createdAt,
            updatedAt: Date(), windowIndex: placement.window, tabIndex: placement.tab),
            generation: live.generation, owner: ObjectIdentifier(window))
    }
    private func acknowledged(_ snapshot: Snapshot, id: UUID) -> Bool {
        guard let live = lives[id], let saved = acknowledged[id],
              live.window.map(ObjectIdentifier.init) == snapshot.owner else { return false }
        return live.text == snapshot.text && live.generation == snapshot.generation &&
            saved.text == snapshot.text && saved.generation == snapshot.generation &&
            saved.owner == snapshot.owner && saved.meta.windowIndex == snapshot.meta.windowIndex &&
            saved.meta.tabIndex == snapshot.meta.tabIndex
    }
    private func sameWrite(_ lhs: Snapshot, _ rhs: Snapshot) -> Bool {
        lhs.text == rhs.text && lhs.generation == rhs.generation && lhs.owner == rhs.owner
    }
    func flush(id: UUID) {
        guard !isTerminating, !disposed.contains(id), !pendingReopenFinalization.contains(id),
              let window = lives[id]?.window else { return }
        guard !refusedCloses.contains(ObjectIdentifier(window)), let snapshot = snapshot(id: id) else { return }
        if activeWrites[id] != nil {
            if !acknowledged(snapshot, id: id) { coalescedEdits[id] = snapshot }
            return
        }
        guard !acknowledged(snapshot, id: id) else {
            // Editor state is deliberately published on the next turn, including
            // the unchanged empty-Source close which must be reentrant-safe.
            DispatchQueue.main.async { [weak self] in
                self?.finishAcknowledgement(id: id, snapshot: snapshot)
            }
            return
        }
        // A retry of C supersedes a coalesced B rather than replaying B after C.
        coalescedEdits.removeValue(forKey: id)?.admission.invalidate()
        start(snapshot, id: id)
    }
    private func start(_ snapshot: Snapshot, id: UUID) {
        activeWrites[id] = snapshot
        #if DEBUG
        if failingScratchSaves.contains(id) { finish(snapshot, id: id, success: false); return }
        #endif
        let admission = snapshot.admission
        Task.detached { [store, weak self] in
            var success = true
            do { try store.save(id: id, text: snapshot.text, meta: snapshot.meta) {
                admission.isCurrent
            } } catch { success = false }
            await self?.finish(snapshot, id: id, success: success)
        }
    }
    private func invalidate(_ id: UUID) {
        activeWrites.removeValue(forKey: id)?.admission.invalidate()
        coalescedEdits.removeValue(forKey: id)?.admission.invalidate()
        retryTasks.removeValue(forKey: id)?.cancel()
    }
    private func recordFailure(id: UUID) {
        unflushed.insert(id)
        guard let window = lives[id]?.window else { return }
        let key = ObjectIdentifier(window)
        // Regular autosave must not replace the explicit Retry Close recovery.
        guard closeRecoveries[key] == nil, !preparedCloses.contains(key), !isTerminating else { return }
        let recovery = ScratchCloseRecovery(window: window)
        recovery.noteFailedStore()
        closeRecoveries[key] = recovery
        let document = window.windowController?.document as? NSDocument
        if document?.isDocumentEdited != true { document?.updateChangeCount(.changeDone) }
    }
    private func ackSnapshot(id: UUID, snapshot: Snapshot) {
        guard acknowledged(snapshot, id: id) else { return }
        // Persistent state is recorded now; Editor and object publications wait
        // one turn so AppKit lifecycle callbacks remain reentrant-safe.
        unflushed.remove(id)
        DispatchQueue.main.async { [weak self] in
            self?.finishAcknowledgement(id: id, snapshot: snapshot)
        }
    }
    private func finishAcknowledgement(id: UUID, snapshot: Snapshot? = nil) {
        guard let snapshot = snapshot ?? self.snapshot(id: id), acknowledged(snapshot, id: id),
              activeWrites[id] == nil, coalescedEdits[id] == nil else { return }
        unflushed.remove(id)
        guard let window = lives[id]?.window else { return }
        (window.windowController?.document as? NSDocument)?.updateChangeCount(.changeCleared)
        closeRecoveries.removeValue(forKey: ObjectIdentifier(window))
        if pendingReopenFinalization.contains(id) {
            finishReopenIfOwned(id, owner: snapshot.owner, text: snapshot.text)
        }
        NotificationCenter.default.post(name: .tabsDidChange, object: nil)
    }
    private func finishReopenIfOwned(_ id: UUID, owner: ObjectIdentifier, text: String) {
        guard pendingReopenFinalization.contains(id),
              let snapshot = snapshot(id: id, text: text),
              snapshot.owner == owner, lives[id]?.text == text,
              let live = lives[id], live.storedText == text,
              let storedMeta = live.storedMeta else { return }
        do {
            try store.finishReopen(id: id, text: text, committedMeta: storedMeta)
            pendingReopenFinalization.remove(id)
        } catch {
            // Retry on the next close, quit, attachment or interrupted-restore launch.
            return
        }
        let reopening = ((try? store.recentlyClosed(limit: .max)) ?? []).contains { $0.id == id }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if reopening, self.recentlyClosed.contains(where: { $0.id == id }) { self.refreshClosed() }
            NotificationCenter.default.post(name: .tabsDidChange, object: nil)
        }
    }
    private func publishTabsChange() {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .tabsDidChange, object: nil)
        }
    }
    private func finish(_ snapshot: Snapshot, id: UUID, success: Bool) {
        guard let active = activeWrites[id], sameWrite(active, snapshot) else { return }
        activeWrites[id] = nil
        if success {
            attemptedRetries.removeValue(forKey: id)
            acknowledged[id] = snapshot
            if let next = coalescedEdits.removeValue(forKey: id), !acknowledged(next, id: id) {
                start(next, id: id)
            } else {
                coalescedEdits[id] = nil
            }
            ackSnapshot(id: id, snapshot: snapshot)
        } else if !snapshot.admission.isCurrent || disposed.contains(id) {
            coalescedEdits[id] = nil
        } else {
            recordFailure(id: id)
            let generation = lives[id]?.generation ?? snapshot.generation
            guard retryTasks[id] == nil, attemptedRetries[id] != generation else { return }
            attemptedRetries[id] = generation
            retryTasks[id] = Task { [weak self] in
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { return }
                self.retryTasks[id] = nil
                self.flush(id: id)
            }
        }
        publishTabsChange()
    }

    @discardableResult
    private func storeCheckpoint(_ snapshot: Snapshot, id: UUID) -> Bool {
        // An earlier admitted disk write wins first and is overwritten here; an
        // enqueue that has not yet entered the Store sees this invalidation.
        invalidate(id)
        do {
            #if DEBUG
            if failingScratchSaves.contains(id) { throw CocoaError(.fileWriteNoPermission) }
            #endif
            try store.save(id: id, text: snapshot.text, meta: snapshot.meta) {
                snapshot.admission.invalidate()
                return true
            }
            acknowledged[id] = snapshot
            ackSnapshot(id: id, snapshot: snapshot)
            return true
        } catch {
            recordFailure(id: id)
            return false
        }
    }

    /// Commits the latest Editor Source without moving anything to Recently Closed.
    /// AppKit's acceptance of the close is the later, separate archive decision.
    @discardableResult
    func prepareForClose(window: NSWindow) -> Bool {
        let key = ObjectIdentifier(window)
        guard window.tabbingIdentifier == "SkinnyDipDocument" || scratchByWindow[key] != nil else { return true }
        guard preparedCloses.insert(key).inserted else {
            return closeRecoveries[key] == nil
        }
        // This is a new explicit close attempt, not the binding callback after it.
        if let id = scratchByWindow[key], let live = lives[id],
           live.window.map(ObjectIdentifier.init) == key {
            let _ = commitPreparedSource(id: id, window: window)
            let stored = storeForClose(id: id)
            guard stored else {
                refusedCloses.insert(key)
                if let document = window.windowController?.document as? NSDocument,
                   !document.isDocumentEdited {
                    document.updateChangeCount(.changeDone)
                }
                let recovery = closeRecoveries[key] ?? ScratchCloseRecovery(window: window)
                recovery.noteFailedStore()
                closeRecoveries[key] = recovery
                return false
            }
            (window.windowController?.document as? NSDocument)?.updateChangeCount(.changeCleared)
            if closeRecoveries[key] != nil { closeRecoveries[key] = nil }
            return true
        }
        // A saved file stays with AppKit's close. Writing it here and then
        // clearing the change count drops the edit when that write fails.
        return true
    }

    private func commitPreparedSource(id: UUID, window: NSWindow) -> Bool {
        guard var live = lives[id], live.window === window,
              let latest = live.controller?.preparedSource(fallback: live.text),
              latest != live.text else { return false }
        live.text = latest
        live.generation += 1
        lives[id] = live
        unflushed.insert(id)
        let key = ObjectIdentifier(window)
        preparedCloses.remove(key)
        refusedCloses.remove(key)
        if var open = openDocuments[key] {
            open.text = latest
            openDocuments[key] = open
        }
        return true
    }

    /// A final checkpoint. Recently Closed is entered only by windowWillClose,
    /// after AppKit has actually accepted this close.
    private func storeForClose(id: UUID) -> Bool {
        guard let window = lives[id]?.window else { return false }
        if pendingReopenFinalization.contains(id) {
            finishReopenIfOwned(id, owner: ObjectIdentifier(window), text: lives[id]?.text ?? "")
            guard !pendingReopenFinalization.contains(id) else { return false }
        }
        guard let snapshot = snapshot(id: id), !acknowledged(snapshot, id: id) else { return true }
        return storeCheckpoint(snapshot, id: id)
    }

    func closeRecovery(for window: NSWindow) -> ScratchCloseRecovery? {
        closeRecoveries[ObjectIdentifier(window)]
    }

    /// Cancels this window's saved-file autosave while its document is still the
    /// one closing, then settles the scratch maps. Publications wait until this
    /// returns and do not retain the window: a task that captured it would leave
    /// the window in the thread's root pool, and a later turn can find a different
    /// document at the same address (#123, #124).
    func noteWindowClosing(_ window: NSWindow) {
        if let document = window.windowController?.document as? NSDocument {
            dropSavedFileAutosaveState(for: document)
        }
        // Closing a pinned Tab unpins it; quitting closes every window and doesn't.
        PinnedDocuments.shared.windowClosing(window, terminating: isTerminating)
        windowWillClose(window)
    }

    func windowWillClose(_ window: NSWindow) {
        let key = ObjectIdentifier(window)
        let prepared = preparedCloses.contains(key)
        openDocuments[key] = nil
        refusedCloses.remove(key)
        preparedCloses.remove(key)
        if closeRecoveries[key] != nil { closeRecoveries[key] = nil }
        let id = scratchByWindow.removeValue(forKey: key)
        let live = id.flatMap { lives[$0] }
        let hadScratch = id != nil && live != nil
        if hadScratch, let id {
            // A direct document.close() does not pass performClose. Commit its
            // pending Source too, before removing the sole in-memory snapshot.
            if !prepared { _ = commitPreparedSource(id: id, window: window) }
            // A failed direct close leaves its previously stored checkpoint active
            // for launch instead of inventing empty Source or deleting that file.
            if storeForClose(id: id), !isTerminating, !prepared {
                try? store.close(id: id)
            }
        }
        if let id {
            invalidate(id)
            lives[id] = nil
            acknowledged[id] = nil
            pendingReopenFinalization.remove(id)
        }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if hadScratch, let id, self.unflushed.contains(id) { self.unflushed.remove(id) }
            if hadScratch { self.refreshClosed() }
            NotificationCenter.default.post(name: .tabsDidChange, object: nil)
        }
    }

    /// Quit asked the delegate. The save itself already ran from `NSApplication.terminate`
    /// before AppKit's unsaved-document review; this marks the quit so closing a Scratch
    /// Document keeps it for the next launch instead of moving it to Recently Closed.
    func terminate() -> NSApplication.TerminateReply {
        isTerminating = true
        prepareForQuit()
        return .terminateNow
    }

    /// A committed edit in a saved file. The text view keeps its own undo manager,
    /// so nothing else moves the document's change count. Record every binding
    /// change, including one that arrives while an autosave of the previous
    /// change is still writing: AppKit's change-count token is how that save
    /// tells the later edit apart. Untitled documents stay with the scratch store.
    func noteCommittedEdit(in window: NSWindow?, text: String) {
        guard let document = window?.windowController?.document as? NSDocument else { return }
        guard let url = document.fileURL, isUserFile(url) else { return }
        document.updateChangeCount(.changeDone)
        // A draft of a real file stays edited until quit. Autosaving it while it
        // is still a draft writes the previous checkpoint back.
        guard !document.isDraft else { return }
        let key = ObjectIdentifier(document)
        // The text the file had when it opened is a save too: a sync client can
        // replay it right after our first autosave.
        if saveEchoHistories[key] == nil, let opened = try? String(contentsOf: url, encoding: .utf8) {
            var history = SaveEchoHistory()
            history.recordSaved(opened, at: .distantPast)
            saveEchoHistories[key] = history
        }
        latestCommittedText[key] = text
        autosaveTasks[key]?.cancel()
        autosaveTasks[key] = Task { @MainActor [weak self, weak document] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self, let document else { return }
            guard document.isDocumentEdited || document.hasUnautosavedChanges else { return }
            guard let url = document.fileURL, !document.isDraft, self.isUserFile(url) else { return }
            let wroteText = self.latestCommittedText[key] ?? text
            self.autosaveUserFile(document, key: key, wroteText: wroteText, retryingConflict: false)
        }
    }

    /// Whether a binding change is a sync client replaying an older autosave.
    func isStaleSaveEcho(_ text: String, in window: NSWindow?) -> Bool {
        guard let document = window?.windowController?.document as? NSDocument else { return false }
        guard let history = saveEchoHistories[ObjectIdentifier(document)] else { return false }
        return history.isStaleEcho(text, now: Date())
    }

    private func dropSavedFileAutosaveState(for document: NSDocument) {
        let key = ObjectIdentifier(document)
        autosaveTasks.removeValue(forKey: key)?.cancel()
        saveEchoHistories.removeValue(forKey: key)
        latestCommittedText.removeValue(forKey: key)
    }

    private func autosaveUserFile(
        _ document: NSDocument,
        key: ObjectIdentifier,
        wroteText: String,
        retryingConflict: Bool
    ) {
        document.autosave(withImplicitCancellability: true) { [weak self, weak document] error in
            guard let self, let document else { return }
            if !retryingConflict,
               let error = error as NSError?,
               error.domain == NSCocoaErrorDomain,
               error.code == 67000,
               let url = document.fileURL,
               let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
               let modDate = attrs[.modificationDate] as? Date {
                document.fileModificationDate = modDate
                // The retry writes what the document holds now, which may be a later commit.
                let latest = self.latestCommittedText[key] ?? wroteText
                self.autosaveUserFile(document, key: key, wroteText: latest, retryingConflict: true)
                return
            }
            // A window closed mid-save dropped this document's state; recording
            // now would hand its history to a document reusing the address.
            if error == nil, self.latestCommittedText[key] != nil {
                var history = self.saveEchoHistories[key] ?? SaveEchoHistory()
                history.recordSaved(wroteText, at: Date())
                self.saveEchoHistories[key] = history
            }
            // AppKit clears the change count before this runs. The next turn
            // is when the Tab dot and the footer can read the clean state.
            DispatchQueue.main.async { [weak document] in
                if let document { PinnedDocuments.shared.noteSaved(document) }
                NotificationCenter.default.post(name: .tabsDidChange, object: nil)
            }
        }
    }

    /// The user cancelled AppKit's quit review. `prepareForQuit` had stopped
    /// scratch flushes and Recently Closed; both apply again.
    func resumeAfterCancelledQuit() {
        isTerminating = false
        // A scratch debounce that expired during the review returned without
        // writing. Send anything the store does not already have.
        let saved = Dictionary(uniqueKeysWithValues: ((try? store.open()) ?? []).map { ($0.id, $0.text) })
        for (id, live) in lives where (saved[id] ?? "") != live.text {
            flush(id: id)
        }
    }

    /// An untitled document's change count. Scratch text is stored by us, so
    /// AppKit must not also try to autosave it. A quit in progress leaves the
    /// count alone: `saveAll` clears it after a successful write, and a failed
    /// write has to stay dirty until AppKit's review.
    func clearUntitledEdits(of document: NSDocument) {
        guard !isTerminating else { return }
        guard document.fileURL == nil else { return }
        guard !unflushed.contains(scratchID(for: document) ?? UUID()) else { return }
        // The native binding commit can arrive after the failed performClose.
        // It cannot turn the preserved document into a false Saved state.
        guard !document.windowControllers.contains(where: { controller in
            guard let window = controller.window else { return false }
            return closeRecoveries[ObjectIdentifier(window)] != nil
        }) else { return }
        document.updateChangeCount(.changeCleared)
    }

    func scratchID(for document: NSDocument) -> UUID? {
        for window in document.windowControllers.compactMap(\.window) {
            if let id = scratchByWindow[ObjectIdentifier(window)] { return id }
        }
        return nil
    }

    /// Settles documents before AppKit's unsaved-document review. Scratch text is
    /// stored by us. A draft with no file would otherwise put up the save panel.
    /// A saved file is not compared and not written here: AppKit autosaves it
    /// from its own change count.
    func prepareForQuit() {
        // Before the nested autosave run loop. A scratch debounce that fires
        // there must not clear a change count `saveAll` just set.
        isTerminating = true
        flushEditors()
        // `flushPendingEdit` writes the binding directly. SwiftUI may still
        // publish that value onto the document snapshot on a later turn, and a
        // run loop spun from inside the turn that started quit cannot be relied
        // on to do it. Autosave only runs once the snapshot matches the editor.
        commitEditorTextBeforeAutosave()
        saveAll()
        preserveDrafts()
        autosaveEditedUserFiles()
    }

    /// Saved files whose document snapshot does not yet hold the editor text.
    /// Autosaving one of them writes the previous text and clears the change count.
    private func commitEditorTextBeforeAutosave() {
        let deadline = Date().addingTimeInterval(1)
        while Date() < deadline, !documentsWaitingForEditorText().isEmpty {
            RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01))
        }
    }

    private func documentsWaitingForEditorText() -> [NSDocument] {
        NSDocumentController.shared.documents.filter { document in
            guard let url = document.fileURL, !document.isDraft, isUserFile(url) else { return false }
            guard document.isDocumentEdited || document.hasUnautosavedChanges else { return false }
            guard let editorText = text(of: document) else { return false }
            return snapshotText(of: document) != editorText
        }
    }

    /// What AppKit would write. Nil when the document cannot produce a wrapper.
    private func snapshotText(of document: NSDocument) -> String? {
        guard let type = document.fileType,
              let wrapper = try? document.fileWrapper(ofType: type),
              let data = wrapper.regularFileContents,
              let text = String(data: data, encoding: .utf8) else { return nil }
        return text
    }

    /// Writes every Scratch Document with its placement, the way quit does.
    func saveAll() {
        failedScratchSaves.removeAll()
        finishPendingReopens()
        for (id, live) in lives {
            guard let snapshot = snapshot(id: id, text: live.text) else {
                failedScratchSaves.insert(id)
                continue
            }
            if storeCheckpoint(snapshot, id: id) {
                (live.window?.windowController?.document as? NSDocument)?.updateChangeCount(.changeCleared)
            } else {
                failedScratchSaves.insert(id)
            }
        }
    }

    /// File ▸ Duplicate makes an untitled draft (`fileURL == nil`, `isDraft`).
    /// On unmodified main, quitting that document presents a Save sheet, because
    /// in-place autosave requires a file URL. Keep the text as a Scratch Document
    /// and clear the draft so the review has nothing to ask about. A draft that
    /// still points at a real file is just an edited user file: clearing the flag
    /// lets AppKit autosave it from its own change count. A failed read or a
    /// failed scratch write stays edited, so the panel can still ask about that
    /// one document.
    private func preserveDrafts() {
        for document in NSDocumentController.shared.documents where document.isDraft {
            guard let text = text(of: document) else {
                document.updateChangeCount(.changeDone)
                continue
            }
            let window = document.windowControllers.compactMap(\.window).first
            let scratchID = window.flatMap { scratchByWindow[ObjectIdentifier($0)] }
            if let url = document.fileURL, isDurableUserFile(url) {
                document.isDraft = false
                continue
            }
            if let scratchID {
                if scratchHasCurrentText(scratchID, text: text) {
                    // A temporary or missing URL must not stay attached, or the
                    // next edit autosaves there and ⌘S treats it as the file.
                    document.fileURL = nil
                    document.isDraft = false
                    document.updateChangeCount(.changeCleared)
                } else {
                    document.updateChangeCount(.changeDone)
                }
                continue
            }
            if !adoptRecoveredScratch(text, window: window) {
                document.updateChangeCount(.changeDone)
                continue
            }
            // The draft's URL is a temporary or missing file. Leaving it set
            // makes a later edit autosave there, and ⌘S saves there instead of
            // asking for a permanent place. This tab is an untitled Scratch now.
            document.fileURL = nil
            document.isDraft = false
            document.updateChangeCount(.changeCleared)
            guard let window, let id = scratchByWindow[ObjectIdentifier(window)] else { continue }
            // After the URL change, so the Tab's document binding still accepts the id.
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .adoptScratchDocument, object: window, userInfo: ["id": id])
            }
        }
    }

    /// Asks AppKit to autosave each saved file it already considers edited.
    /// Skinny does not compare text and does not write the bytes. A file AppKit
    /// does not consider edited — including one another app changed — is left alone.
    /// A failed autosave leaves that document edited so the system panel can ask
    /// about it alone.
    private func autosaveEditedUserFiles() {
        for document in NSDocumentController.shared.documents {
            guard let url = document.fileURL, !document.isDraft, isUserFile(url) else { continue }
            guard document.isDocumentEdited || document.hasUnautosavedChanges else { continue }
            // The snapshot still has the previous text. Leave the document
            // edited so AppKit asks instead of saving that text and clearing it.
            guard snapshotText(of: document) == text(of: document) else {
                if !document.isDocumentEdited { document.updateChangeCount(.changeDone) }
                continue
            }
            let wait = QuitSaveWait()
            document.autosave(withImplicitCancellability: false) { error in
                wait.error = error
                wait.finished = true
            }
            let deadline = Date().addingTimeInterval(5)
            while !wait.finished, Date() < deadline {
                RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.02))
            }
            if !wait.finished || wait.error != nil {
                if !document.isDocumentEdited { document.updateChangeCount(.changeDone) }
            }
        }
    }

    private func finishPendingReopens() {
        for id in pendingReopenFinalization {
            guard let live = lives[id], let window = live.window else { continue }
            finishReopenIfOwned(id, owner: ObjectIdentifier(window), text: live.text)
        }
    }

    /// Stores a draft that has no file as a Scratch Document for this window, and
    /// registers it so later edits and quits keep writing that same file.
    /// Empty text is nothing to store, but the Tab still has to be a Scratch
    /// Document or a later edit never flushes. A failed write of real text returns false.
    @discardableResult
    private func adoptRecoveredScratch(_ text: String, window: NSWindow?) -> Bool {
        guard let window else { return text.isEmpty }
        let id = UUID()
        let now = Date()
        if text.isEmpty {
            rememberScratch(id: id, text: "", window: window, createdAt: now)
            return true
        }
        let placement = placement(of: window)
        do {
            try store.save(
                id: id,
                text: text,
                meta: ScratchMeta(
                    createdAt: now,
                    updatedAt: now,
                    windowIndex: placement.window,
                    tabIndex: placement.tab
                )
            )
        } catch {
            return false
        }
        rememberScratch(id: id, text: text, window: window, createdAt: now)
        return true
    }

    /// Keeps a recovered draft on its window. Does not write; the caller saved
    /// any text worth keeping. The adopt notification is posted by the caller
    /// after the document has dropped its draft URL, so the Tab takes the id.
    private func rememberScratch(id: UUID, text: String, window: NSWindow, createdAt: Date) {
        lives[id] = Live(text: text, createdAt: createdAt, controller: nil, window: window)
        let key = ObjectIdentifier(window)
        scratchByWindow[key] = id
        if var open = openDocuments[key] {
            open.scratchID = id
            open.text = text
            open.fileName = nil
            openDocuments[key] = open
        } else {
            openDocuments[key] = OpenDocument(text: text, fileName: nil, suggested: "", scratchID: id)
        }
    }

    private func scratchHasCurrentText(_ id: UUID, text: String) -> Bool {
        if failedScratchSaves.contains(id) { return false }
        let saved = (try? store.open())?.first { $0.id == id }
        if text.isEmpty { return saved == nil }
        return saved?.text == text
    }

    private func flushEditors() {
        for window in NSApp.windows {
            guard let editor = editorView(in: window) else { continue }
            editor.editorCoordinator?.flushPendingEdit()
            let text = editor.string
            let key = ObjectIdentifier(window)
            if var open = openDocuments[key] {
                open.text = text
                openDocuments[key] = open
            }
            if let id = scratchByWindow[key], var live = lives[id], live.text != text {
                live.text = text
                live.generation += 1
                lives[id] = live
                unflushed.insert(id)
            }
        }
    }

    private func text(of document: NSDocument) -> String? {
        let windows = document.windowControllers.compactMap(\.window)
        for window in windows {
            if let editor = editorView(in: window) { return editor.string }
        }
        // The platform document does not implement `data(ofType:)`. The default
        // raises, which `try?` does not catch, so a draft with no editor yet
        // must come back as unreadable rather than crash quit.
        return nil
    }

    private func editorView(in window: NSWindow) -> NativeEditorTextView? {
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

    /// A path is a scratch file only when it lives in this store. A user file
    /// whose path happens to contain `/Scratch/` is still their file.
    func isScratchFile(_ url: URL) -> Bool {
        let file = Self.resolvedPath(url)
        let root = Self.resolvedPath(store.root)
        return file == root || file.hasPrefix(root + "/")
    }

    private static func resolvedPath(_ url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path
    }

    private func isUserFile(_ url: URL) -> Bool {
        !isScratchFile(url)
    }

    /// A file the user already has, not an autosave or scratch copy.
    private func isDurableUserFile(_ url: URL) -> Bool {
        guard isUserFile(url), !isAutosaveCopy(url) else { return false }
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) && !directory.boolValue
    }

    /// AppKit's autosave directory, not any folder that happens to use its name.
    private func isAutosaveCopy(_ url: URL) -> Bool {
        guard let directory = try? FileManager.default.url(
            for: .autosavedInformationDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: false
        ) else { return false }
        let file = Self.resolvedPath(url)
        let root = Self.resolvedPath(directory)
        return file == root || file.hasPrefix(root + "/")
    }

    func discardScratch(id: UUID) {
        pendingReopenFinalization.remove(id)
        invalidate(id)
        disposed.insert(id)
        acknowledged[id] = nil
        try? store.discard(id: id)
        lives[id] = nil
        unflushed.remove(id)
        if let affected = scratchByWindow.first(where: { $0.value == id })?.key,
           let window = NSApp.windows.first(where: { ObjectIdentifier($0) == affected }) {
            closeRecoveries[ObjectIdentifier(window)] = nil
        }
        scratchByWindow = scratchByWindow.filter { $0.value != id }
    }

    func reopenMostRecent() {
        guard let newest = recentlyClosed.first else { return }
        reopen(id: newest.id)
    }

    /// The ordinary menu command uses AppKit's key window. Lifecycle tests can
    /// name their real surviving native host without requiring foreground activation.
    func reopen(id: UUID, in host: NSWindow? = nil) {
        guard let restored = try? store.reopen(id: id) else { return }
        queue.append(Queued(id: id, text: restored.text, meta: restored.meta,
            storedMeta: restored.meta, storedText: restored.text, reopenedFromClosed: true, pinnedTitle: nil))
        DocumentTabs.newDocument(in: host ?? NSApp.keyWindow)
        NotificationCenter.default.post(name: .tabsDidChange, object: nil)
    }

    @discardableResult
    func newTabFromClipboard(
        contents: PasteboardContents,
        in window: NSWindow?,
        openDocument: (NSWindow?, Int?) -> Void = { DocumentTabs.newDocument(in: $0, at: $1) }
    ) -> Bool {
        guard let text = PasteAsMarkdown.text(for: contents),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return false }
        queue.append(Queued(
            id: UUID(), text: text,
            meta: ScratchMeta(createdAt: Date(), updatedAt: Date(), windowIndex: 0, tabIndex: 0),
            pinnedTitle: nil
        ))
        guard let window, openDocuments[ObjectIdentifier(window)] != nil else {
            // The command's caller resolves the normal front window. With no
            // document host, a rejected conversion must never reach this step
            // and a useful conversion creates a new window.
            openDocument(nil, nil)
            return true
        }
        openScratchAfter(window, openDocument: openDocument)
        return true
    }

    /// A supplied-text Scratch lives in the ordinary document window. Unlike
    /// Clipboard import, this command never invents a host when there is none.
    @discardableResult
    func newTabWithText(_ text: String, in window: NSWindow?) -> Bool {
        guard let window, openDocuments[ObjectIdentifier(window)] != nil else { return false }
        queue.append(Queued(
            id: UUID(), text: text,
            meta: ScratchMeta(createdAt: Date(), updatedAt: Date(), windowIndex: 0, tabIndex: 0),
            pinnedTitle: nil
        ))
        openScratchAfter(window)
        return true
    }

    func duplicate(window: NSWindow) {
        let key = ObjectIdentifier(window)
        guard let document = openDocuments[key] else { return }
        let title = DocumentTitle.duplicateTitle(fileName: document.fileName, suggested: document.suggested)
        let now = Date()
        queue.append(Queued(
            id: UUID(),
            text: document.text,
            meta: ScratchMeta(createdAt: now, updatedAt: now, windowIndex: 0, tabIndex: 0),
            pinnedTitle: title
        ))
        openScratchAfter(window)
    }

    private func openScratchAfter(
        _ window: NSWindow,
        openDocument: (NSWindow?, Int?) -> Void = { DocumentTabs.newDocument(in: $0, at: $1) }
    ) {
        let group = window.tabGroup
        let before = Set((group?.windows ?? [window]).map { ObjectIdentifier($0) })
        let currentIndex = group?.windows.firstIndex(where: { $0 === window }) ?? 0
        openDocument(window, currentIndex + 1)
        guard let group else { return }
        guard let newWindow = group.windows.first(where: { !before.contains(ObjectIdentifier($0)) }) else { return }
        let from = group.windows.firstIndex(where: { $0 === newWindow }) ?? 0
        let destination = min(currentIndex + 1, max(group.windows.count - 1, 0))
        if from != destination {
            group.removeWindow(newWindow)
            group.insertWindow(newWindow, at: min(destination, group.windows.count))
        }
        group.selectedWindow = newWindow
        NotificationCenter.default.post(name: .tabsDidChange, object: nil)
    }

    /// A Scratch Document with no text: closing it loses nothing (ADR-0007).
    func isBlank(_ window: NSWindow) -> Bool {
        guard let document = openDocuments[ObjectIdentifier(window)] else { return false }
        return document.scratchID != nil && document.fileName == nil && document.text.isEmpty
    }

    func isUnflushed(_ window: NSWindow) -> Bool {
        guard let id = scratchByWindow[ObjectIdentifier(window)] else { return false }
        return unflushed.contains(id)
    }

    func refreshClosed() {
        // A read error must not erase the user's still-valid last known list.
        if let entries = try? store.recentlyClosed(limit: 20) { recentlyClosed = entries }
    }

    private func placement(of window: NSWindow?) -> (window: Int, tab: Int) {
        guard let window else { return (0, 0) }
        let documentWindows = NSApp.windows
            .filter { $0.tabbingIdentifier == "SkinnyDipDocument" }
            .sorted { $0.windowNumber < $1.windowNumber }
        var groups: [NSWindowTabGroup] = []
        for candidate in documentWindows {
            guard let group = candidate.tabGroup else { continue }
            if !groups.contains(where: { $0 === group }) { groups.append(group) }
        }
        let windowIndex = groups.firstIndex(where: { $0 === window.tabGroup }) ?? 0
        let tabIndex = window.tabGroup?.windows.firstIndex(where: { $0 === window }) ?? 0
        return (windowIndex, tabIndex)
    }
}

/// Thread-safe only for whether this particular admitted snapshot may write.
/// It has no access to MainActor session state.
final class ScratchAdmission: @unchecked Sendable {
    private let lock = NSLock()
    private var current = true
    var isCurrent: Bool { lock.lock(); defer { lock.unlock() }; return current }
    func invalidate() { lock.lock(); current = false; lock.unlock() }
}

/// The completion of `NSDocument.autosave` is delivered on the main queue.
private final class QuitSaveWait: @unchecked Sendable {
    var error: Error?
    var finished = false
}

extension NSWindow {
    /// File ▸ Close already closes a tab. ⌘W and the tab ✕ call the same method
    /// after saving, so AppKit does not ask about a scratch document. A failed
    /// final Scratch store vetoes the actual close instead of losing its Editor.
    func closeDocumentWindow() {
        guard ScratchSession.shared.prepareForClose(window: self) else {
            NSSound.beep()
            return
        }
        performClose(standardWindowButton(.closeButton) ?? self)
    }
}
#endif
