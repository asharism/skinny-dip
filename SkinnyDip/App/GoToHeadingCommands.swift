#if os(macOS)
import AppKit
import SwiftUI

/// A narrow navigation command for the focused document's native Editor.
struct GoToHeadingCommands: Commands {
    @ObservedObject private var keyWindowState = DocumentCommandWindowState.shared

    var body: some Commands {
        CommandGroup(after: .sidebar) {
            Button("Go to Heading…") {
                Self.open()
            }
            .keyboardShortcut("o", modifiers: [.command, .shift])
            .disabled(!Self.isAvailable(in: DocumentCommands.focusedDocumentWindow))
            .help("Find a heading in this document (⇧⌘O)")
        }
    }

    static func open(in window: NSWindow? = NSApp.keyWindow) {
        guard let editor = DocumentCommands.focusedDocumentWindow(window).flatMap(EditorResponders.active(in:)) else { return }
        NSApp.sendAction(EditorResponders.goToHeadingSelector, to: editor, from: nil)
    }

    /// Window identity is a test input: an unactivated test host cannot reliably
    /// make a real NSWindow key by changing focus manually.
    static func isAvailable(in window: NSWindow?) -> Bool {
        DocumentCommands.focusedDocumentWindow(window) != nil && EditorResponders.active(in: window) != nil
    }
}
#endif
