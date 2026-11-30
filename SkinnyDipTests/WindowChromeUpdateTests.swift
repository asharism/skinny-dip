#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import SkinnyDip

/// Document windows configure themselves from `WindowChrome.updateNSView`.
/// Publishing `WindowTabModel.items` or mutating the window there is the
/// "Publishing changes from within view updates" / reentrant-layout warning (#128).
@MainActor
struct WindowChromeUpdateTests {
    @Test func openingAndClosingDoesNotPublishOrMutateDuringTheViewUpdate() async throws {
        let model = WindowTabModel()
        let window = NSWindow(
            contentRect: NSRect(x: 240, y: 240, width: 640, height: 420),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }

        let hosting = NSHostingView(rootView: ChromeHost(model: model, title: "Notes.md"))
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        await nextTurn()
        await nextTurn()

        #expect(model.itemAssignmentsDuringViewUpdate == 0)
        #expect(model.windowMutationsDuringViewUpdate == 0)
        #expect(window.title == "Notes.md")
        #expect(model.items.map(\.title) == ["Notes.md"])
        #expect(window.isOpaque == false)
        #expect(window.backgroundColor == .clear)

        hosting.rootView = ChromeHost(model: model, title: "Renamed.md")
        window.contentView?.layoutSubtreeIfNeeded()
        await nextTurn()
        await nextTurn()

        #expect(model.itemAssignmentsDuringViewUpdate == 0)
        #expect(model.windowMutationsDuringViewUpdate == 0)
        #expect(window.title == "Renamed.md")

        window.close()
        await nextTurn()
        await nextTurn()
        #expect(model.itemAssignmentsDuringViewUpdate == 0)
        #expect(model.windowMutationsDuringViewUpdate == 0)
    }

    @Test func themeStoreInitDoesNotPublish() {
        let store = ThemeStore()
        #expect(ThemeStore.lastInitPublished == false)
        #expect(!store.files.isEmpty)
    }

    private func nextTurn() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { continuation.resume() }
        }
    }
}

private struct ChromeHost: View {
    @ObservedObject var model: WindowTabModel
    var title: String

    var body: some View {
        Color.clear
            .frame(width: 480, height: 320)
            .background {
                WindowChrome(title: title, appearance: nil, model: model, onWindow: { _ in })
            }
    }
}
#endif
