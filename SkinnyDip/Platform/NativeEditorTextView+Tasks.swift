#if os(macOS)
import AppKit
import MarkdownCore

/// Tasks (#135): Format ▸ Toggle Task (⌘Return) and the Preview's clickable
/// boxes. The rules are in `MarkdownCore/MarkdownEditing/Task.swift`.
extension NativeEditorTextView {
    /// Format ▸ Toggle Task (⌘Return): every touched line, across a Multi-Selection too.
    @objc func skinnyDipToggleTask(_ sender: Any?) {
        if performMulti(MarkdownEditing.toggleTask, lines: true) { return }
        perform(MarkdownEditing.toggleTask)
    }

    /// A click on a Task's box in the Preview, which showed it as `checked`.
    /// Flips the box in the Markdown Source as one undoable edit that keeps
    /// every selection, without taking focus, so it works with the Editor
    /// hidden. Ignored (false) when the source line no longer holds a box in
    /// that state, or while marked text or Writing Tools own the text.
    @discardableResult
    func toggleTaskBox(line: Int, checked: Bool) -> Bool {
        guard !hasMarkedText(), !isWritingToolsActive,
              let span = MarkdownEditing.toggleTaskBox(line: line, checked: checked, in: string)
        else { return false }
        let range = NSRange(location: span.range.lowerBound, length: span.range.count)
        // The flip keeps the text's length, so every selection stays where it is.
        multiApply([MultiSpan(range: range, replacement: span.replacement)], after: multiSelections)
        return true
    }
}
#endif
