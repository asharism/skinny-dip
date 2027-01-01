#if os(macOS)
import AppKit
import Testing
import WebKit
import MarkdownCore
@testable import SkinnyDip

@MainActor
struct PreviewTaskTests {
    private static let markdown = "- [ ] Open task\n\n- [x] Finished task\n\n- Ordinary item\n"

    @Test func onlyInteractiveTasksExposeCheckboxSemantics() async throws {
        let inert = try await Self.loadedPreview()
        let live = try await Self.loadedPreview(interactive: true)
        let script = """
            return [...document.querySelectorAll('[data-task-line]')].map(box => [
                box.getAttribute('role') || '',
                box.getAttribute('aria-checked') || '',
                box.getAttribute('tabindex') || 'none'
            ]);
            """
        let inertTasks = try #require(await inert.callAsyncJavaScript(script, contentWorld: .page) as? [[String]])
        let liveTasks = try #require(await live.callAsyncJavaScript(script, contentWorld: .page) as? [[String]])
        #expect(inertTasks.count == 2)
        #expect(inertTasks.allSatisfy { $0 == ["", "", "none"] })
        #expect(liveTasks == [
            ["checkbox", "false", "0"],
            ["checkbox", "true", "0"],
        ])
        #expect(!PreviewHTML.render(Self.markdown).contains("role=\"checkbox\""))
    }

    @Test func spaceRequestsTheExistingMutationPathAndKeepsFocus() async throws {
        let messages = PreviewTaskMessages()
        let live = try await Self.loadedPreview(interactive: true, messages: messages)
        let result = try #require(await live.callAsyncJavaScript("""
            const box = document.querySelector('[data-task-line="1"]');
            box.focus();
            const event = new KeyboardEvent('keydown', {
                key: ' ', code: 'Space', bubbles: true, cancelable: true
            });
            return [!box.dispatchEvent(event), document.activeElement === box];
            """, contentWorld: .page) as? [Bool])
        #expect(result == [true, true])

        _ = try await live.callAsyncJavaScript("""
            const box = document.querySelector('[data-task-line="1"]');
            const event = new KeyboardEvent('keyup', {
                key: ' ', code: 'Space', bubbles: true, cancelable: true
            });
            box.dispatchEvent(event);
            """, contentWorld: .page)

        let request = messages.requests.first as? [String: Any]
        #expect(request?["line"] as? Int == 1)
        #expect(request?["checked"] as? Bool == false)
        _ = try await live.callAsyncJavaScript(
            "setScrollSync(false); render(html);",
            arguments: ["html": PreviewHTML.render("- [x] Open task\n\n- [x] Finished task\n")],
            contentWorld: .page
        )
        let refreshed = try #require(await live.callAsyncJavaScript(
            "const box = document.querySelector('[data-task-line=\"1\"]'); return [box.getAttribute('aria-checked'), String(document.activeElement === box)];",
            contentWorld: .page
        ) as? [String])
        #expect(refreshed == ["true", "true"])
    }

    @Test func focusRestorationKeepsSameOccurrenceOnOneSourceLine() async throws {
        let live = try await Self.loadedPreview(interactive: true)
        let result = try #require(await live.callAsyncJavaScript("""
            const root = document.getElementById('content');
            const first = root.querySelector('[data-task-line="1"]');
            const second = first.cloneNode(true);
            first.after(second);
            second.focus();
            render(root.innerHTML);
            const tasks = [...root.querySelectorAll('[data-task-line="1"]')];
            return [tasks.length, document.activeElement === tasks[0], document.activeElement === tasks[1]];
            """, contentWorld: .page) as? [Int])
        #expect(result == [2, 0, 1])
    }

    private static func loadedPreview(interactive: Bool = false, messages: PreviewTaskMessages? = nil) async throws -> PreviewWebView {
        var configuration = WKWebViewConfiguration()
        var coordinator: PreviewView.Coordinator?
        if interactive {
            let liveCoordinator = PreviewView.Coordinator()
            coordinator = liveCoordinator
            configuration = PreviewView.configuration(for: liveCoordinator)
            if let messages {
                configuration.userContentController.removeScriptMessageHandler(forName: "toggleTask")
                configuration.userContentController.add(messages, name: "toggleTask")
            }
        }
        let webView = PreviewWebView(frame: NSRect(x: 0, y: 0, width: 640, height: 480), configuration: configuration)
        coordinator?.webView = webView
        try await load(webView)
        return webView
    }

    private static func load(_ webView: PreviewWebView) async throws {
        let page = try #require(WebBundleResources.page(named: "preview.html"))
        webView.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
        for _ in 0..<100 {
            if (try? await webView.evaluateJavaScript("typeof render")) as? String == "function" { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        _ = try await webView.callAsyncJavaScript(
            "setScrollSync(false); render(html);",
            arguments: ["html": PreviewHTML.render(markdown)],
            contentWorld: .page
        )
    }
}
@MainActor private final class PreviewTaskMessages: NSObject, WKScriptMessageHandler {
    var requests: [Any] = []

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        requests.append(message.body)
    }
}

#endif
