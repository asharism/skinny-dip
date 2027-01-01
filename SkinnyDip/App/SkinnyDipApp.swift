import SwiftUI
import MarkdownCore
#if os(macOS)
import AppKit

/// Opens an untitled document on launch when nothing is restored; skipped for Finder-open and state restoration.
@MainActor
private final class SkinnyDipAppDelegate: NSObject, NSApplicationDelegate {
    private var didFinishLaunch = false
    /// Launched by opening files (Finder, Dock, `open`): no empty Tab beside them.
    private var openedFilesAtLaunch = false
    private var launchURLs: [URL] = []
    /// The launch Untitled waits for both: AppKit restores windows after launch
    /// finishes when there is state to restore, and before it when there is none.
    private var didLaunch = false
    private var didRestore = false
    private var didCheckUntitled = false

    /// Pinned Documents open once AppKit has restored its windows, so a file it
    /// already reopened keeps its Tab. The Untitled check waits for them.
    private func openUntitledIfNothingOpened() {
        guard didLaunch, didRestore, !didCheckUntitled else { return }
        didCheckUntitled = true
        // DocumentTabs hears that restoring finished on a later turn and then marks
        // every document window placed. A pinned file opening by then would keep
        // a window of its own instead of joining the first Window.
        DocumentTabs.finishRestoring()
        PinnedDocuments.shared.openAtLaunch { [weak self] _ in
            self?.openUntitledUnlessSomethingOpened()
        }
    }

    private func openUntitledUnlessSomethingOpened() {
        let hasDocument = NSApp.windows.contains { $0.windowController?.document is NSDocument }
        guard !hasDocument, !openedFilesAtLaunch else { return }
        for case let panel as NSOpenPanel in NSApp.windows {
            panel.cancel(nil)
        }
        DocumentTabs.newDocument(in: nil)
    }

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool {
        guard !didFinishLaunch else { return false }
        return ScratchSession.shared.shouldOpenUntitled
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let reply = ScratchSession.shared.terminate()
        // A cancel reply never reaches the document review. `.terminateLater` stays
        // terminating until `reply(toApplicationShouldTerminate:)`; that reply is
        // not used. A review the user cancels returns from `NSApplication.terminate`.
        if reply == .terminateCancel {
            ScratchSession.shared.resumeAfterCancelledQuit()
        }
        return reply
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        PreviewVisibility.migrate()
        DocumentTabs.install()
        NotificationCenter.default.addObserver(forName: NSApplication.didFinishRestoringWindowsNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.didRestore = true
                self?.openUntitledIfNothingOpened()
            }
        }
        UserDefaults.standard.register(defaults: [
            "AppleWindowTabbingMode": "always",
            "uiZoom": 1.0,
            "scrollSync": true,
            "themeMode": ThemeSelection.matchSystem,
            "themeFixed": ThemeSelection.defaultLight,
            "themeLight": ThemeSelection.defaultLight,
            "themeDark": ThemeSelection.defaultDark,
            "paneOrientation": "sideBySide",
        ])
        NSWindow.allowsAutomaticWindowTabbing = true
        ScratchSession.shared.installCloseHook()
        ScratchSession.shared.prepareLaunch()
        EditorTextCheckerDefaults.enable()
        object_setClass(NSApp, SkinnyDipApplication.self)
        NewTabFromClipboardMenuAdapter.shared.installIfPresent()
        if let editMenu = NSApp.mainMenu?.item(withTitle: "Edit")?.submenu {
            editMenu.delegate = EditMenuDelegate.shared
        }
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let characters = event.charactersIgnoringModifiers?.lowercased()
            if flags == .command, characters == "=" {
                let next = ZoomLevel(UserDefaults.standard.object(forKey: "uiZoom") as? Double ?? 1).next()
                UserDefaults.standard.set(next.value, forKey: "uiZoom")
                return nil
            }
            // ⌘W closes the Tab through `closeDocumentWindow`, which saves Scratch Documents first.
            if flags == .command, characters == "w",
               let window = NSApp.keyWindow, !(window is NSPanel) {
                window.closeDocumentWindow()
                return nil
            }
            return event
        }
    }

    func applicationWillUpdate(_ notification: Notification) {
        // SwiftUI assembles its Commands after the app delegate's launch hooks.
        NewTabFromClipboardMenuAdapter.shared.installIfPresent()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        ScratchSession.shared.openRestoredDocuments()
        let urls = launchURLs
        launchURLs = []
        for url in urls {
            Self.show(url)
        }
        didLaunch = true
        openUntitledIfNothingOpened()
        // AppKit posts this whether or not it restored anything; a fallback in case it doesn't.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            DocumentTabs.finishRestoring()
            self?.didRestore = true
            self?.openUntitledIfNothingOpened()
        }
        EditorSpellCheck.warmUp()
        AppWritingTools.installMainMenuWritingTools()
        FormatCommands.hideWhileEmpty()
        didFinishLaunch = true
        _ = AppUpdater.shared
        #if DEBUG
        DebugSnapshot.installIfRequested()
        DebugSoak.installIfRequested()
        DebugDrive.installIfRequested()
        #endif
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        AppWritingTools.installMainMenuWritingTools()
        FormatCommands.hideWhileEmpty()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        if !didFinishLaunch {
            openedFilesAtLaunch = true
            launchURLs.append(contentsOf: urls)
        }
        for url in urls {
            _ = url.startAccessingSecurityScopedResource()
            if didFinishLaunch { Self.show(url) }
        }
    }

    /// The file from `open` is the document the user asked for. Restored Scratch
    /// Documents must not stay in front of it.
    private static func show(_ url: URL) {
        if let open = NSDocumentController.shared.document(for: url) {
            open.windowControllers.first?.window?.makeKeyAndOrderFront(nil)
            return
        }
        NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { document, _, _ in
            document?.windowControllers.first?.window?.makeKeyAndOrderFront(nil)
        }
    }
}
#endif

