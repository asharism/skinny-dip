#if os(macOS)
enum MarkedKeyboardBacktickEvent {
    case pending
    case declined
    case owned
}
import AppKit
import MarkdownCore

/// The editor's text view: AppKit `NSTextView` on TextKit 2
/// (ADR-0010). Spell check, autocorrect, dictation and Writing Tools come from
/// AppKit. Copy and paste go through MarkdownCore:
/// never AppKit's own RTF copy, and ⌘V is Paste as Markdown.
final class NativeEditorTextView: NSTextView, EditorResponder {
    weak var editorCoordinator: NativeEditorView.Coordinator?
    var headingPicker: GoToHeadingViewController?
    /// Tests point this at a private pasteboard.
    var pasteboard: NSPasteboard = .general

    /// Multi-Selection (#119): extra carets/ranges AppKit cannot hold (it drops
    /// empty ranges); the primary stays in `selectedRange`.
    var multiExtras: [NSRange] = [] {
        didSet {
            if multiExtras.isEmpty, !multiApplying { multiBreakTyping() }
            setNeedsDisplay(visibleRect)
            multiRefreshCarets()
            editorCoordinator?.textViewDidChangeSelection(Notification(name: NSTextView.didChangeSelectionNotification, object: self))
        }
    }
    /// The indicators the Multi-Selection owns; AppKit's subviews untouched.
    var multiIndicators: [NSTextInsertionIndicator] = []
    /// True while the Multi-Selection sets selections itself.
    var multiApplying = false
    /// The open typing run, so consecutive keystrokes stay one undo step.
    var multiTypingSession: MultiTypingSession?
    /// ⌥-click tracking: where the click landed and the ranges before it.
    var multiClickLocation: NSPoint?
    var multiClickRangesBefore: [NSRange] = []

    /// Occurrence session (#117): the term, its matching mode, and the order
    /// ⌘D added selections (the last is primary). Selections themselves live
    /// in AppKit's `selectedRanges`.
    var occurrenceTerm: String?
    var occurrenceWholeWord = false
    struct OccurrenceSelectionOwner: Equatable {
        let primary: NSRange
        let ranges: Set<NSRange>
        let source: String
        let affinity: NSSelectionAffinity
        let term: String
        let wholeWord: Bool
    }
    var occurrenceSelectionOwner: OccurrenceSelectionOwner?
    /// The exact marked-key transaction accepted at the native boundary.
    var isHandlingKeyDown = false
    @MainActor var markedKeyboardBacktickEvent: MarkedKeyboardBacktickEvent?
    /// Core admission and the retained edit live for this native event only.
    var pendingMarkedBacktick: AcceptedMarkedBacktick?
    var correctingHardLFUpstreamAffinity = false
    #if DEBUG
    var debugBacktickOneTickLiteralProposalCount = 0
    var debugBacktickOneTickNoOpMarkerCount = 0
    #endif
    var occurrenceAdded: [NSRange] = []
    /// Where Add Next searches next, independently of removable logical
    /// matches. A retained non-occurrence may occupy this old search position
    /// after replacement and exact Undo without becoming an occurrence.
    var occurrenceSearchCursor: NSRange?
    /// An accepted external Source replacement may hand the open session's
    /// logical start and cursor to its next Add Next. These are not matches:
    /// retained selections are revalidated against the new Source first.
    var occurrenceRestartSeed: OccurrenceRestartSeed?
    /// Exact selection predecessors and this one linear Select All anchor are
    /// owned by occurrence commands, not a generic checkpoint/history system.
    var occurrenceSelectionHistory: [NativeEditorTextView.OccurrenceSelectionStep] = []
    var occurrenceSelectAllHistory: NativeEditorTextView.OccurrenceSelectAllHistory?
    /// True while the session sets selections itself: no session reset.
    var occurrenceApplying = false

