import Foundation
import MarkdownCore
import Testing

/// Caret notation for Editing Command tests (ADR-0012): `|` is the caret and
/// `«…»` a selection, so a case reads as one line:
///
///     expectEdit(MarkdownEditing.newline, from: "- a|", to: "- a\n- |")
///
/// Multi-Selection (#116) adds several carets and ranges in one string, and
/// marks the primary (the one added last): `‖` primary caret, `‹…›` primary
/// range; `|` and `«…»` are the extras. With no primary marker the last
/// selection in document order is primary. With one selection the original
/// notation applies, so existing tables are unchanged:
///
///     expectEdit({ MarkdownEditing.type("X", in: $0) },
///                from: "‖one\ntwo|", to: "X‖one\nXtwo|")
///
/// The markers are never part of the text, so a fixture can't contain a
/// literal `|`, `‖`, `«`, `»`, `‹` or `›`; build that `EditorState` by hand.
enum EditFixture {
    /// `"- a|"` → text `"- a"`, caret at 3. `"«ab»c"` → selection 0..<2.
    /// Several `|`/`‖` carets and `«…»`/`‹…›` ranges may appear together.
    static func state(_ fixture: String) -> EditorState {
        var text = ""
        var selections: [(range: Range<Int>, isPrimary: Bool)] = []
        var start: Int?
        for character in fixture {
            switch character {
            case "|": selections.append((text.utf16.count..<text.utf16.count, false))
            case "‖": selections.append((text.utf16.count..<text.utf16.count, true))
            case "«": start = text.utf16.count
            case "‹": start = text.utf16.count
            case "»", "›":
                guard let lower = start, lower <= text.utf16.count else {
                    preconditionFailure("EditFixture needs a matching opening marker: \(fixture.debugDescription)")
                }
                selections.append((lower..<text.utf16.count, character == "›"))
                start = nil
            default: text.append(character)
            }
        }
        guard !selections.isEmpty, start == nil else {
            preconditionFailure("EditFixture needs at least one caret or selection: \(fixture.debugDescription)")
        }
        let primaryIndex = selections.firstIndex { $0.isPrimary } ?? (selections.count - 1)
        return EditorState(text: text, selections: selections.map(\.range), primaryIndex: primaryIndex)
    }

    /// The state back in caret notation: `|` for an empty selection, `«…»`
    /// otherwise. With several selections the primary gets `‖` / `‹…›`.
    static func render(_ state: EditorState) -> String {
        let text = state.text as NSString
        if state.selections.count == 1 {
            let selection = state.selection
            let lower = text.substring(to: selection.lowerBound)
            let upper = text.substring(from: selection.upperBound)
            if selection.isEmpty { return lower + "|" + upper }
            let inner = text.substring(with: NSRange(location: selection.lowerBound, length: selection.count))
            return lower + "«" + inner + "»" + upper
        }
        var result = ""
        var cursor = 0
        for (index, selection) in state.selections.enumerated() {
            result += text.substring(with: NSRange(location: cursor, length: selection.lowerBound - cursor))
            let isPrimary = index == state.primaryIndex
            if selection.isEmpty {
                result += isPrimary ? "‖" : "|"
            } else {
                let inner = text.substring(with: NSRange(location: selection.lowerBound, length: selection.count))
                result += (isPrimary ? "‹" : "«") + inner + (isPrimary ? "›" : "»")
            }
            cursor = selection.upperBound
        }
        result += text.substring(from: cursor)
        return result
    }
}

/// Runs `command` on `fixture` and renders the result, or `nil` when the command
/// declines ("not mine": the app falls through to AppKit).
func apply(_ command: (EditorState) -> TextEdit?, _ fixture: String) -> String? {
    let state = EditFixture.state(fixture)
    return command(state).map { EditFixture.render($0.applied(to: state)) }
}

/// One-line Editing Command case: `command` turns `from` into `to`. Pass
/// `to: nil` to require that the command declines.
func expectEdit(
    _ command: (EditorState) -> TextEdit?,
    from fixture: String,
    to expected: String?,
    sourceLocation: SourceLocation = #_sourceLocation
) {
    #expect(apply(command, fixture) == expected, "from \(fixture.debugDescription)", sourceLocation: sourceLocation)
}