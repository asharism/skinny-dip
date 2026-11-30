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
    /// Scratch ids whose next quit save should fail. Tests use this so they
    /// don't have to lock the shared scratch folder.
    var failingScratchSaves: Set<UUID> = []
    #endif
    /// Scratch ids `saveAll` could not write on this quit.
    private var failedScratchSaves: Set<UUID> = []
    /// Text this process last read or last successfully saved for a document.
    /// Quit compares the editor to this, never to whatever is currently on disk.
    private var baselineText: [ObjectIdentifier: String] = [:]
    /// Identifies the document a baseline belongs to. A closed document's address
    /// can be reused before its `willClose` task runs; the token stops that task
    /// from clearing the new document's baseline.
    private var baselineToken: [ObjectIdentifier: UUID] = [:]
    private var saveObservers: [ObjectIdentifier: NSKeyValueObservation] = [:]
    private var autosaveTasks: [ObjectIdentifier: Task<Void, Never>] = [:]
    private var lives: [UUID: Live] = [:]
    private var scratchByWindow: [ObjectIdentifier: UUID] = [:]
    private var openDocuments: [ObjectIdentifier: OpenDocument] = [:]
    private var preparedCloses = Set<ObjectIdentifier>()
    private var didInstallHook = false

    struct Queued {
        var id: UUID
        var text: String
        var meta: ScratchMeta
        var pinnedTitle: String?
    }

    struct Live {
        var text: String
        var createdAt: Date
        var controller: EditorController?
        weak var window: NSWindow?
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

    /// Saves a scratch before AppKit closes the window. The original close runs
    /// afterwards, so the tab still goes away.
    func installCloseHook() {
        guard !didInstallHook else { return }
        didInstallHook = true
        guard let method = class_getInstanceMethod(NSWindow.self, #selector(NSWindow.performClose(_:))) else { return }
        let original = method_getImplementation(method)
        typealias PerformClose = @convention(c) (AnyObject, Selector, Any?) -> Void
        let perform = unsafeBitCast(original, to: PerformClose.self)
        let block: @convention(block) (NSWindow, Any?) -> Void = { window, sender in
            if window.tabbingIdentifier == "SkinnyDipDocument" {
                ScratchSession.shared.prepareForClose(window: window)
            }
            perform(window, #selector(NSWindow.performClose(_:)), sender)
        }
        method_setImplementation(method, imp_implementationWithBlock(block))
    }

    func prepareLaunch() {
        // Periodic autosave applies to every edited document. SwiftUI marks an
        // untitled Scratch Document edited when its binding is written, and that
        // document has no file, so AppKit's autosave fails. Leave the timer off.
        // Saved files are autosaved from `noteUserFileEdit` instead.
        NSDocumentController.shared.autosavingDelay = 0
        try? store.purgeClosed(olderThan: 30)
        pendingRestore = ((try? store.open()) ?? []).isEmpty == false
        refreshClosed()
    }

    var shouldOpenUntitled: Bool { !pendingRestore }

    func openRestoredDocuments() {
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
                queue = [Queued(id: tab.id, text: tab.text, meta: tab.meta, pinnedTitle: nil)]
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
                createdAt: next.meta.createdAt
            )
        }
        return MarkdownDocument(source: "", scratchID: UUID(), createdAt: Date())
    }

    func attach(
        scratchID: UUID?,
        text: String,
        createdAt: Date,
        controller: EditorController,
        window: NSWindow,
        fileName: String?,
        suggested: String
    ) {
        let key = ObjectIdentifier(window)
        openDocuments[key] = OpenDocument(text: text, fileName: fileName, suggested: suggested, scratchID: scratchID)
        if let document = window.windowController?.document as? NSDocument {
            let documentKey = ObjectIdentifier(document)
            let known = objc_getAssociatedObject(document, &BaselineIdentity.key) as? UUID
            // A new document can reuse a closed document's address before that
            // close runs. The associated token says whether this baseline is ours.
            if known == nil || baselineToken[documentKey] != known {
                let token = UUID()
                objc_setAssociatedObject(document, &BaselineIdentity.key, token, .OBJC_ASSOCIATION_RETAIN)
                baselineToken[documentKey] = token
                baselineText[documentKey] = text
            }
        }
        guard let scratchID else {
            window.isRestorable = true
            return
        }
        var live = lives[scratchID] ?? Live(text: text, createdAt: createdAt, controller: controller, window: window)
        live.text = text
        live.controller = controller
        live.window = window
        lives[scratchID] = live
        scratchByWindow[key] = scratchID
        window.isRestorable = false
    }

    func noteText(scratchID: UUID?, window: NSWindow?, text: String, suggested: String, fileName: String?) {
        if let window {
            openDocuments[ObjectIdentifier(window)] = OpenDocument(
                text: text,
                fileName: fileName,
                suggested: suggested,
                scratchID: scratchID
            )
        }
        guard let scratchID, var live = lives[scratchID] else { return }
        live.text = text
        lives[scratchID] = live
        unflushed.insert(scratchID)
    }

    func flush(id: UUID) {
        guard let live = lives[id] else { return }
        let placement = placement(of: live.window)
        let meta = ScratchMeta(
            createdAt: live.createdAt,
            updatedAt: Date(),
            windowIndex: placement.window,
            tabIndex: placement.tab
        )
        let text = live.text
        let store = store
        Task.detached {
            try? store.save(id: id, text: text, meta: meta)
        }
        unflushed.remove(id)
    }

    func prepareForClose(window: NSWindow) {
        let key = ObjectIdentifier(window)
        guard window.tabbingIdentifier == "SkinnyDipDocument" || scratchByWindow[key] != nil else { return }
        guard preparedCloses.insert(key).inserted else { return }
        if let id = scratchByWindow[key], let live = lives[id] {
            let placement = placement(of: window)
            let meta = ScratchMeta(
                createdAt: live.createdAt,
                updatedAt: Date(),
                windowIndex: placement.window,
                tabIndex: placement.tab
            )
            try? store.save(id: id, text: live.text, meta: meta)
            (window.windowController?.document as? NSDocument)?.updateChangeCount(.changeCleared)
            return
        }
        if let document = window.windowController?.document as? NSDocument,
           let url = document.fileURL,
           document.isDocumentEdited {
            try? document.write(to: url, ofType: document.fileType ?? "net.daringfireball.markdown")
            document.updateChangeCount(.changeCleared)
        }
    }

    /// Records the document in the window now, then finishes the close on the
    /// next turn. The document address may belong to someone else by then.
    func noteWindowClosing(_ window: NSWindow) {
        let document = window.windowController?.document as? NSDocument
        let documentKey = document.map(ObjectIdentifier.init)
        let token = documentKey.flatMap { baselineToken[$0] }
        Task { @MainActor in
            self.windowWillClose(window, baselineKey: documentKey, baselineToken: token)
        }
    }

    func windowWillClose(_ window: NSWindow, baselineKey: ObjectIdentifier? = nil, baselineToken token: UUID? = nil) {
        let key = ObjectIdentifier(window)
        let documentKey = baselineKey ?? (window.windowController?.document as? NSDocument).map(ObjectIdentifier.init)
        if let documentKey, self.baselineToken[documentKey] == token {
            baselineText[documentKey] = nil
            baselineToken[documentKey] = nil
            saveObservers.removeValue(forKey: documentKey)?.invalidate()
            autosaveTasks.removeValue(forKey: documentKey)?.cancel()
        }
        defer {
            openDocuments[key] = nil
            preparedCloses.remove(key)
            NotificationCenter.default.post(name: .tabsDidChange, object: nil)
        }
        guard let id = scratchByWindow.removeValue(forKey: key), let live = lives.removeValue(forKey: id) else { return }
        if !isTerminating, !live.text.isEmpty {
            try? store.close(id: id)
            refreshClosed()
        }
        unflushed.remove(id)
    }

    /// Quit asked the delegate. The save itself already ran from `NSApplication.terminate`
    /// before AppKit's unsaved-document review; this marks the quit so closing a Scratch
    /// Document keeps it for the next launch instead of moving it to Recently Closed.
    func terminate() -> NSApplication.TerminateReply {
        isTerminating = true
        prepareForQuit()
        return .terminateNow
    }

    /// A committed edit in a saved file. The text view's undo manager never tells
    /// the document, so mark it and autosave in place a moment later. Scratch
    /// documents and drafts are stored by us; SwiftUI's binding write is what
    /// marks those edited, and that mark has to be cleared or AppKit tries to
    /// autosave a document with no file.
    func noteUserFileEdit(in window: NSWindow?) {
        guard let document = window?.windowController?.document as? NSDocument else { return }
        if let url = document.fileURL, !document.isDraft, isUserFile(url) {
            if !document.isDocumentEdited {
                document.updateChangeCount(.changeDone)
            }
            watchSaves(of: document)
            scheduleUserFileAutosave(document)
            return
        }
        // A draft of a real file is saved on quit from this flag when the
        // baseline did not survive until then. Autosave stays off for it.
        if let url = document.fileURL, document.isDraft, isUserFile(url) {
            if !document.isDocumentEdited {
                document.updateChangeCount(.changeDone)
            }
            return
        }
        clearAppKitEdit(document)
        DispatchQueue.main.async { [weak document] in
            guard let document else { return }
            self.clearAppKitEdit(document)
        }
    }

    /// Untitled documents have no file. SwiftUI's binding write marks them
    /// edited, and that is what made AppKit try to autosave them. A draft of a
    /// real file stays edited until quit saves it: with no baseline, that flag
    /// is the only record of the edit.
    private func clearAppKitEdit(_ document: NSDocument) {
        guard document.fileURL == nil else { return }
        document.updateChangeCount(.changeCleared)
    }

    /// Autosave this saved file about two seconds after the latest edit.
    /// `autosavingDelay` stays 0 so the same timer never runs for an untitled
    /// Scratch Document.
    private func scheduleUserFileAutosave(_ document: NSDocument) {
        let key = ObjectIdentifier(document)
        autosaveTasks[key]?.cancel()
        autosaveTasks[key] = Task { @MainActor [weak document] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let document else { return }
            guard document.isDocumentEdited || document.hasUnautosavedChanges else { return }
            guard let url = document.fileURL, !document.isDraft, self.isUserFile(url) else { return }
            let snapshot = self.text(of: document)
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                document.autosave(withImplicitCancellability: true) { _ in
                    continuation.resume()
                }
            }
            if let snapshot {
                self.adoptBaseline(snapshot, for: document, url: url)
            }
        }
    }

    /// A later save (autosave, or ⌘S) moves `fileModificationDate`. Record the
    /// model only when those bytes are what landed, so a newer keystroke does
    /// not become the baseline of an older write.
    private func watchSaves(of document: NSDocument) {
        let key = ObjectIdentifier(document)
        guard saveObservers[key] == nil else { return }
        saveObservers[key] = document.observe(\.fileModificationDate, options: [.new]) { [weak self, weak document] _, _ in
            Task { @MainActor [weak self, weak document] in
                guard let self, let document, let url = document.fileURL else { return }
                // The SwiftUI document writes a file wrapper and does not implement
                // `data(ofType:)`. Read the editor, and only keep it when those
                // bytes are what the save left on disk.
                guard let editor = self.editorText(of: document) else { return }
                self.adoptBaseline(editor, for: document, url: url)
            }
        }
    }

    private func editorText(of document: NSDocument) -> String? {
        for window in document.windowControllers.compactMap(\.window) {
            if let editor = editorView(in: window) { return editor.string }
        }
        return nil
    }

    private func adoptBaseline(_ text: String, for document: NSDocument, url: URL) {
        guard (try? String(contentsOf: url, encoding: .utf8)) == text else { return }
        baselineText[ObjectIdentifier(document)] = text
    }

    func scratchID(for document: NSDocument) -> UUID? {
        for window in document.windowControllers.compactMap(\.window) {
            if let id = scratchByWindow[ObjectIdentifier(window)] { return id }
        }
        return nil
    }

    /// Writes every open document and clears the ones that made it to disk.
    /// A file that cannot be written stays edited, so AppKit's save panel can
    /// still ask about that document alone.
    func prepareForQuit() {
        flushEditors()
        // The binding update reaches the FileDocument on the main queue. One
        // pass lets NSDocument save that text instead of its previous checkpoint.
        RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01))
        saveAll()
        saveUserFiles()
        preserveDrafts()
    }

    /// Writes every Scratch Document with its placement, the way quit does.
    func saveAll() {
        failedScratchSaves.removeAll()
        for (id, live) in lives {
            let placement = placement(of: live.window)
            let meta = ScratchMeta(
                createdAt: live.createdAt,
                updatedAt: Date(),
                windowIndex: placement.window,
                tabIndex: placement.tab
            )
            let document = live.window?.windowController?.document as? NSDocument
            do {
                #if DEBUG
                if failingScratchSaves.contains(id) {
                    throw CocoaError(.fileWriteNoPermission)
                }
                #endif
                try store.save(id: id, text: live.text, meta: meta)
                document?.updateChangeCount(.changeCleared)
            } catch {
                failedScratchSaves.insert(id)
                document?.updateChangeCount(.changeDone)
            }
        }
    }

    /// Saves documents that live in the user's own files, in place.
    /// Dirtiness is a local edit: the editor against the text we last read or
    /// wrote, or AppKit's change count. A file another app changed is left alone.
    func saveUserFiles() {
        for document in NSDocumentController.shared.documents {
            guard let url = document.fileURL, !document.isDraft, isUserFile(url) else { continue }
            guard let text = text(of: document) else {
                document.updateChangeCount(.changeDone)
                continue
            }
            guard needsUserSave(document, text: text) else {
                if document.isDocumentEdited || document.hasUnautosavedChanges {
                    document.updateChangeCount(.changeCleared)
                }
                continue
            }
            do {
                try persist(text, document: document, to: url)
                noteSaved(text, on: document)
            } catch {
                if !document.isDocumentEdited { document.updateChangeCount(.changeDone) }
            }
        }
    }

    /// A draft (Duplicate, an import, a locked file AppKit will not overwrite) still
    /// prompts on quit even after its change count is cleared. Keep the text as a
    /// Scratch Document, and write a real user file in place when the user edited it.
    /// A failed write leaves that draft edited so AppKit can still ask about it.
    private func preserveDrafts() {
        for document in NSDocumentController.shared.documents where document.isDraft {
            // Nil means the text could not be read. Treating that as "" would
            // write an empty file or drop the draft.
            guard let text = text(of: document) else {
                document.updateChangeCount(.changeDone)
                continue
            }
            let window = document.windowControllers.compactMap(\.window).first
            let scratchID = window.flatMap { scratchByWindow[ObjectIdentifier($0)] }
            if let url = document.fileURL, isDurableUserFile(url) {
                if needsUserSave(document, text: text) {
                    // Saving while it is still a draft promotes the draft and can
                    // put the previous bytes back. Clear the flag first so this
                    // is an ordinary in-place save, and restore it if that fails.
                    document.isDraft = false
                    do {
                        try persist(text, document: document, to: url)
                        // Clearing the draft before `persist` is not enough. The
                        // presenter puts the pre-draft bytes back afterwards.
                        // `terminationKeepsDraftTextAndClearsTheDraft` still sees
                        // "before\n" on disk without this second write.
                        RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.05))
                        if (try? String(contentsOf: url, encoding: .utf8)) != text {
                            try coordinatedWrite(text, to: url, presenter: document)
                            if let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate {
                                document.fileModificationDate = date
                            }
                        }
                        if (try? String(contentsOf: url, encoding: .utf8)) != text {
                            throw CocoaError(.fileWriteUnknown)
                        }
                        noteSaved(text, on: document)
                    } catch {
                        document.isDraft = true
                        if scratchID == nil { _ = adoptRecoveredScratch(text, window: window) }
                        document.updateChangeCount(.changeDone)
                        continue
                    }
                }
                document.isDraft = false
                document.updateChangeCount(.changeCleared)
                continue
            }
            if let scratchID {
                // `saveAll` already tried. Clear the draft only when that write
                // kept this text; a failed scratch save must stay dirty.
                if scratchHasCurrentText(scratchID, text: text) {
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
            document.isDraft = false
            document.updateChangeCount(.changeCleared)
        }
    }

    /// Stores a draft that has no file as a Scratch Document for this window, and
    /// registers it so later edits and quits keep writing that same file.
    /// Empty text is nothing to lose. A failed write of real text returns false.
    @discardableResult
    private func adoptRecoveredScratch(_ text: String, window: NSWindow?) -> Bool {
        if text.isEmpty { return true }
        guard let window else { return false }
        let id = UUID()
        let now = Date()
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
        lives[id] = Live(text: text, createdAt: now, controller: nil, window: window)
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
        NotificationCenter.default.post(name: .adoptScratchDocument, object: window, userInfo: ["id": id])
        return true
    }

    /// Saves through `NSDocument` so the file presenter and the modification date
    /// stay on the bytes that were just written. `write(to:)` left the presenter
    /// holding the previous checkpoint, and it wrote that checkpoint back.
    private func persist(_ text: String, document: NSDocument, to url: URL) throws {
        let wait = QuitSaveWait()
        document.save(to: url, ofType: fileType(of: document), for: .saveOperation) { error in
            wait.error = error
            wait.finished = true
        }
        let deadline = Date().addingTimeInterval(5)
        while !wait.finished, Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.02))
        }
        if !wait.finished { throw CocoaError(.fileWriteUnknown) }
        if let error = wait.error { throw error }
        let onDisk = try String(contentsOf: url, encoding: .utf8)
        // The platform document saved its model. If that model does not yet hold
        // the editor text, fail rather than report a stale checkpoint as success.
        guard onDisk == text else { throw CocoaError(.fileWriteUnknown) }
    }

    /// Used when `NSDocument.save` did not leave the editor text on disk.
    /// The caller sets `fileModificationDate` afterwards so the presenter does
    /// not write its previous checkpoint back over this one.
    private func coordinatedWrite(_ text: String, to url: URL, presenter: NSFilePresenter) throws {
        var coordinationError: NSError?
        var writeError: Error?
        NSFileCoordinator(filePresenter: presenter).coordinate(
            writingItemAt: url,
            options: .forReplacing,
            error: &coordinationError
        ) { target in
            do {
                try Data(text.utf8).write(to: target, options: .atomic)
            } catch {
                writeError = error
            }
        }
        if let coordinationError { throw coordinationError }
        if let writeError { throw writeError }
    }

    private func noteSaved(_ text: String, on document: NSDocument) {
        baselineText[ObjectIdentifier(document)] = text
        if self.text(of: document) != text {
            document.updateChangeCount(.changeDone)
        } else {
            document.updateChangeCount(.changeCleared)
        }
    }

    /// True when the editor has moved on from the text we last read or saved.
    /// With no baseline, only AppKit's change count counts: an unread difference
    /// on disk is not an edit we made.
    private func needsUserSave(_ document: NSDocument, text: String) -> Bool {
        if let baseline = baselineText[ObjectIdentifier(document)] {
            return text != baseline
        }
        return document.isDocumentEdited || document.hasUnautosavedChanges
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
            if let id = scratchByWindow[key], var live = lives[id] {
                live.text = text
                lives[id] = live
            }
        }
    }

    private func text(of document: NSDocument) -> String? {
        let windows = document.windowControllers.compactMap(\.window)
        for window in windows {
            if let editor = editorView(in: window) { return editor.string }
        }
        guard let data = try? document.data(ofType: fileType(of: document)) else { return nil }
        return String(data: data, encoding: .utf8)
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

    private func fileType(of document: NSDocument) -> String {
        document.fileType ?? "net.daringfireball.markdown"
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
        guard isUserFile(url), !url.path.contains("Autosave Information") else { return false }
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) && !directory.boolValue
    }

    func discardScratch(id: UUID) {
        try? store.discard(id: id)
        lives[id] = nil
        unflushed.remove(id)
        scratchByWindow = scratchByWindow.filter { $0.value != id }
    }

    func reopenMostRecent() {
        guard let newest = recentlyClosed.first else { return }
        reopen(id: newest.id)
    }

    func reopen(id: UUID) {
        guard let restored = try? store.reopen(id: id) else { return }
        queue.append(Queued(id: id, text: restored.text, meta: restored.meta, pinnedTitle: nil))
        DocumentTabs.newDocument(in: NSApp.keyWindow)
        refreshClosed()
        NotificationCenter.default.post(name: .tabsDidChange, object: nil)
    }

    func duplicate(window: NSWindow) {
        let key = ObjectIdentifier(window)
        guard let document = openDocuments[key] else { return }
        let title = DocumentTitle.duplicateTitle(fileName: document.fileName, suggested: document.suggested)
        let group = window.tabGroup
        let before = Set((group?.windows ?? [window]).map { ObjectIdentifier($0) })
        let currentIndex = group?.windows.firstIndex(where: { $0 === window }) ?? 0
        queue.append(Queued(
            id: UUID(),
            text: document.text,
            meta: ScratchMeta(createdAt: Date(), updatedAt: Date(), windowIndex: 0, tabIndex: 0),
            pinnedTitle: title
        ))
        DocumentTabs.newDocument(in: window, at: currentIndex + 1)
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
        recentlyClosed = (try? store.recentlyClosed(limit: 20)) ?? []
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

/// Associated with an `NSDocument` so a reused address does not inherit its baseline.
private enum BaselineIdentity: Sendable {
    nonisolated(unsafe) static var key: UInt8 = 0
}

/// The completion of `NSDocument.save` is delivered on the main queue.
private final class QuitSaveWait: @unchecked Sendable {
    var error: Error?
    var finished = false
}

extension NSWindow {
    /// File ▸ Close already closes a tab. ⌘W and the tab ✕ call the same method
    /// after saving, so AppKit does not ask about a scratch document.
    func closeDocumentWindow() {
        ScratchSession.shared.prepareForClose(window: self)
        performClose(standardWindowButton(.closeButton) ?? self)
    }
}
#endif
