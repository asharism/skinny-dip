#if os(macOS)
import Foundation
import MarkdownCore

/// The three copy commands (ADR-0011): ⌘C, ⌘⇧C and ⌥⌘C.
enum CopyCommand: Equatable {
    /// The standard Copy: the selected Markdown, plain text only, nothing with no selection.
    case plain
    /// Bare HTML plus the Markdown; the whole document with no selection.
    case richText
    /// The Bare HTML as plain text; the whole document with no selection.
    case html
}

/// Single place that builds copy payloads for the menu, the editors' `copy(_:)`
/// overrides (WebKit and AppKit must not put styled HTML or RTF on the
/// pasteboard), the Preview, and app tests.
@MainActor
enum CopyWriter {
    static func richTextPayload(
        for source: CopySource,
        options: RenderOptions = RenderSettings.options()
    ) -> CopyPayload {
        CopyAsRichText.payload(for: source.markdown, selection: source.selection, options: options)
    }

    @discardableResult
    static func write(
        _ command: CopyCommand,
        markdown: String,
        selection: Range<String.Index>?,
        documentID: UUID? = nil,
        clipboard: any Clipboard = MacClipboard()
    ) -> Bool {
        switch command {
        case .plain:
            return writePlainSelection(markdown: markdown, selection: selection, documentID: documentID, clipboard: clipboard)
        case .richText:
            return writeRichText(from: CopySource(markdown: markdown, selection: selection, documentID: documentID), clipboard: clipboard)
        case .html:
            return writeHTML(markdown: markdown, selection: selection, documentID: documentID, clipboard: clipboard)
        }
    }

    /// ⌘C: the selected Markdown exactly as typed, as plain text only. With no
    /// selection the pasteboard is left alone and this returns false without
    /// feedback. A failed write also returns false, after reporting the failure.
    @discardableResult
    static func writePlainSelection(
        markdown: String,
        selection: Range<String.Index>?,
        documentID: UUID? = nil,
        clipboard: any Clipboard = MacClipboard()
    ) -> Bool {
        guard let selection, !selection.isEmpty else { return false }
        let wrote = clipboard.write(plainText: CopyAsMarkdown.text(for: markdown, selection: selection))
        return finish(wrote, .markdown, documentID: documentID)
    }

    @discardableResult
    static func writeRichText(from source: CopySource, clipboard: any Clipboard) -> Bool {
        let payload = richTextPayload(for: source)
        return finish(clipboard.write(payload), .richText, documentID: source.documentID, omissions: payload.omissions)
    }

    @discardableResult
    static func writeRichText(
        markdown: String,
        selection: Range<String.Index>?,
        documentID: UUID? = nil,
        clipboard: any Clipboard = MacClipboard()
    ) -> Bool {
        writeRichText(from: CopySource(markdown: markdown, selection: selection, documentID: documentID), clipboard: clipboard)
    }

    /// Copy as Markdown, from the Copy split button: the selection, or the whole document.
    @discardableResult
    static func writeMarkdown(
        markdown: String,
        selection: Range<String.Index>?,
        documentID: UUID? = nil,
        clipboard: any Clipboard = MacClipboard()
    ) -> Bool {
        let text = CopyAsMarkdown.text(for: markdown, selection: selection)
        return finish(clipboard.write(plainText: text), .markdown, documentID: documentID)
    }

    @discardableResult
    static func writeHTML(
        markdown: String,
        selection: Range<String.Index>?,
        documentID: UUID? = nil,
        clipboard: any Clipboard = MacClipboard()
    ) -> Bool {
        let output = CopyAsHTML.output(
            for: markdown,
            selection: selection,
            options: RenderSettings.options()
        )
        return finish(clipboard.write(plainText: output.html), .html, documentID: documentID, omissions: output.omissions)
    }

    /// Multi-Selection uses the same write result and feedback as every other
    /// copy route. Only empty carets remain a mute no-op.
    @discardableResult
    static func writeMultiSelection(
        _ command: CopyCommand,
        ranges: [Range<Int>],
        in markdown: String,
        documentID: UUID? = nil,
        clipboard: any Clipboard
    ) -> Bool {
        let joined = MarkdownEditing.joinedCopy(selections: ranges, in: markdown)
        guard !joined.isEmpty else { return false }
        let options = RenderSettings.options()
        switch command {
        case .plain:
            return finish(clipboard.write(plainText: joined), .markdown, documentID: documentID)
        case .richText:
            let payload = CopyAsRichText.payload(forJoined: joined, in: markdown, options: options, selections: ranges)
            return finish(clipboard.write(payload), .richText, documentID: documentID, omissions: payload.omissions)
        case .html:
            let output = CopyAsHTML.output(forJoined: joined, in: markdown, options: options, selections: ranges)
            return finish(clipboard.write(plainText: output.html), .html, documentID: documentID, omissions: output.omissions)
        }
    }

    private static func finish(
        _ wrote: Bool,
        _ kind: CopyKind,
        documentID: UUID?,
        omissions: [CopyOmission] = []
    ) -> Bool {
        guard wrote else {
            CopyFailureStatus.post(documentID: documentID)
            return false
        }
        CopyFeedback.post(kind, documentID: documentID, omissions: omissions)
        return true
    }
}
#endif
