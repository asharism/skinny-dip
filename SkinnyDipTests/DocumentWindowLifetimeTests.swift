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
        autoreleasepool { closeNewDocument(held) }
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
    }

    @MainActor
    private func closeNewDocument(_ held: HeldViews) {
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
        // The editor publishes the text after 200ms. The title task then refreshes
        // the strip at 300ms, and the scratch-save task refreshes it again at 1s.
        let refreshed = expectation(description: "refreshed")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            refreshed.fulfill()
        }
        wait(for: [refreshed], timeout: 3)
        var editorHoldsTheEdit = false
        let sawEdit = expectation(description: "saw edit")
        DispatchQueue.main.async {
            editorHoldsTheEdit = autoreleasepool {
                held.editor?.string.contains("Hello edited tab") == true
            }
            sawEdit.fulfill()
        }
        wait(for: [sawEdit], timeout: 2)
        XCTAssertTrue(editorHoldsTheEdit, "the edit never reached the editor")

        let closed = expectation(description: "closed")
        DispatchQueue.main.async {
            autoreleasepool { held.window?.performClose(nil) }
            closed.fulfill()
        }
        wait(for: [closed], timeout: 2)

        let drained = expectation(description: "drained")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            drained.fulfill()
        }
        wait(for: [drained], timeout: 2)
    }
}

/// Opening a saved file over a blank Scratch Tab closes that Tab from inside
/// the shell's view update. The close must not publish the strip or
/// `unflushed` until that update has returned.
@MainActor
struct BlankScratchReplacementTests {
    @Test func replacingABlankScratchTabDefersObservableUpdates() async throws {
        let blank = try await blankScratchWindow()
        let model = WindowTabModel()
        model.attach(blank)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("replace-blank-\(UUID().uuidString).md")
        try "opened file\n".write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }

        await nextTurn {
            blank.makeKeyAndOrderFront(nil)
            blank.tabGroup?.selectedWindow = blank
        }

        let result = await withCheckedContinuation { (continuation: CheckedContinuation<ReplacementResult, Never>) in
            NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { document, _, _ in
                MainActor.assumeIsolated {
                    guard let opened = document?.windowControllers.first?.window else {
                        continuation.resume(returning: ReplacementResult(
                            opened: false, measured: false, inline: 0, blankLeftTheGroup: false, fileURLMatches: false
                        ))
                        return
                    }
                    let blankWasOpen = autoreleasepool { blank.windowController != nil }
                    let hits = PublicationCount()
                    let sessionSink = ScratchSession.shared.objectWillChange.sink { hits.value += 1 }
                    let modelSink = model.objectWillChange.sink { hits.value += 1 }
                    hits.value = 0
                    if blankWasOpen {
                        DocumentTabs.adoptIfNeeded(opened)
                    }
                    let during = hits.value
                    let left = blank.leftTheTabGroup(of: opened)
                    let matches = autoreleasepool {
                        (opened.windowController?.document as? NSDocument)?.fileURL?.path == url.path
                    }
                    _ = (sessionSink, modelSink)
                    DispatchQueue.main.async {
                        continuation.resume(returning: ReplacementResult(
                            opened: true,
                            measured: blankWasOpen,
                            inline: during,
                            blankLeftTheGroup: left,
                            fileURLMatches: matches
                        ))
                    }
                }
            }
        }
        #expect(result.opened, "the saved file did not open")
        #expect(result.measured, "the blank Tab was replaced before publications could be measured")
        #expect(result.inline == 0)
        #expect(result.fileURLMatches)
        #expect(result.blankLeftTheGroup, "the blank Tab is still in the group")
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

private struct ReplacementResult: Sendable {
    var opened: Bool
    var measured: Bool
    var inline: Int
    var blankLeftTheGroup: Bool
    var fileURLMatches: Bool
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

private final class PublicationCount {
    var value = 0
}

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
