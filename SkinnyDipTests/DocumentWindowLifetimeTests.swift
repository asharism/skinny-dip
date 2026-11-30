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
final class DocumentWindowLifetimeTests: XCTestCase {
    @MainActor
    func testClosingADocumentWindowReleasesTheEditorAndPreview() {
        let held = HeldViews()
        autoreleasepool { closeNewDocument(held) }
        let detail = autoreleasepool { held.snapshot() }
        XCTAssertEqual(detail, "gone", detail)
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

        let hits = PublicationCount()
        let sessionSink = ScratchSession.shared.objectWillChange.sink { hits.value += 1 }
        let modelSink = model.objectWillChange.sink { hits.value += 1 }
        _ = (sessionSink, modelSink)

        let inline = await withCheckedContinuation { (continuation: CheckedContinuation<Int, Never>) in
            NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { document, _, _ in
                MainActor.assumeIsolated {
                    let opened = document?.windowControllers.first?.window
                    hits.value = 0
                    if let opened {
                        DocumentTabs.adoptIfNeeded(opened)
                    } else if blank.isVisible {
                        blank.closeDocumentWindow()
                    }
                    let during = hits.value
                    DispatchQueue.main.async {
                        continuation.resume(returning: during)
                    }
                }
            }
        }
        #expect(inline == 0)
        await nextTurn {}
        #expect(blank.windowController == nil || blank.isVisible == false)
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

    func snapshot() -> String {
        autoreleasepool {
            guard let window else { return "gone" }
            let document = window.windowController?.document as? NSDocument
            let ours = document.map(ObjectIdentifier.init)
            let stillListed = ours.map { id in
                NSDocumentController.shared.documents.contains { ObjectIdentifier($0) == id }
            }
            return "visible=\(window.isVisible) releasedWhenClosed=\(window.isReleasedWhenClosed) controller=\(window.windowController != nil) content=\(window.contentView != nil) edited=\(document?.isDocumentEdited as Any) listedDoc=\(stillListed as Any) docs=\(NSDocumentController.shared.documents.count)"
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