    /// One bounded selection-only Split step (⌘U Undo Selection).
    var splitSelectionHistory: SplitSelectionHistory?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        // A new Tab starts with the caret in the editor.
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self, let window, self.window === window else { return }
            if window.firstResponder === window || window.firstResponder == nil {
                window.makeFirstResponder(self)
            }
        }
    }

    // MARK: EditorResponder

    func insertMarkdownFromPasteboard(plain: Bool) {
        let contents = pasteboard.pasteContents
        // A URL over a selection links it (#94); paste plain never does.
        if !plain, let url = MarkdownEditing.linkURL(in: contents), perform({ MarkdownEditing.pasteLink($0, url: url) }) { return }
        let text = plain ? PasteAsMarkdown.plainText(for: contents) : PasteAsMarkdown.text(for: contents)
        guard let text else {
            if pasteboard.canPasteFromPasteboard { PasteFailureStatus.post(documentID: documentID) }
            return
        }
        // An empty conversion inserts nothing. Never replace a selection with
        // nothing or collapse its additional carets as if that were a paste.
        guard !text.isEmpty else {
            if pasteboard.canPasteFromPasteboard { PasteFailureStatus.post(documentID: documentID) }
            return
        }
        // Multi-Selection (#121): one clipboard line per selection when the
        // counts match, else the whole clipboard at every selection.
        let selections = multiSanitizedSelections
        if selections.count > 1 {
            let parts = MarkdownEditing.pasteParts(text, count: selections.count)
            let spans = zip(selections, parts).map { MultiSpan(range: $0.0.range, replacement: $0.1) }
            let editSpans = spans.map { TextEdit.Span(range: $0.range.location..<NSMaxRange($0.range), replacement: $0.replacement) }
            let after = selections.map { sel -> (NSRange, Bool) in
                // Caret at the end of the inserted part, rebased past the
                // earlier replacements.
                let end = MarkdownEditing.offset(NSMaxRange(sel.range), after: editSpans)
                return (NSRange(location: end, length: 0), sel.isPrimary)
            }
            multiApply(spans, after: after)
            return
        }
        insertAsOneUndoStep(text)
    }

    @objc func skinnyDipUndo(_ sender: Any?) {
        undoManager?.undo()
    }

    @objc func skinnyDipRedo(_ sender: Any?) {
        undoManager?.redo()
    }

    /// AppKit hands Writing Tools the selection itself.
    func prepareWritingToolsSelection() async {}

    // MARK: Paste

    @objc override func paste(_ sender: Any?) {
        insertMarkdownFromPasteboard(plain: false)
    }

    @objc override func pasteAsPlainText(_ sender: Any?) {
        insertMarkdownFromPasteboard(plain: true)
    }

    @objc override func pasteAsRichText(_ sender: Any?) {
        insertMarkdownFromPasteboard(plain: false)
    }

    private func insertAsOneUndoStep(_ text: String) {
        breakUndoCoalescing()
        insertText(text, replacementRange: selectedRange())
        breakUndoCoalescing()
    }

    // MARK: Copy

    func copySource() -> (markdown: String, selection: Range<String.Index>?) {
        let markdown = string
        let ranges = selectedRanges.map(\.rangeValue)
        guard ranges.count == 1, let range = ranges.first, range.length > 0 else { return (markdown, nil) }
        return (markdown, UTF16Selection.range(in: markdown, from: range.location, to: NSMaxRange(range)))
    }

    private var documentID: UUID? { editorCoordinator?.parent.documentID }

    /// ⌘C (ADR-0011): the selected Markdown as plain text only; nothing with no selection.
    @objc override func copy(_ sender: Any?) {
        write(.plain)
    }

    /// ⌘X follows ⌘C, then deletes the selection as one undo step.
    @objc override func cut(_ sender: Any?) {
        let selections = multiSanitizedSelections
        if selections.count > 1 {
            guard write(.plain) else { return }
            let spans = selections.filter { $0.range.length > 0 }.map {
                MultiSpan(range: $0.range, replacement: "")
            }
            let editSpans = spans.map { TextEdit.Span(range: $0.range.location..<NSMaxRange($0.range), replacement: $0.replacement) }
            let after = selections.map {
                (NSRange(location: MarkdownEditing.offset($0.range.location, after: editSpans), length: 0), $0.isPrimary)
            }
            multiApply(spans, after: after)
            return
        }
        guard selectedRange().length > 0, write(.plain) else { return }
        breakUndoCoalescing()
        delete(sender)
        breakUndoCoalescing()
    }

    @objc func skinnyDipCopyRichText(_ sender: Any?) {
        write(.richText)
    }

    @objc func skinnyDipCopyHTML(_ sender: Any?) {
        write(.html)
    }

    @discardableResult
    private func write(_ command: CopyCommand) -> Bool {
        // Commit before feedback so its Source update precedes the notice rather
        // than arriving after Copy and looking like a subsequent user edit.
        editorCoordinator?.flushPendingEdit()
        // Multi-Selection (#121): the ranges joined with newlines; rich copy
        // renders the joined text with the whole document's link definitions.
        let selections = multiSanitizedSelections
        if selections.count > 1 {
            let ranges = selections.map { $0.range.location..<NSMaxRange($0.range) }.filter { !$0.isEmpty }.sorted { $0.lowerBound < $1.lowerBound }
            let joined = MarkdownEditing.joinedCopy(selections: ranges, in: string)
            guard !joined.isEmpty else { return false }
            let clipboard = MacClipboard(pasteboard: pasteboard)
            let options = RenderSettings.options()
            switch command {
            case .plain:
                clipboard.write(plainText: joined)
                CopyFeedback.post(.markdown, documentID: documentID)
            case .richText:
                let payload = CopyAsRichText.payload(forJoined: joined, in: string, options: options, selections: ranges)
                clipboard.write(payload)
                CopyFeedback.post(.richText, documentID: documentID, omissions: payload.omissions)
            case .html:
                let output = CopyAsHTML.output(forJoined: joined, in: string, options: options, selections: ranges)
                clipboard.write(plainText: output.html)
                CopyFeedback.post(.html, documentID: documentID, omissions: output.omissions)
            }
            return true
        }
        let source = copySource()
        if command == .plain, source.selection == nil { return false }
        CopyWriter.write(command, markdown: source.markdown, selection: source.selection, documentID: documentID, clipboard: MacClipboard(pasteboard: pasteboard))
        return true
    }

    /// Drags and Services read the selection through here: the selected Markdown
    /// as plain text, like ⌘C, never AppKit's RTF.
    override func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        let source = copySource()
        guard let selection = source.selection else { return false }
        MacClipboard(pasteboard: pboard).write(plainText: CopyAsMarkdown.text(for: source.markdown, selection: selection))
        return true
    }

    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] {
        [.string]
    }

    // MARK: Menus

    private var canCopyRichText: Bool { selectedRange().length > 0 || !string.isEmpty }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(cut(_:)), #selector(copy(_:)):
            return multiSelections.contains { $0.range.length > 0 }
        case #selector(skinnyDipCopyRichText(_:)), #selector(skinnyDipCopyHTML(_:)):
            return canCopyRichText
        case #selector(paste(_:)), #selector(pasteAsPlainText(_:)), #selector(pasteAsRichText(_:)):
            return pasteboard.canPasteFromPasteboard
        case EditorResponders.undoSelector:
            return undoManager?.canUndo ?? false
        case EditorResponders.redoSelector:
            return undoManager?.canRedo ?? false
        default:
            if let action = item.action, let valid = validatesSplitSelectionItem(action) { return valid }
            if let action = item.action, let valid = validatesOccurrenceItem(action) { return valid }
            return super.validateUserInterfaceItem(item)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let menu = super.menu(for: event) else { return nil }
        customizeCopyMenu(menu)
        NotificationCenter.default.post(name: .editorMenuWillOpen, object: nil)
        return menu
    }

    /// The context menu's Copy stays the plain Copy, followed by Copy as Rich Text
    /// and Copy as HTML (ADR-0011).
    private func customizeCopyMenu(_ menu: NSMenu) {
        guard !menu.items.contains(where: { $0.action == #selector(skinnyDipCopyRichText(_:)) }),
              let copyIndex = menu.items.firstIndex(where: { $0.action == #selector(copy(_:)) })
        else { return }
        let copyItem = menu.items[copyIndex]
        copyItem.title = "Copy"
        copyItem.target = self

        let richItem = NSMenuItem(title: "Copy as Rich Text", action: #selector(skinnyDipCopyRichText(_:)), keyEquivalent: "")
        richItem.target = self
        menu.insertItem(richItem, at: copyIndex + 1)

        let htmlItem = NSMenuItem(title: "Copy as HTML", action: #selector(skinnyDipCopyHTML(_:)), keyEquivalent: "")
        htmlItem.target = self
        menu.insertItem(htmlItem, at: copyIndex + 2)
    }
}
#endif
