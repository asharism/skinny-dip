#if os(macOS)
import AppKit
import MarkdownCore

extension NativeEditorTextView {
    /// Format ▸ Insert Table. Deliberately uses only the single-selection path;
    /// a nil edit declines without falling through to another editing action.
    @objc func skinnyDipInsertTable(_ sender: Any?) {
        perform(MarkdownEditing.insertTable)
    }
}
#endif
