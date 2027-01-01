#if os(macOS)
import AppKit
import Combine
import Testing
import XCTest
@testable import SkinnyDip

/// A document window closed the way the app closes one (`performClose` on the
/// run loop) must drop the window, the editor, and the Preview (#123).
///
/// The close runs inside an autorelease pool that pops before the check.
/// AppKit autoreleases the window onto that pool; checking first still sees it.
/// An edit's spell checking lets go of the text view on a later turn, same
/// bound as `tabCloseReleasesTextView`. Preview is forced on so a host with
/// "Show Preview in new documents" off still builds a `PreviewWebView`.
final class DocumentWindowLifetimeTests: XCTestCase {
    @MainActor
    func testClosingADocumentWindowReleasesTheEditorAndPreview() {
        let defaults = UserDefaults.standard
        let key = PreviewVisibility.inNewDocuments
        let previous = defaults.object(forKey: key)
        defaults.set(true, forKey: key)
        defer {
            if let previous {
                defaults.set(previous, forKey: key)
            } else {
                defaults.removeObject(forKey: key)
            }
        }
        let held = HeldViews()
        // The id is a value. Keeping the window or its document here would
        // make the release check pass for the wrong reason.
        var closedScratch: UUID?
        defer {
            if let closedScratch {
                ScratchSession.shared.discardScratch(id: closedScratch)
                ScratchSession.shared.refreshClosed()
            }
        }
        closedScratch = autoreleasepool { closeNewDocument(held) }
        // Same bound as tabCloseReleasesTextView: spell checking lets go on a
        // later turn, after the close's own pool has popped.
        let settled = expectation(description: "settled")
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { settled.fulfill() }
        wait(for: [settled], timeout: 4)
        let gone = autoreleasepool { () -> (Bool, Bool, Bool) in
            (held.window == nil, held.editor == nil, held.preview == nil)
        }
        XCTAssertTrue(gone.0, "window is still alive")
        XCTAssertTrue(gone.1, "editor is still alive")
        XCTAssertTrue(gone.2, "preview is still alive")
        XCTAssertNotNil(closedScratch)
    }

    /// The review's lifetime check uses the same real native window, scoped
    /// autorelease pools and settling bound as the ordinary close above.
    @MainActor
    func testClosingAFailedRecoveryReleasesTheWindowAndEditorAfterLastTabRetry() {
        let defaults = UserDefaults.standard
        let key = PreviewVisibility.inNewDocuments
        let previous = defaults.object(forKey: key)
        defaults.set(true, forKey: key)
        defer {
            if let previous {
                defaults.set(previous, forKey: key)
            } else {
                defaults.removeObject(forKey: key)
            }
        }
        let held = HeldViews()
        var closedScratch: UUID?
        defer {
            if let closedScratch {
                ScratchSession.shared.failingScratchSaves.remove(closedScratch)
                ScratchSession.shared.discardScratch(id: closedScratch)
                ScratchSession.shared.refreshClosed()
            }
        }
        closedScratch = autoreleasepool { recoverLastNativeDocument(held) }
        let settled = expectation(description: "recovered window and Editor settled")
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { settled.fulfill() }
        wait(for: [settled], timeout: 4)
        let gone = autoreleasepool { (held.window == nil, held.editor == nil) }
        guard closedScratch != nil else {
            XCTFail("the real failed close and retry did not complete")
            return
        }
        XCTAssertTrue(gone.0, "the recovered NSWindow is still alive")
        XCTAssertTrue(gone.1, "the recovered NativeEditorTextView is still alive")
        XCTAssertNotNil(closedScratch)
    }

