#if os(macOS)
import AppKit
import MarkdownCore
import Testing
@testable import SkinnyDip

/// Find (#118): the AppKit find bar, Editor-only. ⌘F from the Preview moves
/// focus to the Editor; Select All gives every match as a Multi-Selection;
/// Replace All is one undo step.
@MainActor
struct FindEditorTests {
    @Test func findFromPreviewFocusesTheEditor() throws {
        let harness = NativeEditorHarness(text: "cat cat")
        defer { harness.teardown() }
        let textView = try harness.focus()
        let window = try #require(textView.window)
        let preview = PreviewWebView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        window.contentView?.addSubview(preview)
        defer { preview.removeFromSuperview() }
        #expect(window.makeFirstResponder(preview))

        let item = NSMenuItem(title: "Find…", action: NSSelectorFromString("performFindPanelAction:"), keyEquivalent: "")
        item.tag = Int(NSTextFinder.Action.showFindInterface.rawValue)
        preview.performFindPanelAction(item)
        // Focus left the Preview; opening the bar puts it in the bar's search
        // field, inside the Editor's scroll view — never in the Preview.
        let responder = window.firstResponder as? NSView
        #expect(responder !== preview)
        #expect(responder?.isDescendant(of: textView.enclosingScrollView ?? textView) == true)
    }

    /// A finder wired to the text view with its bar shown, so the search
    /// string lives in the bar's search field exactly as in the app.
    private func makeFinder(_ textView: NativeEditorTextView, search: String) -> NSTextFinder {
        let finder = NSTextFinder()
        finder.setValue(textView, forKey: "client")
        finder.findBarContainer = textView.enclosingScrollView
        finder.performAction(.showReplaceInterface)
        func fields(_ view: NSView?) -> [NSTextField] {
            guard let view else { return [] }
            var result: [NSTextField] = []
            if let field = view as? NSTextField { result.append(field) }
            for child in view.subviews { result += fields(child) }
            return result
        }
        let barFields = fields(finder.findBarContainer?.findBarView)
        barFields.first?.stringValue = search
        if barFields.count > 1 { barFields[1].stringValue = "dog" }
        return finder
    }

    /// The finder retains its client and bar past the test unless both are cleared.
    private func releaseFinder(_ finder: NSTextFinder) {
        finder.cancelFindIndicator()
        finder.performAction(.hideFindInterface)
        if let container = finder.findBarContainer {
            container.isFindBarVisible = false
            container.findBarView = nil
        }
        finder.findBarContainer = nil
        finder.client = nil
    }

    @Test func teardownFreesTheTextView() async throws {
        let released = try textViewAfterTeardown(showFindBar: false)
        #expect(await waitUntilReleased(released))
    }

    @Test func teardownFreesTheTextViewAfterTheFindBarWasShown() async throws {
        let released = try textViewAfterTeardown(showFindBar: true)
        #expect(await waitUntilReleased(released))
    }

    /// Holds only a weak reference. The text view's last strong references
    /// live inside `textViewAfterTeardown` and are gone before this returns.
    private final class ReleasedEditor {
        weak var textView: NativeEditorTextView?
    }

    private func textViewAfterTeardown(showFindBar: Bool) throws -> ReleasedEditor {
        let released = ReleasedEditor()
        try autoreleasepool {
            let harness = NativeEditorHarness(text: "cat cat")
            let editor = try harness.focus()
            released.textView = editor
            if showFindBar {
                let item = NSMenuItem(title: "Find…", action: NSSelectorFromString("performFindPanelAction:"), keyEquivalent: "")
                item.tag = Int(NSTextFinder.Action.showFindInterface.rawValue)
                editor.performFindPanelAction(item)
                let shown = Date(timeIntervalSinceNow: 0.5)
                while editor.enclosingScrollView?.isFindBarVisible != true, Date() < shown {
                    RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01))
                }
                #expect(editor.enclosingScrollView?.isFindBarVisible == true)
            }
            harness.teardown()
        }
        return released
    }

    /// AppKit drops the text view on a later main-queue pass (spell checking),
    /// same bound as `tabCloseReleasesTextView`. The weak load stays inside
    /// `isReleased`, so this wait does not keep the view alive.
    private func waitUntilReleased(_ released: ReleasedEditor) async -> Bool {
        let deadline = Date().addingTimeInterval(4)
        while !isReleased(released), Date() < deadline {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return isReleased(released)
    }

    private func isReleased(_ released: ReleasedEditor) -> Bool {
        released.textView == nil
    }

    @Test func findBarSelectAllGivesEveryMatch() throws {
        let harness = NativeEditorHarness(text: "cat one cat two cat")
        defer { harness.teardown() }
        let textView = try harness.focus()
        let finder = makeFinder(textView, search: "cat")
        defer { releaseFinder(finder) }
        finder.performAction(.selectAll)
        #expect(textView.selectedRanges.map(\.rangeValue) == [
            NSRange(location: 0, length: 3), NSRange(location: 8, length: 3), NSRange(location: 16, length: 3),
        ])
    }

    /// Replace All with no replacement string deletes every match; the whole
    /// replace must be one undo step that leaves the rest of the source intact.
    @Test func replaceAllIsOneUndoStep() throws {
        let harness = NativeEditorHarness(text: "cat one cat two cat")
        defer { harness.teardown() }
        let textView = try harness.focus()
        let finder = makeFinder(textView, search: "cat")
        defer { releaseFinder(finder) }
        // The app groups undo per event; the harness needs an explicit group
        // for AppKit's multi-range replace to register its one undo step.
        harness.event { finder.performAction(.replaceAll) }
        #expect(textView.string == "dog one dog two dog")
        textView.undoManager?.undo()
        #expect(textView.string == "cat one cat two cat")
        #expect(textView.undoManager?.canUndo == false)
    }

    @Test func theEditorAnswersFindActions() throws {
        let harness = NativeEditorHarness(text: "cat")
        defer { harness.teardown() }
        let textView = try harness.focus()
        let item = NSMenuItem(title: "Find…", action: NSSelectorFromString("performFindPanelAction:"), keyEquivalent: "")
        item.tag = Int(NSTextFinder.Action.showFindInterface.rawValue)
        #expect(textView.validateUserInterfaceItem(item))
    }
}
#endif
