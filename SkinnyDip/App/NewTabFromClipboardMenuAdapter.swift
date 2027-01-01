#if os(macOS)
import AppKit

/// A native target lets AppKit re-inspect pasteboard flavors each time the File
/// menu validates this item. It does not claim that conversion will succeed;
/// NewTabFromClipboardCommand.perform remains the one guarded production path.
@MainActor
final class NewTabFromClipboardMenuAdapter: NSObject, NSMenuItemValidation {
    static let shared = NewTabFromClipboardMenuAdapter()

    func installIfPresent() {
        guard let file = NSApp.mainMenu?.items.first(where: { $0.title == "File" })?.submenu else { return }
        for item in file.items where item.title == NewTabFromClipboardCommand.title {
            guard item.target !== self else { continue }
            item.target = self
            item.action = #selector(newTabFromClipboard(_:))
        }
    }

    static func validate(_ menuItem: NSMenuItem, pasteboard: NSPasteboard = .general) -> Bool {
        NewTabFromClipboardCommand.canPaste(pasteboard: pasteboard)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        Self.validate(menuItem)
    }

    @objc private func newTabFromClipboard(_ sender: NSMenuItem) {
        NewTabFromClipboardCommand.perform()
    }
}
#endif
