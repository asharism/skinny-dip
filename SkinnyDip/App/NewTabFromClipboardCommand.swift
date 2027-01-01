#if os(macOS)
import AppKit
import MarkdownCore

/// Clipboard input becomes a new document, never an implicit edit to the
/// current one (ADR-0016). Flavor inspection only offers the menu; conversion
/// still decides whether there is anything to open.
@MainActor
enum NewTabFromClipboardCommand {
    static let title = "New Tab from Clipboard"

    static func canPaste(pasteboard: NSPasteboard) -> Bool {
        pasteboard.canPasteFromPasteboard
    }

    @discardableResult
    static func perform(
        pasteboard: NSPasteboard = .general,
        in window: NSWindow? = DocumentTabs.frontDocumentTab()
    ) -> Bool {
        // Snapshot every relevant flavor once; don't convert again in the menu
        // or read a newer clipboard halfway through this action.
        let contents = pasteboard.pasteContents
        return ScratchSession.shared.newTabFromClipboard(contents: contents, in: window)
    }
}
#endif
