#if os(macOS)
import AppKit
import MarkdownCore
import Testing
import WebKit
@testable import SkinnyDip

/// Tasks (#135): Format ▸ Toggle Task (⌘Return) in the Editor, and a click on
/// a box in the Preview flipping the Markdown Source.
@MainActor
struct TaskEditorTests {
    private func toggle(_ harness: NativeEditorHarness) {
        harness.event {
            #expect(NSApp.sendAction(#selector(NativeEditorTextView.skinnyDipToggleTask(_:)), to: harness.textView, from: nil))
        }
    }

    // MARK: Format ▸ Toggle Task

    @Test func formatMenuToggleTaskIsCommandReturnAndNothingElseClaimsIt() throws {
        let mainMenu = try #require(NSApp.mainMenu)
        let format = try #require(mainMenu.items.first { $0.title == FormatCommands.menuTitle }?.submenu)
        let item = try #require(format.items.first { $0.title == "Toggle Task" })
        #expect(item.keyEquivalent == "\r")
        #expect(item.keyEquivalentModifierMask == .command)

        func items(_ menu: NSMenu) -> [NSMenuItem] { menu.items.flatMap { [$0] + ($0.submenu.map(items) ?? []) } }
        let claims = items(mainMenu).filter { $0.keyEquivalent == "\r" && $0.keyEquivalentModifierMask == .command }
        #expect(claims.map(\.title) == ["Toggle Task"])
    }