    @MainActor
    private func recoverLastNativeDocument(_ held: HeldViews) -> UUID? {
        // Reuse the passing lifetime case's native creation and settling boundary.
        prepareNewDocument(held)
        guard let window = held.window,
              let editor = held.editor,
              let document = window.windowController?.document as? NSDocument else {
            XCTFail("missing the real native document window")
            return nil
        }
        // Move the actual target Tab through AppKit, not a second document manager.
        window.moveTabToNewWindow(nil)
        guard document.windowControllers.count == 1,
              let group = window.tabGroup,
              group.windows.count == 1,
              let scratchID = ScratchSession.shared.scratchID(for: document) else {
            XCTFail("the real document must be the last, sole Tab of its native group")
            document.close()
            return nil
        }
        defer {
            if !document.windowControllers.isEmpty {
                ScratchSession.shared.failingScratchSaves.remove(scratchID)
                document.close()
            }
        }
        group.selectedWindow = window
        XCTAssertTrue(group.selectedWindow === window)

        // AppKit's edit leaves an older stored checkpoint. The failed store must
        // retain that edit and expose the actual native recovery control.
        ScratchSession.shared.failingScratchSaves.insert(scratchID)
        editor.insertText("\n# Unstored 🟢\n", replacementRange: NSRange(location: (editor.string as NSString).length, length: 0))
        window.performClose(nil)
        XCTAssertEqual(editor.string, "Hello edited tab\n# Unstored 🟢\n")
        XCTAssertTrue(document.isDocumentEdited)
        XCTAssertNotNil(ScratchSession.shared.closeRecovery(for: window))
        XCTAssertEqual(ScratchSession.shared.scratchID(for: document), scratchID)

        var settled = false
        var turns = 0
        while !settled, turns < 100 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            autoreleasepool {
                guard let content = window.contentView else { return }
                content.layoutSubtreeIfNeeded()
                let banner = DriveExecutor.accessibleElements(identifier: "SkinnyScratchCloseRecovery", in: content)
                let retry = DriveExecutor.accessibleButton(named: "Retry Close", in: content)
                settled = banner.contains { ($0 as? NSView)?.isHidden == false }
                    && (retry as? NSButton)?.isHidden == false
            }
            turns += 1
        }
        XCTAssertTrue(settled, "a visible accessible Retry Close follows the failed store")
        guard let content = window.contentView,
              let retry = DriveExecutor.accessibleButton(named: "Retry Close", in: content) else {
            XCTFail("missing the real recovery control")
            return nil
        }
        ScratchSession.shared.failingScratchSaves.remove(scratchID)
        XCTAssertTrue(retry.accessibilityPerformPress())
        XCTAssertTrue(document.windowControllers.isEmpty)
        XCTAssertNil(ScratchSession.shared.closeRecovery(for: window))
        XCTAssertNil(ScratchSession.shared.scratchID(for: document))
        XCTAssertFalse(ScratchSession.shared.recentlyClosed.contains { $0.id == scratchID })
        return scratchID
    }

    @MainActor
    private func prepareNewDocument(_ held: HeldViews) {
        var existing = Set<ObjectIdentifier>()
        let listed = expectation(description: "listed")
        DispatchQueue.main.async {
            autoreleasepool { existing = Set(NSApp.windows.map(ObjectIdentifier.init)) }
            listed.fulfill()
        }
        wait(for: [listed], timeout: 2)

        let created = expectation(description: "created")
        DispatchQueue.main.async {
            autoreleasepool { NSDocumentController.shared.newDocument(nil) }
            created.fulfill()
        }
        wait(for: [created], timeout: 2)

        var opened = false
        let ready = expectation(description: "ready")
        func poll(_ tries: Int) {
            DispatchQueue.main.async {
                let found = autoreleasepool { () -> Bool in
                    held.captureNewDocument(excluding: existing)
                    return held.window != nil && held.editor != nil && held.preview != nil
                }
                if found || tries == 0 {
                    opened = found
                    ready.fulfill()
                } else {
                    poll(tries - 1)
                }
            }
        }
        poll(40)
        wait(for: [ready], timeout: 5)
        XCTAssertTrue(opened, "new document did not open a window with an editor and Preview")

        let typed = expectation(description: "typed")
        DispatchQueue.main.async {
            autoreleasepool {
                held.editor?.insertText("Hello edited tab", replacementRange: NSRange(location: 0, length: 0))
            }
            typed.fulfill()
        }
        wait(for: [typed], timeout: 2)
        // The editor publishes after 200ms. That schedules the title refresh
        // (300ms, which sets the window title) and the scratch save (1s, which
        // clears the dirty flag). Both call `tabs.refresh()`. A fixed sleep can
        // return while those tasks are still pending (#123).
        let expectedTitle = "Hello edited tab"
        var editorHoldsTheEdit = false
        var sawDirty = false
        var titleUpdated = false
        var flushed = false
        let deadline = Date().addingTimeInterval(8)
        while Date() < deadline, !(editorHoldsTheEdit && sawDirty && titleUpdated && flushed) {
            let tick = expectation(description: "refresh")
            DispatchQueue.main.async {
                autoreleasepool {
                    if held.editor?.string.contains(expectedTitle) == true { editorHoldsTheEdit = true }
                    let dirty = held.window.map { ScratchSession.shared.isUnflushed($0) } ?? false
                    if dirty { sawDirty = true }
                    if sawDirty, held.window != nil, !dirty { flushed = true }
                    if held.window?.title == expectedTitle { titleUpdated = true }
                }
                tick.fulfill()
            }
            wait(for: [tick], timeout: 1)
        }
        XCTAssertTrue(editorHoldsTheEdit, "the edit never reached the editor")
        XCTAssertTrue(sawDirty, "the edit never marked the scratch dirty")
        XCTAssertTrue(titleUpdated, "the title refresh never ran")
        XCTAssertTrue(flushed, "the scratch save never flushed")
    }

    @MainActor
    private func closeNewDocument(_ held: HeldViews) -> UUID? {
        prepareNewDocument(held)
        var scratchID: UUID?
        let closed = expectation(description: "closed")
        DispatchQueue.main.async {
            autoreleasepool {
                if let document = held.window?.windowController?.document as? NSDocument {
                    scratchID = ScratchSession.shared.scratchID(for: document)
                }
                held.window?.performClose(nil)
            }
            closed.fulfill()
        }
        wait(for: [closed], timeout: 2)

        let drained = expectation(description: "drained")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            drained.fulfill()
        }
        wait(for: [drained], timeout: 2)
        return scratchID
    }
}

