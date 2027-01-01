#if os(macOS)
import AppKit
import MarkdownCore

/// Line commands (#92): ⌥↑/⌥↓ move, ⇧⌥↑/⇧⌥↓ duplicate, ⌘⇧K delete, ⌘L select.
/// The Format menu's Lines items send these selectors; the focused editor also
/// claims the shortcuts in `performKeyEquivalent`, which AppKit asks before the
/// main menu and before the text view's own key bindings. They replace AppKit's
/// ⌥↑/⌥↓ (paragraph start or end) and ⇧⌥↑/⇧⌥↓ (extend to the paragraph) in
/// the Editor, as in VS Code and Sublime Text. ⌃A/⌃E and ⌘↑/⌘↓ stay AppKit's.
extension NativeEditorTextView {
    /// The shortcuts, matched on `charactersIgnoringModifiers` (lowercased) and
    /// the ⌘⌥⇧⌃ flags. `FormatCommands` shows the same keys; `MenuRoutingTests`
    /// checks the two agree.
    static let lineCommandShortcuts: [(key: String, modifiers: NSEvent.ModifierFlags, action: Selector)] = [
        (arrowUp, .option, #selector(moveLinesUp(_:))),
        (arrowDown, .option, #selector(moveLinesDown(_:))),
        (arrowUp, [.option, .shift], #selector(duplicateLinesUp(_:))),
        (arrowDown, [.option, .shift], #selector(duplicateLinesDown(_:))),
        ("k", [.command, .shift], #selector(deleteLines(_:))),
        ("l", .command, #selector(selectLine(_:))),
    ]

    private static let arrowUp = String(UnicodeScalar(NSUpArrowFunctionKey)!)
    private static let arrowDown = String(UnicodeScalar(NSDownArrowFunctionKey)!)

    static func lineCommand(for event: NSEvent) -> Selector? {
        guard event.type == .keyDown, let key = event.charactersIgnoringModifiers?.lowercased() else { return nil }
        let flags = event.modifierFlags.intersection([.command, .option, .shift, .control])
        return lineCommandShortcuts.first { $0.key == key && $0.modifiers == flags }?.action
    }

    /// Runs a line command's shortcut while this editor has focus. Unfocused
    /// (the Preview or a Settings field), it leaves the key to the menu.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self, let action = Self.lineCommand(for: event) ?? Self.occurrenceCommand(for: event) ?? Self.multiCaretCommand(for: event) {
            _ = tryToPerform(action, with: self)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    @objc func moveLinesUp(_ sender: Any?) {
        performMoveLines(up: true)
    }

    @objc func moveLinesDown(_ sender: Any?) {
        performMoveLines(up: false)
    }

    /// A Multi-Selection uses its own combined mapping, never the generic
    /// line-command union (which would discard the individual selections).
    /// A boundary decline is a handled no-op, not an AppKit fallback.
    private func performMoveLines(up: Bool) {
        guard multiActive else {
            perform { MarkdownEditing.moveLines($0, up: up) }
            return
        }
        let selections = multiSelections
        let state = EditorState(
            text: string,
            selections: selections.map { $0.range.location..<NSMaxRange($0.range) },
            primaryIndex: selections.firstIndex(where: \.isPrimary) ?? selections.count - 1
        )
        guard let edit = MarkdownEditing.combineMoveLines(up: up, in: state) else { return }
        multiApply(
            edit.spans.map {
                MultiSpan(range: NSRange(location: $0.range.lowerBound, length: $0.range.count), replacement: $0.replacement)
            },
            after: edit.selections.enumerated().map {
                (NSRange(location: $0.element.lowerBound, length: $0.element.count), $0.offset == edit.primaryIndex)
            }
        )
    }

    @objc func duplicateLinesUp(_ sender: Any?) {
        if performMulti({ MarkdownEditing.duplicateLines($0, up: true) }, lines: true) { return }
        perform { MarkdownEditing.duplicateLines($0, up: true) }
    }

    @objc func duplicateLinesDown(_ sender: Any?) {
        if performMulti({ MarkdownEditing.duplicateLines($0, up: false) }, lines: true) { return }
        perform { MarkdownEditing.duplicateLines($0, up: false) }
    }

    @objc func deleteLines(_ sender: Any?) {
        if performMulti(MarkdownEditing.deleteLines, lines: true) { return }
        perform(MarkdownEditing.deleteLines)
    }

    /// `NSResponder.selectLine(_:)` selects the wrapped row; ⌘L selects the
    /// logical line and extends. With several selections or marked text,
    /// AppKit's version runs; at the end of the document nothing happens.
    override func selectLine(_ sender: Any?) {
        if !perform(MarkdownEditing.selectLine), editorState == nil { super.selectLine(sender) }
    }
}
#endif
