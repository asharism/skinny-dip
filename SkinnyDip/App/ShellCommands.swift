#if os(macOS)
import AppKit
import SwiftUI
import MarkdownCore

@MainActor
final class DocumentCommandWindowState: ObservableObject {
    static let shared = DocumentCommandWindowState()
    @Published private(set) var revision = 0
    @Published private(set) var canPasteFromPasteboard = NSPasteboard.general.canPasteFromPasteboard
    private var observers: [NSObjectProtocol] = []

    private init() {
        // Copying switches flavors synchronously; becoming active catches an
        // external app's copy. This is availability, not proof of conversion.
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification, NSApplication.didBecomeActiveNotification, .skinnyDipDidCopy] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshClipboardAvailability() }
            })
        }
    }

    func refreshClipboardAvailability() {
        revision += 1
        let available = NSPasteboard.general.canPasteFromPasteboard
        if canPasteFromPasteboard != available { canPasteFromPasteboard = available }
    }
}

struct TabCommands: Commands {
    @ObservedObject private var commandState = DocumentCommandWindowState.shared

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New") {
                DocumentTabs.newDocument(in: DocumentTabs.frontDocumentWindow())
            }
            .keyboardShortcut("n", modifiers: .command)
            Button("New Tab") {
                DocumentTabs.newDocument(in: DocumentTabs.frontDocumentWindow())
            }
            .keyboardShortcut("t", modifiers: .command)
        }
        CommandGroup(after: .newItem) {
            Button(NewTabFromClipboardCommand.title) {
                NewTabFromClipboardCommand.perform()
            }
            .disabled(!commandState.canPasteFromPasteboard)
        }
        CommandMenu("Tabs") {
            ForEach(1...9, id: \.self) { number in
                Button(number == 9 ? "Show Last Tab" : "Show Tab \(number)") {
                    NotificationCenter.default.post(name: .selectTab, object: number)
                }
                .keyboardShortcut(KeyEquivalent(Character("\(number)")), modifiers: .command)
            }
        }
    }
}

struct DocumentCommands: Commands {
    @ObservedObject private var keyWindowState = DocumentCommandWindowState.shared
    @ObservedObject private var session = ScratchSession.shared
    @ObservedObject private var pins = PinnedDocuments.shared
    private let relative = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter
    }()

    private var documentWindowFocused: Bool {
        _ = keyWindowState.revision
        return Self.focusedDocumentWindow != nil
    }

    var body: some Commands {
        CommandGroup(after: .saveItem) {
            Button("Duplicate") {
                NotificationCenter.default.post(name: .duplicateDocument, object: nil)
            }
            .keyboardShortcut("s", modifiers: [.command, .shift])
            // Scratch Documents come back on their own; only saved files pin.
            Button(pins.front.isPinned ? "Unpin Tab" : "Pin Tab") {
                pins.toggleFront()
            }
            .disabled(!pins.front.canPin)
            Button("Reopen Closed Tab") {
                session.reopenMostRecent()
            }
            .keyboardShortcut("t", modifiers: [.command, .shift])
            .disabled(session.recentlyClosed.isEmpty)
            Menu("Recently Closed") {
                if session.recentlyClosed.isEmpty {
                    Button("No Closed Tabs") {}
                        .disabled(true)
                } else {
                    ForEach(session.recentlyClosed, id: \.id) { entry in
                        Button("\(entry.title) · \(relative.localizedString(for: entry.closedAt, relativeTo: Date()))") {
                            session.reopen(id: entry.id)
                        }
                    }
                }
            }
        }
        CommandGroup(replacing: .printItem) {
            Button("Page Setup…") {
                guard let window = Self.focusedDocumentWindow else { return }
                NSPageLayout().beginSheet(using: NSPrintInfo.shared, on: window)
            }
            .disabled(!documentWindowFocused)
            Button("Print…") {
                Self.printDocument()
            }
            .disabled(!documentWindowFocused)
            .keyboardShortcut("p", modifiers: .command)
        }

    }

    @MainActor
    static var focusedDocumentWindow: NSWindow? {
        focusedDocumentWindow(NSApp.keyWindow)
    }

    /// Resolve the target and emit in one decision. Tests inject the notification
    /// sender so they never launch Print's lifecycle or its known test-host crash.
    static func printDocument(
        in keyWindow: NSWindow? = nil,
        selectedTab: (NSWindow) -> NSWindow? = { $0.tabGroup?.selectedWindow },
        sender: (NSWindow) -> Void = { NotificationCenter.default.post(name: .printDocument, object: $0) }
    ) {
        guard let window = focusedDocumentWindow(keyWindow ?? NSApp.keyWindow, selectedTab: selectedTab) else { return }
        sender(window)
    }

    /// Respond at invocation/validation time; never fall back to a background tab.
    static func focusedDocumentWindow(_ keyWindow: NSWindow?, selectedTab: (NSWindow) -> NSWindow? = { $0.tabGroup?.selectedWindow }) -> NSWindow? {
        guard let window = keyWindow,
              window.tabbingIdentifier == "SkinnyDipDocument",
              !(window is NSPanel)
        else { return nil }
        return selectedTab(window) ?? window
    }
}

struct ViewCommands: Commands {
    @AppStorage("uiZoom") private var uiZoom = 1.0
    @AppStorage("scrollSync") private var scrollSync = true
    @AppStorage(EditorSettings.showsLineNumbers) private var showsLineNumbers = true
    @AppStorage("themeMode") private var themeMode = ThemeSelection.matchSystem
    @AppStorage("themeFixed") private var themeFixed = ThemeSelection.defaultLight
    @ObservedObject private var themes = ThemeStore()

    var body: some Commands {
        CommandGroup(after: .toolbar) {
            Menu("Theme") {
                Picker("Theme", selection: themeChoice) {
                    Text("Match System").tag(ThemeSelection.matchSystem)
                    Divider()
                    ForEach(themes.lightThemes, id: \.id) { theme in
                        Text(theme.name).tag(theme.id)
                    }
                    Divider()
                    ForEach(themes.darkThemes, id: \.id) { theme in
                        Text(theme.name).tag(theme.id)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
            Toggle("Scroll Sync", isOn: $scrollSync)
            lineNumbersItem
            Divider()
            // Never disabled: SwiftUI Commands keep the enabled state they had at
            // launch, so ⌘0 stayed dead after zooming from 100%. ZoomLevel clamps,
            // so Zoom In at 200% and Actual Size at 100% are no-ops.
            Button("Zoom In") { uiZoom = ZoomLevel(uiZoom).next().value }
                .keyboardShortcut("+", modifiers: .command)
            Button("Zoom Out") { uiZoom = ZoomLevel(uiZoom).previous().value }
                .keyboardShortcut("-", modifiers: .command)
            Button("Actual Size") { uiZoom = ZoomLevel.reset().value }
                .keyboardShortcut("0", modifiers: .command)
        }
    }

    private var lineNumbersItem: some View {
        Button(showsLineNumbers ? "Hide Line Numbers" : "Show Line Numbers") { showsLineNumbers.toggle() }
            .keyboardShortcut("l", modifiers: [.command, .option])
    }

    private var themeChoice: Binding<String> {
        Binding(
            get: { themeMode == ThemeSelection.fixed ? themeFixed : ThemeSelection.matchSystem },
            set: { newValue in
                if newValue == ThemeSelection.matchSystem {
                    themeMode = ThemeSelection.matchSystem
                } else {
                    themeMode = ThemeSelection.fixed
                    themeFixed = newValue
                }
            }
        )
    }
}
#endif