#if DEBUG
/// Opening a saved file over a blank Scratch Tab closes that Tab from inside
/// the shell's view update. The close must not publish the strip or
/// `unflushed` until that update has returned.
@MainActor
struct BlankScratchReplacementTests {
    @Test func replacingABlankScratchTabDefersObservableUpdates() async throws {
        let blank = try await blankScratchWindow()
        var cleanupScratchID: UUID?
        defer {
            if blank.windowController != nil {
                if let document = blank.windowController?.document as? NSDocument {
                    document.close()
                } else {
                    blank.close()
                }
            }
            if let cleanupScratchID {
                ScratchSession.shared.discardScratch(id: cleanupScratchID)
            }
        }
        // The shell's model already handles this window's close. A second model
        // would install its own handler and hide a missing one on the real Tab.
        let model = try #require(WindowTabModel.attached(to: blank))
        let document = try #require(blank.windowController?.document as? NSDocument)
        let scratchID = try #require(ScratchSession.shared.scratchID(for: document))
        cleanupScratchID = scratchID
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("replace-blank-\(UUID().uuidString).md")
        try "opened file\n".write(to: url, atomically: true, encoding: .utf8)
        let opened = OpenedFile()
        defer {
            DocumentTabs.testingAroundBlankClose = nil
            opened.closeAndDelete(url)
        }

        await nextTurn {
            blank.makeKeyAndOrderFront(nil)
            blank.tabGroup?.selectedWindow = blank
        }

        ScratchSession.shared.noteText(scratchID: scratchID, window: blank, text: "", suggested: "", fileName: nil)
        // Sample on the close call itself. A willClose observer can run before
        // the app's and record zero even when the close publishes synchronously.
        let hits = PublicationCount()
        let sessionSink = ScratchSession.shared.objectWillChange.sink { _ in hits.increment() }
        let modelSink = model.objectWillChange.sink { _ in hits.increment() }
        let samples = ClosePublication()
        DocumentTabs.testingAroundBlankClose = { replaced, incoming, close in
            let opensFixture = (incoming.windowController?.document as? NSDocument)?.fileURL?.path == url.path
            let matches = replaced === blank && opensFixture && samples.before == nil
            guard matches else {
                close()
                return
            }
            let before = hits.value
            close()
            samples.replaced = ObjectIdentifier(replaced)
            samples.incoming = ObjectIdentifier(incoming)
            samples.before = before
            samples.after = hits.value
            samples.unflushedAfter = ScratchSession.shared.unflushed.contains(scratchID)
            // Queued after this close's own deferred publications.
            DispatchQueue.main.async {
                samples.next = hits.value
                samples.unflushedNext = ScratchSession.shared.unflushed.contains(scratchID)
            }
        }

        let once = ResumeOnce()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                once.run { continuation.resume() }
            }
            NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { document, _, _ in
                MainActor.assumeIsolated {
                    opened.document = document
                    once.run { continuation.resume() }
                }
            }
        }
        let deadline = Date().addingTimeInterval(3)
        while samples.next == nil, Date() < deadline {
            await nextTurn {}
        }
        let leftDeadline = Date().addingTimeInterval(2)
        while Date() < leftDeadline {
            let left = await nextTurn { () -> Bool in
                guard let window = opened.document?.windowControllers.first?.window else { return false }
                return blank.leftTheTabGroup(of: window)
            }
            if left { break }
        }
        _ = (sessionSink, modelSink)

        let snapshot = await nextTurn { () -> (Bool, Bool, Bool) in
            let window = opened.document?.windowControllers.first?.window
            let matches = opened.document?.fileURL?.path == url.path
            let left = window.map { blank.leftTheTabGroup(of: $0) } ?? false
            return (opened.document != nil, matches, left)
        }
        let before = try #require(samples.before, "the blank Tab never closed")
        let after = try #require(samples.after)
        let next = try #require(samples.next)
        let fileWindow = opened.document?.windowControllers.compactMap(\.window).first
        #expect(samples.replaced == ObjectIdentifier(blank))
        #expect(samples.incoming == fileWindow.map(ObjectIdentifier.init))
        #expect(before == after)
        #expect(next > after)
        #expect(samples.unflushedAfter == true)
        #expect(samples.unflushedNext == false)
        #expect(snapshot.0, "the saved file did not open")
        #expect(snapshot.1)
        #expect(snapshot.2, "the blank Tab is still in the group")
        await opened.closeAndDeleteWhenClosed(url)
    }

    private func blankScratchWindow() async throws -> NSWindow {
        let existing = await windowIDs()
        await nextTurn {
            NSDocumentController.shared.newDocument(nil)
        }
        for _ in 0..<40 {
            var found: NSWindow?
            await nextTurn {
                autoreleasepool {
                    found = NSApp.windows.first {
                        !existing.contains(ObjectIdentifier($0))
                            && $0.windowController?.document is NSDocument
                            && ScratchSession.shared.isBlank($0)
                    }
                }
            }
            if let found { return found }
        }
        Issue.record("new document did not become a blank Scratch Tab")
        throw CancellationError()
    }
}

