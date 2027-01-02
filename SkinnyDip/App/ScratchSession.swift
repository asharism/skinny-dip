#if os(macOS)
import AppKit
import Foundation
import MarkdownCore
import SwiftUI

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
    var unflushed: Set<UUID> = [] {
        didSet { scheduleStatePublication() }
    }

    private var queue: [Queued] = []
    private var pendingRestore = false
    var isTerminating = false
    #if DEBUG
    /// Scratch ids whose saves should fail for a deterministic quit or close.
    /// Only DEBUG tests can nominate a failure; no other disk failures are injected.
    var failingScratchSaves: Set<UUID> = []
    var failingScratchArchives: Set<UUID> = []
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
            Data(lhs.text.utf8) == Data(rhs.text.utf8) && lhs.meta == rhs.meta && lhs.generation == rhs.generation &&
                lhs.owner == rhs.owner && lhs.admission === rhs.admission
        }
    }
    private var acknowledged: [UUID: Snapshot] = [:]
    private var activeWrites: [UUID: Snapshot] = [:]
    private var coalescedEdits: [UUID: Snapshot] = [:]
    private var retryTasks: [UUID: Task<Void, Never>] = [:]
    private var attemptedRetries: [UUID: Int] = [:]
    /// Native byte-exact commits schedule the ordinary debounce here as well;
    /// canonical String equality elsewhere cannot swallow the only save.
    private var scratchDebounceTasks: [UUID: Task<Void, Never>] = [:]
    private var pendingReopenFinalization = Set<UUID>()
    private var disposed = Set<UUID>()
    private struct PreparedClose {
        let id: UUID
        let owner: ObjectIdentifier
        let snapshot: Snapshot
        var retiresSource = false
    }
    private var preparedCloses: [UUID: PreparedClose] = [:]
    /// Only the receipt of this exact empty Snapshot authorizes retirement.
    private var retiredCheckpoints: [UUID: Snapshot] = [:]
    private var refusedCloses = Set<UUID>()
    /// Recovery belongs to one durable transaction, never to a window address.
    /// Dictionary changes are immediate for native actions; publication is deferred.
    private(set) var closeRecoveries: [UUID: ScratchCloseRecovery] = [:] {
        didSet { scheduleStatePublication() }
    }
    private var statePublicationScheduled = false
    /// IDs of accepted close transactions. No detached Editor participates in retry.
    private var pendingAcceptedArchives = Set<UUID>()
    /// The exact durable checkpoint captured before AppKit accepted the close.
    /// Retry never obtains Source or placement from the detached Editor.
    private var acceptedArchiveCheckpoints: [UUID: Snapshot] = [:]
    private var didInstallHook = false
    private var documentIDs: [ObjectIdentifier: UUID] = [:]
    private var windowObservers: [ObjectIdentifier: NSObjectProtocol] = [:]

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
        /// The live owner's original transaction token, independent of the
        /// one-time disk bytes retained for attachment acknowledgement.
        var reopeningToken: UUID?
        /// A moved host must not replay its old binding over refused newer Source.
        var awaitingPreservedBinding = false
        /// The real ContentView `$document.source`, supplied by its registration.
        var source: Binding<String>?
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

        // NSObject.performClose bypasses NSDocument.close. Keep that same
        // pre-acceptance checkpoint; after quit has begun AppKit may call this
        // route itself during its unsaved-document review.
        guard let closeMethod = class_getInstanceMethod(NSDocument.self, #selector(NSDocument.close)) else { return }
        let closeOriginal = method_getImplementation(closeMethod)
        typealias CloseDocument = @convention(c) (AnyObject, Selector) -> Void
        let close = unsafeBitCast(closeOriginal, to: CloseDocument.self)
        let closeBlock: @convention(block) (NSDocument) -> Void = { document in
            guard let window = document.windowControllers.compactMap(\.window).first(where: {
                $0.tabbingIdentifier == "SkinnyDipDocument"
            }) else {
                close(document, #selector(NSDocument.close))
                return
            }
            let session = ScratchSession.shared
            if session.isTerminating {
                //saveAll did the Store checkpoint and marked failures dirty.
                //Do not veto AppKit's own review or do a second performClose.
            } else if !session.prepareForClose(window: window) {
                NSSound.beep()
                return
            }
            close(document, #selector(NSDocument.close))
        }
        method_setImplementation(closeMethod, imp_implementationWithBlock(closeBlock))
    }



    func prepareLaunch() {
        // 0 is the default, and it means NSDocument does no periodic autosave.
        // That timer applies to every edited document. An untitled Scratch
        // Document has no file, so the timer fails and asks to save. A saved
        // file is marked edited on each commit and autosaved from there.
        NSDocumentController.shared.autosavingDelay = 0
        try? store.recoverAcceptedArchives()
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
        source: Binding<String>? = nil,
        window: NSWindow,
        fileName: String?,
        suggested: String
    ) {
        let key = ObjectIdentifier(window)
        openDocuments[key] = OpenDocument(text: text, fileName: fileName, suggested: suggested, scratchID: scratchID)
        for id in pendingAcceptedArchives where id != scratchID {
            // An accepted Scratch's durable recovery never follows a recycled
            // window address, including when this new address accepts B.
            finishRecoveredArchive(id: id)
        }
        guard let scratchID else {
            window.isRestorable = true
            return
        }
        let previous = lives[scratchID]
        let firstAttachment = previous == nil
        let oldOwner = previous?.window.map(ObjectIdentifier.init)
        let sameOwner = oldOwner == key
        var refusedTransfer = false
        var preserveLatestSource = false
        if oldOwner != key {
            preserveLatestSource = preparedCloses[scratchID] != nil ||
                refusedCloses.contains(scratchID) || closeRecoveries[scratchID] != nil
            // The failed owner may have died before its replacement attached.
            // Refusal and its exact Source belong to the UUID, not weak liveness.
            if preserveLatestSource {
                refusedCloses.insert(scratchID)
                refusedTransfer = true
                recoveryFor(scratchID, window: window).bind(window)
            }
        }
        let newDiskRestoration = firstAttachment && reopenedFromClosed
        if !sameOwner {
            // A new Editor owns no old snapshot, but its writer remains admitted.
            scratchByWindow = scratchByWindow.filter { $0.value != scratchID }
            disposed.remove(scratchID)
            acknowledged[scratchID] = nil
        }
        var live = previous ?? Live(text: text, createdAt: createdAt, controller: controller, window: window)
        if preserveLatestSource {
            // The replacement's older Binding is not a user edit. Retain B and
            // keep it unflushed until the real Native wrapper publishes B.
            live.awaitingPreservedBinding = true
            unflushed.insert(scratchID)
        }
        if firstAttachment, let storedMeta {
            live.createdAt = storedMeta.createdAt
            // Second-host adoption retains its original one-shot identity.
            live.reopeningToken = storedMeta.reopeningToken ?? live.reopeningToken
        }
        let generation = live.generation
        if firstAttachment, let storedMeta, let storedText,
           store.persistedReceipt(id: scratchID, text: storedText, meta: storedMeta) != nil,
           !failedScratchSaves.contains(scratchID), !unflushed.contains(scratchID) {
            // Acknowledge the bytes read from Disk, not a newer UI value whose
            // attachment did not happen until after its binding changed.
            acknowledged[scratchID] = Snapshot(text: storedText, meta: storedMeta, generation: generation, owner: key)
        }
        if firstAttachment || !sameOwner {
            // An older binding must never erase preserved failed-close Source.
            live.text = preserveLatestSource ? previous?.text ?? text : text
            if preserveLatestSource { openDocuments[key]?.text = live.text }
            if !firstAttachment {
                // A replacement attachment is a distinct editor generation,
                // even when its binding still holds an older Source.
                live.generation += 1
                live.storedText = nil
                live.storedMeta = nil
            }
        }
        live.controller = controller
        if preserveLatestSource { live.source = source }
        live.window = window
        if firstAttachment, storedText.map({ Data($0.utf8) }) == Data(text.utf8) {
            live.storedText = storedText
            live.storedMeta = storedMeta
        }
        if live.storedText == nil { live.storedMeta = nil }
        live.storedText = nil
        lives[scratchID] = live
        if let document = window.windowController?.document as? NSDocument {
            documentIDs[ObjectIdentifier(document)] = scratchID
        }
        scratchByWindow[key] = scratchID
        if refusedTransfer { unflushed.insert(scratchID) }
        window.isRestorable = false
        if live.awaitingPreservedBinding {
            let source = live.text
            DispatchQueue.main.async { [weak self, weak controller] in
                guard let self, var live = self.lives[scratchID],
                      live.window === window, live.controller === controller,
                      live.awaitingPreservedBinding else { return }
                guard let coordinator = controller?.nativeTextView?.editorCoordinator,
                      let sourceBinding = live.source,
                      live.window.map(ObjectIdentifier.init) == ObjectIdentifier(window)
                else { return }
                // Install the actual ContentView Source before Native authority.
                sourceBinding.wrappedValue = source
                coordinator.publishPreservedSource(source)
                // The wrapper publishes the source binding synchronously. Its
                // echo is accepted only because it is byte-identical to B.
                if Data(live.text.utf8) == Data(source.utf8),
                   Data(sourceBinding.wrappedValue.utf8) == Data(source.utf8) {
                    live.awaitingPreservedBinding = false
                    self.lives[scratchID] = live
                }
                if var open = self.openDocuments[ObjectIdentifier(window)] {
                    open.text = source
                    self.openDocuments[ObjectIdentifier(window)] = open
                }
                self.publishTabsChange()
            }
        }
        if windowObservers[key] == nil {
            windowObservers[key] = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification, object: window, queue: .main
            ) { [weak self] _ in
                // Capture only the Sendable key; AppKit's Notification is not
                // Sendable across the observer's isolation boundary.
                MainActor.assumeIsolated {
                    self?.noteWindowClosing(key: key)
                }
            }
        }
        if newDiskRestoration { pendingReopenFinalization.insert(scratchID) }
        if firstAttachment, pendingAcceptedArchives.contains(scratchID) {
            dispose(scratchID)
            finishRecoveredArchive(id: scratchID)
            return
        }
        if firstAttachment { _ = finishReopenIfOwned(scratchID, owner: key, text: text) }
        if !sameOwner, !live.text.isEmpty, !refusedTransfer {
            let placement = placement(of: window)
            let needsInitialSave = !firstAttachment ||
                storedText.map({ Data($0.utf8) }) != Data(text.utf8) ||
                storedMeta?.windowIndex != placement.window || storedMeta?.tabIndex != placement.tab
            if needsInitialSave {
                unflushed.insert(scratchID)
                Task { @MainActor [weak self] in self?.flush(id: scratchID) }
            }
        }
        if newDiskRestoration {
            _ = finishReopenIfOwned(scratchID, owner: key, text: text)
        }
        if pendingReopenFinalization.contains(scratchID) { presentReopenRecovery(scratchID) }
    }

    func noteText(scratchID: UUID?, window: NSWindow?, text: String, suggested: String, fileName: String?, unflushed unflushedEdit: Bool = true) {
        if let window {
            openDocuments[ObjectIdentifier(window)] = OpenDocument(
                text: text, fileName: fileName, suggested: suggested, scratchID: scratchID
            )
        }
        guard let scratchID, var live = lives[scratchID] else { return }
        // The real Native replacement publishes B with the remote-edit guard.
        // Only its byte-identical binding echo may finish the handoff; an older
        // Binding A cannot clear it or remove the failed-close transaction.
        if live.awaitingPreservedBinding {
            guard Data(live.text.utf8) == Data(text.utf8), !unflushedEdit else { return }
            live.awaitingPreservedBinding = false
            lives[scratchID] = live
            return
        }
        // B's exact binding echo clears this gate. Once the new editor owns
        // that Source, its later real edits may differ from the binding while
        // the ordinary native edit is being committed.
        // A deliberate blank replacement is an edit even though its string is
        // unchanged. Establish settlement authority before any equality guard.
        if unflushedEdit { unflushed.insert(scratchID); live.awaitingPreservedBinding = false; lives[scratchID] = live }
        if let window {
            let key = ObjectIdentifier(window)
            guard live.window.map(ObjectIdentifier.init) == key else { return }
            if preparedCloses.removeValue(forKey: scratchID) != nil {
                refusedCloses.remove(scratchID)
            }
        }
        guard Data(live.text.utf8) != Data(text.utf8) else { return }
        live.text = text
        preparedCloses = preparedCloses.filter { $0.value.id != scratchID }
        live.generation += 1
        lives[scratchID] = live
        unflushed.insert(scratchID)
        // Newer Source still finishes Reopen using its durable token; the
        // Store validates the current checkpoint instead of its original text.
    }

    private func snapshot(id: UUID, text: String? = nil) -> Snapshot? {
        guard let live = lives[id], let window = live.window else { return nil }
        let placement = placement(of: window)
        cancelScratchDebounce(id: id)
        return Snapshot(text: text ?? live.text, meta: ScratchMeta(createdAt: live.createdAt,
            updatedAt: Date(), windowIndex: placement.window, tabIndex: placement.tab,
            reopeningToken: live.reopeningToken),
            generation: live.generation, owner: ObjectIdentifier(window))
    }
    private func acknowledged(_ snapshot: Snapshot, id: UUID) -> Bool {
        guard let live = lives[id], let window = live.window,
              live.window.map(ObjectIdentifier.init) == snapshot.owner,
              let saved = acknowledged[id] else { return false }
        let currentPlacement = placement(of: window)
        return Data(live.text.utf8) == Data(snapshot.text.utf8) && live.generation == snapshot.generation &&
            Data(saved.text.utf8) == Data(snapshot.text.utf8) && saved.generation == snapshot.generation &&
            saved.owner == snapshot.owner &&
            saved.meta.createdAt == snapshot.meta.createdAt &&
            saved.meta.windowIndex == snapshot.meta.windowIndex &&
            saved.meta.tabIndex == snapshot.meta.tabIndex &&
            snapshot.meta.windowIndex == currentPlacement.window &&
            snapshot.meta.tabIndex == currentPlacement.tab &&
            saved.meta.reopeningToken == snapshot.meta.reopeningToken
    }
    private func bindSaved(_ snapshot: Snapshot, to receipt: ScratchStoreReceipt) -> Snapshot {
        Snapshot(text: snapshot.text, meta: receipt.meta,
            generation: snapshot.generation, owner: snapshot.owner)
    }

    private func sameWrite(_ lhs: Snapshot, _ rhs: Snapshot) -> Bool {
        // Snapshot equality includes generation, owner, placement, full metadata,
        // and admission identity, not merely text and the public scratch ID.
        lhs == rhs
    }
    func flush(id: UUID) {
        guard !isTerminating, !disposed.contains(id), !pendingAcceptedArchives.contains(id),
              let window = lives[id]?.window else { return }
        guard !refusedCloses.contains(id),
              preparedCloses[id] == nil,
              !pendingAcceptedArchives.contains(id), let snapshot = snapshot(id: id) else { return }
        if activeWrites[id] != nil {
            // Coalesce the current Source even if placement temporarily repeats.
            // A stale completion must never remove the replacement write.
            coalescedEdits[id] = snapshot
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
    private func cancelRetry(_ id: UUID) {
        retryTasks.removeValue(forKey: id)?.cancel()
    }
    private func start(_ snapshot: Snapshot, id: UUID) {
        cancelRetry(id)
        activeWrites[id] = snapshot
        #if DEBUG
        if failingScratchSaves.contains(id) { finish(snapshot, id: id, receipt: nil); return }
        #endif
        let admission = snapshot.admission
        Task.detached { [store, weak self] in
            let receipt = try? store.save(id: id, text: snapshot.text, meta: snapshot.meta) {
                admission.isCurrent
            }
            await self?.finish(snapshot, id: id, receipt: receipt)
        }
    }
    private func invalidate(_ id: UUID) {
        activeWrites.removeValue(forKey: id)?.admission.invalidate()
        coalescedEdits.removeValue(forKey: id)?.admission.invalidate()
        cancelRetry(id)
    }
    private func recordFailure(id: UUID) {
        unflushed.insert(id)
        let acceptedArchive = pendingAcceptedArchives.contains(id)
        if isTerminating { failedScratchSaves.insert(id) } else if !acceptedArchive {
            // A refused ordinary close invalidates the acknowledgement, but a
            // Disk error retains the exact checkpoint for its guarded retry.
            acknowledged[id] = nil
        }
        guard let window = lives[id]?.window else { return }
        let key = ObjectIdentifier(window)
        // Regular autosave must not replace the explicit Retry Close recovery.
        guard !isTerminating else { return }
        let recovery = recoveryFor(id, window: window)
        recovery.noteFailedStore()
        let document = window.windowController?.document as? NSDocument
        if document?.isDocumentEdited != true { document?.updateChangeCount(.changeDone) }
    }
    private func ackSnapshot(id: UUID, snapshot: Snapshot) {
        // Persistence is synchronous; SwiftUI/object publication is always
        // deferred, including during native close and nested quit run loops.
        DispatchQueue.main.async { [weak self] in
            self?.finishAcknowledgement(id: id, snapshot: snapshot)
        }
    }
    private func finishAcknowledgement(id: UUID, snapshot: Snapshot? = nil) {
        guard let snapshot = snapshot ?? self.snapshot(id: id), acknowledged(snapshot, id: id),
              activeWrites[id] == nil, coalescedEdits[id] == nil,
              lives[id] != nil, !disposed.contains(id),
              !failedScratchSaves.contains(id) else { return }
        if pendingReopenFinalization.contains(id) || snapshot.meta.reopeningToken != nil {
            guard finishReopenIfOwned(id, owner: snapshot.owner, text: snapshot.text) else { return }
        }
        if isTerminating || disposed.contains(id) { return }
        unflushed.remove(id)
        guard let window = lives[id]?.window,
              ObjectIdentifier(window) == snapshot.owner,
              !pendingAcceptedArchives.contains(id),
              !refusedCloses.contains(id) else { return }
        (window.windowController?.document as? NSDocument)?.updateChangeCount(.changeCleared)
        clearRecovery(id: id)
        NotificationCenter.default.post(name: .tabsDidChange, object: nil)
    }
    private func settleRetiredEmpty(_ id: UUID) {
        // A committed empty Reopen has no Active or Closed pair. This is the
        // settlement of that durable transition, never pending accepted Close.
        guard let window = lives[id]?.window else { return }
        openDocuments[ObjectIdentifier(window)] = nil
        if let observer = windowObservers.removeValue(forKey: ObjectIdentifier(window)) {
            NotificationCenter.default.removeObserver(observer)
        }
        settledArchive(id, key: ObjectIdentifier(window))
        (window.windowController?.document as? NSDocument)?.updateChangeCount(.changeCleared)
    }

    private func finishReopenIfOwned(_ id: UUID, owner: ObjectIdentifier, text: String) -> Bool {
        guard pendingReopenFinalization.contains(id),
              let live = lives[id], Data(live.text.utf8) == Data(text.utf8), live.window.map(ObjectIdentifier.init) == owner,
              let originalToken = live.reopeningToken
        else { return false }
        var isEmptyRetirement = false
        do {
            // Reopen may resume after its committed final removed Active's
            // redundant pair. Authenticate from the original Closed transaction,
            // then acknowledge the actual persisted nil-token receipt.
            _ = try store.reopen(id: id)
            guard let checkpoint = try store.open().first(where: { $0.id == id }),
                  Data(checkpoint.text.utf8) == Data(text.utf8), checkpoint.reopening,
                  checkpoint.meta.reopeningToken == originalToken,
                  checkpoint.meta.archivePending != true else { return false }
            let receipt = try store.finishReopen(id: id, text: text, committedMeta: checkpoint.meta)
            isEmptyRetirement = receipt.disposition == .retired
            pendingReopenFinalization.remove(id)
            if var live = lives[id], Data(live.text.utf8) == Data(text.utf8),
               live.window.map(ObjectIdentifier.init) == owner {
                live.storedText = text
                live.storedMeta = receipt.meta
                live.reopeningToken = nil
                lives[id] = live
                acknowledged[id] = Snapshot(text: text, meta: receipt.meta,
                    generation: live.generation, owner: owner)
            }
        } catch {
            // Keep the durable identity and an actionable recovery banner. Do
            // not turn an unattached/corrupt Reopen into a bulletin-only error.
            presentReopenRecovery(id)
            return false
        }
        presentReopenRecovery(id, resolved: true)
        if isEmptyRetirement, lives[id] != nil,
           let checkpoint = acknowledged[id], sameWrite(checkpoint, checkpoint) {
            retiredCheckpoints[id] = checkpoint
            unflushed.remove(id)
        }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.refreshClosed()
            NotificationCenter.default.post(name: .tabsDidChange, object: nil)
        }
        return true
    }
    /// Presentation is deferred from close/quit callbacks. Successful
    /// resolution removes only this ID's non-archive recovery state.
    private func presentReopenRecovery(_ id: UUID, resolved: Bool = false) {
        guard lives[id] != nil, !pendingAcceptedArchives.contains(id),
              preparedCloses[id] == nil else { return }
        if resolved {
            guard !pendingReopenFinalization.contains(id) else { return }
            clearRecovery(id: id)
        } else {
            guard pendingReopenFinalization.contains(id), let window = lives[id]?.window else { return }
            _ = recoveryFor(id, window: window)
        }
        publishTabsChange()
    }

    private func scheduleStatePublication() {
        guard !statePublicationScheduled else { return }
        statePublicationScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.statePublicationScheduled = false
            self.objectWillChange.send()
        }
    }

    /// Logical recovery exists before the native callback returns. Only its
    /// ObservableObject notification waits for the next turn.
    @discardableResult
    private func recoveryFor(_ id: UUID, window: NSWindow? = nil) -> ScratchCloseRecovery {
        let recovery = closeRecoveries[id] ?? ScratchCloseRecovery(window: window ?? lives[id]?.window, scratchID: id)
        if let window { recovery.bind(window) }
        closeRecoveries[id] = recovery
        return recovery
    }

    private func publishTabsChange() {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .tabsDidChange, object: nil)
        }
    }

    /// Disk recovery may finish after the accepted close has detached its window.
    /// It never writes or replays the detached Editor's Source into the Store.
    private func finishRecoveredArchive(id: UUID) {
        cancelScratchDebounce(id: id)
        guard let accepted = acceptedArchiveCheckpoints[id], pendingAcceptedArchives.contains(id) else { return }
        do {
            // The single Store transaction owns this checkpoint from admission
            // through cleanup. A same-ID final Closed pair is not sufficient.
            try store.recoverAcceptedArchive(id: id, acceptedText: accepted.text, acceptedMeta: accepted.meta)
        } catch {
            // Do no unlocked read-then-close fallback here. That interval could
            // substitute another transaction after authenticating this one.
            return
        }
        pendingAcceptedArchives.remove(id)
        acceptedArchiveCheckpoints.removeValue(forKey: id)
        preparedCloses = preparedCloses.filter { $0.value.id != id }
        pendingReopenFinalization.remove(id)
        invalidate(id)
        coalescedEdits[id] = nil
        disposed.insert(id)
        refusedCloses.remove(id)
        lives[id] = nil
        acknowledged[id] = nil
        scratchByWindow = scratchByWindow.filter { $0.value != id }
        documentIDs = documentIDs.filter { $0.value != id }
        publishTabsChange()
        DispatchQueue.main.async { [weak self] in
            guard let self, self.lives[id] == nil else { return }
            self.unflushed.remove(id)
            self.clearRecovery(id: id)
            self.refreshClosed()
        }
    }


    private func finish(_ snapshot: Snapshot, id: UUID, receipt: ScratchStoreReceipt?) {
        guard let active = activeWrites[id], sameWrite(active, snapshot) else { return }
        activeWrites[id] = nil
        preparedCloses[id] = nil
        retiredCheckpoints = retiredCheckpoints.filter { $0.key != id || $0.value == snapshot }
        if let receipt {
            attemptedRetries.removeValue(forKey: id)
            acknowledged[id] = bindSaved(snapshot, to: receipt)
            if receipt.disposition == .retired {
                retiredCheckpoints[id] = acknowledged[id]
                unflushed.remove(id)
            }
            // Successful persistence acknowledges this generation; finishReopen
            // removes the transaction only after its guarded disk finalization.
            if let next = coalescedEdits.removeValue(forKey: id), lives[id] != nil, !acknowledged(next, id: id) {
                start(next, id: id)
            } else {
                invalidate(id)
                coalescedEdits[id] = nil
            }
            ackSnapshot(id: id, snapshot: snapshot)
        } else if !snapshot.admission.isCurrent || disposed.contains(id) {
            invalidate(id)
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
                self.unflushed.insert(id)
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
            let admission = snapshot.admission
            let receipt = try store.save(id: id, text: snapshot.text, meta: snapshot.meta) { admission.isCurrent }
            acknowledged[id] = bindSaved(snapshot, to: receipt)
            if receipt.disposition == .retired {
                retiredCheckpoints[id] = acknowledged[id]
                unflushed.remove(id)
            }
            failedScratchSaves.remove(id)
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
        if let id = scratchByWindow[key], let prepared = preparedCloses[id], prepared.owner != key {
            preparedCloses[id] = nil
        }
        if let accepted = scratchByWindow[key], pendingAcceptedArchives.contains(accepted) {
            finishRecoveredArchive(id: accepted)
            guard !pendingAcceptedArchives.contains(accepted) else {
                _ = recoveryFor(accepted, window: window)
                return false
            }
            preparedCloses[accepted] = nil
            (window.windowController?.document as? NSDocument)?.updateChangeCount(.changeCleared)
            return true
        }
        guard let id = scratchByWindow[key], let live = lives[id], live.window === window else { return true }
        preparedCloses[id] = nil
        _ = commitPreparedSource(id: id, window: window)
        guard storeForClose(id: id) else {
            if disposed.contains(id), !pendingAcceptedArchives.contains(id) {
                return true
            }
            recordFailure(id: id)
            refusedCloses.insert(id)
            return false
        }
        guard let checkpoint = acknowledged[id],
              acknowledged(checkpoint, id: id) else {
            recordFailure(id: id)
            refusedCloses.insert(id)
            return false
        }
        // This is the exact checkpoint persisted by the close transaction, not
        // another independently dated sample of the editor's metadata.
        let preservesEmptyRetirement = retiredCheckpoints[id].map { sameWrite($0, checkpoint) } == true
        preparedCloses[id] = PreparedClose(id: id, owner: key, snapshot: checkpoint, retiresSource: preservesEmptyRetirement)
        refusedCloses.remove(id)
        // The accepted willClose path settles the logical unflushed state. Its
        // ObservableObject publication remains deferred for blank replacement.
        (window.windowController?.document as? NSDocument)?.updateChangeCount(.changeCleared)
        return true
    }



    private func commitPreparedSource(id: UUID, window: NSWindow) -> Bool {
        guard lives[id]?.window === window || window.windowController?.document == nil else { return false }
        guard var live = lives[id], live.awaitingPreservedBinding == false,
              let latest = live.controller?.preparedSource(fallback: live.text),
              Data(live.text.utf8) != Data(latest.utf8) else { return false }
        live.text = latest
        live.generation += 1
        lives[id] = live
        unflushed.insert(id)
        let key = ObjectIdentifier(window)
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
        // Invalidate old writers even if this generation needs no new save.
        invalidate(id)
        guard !pendingAcceptedArchives.contains(id) else { return false }
        if !pendingReopenFinalization.contains(id) {
            do {
                // A damaged journal is still unresolved Source, never evidence
                // that an empty quit is allowed to discard the original.
                if try store.hasUnresolvedReopen(id: id) { pendingReopenFinalization.insert(id) }
            } catch {
                pendingReopenFinalization.insert(id)
                presentReopenRecovery(id)
                return false
            }
        }
        // Commit the editor's newest exact Source while its original token is
        // still authoritative. Finalizing the older journal first would reject
        // the text mismatch and deadlock a retry after the fault is removed.
        guard let checkpoint = snapshot(id: id),
              acknowledged(checkpoint, id: id) || storeCheckpoint(checkpoint, id: id) else { return false }
        if pendingReopenFinalization.contains(id) {
            guard finishReopenIfOwned(id, owner: ObjectIdentifier(window), text: checkpoint.text) else {
                recordFailure(id: id)
                return false
            }
        }
        return true
    }



    func retryClose(_ recovery: ScratchCloseRecovery, window: NSWindow? = nil) {
        guard let id = recovery.scratchID else { (window ?? recovery.window)?.closeDocumentWindow(); return }
        if pendingAcceptedArchives.contains(id) {
            finishRecoveredArchive(id: id)
            guard !pendingAcceptedArchives.contains(id) else {
                _ = recoveryFor(id, window: window ?? recovery.window)
                return
            }
            // A completed accepted transaction does not reopen a detached owner.
            if window?.windowController?.document != nil { window?.windowController?.close() }
            return
        }
        guard let window = window ?? recovery.window else { return }
        guard scratchByWindow[ObjectIdentifier(window)] == id else { return }
        window.closeDocumentWindow()
    }


    func closeRecovery(for window: NSWindow) -> ScratchCloseRecovery? {
        scratchByWindow[ObjectIdentifier(window)].flatMap { closeRecoveries[$0] }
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
        if let document = window.windowController?.document as? NSDocument {
            documentIDs.removeValue(forKey: ObjectIdentifier(document))
            dropSavedFileAutosaveState(for: document)
        }
        windowWillClose(window)
    }

    private func noteWindowClosing(key: ObjectIdentifier) {
        guard let id = scratchByWindow[key],
              let window = lives[id]?.window, ObjectIdentifier(window) == key else { return }
        noteWindowClosing(window)
    }

    func windowWillClose(_ window: NSWindow) {
        let key = ObjectIdentifier(window)
        guard let id = scratchByWindow[key] else { return }
        guard lives[id]?.window === window else {
            scratchByWindow.removeValue(forKey: key)
            if preparedCloses[id]?.owner == key { preparedCloses[id] = nil }
            return
        }
        let acceptedRecovery = pendingAcceptedArchives.contains(id)
        if let observer = windowObservers.removeValue(forKey: key) {
            NotificationCenter.default.removeObserver(observer)
        }
        if isTerminating {
            // This window really closed during AppKit's nested review. A later
            // cancel must not enumerate it as another ordinary live owner.
            guard !acceptedRecovery else { return }
            openDocuments[key] = nil
            scratchByWindow[key] = nil
            refusedCloses.remove(id)
            clearRecovery(id: id)
            unflushed.remove(id)
            dispose(id)
            lives[id] = nil
            acknowledged[id] = nil
            publishTabsChange()
            return
        }
        scratchByWindow.removeValue(forKey: key)
        if !acceptedRecovery {
            openDocuments[key] = nil
            refusedCloses.remove(id)
            clearRecovery(id: id)
        }
        if let prepared = preparedCloses[id], prepared.retiresSource,
           prepared.owner == key, let live = lives[id], live.window === window,
           Data(live.text.utf8) == Data(prepared.snapshot.text.utf8),
           live.generation == prepared.snapshot.generation,
           acknowledged(prepared.snapshot, id: id) {
            // Intentional empty was already durably retired. There is no archive
            // pair to recover, and entering pending acceptance would trap Retry.
            settledArchive(id, key: key)
            return
        }
        if let prepared = preparedCloses[id], prepared.id == id,
           prepared.owner == key, let live = lives[id], live.window === window,
           Data(live.text.utf8) == Data(prepared.snapshot.text.utf8),
           live.generation == prepared.snapshot.generation {
            acceptedArchiveCheckpoints[id] = prepared.snapshot
        } else {
            guard storeForClose(id: id) else {
                // AppKit may retain this window after a failed close callback.
                // Preserve its Scratch identity so retry cannot take the no-ID
                // fast path and bypass the failed durable checkpoint.
                scratchByWindow[key] = id
                preparedCloses[id] = nil
                refusedCloses.insert(id)
                _ = recoveryFor(id, window: window)
                publishTabsChange()
                return
            }
            guard let checkpoint = acknowledged[id], acknowledged(checkpoint, id: id) else {
                scratchByWindow[key] = id
                refusedCloses.insert(id)
                _ = recoveryFor(id, window: window)
                publishTabsChange()
                return
            }
            acceptedArchiveCheckpoints[id] = checkpoint
        }
        do {
            // The same lock checks accepted source and metadata before archiving.
            #if DEBUG
            if failingScratchArchives.contains(id) { throw CocoaError(.fileWriteNoPermission) }
            #endif
            guard let accepted = acceptedArchiveCheckpoints[id] else { throw ScratchStoreError.staleWrite }
            try store.close(id: id, acceptedText: accepted.text, acceptedMeta: accepted.meta)
            settledArchive(id, key: key)
        } catch {
            // AppKit already accepted this close. No live or acknowledgement
            // map can replay its detached Editor or erase this per-ID retry.
            invalidatedArchive(id: id, window: window)
        }
    }

    private func invalidatedArchive(id: UUID, window: NSWindow) {
        pendingAcceptedArchives.insert(id)
        // The UUID retains transaction authority. Keep this window address only
        // as its UI lookup route; `attach` replaces it for a later real owner.
        if lives[id]?.window === window {
            scratchByWindow[ObjectIdentifier(window)] = id
        }
        // The durable accepted checkpoint and its ID, not the weak window,
        // own this retry. Publication follows the callback, not native recovery.
        _ = recoveryFor(id, window: window)
        refreshClosedDeferred()
        publishTabsChange()
    }

    private func refreshClosedDeferred() {
        DispatchQueue.main.async { [weak self] in self?.refreshClosed() }
    }

    /// Logical state changes immediately; ObservableObject publication is deferred.
    private func clearRecovery(id: UUID) {
        closeRecoveries.removeValue(forKey: id)
    }



    private func dispose(_ id: UUID) {
        cancelScratchDebounce(id: id)
        invalidate(id)
        coalescedEdits[id] = nil
        preparedCloses = preparedCloses.filter { $0.value.id != id }
        retiredCheckpoints[id] = nil
        disposed.insert(id)
    }

    private func settledArchive(_ id: UUID, key: ObjectIdentifier) {
        cancelScratchDebounce(id: id)
        // No detached Editor remains available to save, acknowledge, or replay.
        invalidate(id)
        coalescedEdits[id] = nil
        disposed.insert(id)
        refusedCloses.remove(id)
        lives[id] = nil
        acknowledged[id] = nil
        scratchByWindow = scratchByWindow.filter { $0.value != id }
        documentIDs = documentIDs.filter { $0.value != id }
        pendingAcceptedArchives.remove(id)
        acceptedArchiveCheckpoints.removeValue(forKey: id)
        preparedCloses = preparedCloses.filter { $0.value.id != id }
        pendingReopenFinalization.remove(id)
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.lives[id] == nil { self.unflushed.remove(id) }
            self.clearRecovery(id: id)
            self.refreshClosed()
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
    @discardableResult
    func noteCommittedEdit(for controller: EditorController? = nil, in window: NSWindow?, text: String) -> Bool {
        if let window, let id = scratchByWindow[ObjectIdentifier(window)], let live = lives[id] {
            // A detached commit retains the identity of its controller. It must
            // not become an edit of a replacement Scratch host at that address.
            if let controller, live.window !== window || live.controller !== controller { return false }
            noteText(scratchID: id, window: window, text: text,
                suggested: openDocuments[ObjectIdentifier(window)]?.suggested ?? "",
                fileName: openDocuments[ObjectIdentifier(window)]?.fileName, unflushed: true)
            guard !(lives[id]?.awaitingPreservedBinding ?? false) else { return false }
            scheduleScratchFlush(id: id)
            return true
        }
        guard let document = window?.windowController?.document as? NSDocument else { return false }
        guard let url = document.fileURL, isUserFile(url) else { return false }
        document.updateChangeCount(.changeDone)
        // A draft of a real file stays edited until quit. Autosaving it while it
        // is still a draft writes the previous checkpoint back.
        guard !document.isDraft else { return false }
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
        return true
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
        for id in failedScratchSaves {
            invalidate(id)
            acknowledged[id] = nil
            preparedCloses = preparedCloses.filter { $0.value.id != id }
            unflushed.insert(id)
        }
        for id in failedScratchSaves where lives[id]?.window != nil {
            flush(id: id)
        }
        // This failed quit checkpoint cannot suppress a later successful write
        // or make a binding replay clear the document's change count.
        failedScratchSaves.removeAll()
        unflushed = unflushed.filter { lives[$0] != nil }
        for id in pendingAcceptedArchives { finishRecoveredArchive(id: id) }
        for (id, live) in lives where live.window != nil {
            guard let checkpoint = snapshot(id: id) else { continue }
            if acknowledged(checkpoint, id: id) {
                DispatchQueue.main.async { [weak self] in
                    self?.finishAcknowledgement(id: id, snapshot: checkpoint)
                }
            } else {
                unflushed.insert(id)
                flush(id: id)
            }
        }
    }



    /// An untitled document's change count. Scratch text is stored by us, so
    /// AppKit must not also try to autosave it. A quit in progress leaves the
    /// count alone: `saveAll` clears it after a successful write, and a failed
    /// write has to stay dirty until AppKit's review.
    func clearUntitledEdits(of document: NSDocument) {
        guard !isTerminating else { return }
        guard document.fileURL == nil else { return }
        guard let id = scratchID(for: document) else { return }
        guard !unflushed.contains(id), !failedScratchSaves.contains(id) else { return }
        // The native binding commit can arrive after the failed performClose.
        // It cannot turn the preserved document into a false Saved state.
        guard !document.windowControllers.contains(where: { controller in
            guard let window = controller.window else { return false }
            return scratchByWindow[ObjectIdentifier(window)].flatMap { closeRecoveries[$0] } != nil
        }) else { return }
        document.updateChangeCount(.changeCleared)
    }

    /// Supplies a recovered draft's Source only at the explicit quit adoption
    /// boundary; it never fabricates acknowledgement from an owner or metadata.
    func scratchText(for document: NSDocument) -> String? {
        guard let id = scratchID(for: document) else { return nil }
        return try? store.open().first(where: { $0.id == id })?.text
    }

    func scratchID(for document: NSDocument) -> UUID? {
        // Resolve through real window ownership first. A detached document or
        // one saved as a user file no longer owns its former Scratch identity.
        guard document.fileURL == nil || document.isDraft else {
            documentIDs.removeValue(forKey: ObjectIdentifier(document))
            return nil
        }
        for controller in document.windowControllers {
            guard let window = controller.window, window.windowController?.document === document,
                  let id = scratchByWindow[ObjectIdentifier(window)] else { continue }
            let key = ObjectIdentifier(document)
            documentIDs[key] = id
            return id
        }
        documentIDs.removeValue(forKey: ObjectIdentifier(document))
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

    private func scheduleScratchFlush(id: UUID) {
        scratchDebounceTasks[id]?.cancel()
        scratchDebounceTasks[id] = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled, let self else { return }
            self.scratchDebounceTasks[id] = nil
            guard !self.isTerminating else { return }
            self.flush(id: id)
            if let window = self.lives[id]?.window,
               let document = window.windowController?.document as? NSDocument {
                self.clearUntitledEdits(of: document)
            }
            self.publishTabsChange()
        }
    }

    private func cancelScratchDebounce(id: UUID) {
        scratchDebounceTasks.removeValue(forKey: id)?.cancel()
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
        // Each normal checkpoint below is persisted before Reopen finalization.
        // Accepted closes belong to durable archive reconciliation, even when
        // AppKit keeps a window alive during a failed/cancelled quit. Neither
        // their detached text nor blank placeholders may re-enter Store saves.
        for id in pendingAcceptedArchives { finishRecoveredArchive(id: id) }
        for (id, live) in lives {
            guard !pendingAcceptedArchives.contains(id) else { continue }
            let document = live.window?.windowController?.document as? NSDocument
            // AppKit owns saved files; do not let an incidental Scratch identity
            // turn their native autosaves into writes to the Scratch Store.
            if let document, document.fileURL != nil, !document.isDraft { continue }
            guard let snapshot = snapshot(id: id, text: live.text) else {
                failedScratchSaves.insert(id)
                document?.updateChangeCount(.changeDone)
                continue
            }
            // Persist the latest exact checkpoint before retiring the original.
            // In particular intentional empty must still remove its Active pair
            // through the Store, rather than acknowledging memory alone.
            if storeCheckpoint(snapshot, id: id) {
                if live.reopeningToken != nil || pendingReopenFinalization.contains(id) {
                    guard let liveWindow = live.window,
                          finishReopenIfOwned(id, owner: ObjectIdentifier(liveWindow), text: live.text)
                    else {
                        failedScratchSaves.insert(id)
                        unflushed.insert(id)
                        document?.updateChangeCount(.changeDone)
                        continue
                    }
                }
                document?.updateChangeCount(.changeCleared)
            } else {
                failedScratchSaves.insert(id)
                document?.updateChangeCount(.changeDone)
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
                if let window = document.windowControllers.compactMap(\.window).first,
                   let id = scratchByWindow[ObjectIdentifier(window)] {
                    failedScratchSaves.insert(id)
                    acknowledged[id] = nil
                    unflushed.insert(id)
                }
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
                guard !failedScratchSaves.contains(scratchID) else { continue }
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
            _ = finishReopenIfOwned(id, owner: ObjectIdentifier(window), text: live.text)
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
        guard !failedScratchSaves.contains(id) else { return false }
        if pendingAcceptedArchives.contains(id) { return false }
        if text.isEmpty {
            guard (try? store.hasUnresolvedReopen(id: id)) == false else { return false }
            if let checkpoint = snapshot(id: id, text: text) {
                return acknowledged(checkpoint, id: id)
            }
            // No live checkpoint is an intentionally empty scratch only after
            // any existing Reopen journal has been proved readable above.
            return lives[id] == nil
        }
        guard let document = try? store.open().first(where: { $0.id == id }),
              let checkpoint = snapshot(id: id, text: text),
              acknowledged(checkpoint, id: id) else { return false }
        return Data(document.text.utf8) == Data(text.utf8)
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
            if let id = scratchByWindow[key], var live = lives[id],
               Data(live.text.utf8) != Data(text.utf8) {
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
        if var live = lives[id] {
            live.storedText = live.text
            live.storedMeta = nil
            live.reopeningToken = nil
            lives[id] = live
        }
        disposed.insert(id)
        documentIDs = documentIDs.filter { $0.value != id }
        acknowledged[id] = nil
        try? store.discard(id: id)
        lives[id] = nil
        unflushed.remove(id)
        if let affected = scratchByWindow.first(where: { $0.value == id })?.key,
           let window = NSApp.windows.first(where: { ObjectIdentifier($0) == affected }) {
            clearRecovery(id: id)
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
        // The existing live owner may have newer unsaved Source. A second menu
        // Reopen must not reattach that ID and replace it with older disk bytes.
        guard lives[id] == nil else { return }
        guard let restored = try? store.reopen(id: id) else { return }
        queue.append(Queued(id: id, text: restored.text, meta: restored.meta,
            storedMeta: restored.meta, storedText: restored.text,
            reopenedFromClosed: restored.meta.reopeningToken != nil, pinnedTitle: nil))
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
