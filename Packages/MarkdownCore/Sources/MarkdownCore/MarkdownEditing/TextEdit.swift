import Foundation

/// What an Editing Command sees (ADR-0012): the Markdown Source and the
/// selections, in UTF-16 offsets, the units `NSTextView` reports.
///
/// Multi-Selection (#116): several places the user edits at once, each a
/// selected range or an empty caret. The **primary** selection is the one
/// added last; single-selection commands read it through `selection`.
public struct EditorState: Equatable, Sendable {
    public var text: String
    /// Every selection in document order; empty ranges are carets.
    public var selections: [Range<Int>]
    /// Index into `selections` of the primary selection.
    public var primaryIndex: Int

    public init(text: String, selections: [Range<Int>], primaryIndex: Int) {
        precondition(!selections.isEmpty, "EditorState needs at least one selection")
        precondition(selections.indices.contains(primaryIndex), "primaryIndex outside selections")
        self.text = text
        self.selections = selections
        self.primaryIndex = primaryIndex
    }

    public init(text: String, selection: Range<Int>) {
        self.init(text: text, selections: [selection], primaryIndex: 0)
    }

    public init(text: String, caret: Int) {
        self.init(text: text, selection: caret..<caret)
    }

    /// The primary selection: what single-selection commands see and change.
    public var selection: Range<Int> {
        get { selections[primaryIndex] }
        set { selections[primaryIndex] = newValue }
    }
}

/// One Editing Command's change: replace each span's `range` with its
/// `replacement`, then select `selections`. The app applies it as one undo
/// step. Keep spans to the text that changes, so spell-check marks and scroll
/// position stay put (ADR-0012 › Minimal edit).
///
/// The single-span case behaves exactly as before #116: `range`,
/// `replacement` and `selection` read the one span and the primary selection.
public struct TextEdit: Equatable, Sendable {
    /// One `(range, replacement)` change, in UTF-16 offsets of the old text.
    public struct Span: Equatable, Sendable {
        public var range: Range<Int>
        public var replacement: String

        public init(range: Range<Int>, replacement: String) {
            self.range = range
            self.replacement = replacement
        }
    }

    /// The changes, in any order; `applied(to:)` runs them bottom-up so
    /// earlier offsets stay valid.
    public var spans: [Span]
    /// The resulting selections in the new text, in document order.
    public var selections: [Range<Int>]
    /// Index into `selections` of the primary selection.
    public var primaryIndex: Int

    public init(spans: [Span], selections: [Range<Int>], primaryIndex: Int) {
        precondition(!selections.isEmpty, "TextEdit needs at least one selection")
        precondition(selections.indices.contains(primaryIndex), "primaryIndex outside selections")
        self.spans = spans
        self.selections = selections
        self.primaryIndex = primaryIndex
    }

    public init(range: Range<Int>, replacement: String, selection: Range<Int>) {
        self.init(spans: [Span(range: range, replacement: replacement)], selections: [selection], primaryIndex: 0)
    }

    /// The single span's range (single-selection commands).
    public var range: Range<Int> { spans[0].range }
    /// The single span's replacement (single-selection commands).
    public var replacement: String { spans[0].replacement }
    /// The primary selection in the new text.
    public var selection: Range<Int> { selections[primaryIndex] }

    /// A pure selection change (⌘L): no text changes and the app adds no undo step.
    public static func select(_ selection: Range<Int>) -> TextEdit {
        TextEdit(range: selection.lowerBound..<selection.lowerBound, replacement: "", selection: selection)
    }

    /// True when the edit only moves the selection.
    public var isSelectionOnly: Bool {
        spans.allSatisfy { $0.range.isEmpty && $0.replacement.isEmpty }
    }

    public func applied(to state: EditorState) -> EditorState {
        var text = state.text as NSString
        // Bottom-up so earlier offsets stay valid; at equal locations (inverse
        // inserts), the later span goes first so text lands in document order.
        let ordered = spans.enumerated()
            .sorted { ($0.element.range.lowerBound, $0.offset) > ($1.element.range.lowerBound, $1.offset) }
            .map(\.element)
        for span in ordered {
            text = text.replacingCharacters(
                in: NSRange(location: span.range.lowerBound, length: span.range.count),
                with: span.replacement
            ) as NSString
        }
        return EditorState(text: text as String, selections: selections, primaryIndex: primaryIndex)
    }

    /// The inverse edit: restores the old text **and every selection**, so one
    /// undo step takes the whole Multi-Selection back. Applying the inverse
    /// registers the redo the same way.
    public func inverse(from old: EditorState) -> TextEdit {
        let ns = old.text as NSString
        var delta = 0
        var inverseSpans: [Span] = []
        for span in spans.sorted(by: { $0.range.lowerBound < $1.range.lowerBound }) {
            let removed = ns.substring(with: NSRange(location: span.range.lowerBound, length: span.range.count))
            let length = span.replacement.utf16.count
            inverseSpans.append(Span(
                range: (span.range.lowerBound + delta)..<(span.range.lowerBound + delta + length),
                replacement: removed
            ))
            delta += length - span.range.count
        }
        return TextEdit(spans: inverseSpans, selections: old.selections, primaryIndex: old.primaryIndex)
    }
}

/// Editing Commands (ADR-0012): pure `(EditorState) -> TextEdit?` functions,
/// where `nil` means "not mine" and the app falls through to AppKit. Each
/// feature extends this in its own file; the shared line helpers are in
/// `LineRanges.swift`, `LinePrefix.swift` and `FencedCode.swift`.
public enum MarkdownEditing {}