/// Window identities copied out of an autorelease pool, so the array from
/// `NSApp.windows` does not outlive the turn.
@MainActor
private func windowIDs() async -> Set<ObjectIdentifier> {
    await withCheckedContinuation { (continuation: CheckedContinuation<Set<ObjectIdentifier>, Never>) in
        CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) {
            let ids = autoreleasepool { Set(NSApp.windows.map(ObjectIdentifier.init)) }
            DispatchQueue.main.async {
                continuation.resume(returning: ids)
            }
        }
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }
}
#endif

@MainActor
private final class HeldViews {
    weak var window: NSWindow?
    weak var editor: NativeEditorTextView?
    weak var preview: PreviewWebView?

    func captureNewDocument(excluding existing: Set<ObjectIdentifier>) {
        if window == nil {
            window = NSApp.windows.first {
                !existing.contains(ObjectIdentifier($0)) && $0.windowController?.document is NSDocument
            }
        }
        if editor == nil { editor = first(NativeEditorTextView.self, in: window) }
        if preview == nil { preview = first(PreviewWebView.self, in: window) }
    }
}

#if DEBUG
/// The file this test opened. Closed before its fixture is deleted, including
/// when an expectation fails (#123).
@MainActor
private final class OpenedFile {
    var document: NSDocument?
    private var deleted = false

