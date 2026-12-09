import Foundation

/// Tasks (#135): Format ▸ Toggle Task (⌘Return) and the Preview's clickable
/// boxes. A Task is a list item with a `[ ]` or `[x]` box (GLOSSARY).
extension MarkdownEditing {
    /// ⌘Return. Each line the selection touches toggles on its own: a Task
    /// flips `[ ]`↔`[x]`, a list item gains `[ ] ` after its marker, any other
    /// line becomes `- [ ] ` after its indent and blockquote markers. Blank
    /// lines inside a multi-line selection stay blank. `nil` when a touched
    /// line is inside fenced code, where `- [ ]` is code, not a Task.
    public static func toggleTask(_ state: EditorState) -> TextEdit? {
        let text = state.text
        let lines = lineRanges(touching: state.selection, in: text)
        var changes: [Change] = []
        for line in lines {
            if lines.count > 1, isBlank(line, in: text) { continue }
            if isInsideFencedCode(line: line.start, in: text) { return nil }
            changes.append(taskChange(line, in: text))
        }
        return edit(state, lines: lines, changes: changes)
    }

    /// A Preview click on the box of the Task on 1-based `line`, which the
    /// Preview showed as `checked`. The Preview lags the Editor, so this
    /// re-checks the source: `nil` unless that line still holds a box in that
    /// state outside fenced code. The span replaces only the box's middle
    /// character; nothing else in the text changes.
    public static func toggleTaskBox(line: Int, checked: Bool, in text: String) -> TextEdit.Span? {
        guard line >= 1 else { return nil }
        var current = lineRange(containing: 0, in: text)
        for _ in 1..<line {
            guard current.terminator != .none else { return nil }
            current = lineRange(containing: current.full.upperBound, in: text)
        }
        guard let box = taskBox(current, in: text), box.isChecked == checked,
              !isInsideFencedCode(line: current.start, in: text)
        else { return nil }
        return flip(box, on: current)
    }

    // MARK: Helpers

    private static func taskChange(_ line: LineRange, in text: String) -> Change {
        if let box = taskBox(line, in: text) {
            let span = flip(box, on: line)
            return Change(range: span.range, replacement: span.replacement)
        }
        let prefix = linePrefix(line.text(in: text))
        if let marker = prefix.list {
            // `-` alone at the end of the line has no space after it yet.
            let at = line.start + prefix.contentStart
            let replacement = prefix.contentStart == marker.range.upperBound ? " [ ] " : "[ ] "
            return Change(range: at..<at, replacement: replacement)
        }
        let at = line.start + prefix.contentStart
        return Change(range: at..<at, replacement: "- [ ] ")
    }

    /// The line's task box: `LinePrefix.task`, or a box that ends the line
    /// right after a list marker (`- [ ]`), which `linePrefix` skips because
    /// no space follows it yet.
    private static func taskBox(_ line: LineRange, in text: String) -> TaskBox? {
        let prefix = linePrefix(line.text(in: text))
        if let task = prefix.task { return task }
        guard prefix.list != nil else { return nil }
        let rest = Array(line.text(in: text).utf16.dropFirst(prefix.contentStart))
        guard rest.count == 3, rest[0] == 0x5B, rest[2] == 0x5D else { return nil }
        let range = prefix.contentStart..<(prefix.contentStart + 3)
        switch rest[1] {
        case 0x20: return TaskBox(isChecked: false, range: range)
        case 0x78, 0x58: return TaskBox(isChecked: true, range: range)
        default: return nil
        }
    }

    private static func flip(_ box: TaskBox, on line: LineRange) -> TextEdit.Span {
        let middle = line.start + box.range.lowerBound + 1
        return TextEdit.Span(range: middle..<(middle + 1), replacement: box.isChecked ? " " : "x")
    }
}