@main
struct SkinnyDipApp: App {
    #if os(macOS)
    @NSApplicationDelegateAdaptor(SkinnyDipAppDelegate.self) private var appDelegate
    #endif

    #if os(macOS)
    @StateObject private var themes = ThemeStore()
    @AppStorage("uiZoom") private var uiZoom = 1.0
    @AppStorage("themeMode") private var themeMode = ThemeSelection.matchSystem
    @AppStorage("themeFixed") private var themeFixed = ThemeSelection.defaultLight
    #endif

    var body: some Scene {
        #if os(macOS)
        DocumentGroup(newDocument: ScratchSession.makeDocumentForGroup()) { file in
            ContentView(document: file.$document, fileURL: file.fileURL)
                .environmentObject(themes)
                .environment(\.metrics, Metrics(zoom: uiZoom))
                .preferredColorScheme(preferredScheme)
        }
        .defaultLaunchBehavior(.presented)
        // Room for two Cards and the full footer at 100% Zoom.
        .defaultSize(width: 1180, height: 760)
        .windowStyle(.hiddenTitleBar)
        .commands {
            CopyCommands()
            FormatCommands()
            SelectionCommands()
            TabCommands()
            DocumentCommands()
            GoToHeadingCommands()
            ViewCommands()
            UpdateCommands()
            MarkdownQuickReferenceCommands()
        }
        #else
        DocumentGroup(newDocument: MarkdownDocument()) { file in
            ContentView(document: file.$document)
        }
        #endif

        #if os(macOS)
        Settings {
            SettingsView()
                .environmentObject(themes)
                .environment(\.metrics, Metrics(zoom: uiZoom))
        }
        .defaultLaunchBehavior(.suppressed)
        #endif
    }

    #if os(macOS)
    private var preferredScheme: ColorScheme? {
        guard themeMode == ThemeSelection.fixed else { return nil }
        return themes.file(id: themeFixed)?.appearance == .dark ? .dark : .light
    }
    #endif
}