    func closeAndDelete(_ url: URL) {
        guard !deleted else { return }
        deleted = true
        document?.close()
        document = nil
        try? FileManager.default.removeItem(at: url)
    }

    func closeAndDeleteWhenClosed(_ url: URL) async {
        guard !deleted else { return }
        deleted = true
        let document = document
        self.document = nil
        if let document {
            await nextTurn { document.close() }
            let deadline = Date().addingTimeInterval(2)
            while Date() < deadline {
                let gone = await nextTurn {
                    autoreleasepool { document.windowControllers.allSatisfy { $0.window == nil } }
                }
                if gone { break }
            }
        }
        try? FileManager.default.removeItem(at: url)
    }
}

private final class ResumeOnce: @unchecked Sendable {
    private var done = false
    func run(_ body: () -> Void) {
        guard !done else { return }
        done = true
        body()
    }
}

private extension NSWindow {
    /// Closed and no longer a member of `other`'s tab group or its own. A Tab
    /// that was only hidden is still in the group.
    func leftTheTabGroup(of other: NSWindow) -> Bool {
        autoreleasepool {
            let inOpened = other.tabGroup?.windows.contains { $0 === self } == true
            let inOwn = tabGroup?.windows.contains { $0 === self } == true
            return windowController == nil && !inOpened && !inOwn
        }
    }
}

/// Publication counts taken around one blank-tab close. Written on the main queue.
private final class ClosePublication: @unchecked Sendable {
    var replaced: ObjectIdentifier?
    var incoming: ObjectIdentifier?
    var before: Int?
    var after: Int?
    var next: Int?
    var unflushedAfter: Bool?
    var unflushedNext: Bool?
}

private final class PublicationCount: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = 0
    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
    func increment() {
        lock.lock()
        storage += 1
        lock.unlock()
    }
}
#endif

@MainActor
private func first<T: NSView>(_ type: T.Type, in window: NSWindow?) -> T? {
    guard let window else { return nil }
    var roots: [NSView] = []
    if let content = window.contentView { roots.append(content) }
    if let border = window.contentView?.superview { roots.append(border) }
    var stack = roots
    while let view = stack.popLast() {
        if let match = view as? T { return match }
        stack.append(contentsOf: view.subviews)
    }
    return nil
}

#if DEBUG
/// Runs `body` on the main run loop, then resumes after that turn's pool has
/// drained. Checking a weak window inside the close turn still sees it.
@MainActor
private func nextTurn<T: Sendable>(_ body: @escaping @MainActor () -> T) async -> T {
    await withCheckedContinuation { (continuation: CheckedContinuation<T, Never>) in
        CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) {
            let value = MainActor.assumeIsolated { body() }
            DispatchQueue.main.async {
                continuation.resume(returning: value)
            }
        }
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }
}
#endif
#endif