    /// AppKit's text bindings don't take ⌘Return: the focused Editor passes it
    /// on, and the main menu claims it.
    @Test func commandReturnReachesTheMenuPastTheEditor() throws {
        let harness = NativeEditorHarness(text: "buy milk")
        defer { harness.teardown() }
        let textView = try harness.focus()
        let window = try #require(textView.window)
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36
        ))
        #expect(!window.performKeyEquivalent(with: event))
        var handled = false
        harness.event { handled = NSApp.mainMenu?.performKeyEquivalent(with: event) == true }
        #expect(handled)
    }

    @Test func toggleTaskOnAPlainLineAListItemAndATaskThenUndo() throws {
        let harness = NativeEditorHarness(text: "milk\n- eggs\n- [ ] bread")
        defer { harness.teardown() }
        let textView = try harness.focus()

        textView.setSelectedRange(NSRange(location: 4, length: 0))
        toggle(harness)
        #expect(textView.string == "- [ ] milk\n- eggs\n- [ ] bread")
        #expect(textView.selectedRange() == NSRange(location: 10, length: 0))

        textView.setSelectedRange(NSRange(location: 17, length: 0))
        toggle(harness)
        #expect(textView.string == "- [ ] milk\n- [ ] eggs\n- [ ] bread")

        textView.setSelectedRange(NSRange(location: 30, length: 0))
        toggle(harness)
        #expect(textView.string == "- [ ] milk\n- [ ] eggs\n- [x] bread")
        toggle(harness)
        #expect(textView.string == "- [ ] milk\n- [ ] eggs\n- [ ] bread")

        textView.undoManager?.undo()
        #expect(textView.string == "- [ ] milk\n- [ ] eggs\n- [x] bread")
        textView.undoManager?.undo()
        textView.undoManager?.undo()
        #expect(textView.string == "- [ ] milk\n- eggs\n- [ ] bread")
        textView.undoManager?.undo()
        #expect(textView.string == "milk\n- eggs\n- [ ] bread")
        #expect(textView.selectedRange() == NSRange(location: 4, length: 0))
    }

    @Test func toggleTaskAcrossAMultiSelectionIsOneUndoStep() throws {
        let harness = NativeEditorHarness(text: "a\n- [ ] b\nc\n- [x] d")
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.setSelectedRange(NSRange(location: 19, length: 0))
        textView.multiExtras = [NSRange(location: 1, length: 0), NSRange(location: 9, length: 0)]
        toggle(harness)
        #expect(textView.string == "- [ ] a\n- [x] b\nc\n- [ ] d")
        textView.undoManager?.undo()
        #expect(textView.string == "a\n- [ ] b\nc\n- [x] d")
        #expect(textView.multiSelections.count == 3)
    }

    // MARK: Preview click

    @Test func previewBoxFlipsTheSourceKeepsTheSelectionAndUndoes() throws {
        let harness = NativeEditorHarness(text: "# List\n\n- [ ] a\n- [x] b\n")
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.setSelectedRange(NSRange(location: 2, length: 3))

        harness.event { #expect(textView.toggleTaskBox(line: 3, checked: false)) }
        #expect(textView.string == "# List\n\n- [x] a\n- [x] b\n")
        #expect(textView.selectedRange() == NSRange(location: 2, length: 3))

        harness.event { #expect(textView.toggleTaskBox(line: 4, checked: true)) }
        #expect(textView.string == "# List\n\n- [x] a\n- [ ] b\n")

        // A stale click (the Preview still showed the old state) is ignored.
        #expect(!textView.toggleTaskBox(line: 4, checked: true))
        #expect(!textView.toggleTaskBox(line: 1, checked: false))

        textView.undoManager?.undo()
        #expect(textView.string == "# List\n\n- [x] a\n- [x] b\n")
        textView.undoManager?.undo()
        #expect(textView.string == "# List\n\n- [ ] a\n- [x] b\n")
        #expect(textView.selectedRange() == NSRange(location: 2, length: 3))
    }

    @Test func previewBoxKeepsAMultiSelection() throws {
        let harness = NativeEditorHarness(text: "- [ ] a\nb\nc")
        defer { harness.teardown() }
        let textView = try harness.focus()
        textView.setSelectedRange(NSRange(location: 11, length: 0))
        textView.multiExtras = [NSRange(location: 9, length: 0)]
        harness.event { #expect(textView.toggleTaskBox(line: 1, checked: false)) }
        #expect(textView.string == "- [x] a\nb\nc")
        #expect(textView.multiSelections.map(\.range) == [NSRange(location: 9, length: 0), NSRange(location: 11, length: 0)])
    }

    /// The whole path: a click in the real `preview.html` posts `toggleTask`,
    /// the coordinator hands it to the Preview, which finds the Editor in its
    /// window, even at zero width with the Preview maximised.
    @Test func clickingABoxInThePageFlipsTheSourceThroughTheMessageHandler() async throws {
        let source = "- [ ] a\n- [x] b\n"
        let harness = NativeEditorHarness(text: source)
        defer { harness.teardown() }
        let textView = try harness.focus()
        // The real app groups undo by event; the message arrives outside any key event.
        textView.undoManager?.groupsByEvent = true
        defer { textView.undoManager?.groupsByEvent = false }
        // Maximised Preview: the Editor stays in the window with no width.
        textView.enclosingScrollView?.frame.size.width = 0

        let coordinator = PreviewView.Coordinator()
        coordinator.scrollSync = false
        let webView = PreviewWebView(frame: NSRect(x: 0, y: 0, width: 480, height: 300), configuration: PreviewView.configuration(for: coordinator))
        coordinator.webView = webView
        textView.window?.contentView?.addSubview(webView)
        defer { webView.removeFromSuperview() }
        let page = try #require(WebBundleResources.page(named: "preview.html"))
        webView.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
        for _ in 0..<100 {
            if (try? await webView.evaluateJavaScript("typeof render")) as? String == "function" { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        _ = try await webView.callAsyncJavaScript(
            "setScrollSync(false); render(html);",
            arguments: ["html": PreviewHTML.render(source)],
            contentWorld: .page
        )
        let style = try await webView.callAsyncJavaScript(
            """
            const done = document.querySelector('[data-task-done]');
            const box = document.querySelector('[data-task-line="1"]');
            return [getComputedStyle(done).textDecorationLine, getComputedStyle(done).opacity, getComputedStyle(box).cursor];
            """,
            contentWorld: .page
        ) as? [String]
        #expect(style == ["line-through", "0.55", "pointer"])

        _ = try await webView.callAsyncJavaScript(
            "document.querySelector('[data-task-line=\"1\"]').click()",
            contentWorld: .page
        )
        for _ in 0..<50 where textView.string == source {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(textView.string == "- [x] a\n- [x] b\n")
        try await Task.sleep(for: .milliseconds(50))
        textView.undoManager?.undo()
        #expect(textView.string == source)
    }
}
#endif
