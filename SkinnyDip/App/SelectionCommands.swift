#if os(macOS)
import AppKit
import SwiftUI

/// The Selection menu (#117): building a Multi-Selection from occurrences.
/// ⌘D Add Next Occurrence, ⇧⌘L Select All Occurrences, ⌘U Undo Selection.
/// Select Line (⌘L) lives here too — it selects, so it reads better under
/// Selection than under Format (moved from Format in #117). The caret
/// commands from #119 join this menu later.
///
/// Occurrence and caret commands send selectors down the responder chain;
/// the matching rules are pure MarkdownCore. Split and ⌘U use the shared
/// helpers below, whose default nil-target dispatch preserves that behavior.
/// Split Selection into Lines is intentionally menu-only: it has no shortcut,
/// and ⇧⌘L remains Select All Occurrences.
struct SelectionCommands: Commands {
    var body: some Commands {
        CommandMenu(Self.menuTitle) {
            Button("Add Next Occurrence") { send(#selector(NativeEditorTextView.skinnyDipAddNextOccurrence(_:))) }
                .keyboardShortcut("d")
            Button("Select All Occurrences") { send(#selector(NativeEditorTextView.skinnyDipSelectAllOccurrences(_:))) }
                .keyboardShortcut("l", modifiers: [.command, .shift])
            Button(NativeEditorTextView.splitSelectionMenuTitle) { Self.splitSelection() }
                .help("Split each selected logical Markdown Source line into its own selection. Soft-wrapped rows are not split.")
            Button("Undo Selection") { Self.undoSelection() }
                .keyboardShortcut("u")

            // Empty carets (#119)
            Divider()
            Button("Add Caret Above") { send(#selector(NativeEditorTextView.skinnyDipAddCaretAbove(_:))) }
                .keyboardShortcut(.upArrow, modifiers: [.command, .option])
            Button("Add Caret Below") { send(#selector(NativeEditorTextView.skinnyDipAddCaretBelow(_:))) }
                .keyboardShortcut(.downArrow, modifiers: [.command, .option])

            Divider()
            Button("Select Line") { send(#selector(NSResponder.selectLine(_:))) }
                .keyboardShortcut("l")
        }
    }

    private func send(_ action: Selector) {
        NSApp.sendAction(action, to: nil, from: nil)
    }

    static func splitSelection(in window: NSWindow? = nil) {
        sendNativeAction(#selector(NativeEditorTextView.skinnyDipSplitSelectionIntoLines(_:)), in: window)
    }

    static func undoSelection(in window: NSWindow? = nil) {
        sendNativeAction(#selector(NativeEditorTextView.skinnyDipUndoSelection(_:)), in: window)
    }

    /// Production preserves AppKit's ordinary nil-target responder-chain path.
    /// A hosted test supplies its own focused window because an inactive runner
    /// cannot make that window key; this uses the same resolver as Go to Heading.
    private static func sendNativeAction(_ action: Selector, in window: NSWindow?) {
        guard let window else {
            NSApp.sendAction(action, to: nil, from: nil)
            return
        }
        guard let editor = EditorResponders.active(in: window) else { return }
        NSApp.sendAction(action, to: editor, from: nil)
    }

    static let menuTitle = "Selection"
}
#endif