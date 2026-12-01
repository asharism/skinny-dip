#if os(macOS)
import AppKit
import SwiftUI

#if DEBUG
/// `WindowChrome` is inside a SwiftUI update while `updateNSView` runs, and
/// while `ChromeProbe` is told it moved to a window. Publishing or mutating
/// the window there logs undefined-behavior warnings (#128).
@MainActor
enum WindowChromeUpdate {
    private static var stack: [WindowTabModel] = []

    static func begin(_ model: WindowTabModel) { stack.append(model) }
    static func end() { _ = stack.popLast() }

    static func isUpdating(_ model: WindowTabModel) -> Bool {
        stack.contains { $0 === model }
    }
}
#endif

@MainActor
private enum ClosedWindows {
    private static let windows = NSHashTable<NSWindow>.weakObjects()
    private static let observer = NotificationCenter.default.addObserver(
        forName: NSWindow.willCloseNotification, object: nil, queue: nil
    ) { note in
        guard let window = note.object as? NSWindow else { return }
        MainActor.assumeIsolated { windows.add(window) }
    }

    static func startObserving() { _ = observer }
    static func contains(_ window: NSWindow) -> Bool { windows.contains(window) }
}

struct WindowChrome: NSViewRepresentable {
    var title: String
    var appearance: NSAppearance?
    var model: WindowTabModel
    var onWindow: (NSWindow) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = ChromeProbe()
        view.onWindow = { [weak coordinator = context.coordinator, weak view] _ in
            guard let view else { return }
            coordinator?.scheduleApply(of: view)
        }
        context.coordinator.parent = self
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        // SwiftUI is mid-update here. Applying now publishes `items` and mutates
        // the window (title, opacity, appearance, tab bar) from inside the update (#128).
        #if DEBUG
        WindowChromeUpdate.begin(model)
        defer { WindowChromeUpdate.end() }
        #endif
        context.coordinator.parent = self
        context.coordinator.scheduleApply(of: nsView)
    }

    @MainActor
    final class Coordinator {
        var parent: WindowChrome?
        private var appliedTitle: String?
        private var appliedAppearance: String?
        /// One apply per turn, using whatever `parent` is by then.
        private var applyPending = false
        /// Hop to the next main-queue turn. A `Task` still runs inside SwiftUI's update.
        func scheduleApply(of view: NSView) {
            ClosedWindows.startObserving()
            guard !applyPending else { return }
            applyPending = true
            DispatchQueue.main.async { [weak self, weak view] in
                guard let self else { return }
                self.applyPending = false
                guard let view, let window = view.window else { return }
                guard !ClosedWindows.contains(window) else { return }
                // A window that was never shown is offscreen but still registered.
                guard NSApp.windows.contains(where: { $0 === window }) else { return }
                self.apply(window)
            }
        }

        func apply(_ window: NSWindow) {
            guard let parent else { return }
            #if DEBUG
            if WindowChromeUpdate.isUpdating(parent.model) {
                parent.model.noteWindowMutationDuringViewUpdate()
            }
            #endif
            if appliedTitle != parent.title {
                appliedTitle = parent.title
                window.title = parent.title
            }
            // Clear, so the glass Chrome can show the desktop (ADR-0005, amended).
            if window.isOpaque || window.backgroundColor != .clear {
                window.isOpaque = false
                window.backgroundColor = .clear
            }
            let appearance = parent.appearance?.name.rawValue ?? ""
            if appliedAppearance != appearance {
                appliedAppearance = appearance
                window.appearance = parent.appearance
            }
            DocumentTabs.configure(window)
            parent.model.attach(window)
            parent.onWindow(window)
        }
    }
}

private final class ChromeProbe: NSView {
    var onWindow: ((NSWindow) -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        // Scheduling only. Applying here lays the hosting view out reentrantly (#128).
        onWindow?(window)
    }
}
#endif

#if os(macOS)
/// The bare title bar around the Tab strip. SwiftUI swallows the mouse there,
/// so this view gives back the standard behaviour: drag moves the window and a
/// double-click does what System Settings ▸ Desktop & Dock says (zoom by default).
struct WindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }

        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            if event.clickCount == 2 {
                switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
                case "Minimize": window.performMiniaturize(nil)
                case "None": break
                default: window.performZoom(nil)
                }
                return
            }
            window.performDrag(with: event)
        }
    }
}
#endif
