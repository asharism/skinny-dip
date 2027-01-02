#if os(macOS)
import AppKit
import MarkdownCore
import SwiftUI

/// The editor (ADR-0010): `NSTextView` on TextKit 2. The scroll view and text view
/// are built by hand because `NSTextView.scrollableTextView()` returns a
/// TextKit 1 view (Silica's `TextController`, MIT).
struct NativeEditorView: NSViewRepresentable {
    @Binding var text: String
    @Binding var selection: Range<String.Index>?
    @Binding var canUndo: Bool
    @Binding var canRedo: Bool
    @Binding var hasEditorSelection: Bool
    var documentID: UUID
    var themeVars: [String: String]
    var controller: EditorController
    /// View › Show Line Numbers (#76), applied live.
    var showsLineNumbers: Bool = true

    static let editDebounceNanoseconds: UInt64 = 200_000_000
    static let placeholder = "Start typing Markdown. ⌘V turns rich text into Markdown."

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

#if DEBUG
    /// Hosted native-input tests count actual registrations at the one manager
    /// the Coordinator gives NSTextView. Production retains this nil default.
    @MainActor static var testUndoManagerFactory: (() -> UndoManager)?
#endif

    func makeNSView(context: Context) -> NSScrollView {
        context.coordinator.makeScrollView()
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.update(from: self)
    }

    static func dismantleNSView(_ scrollView: NSScrollView, coordinator: Coordinator) {
        coordinator.tearDown()
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        private(set) var parent: NativeEditorView
        private(set) weak var textView: NativeEditorTextView?
        private weak var scrollView: NSScrollView?
        private var highlighter: NativeHighlighter?
        private var theme: NativeEditorTheme
#if DEBUG
        private let undoManager = NativeEditorView.testUndoManagerFactory?() ?? UndoManager()
#else
        private let undoManager = UndoManager()
#endif
        /// The text the binding last saw from us, so an update that carries it is no echo.
        private var lastEditorText: String
        /// SwiftUI may still have a replace-all queued when native Undo already
        /// changed the source. Debounce delivery must not overwrite that old text.
        private var pendingExternalBindingText: String?
        private var pendingExternalBindingTask: Task<Void, Never>?
        private var isApplyingRemoteEdit = false
        private var isBindingSyncPending = false
        /// The queued replacement still owns the binding while SwiftUI has
        /// not delivered it to this native view.
        private var hasPendingNativeUndoExternalBinding: Bool {
            isBindingSyncPending &&
                !parent.text.utf16.elementsEqual(lastEditorText.utf16)
        }
        private var debounceTask: Task<Void, Never>?
        private var viewportScheduled = false
        private var lastTextWidth: CGFloat?
        private var reflowAnchor: EditorViewport?
        private var reflowRestoreTask: Task<Void, Never>?
        private var isApplyingReflowRestore = false
        private var lines: LineNumbering?
        private(set) var gutter: NativeEditorGutter
        /// Where the current-line band was last drawn, so a caret move redraws only the two bands.
        var drawnCurrentLines: [NSRect] = []
        /// Multi-Selection #119: AppKit must not register its own undo while the
        /// combined edit applies; one inverse edit is registered instead.
        var multiSuppressAppKitUndo = false

        init(parent: NativeEditorView) {
            self.parent = parent
            theme = NativeEditorTheme(vars: parent.themeVars)
            gutter = NativeEditorGutter(isVisible: parent.showsLineNumbers, theme: theme)
            lastEditorText = parent.text
            super.init()
        }

        func makeScrollView() -> NSScrollView {
            let scrollView = NSScrollView()
            let textView = NativeEditorTextView(usingTextLayoutManager: true)
            textView.frame = NSRect(origin: .zero, size: scrollView.contentSize)
            textView.minSize = .zero
            textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
            textView.isVerticallyResizable = true
            textView.isHorizontallyResizable = false
            textView.autoresizingMask = [.width]
            textView.textContainer?.widthTracksTextView = true
            textView.textContainer?.lineFragmentPadding = 0
            scrollView.documentView = textView
            scrollView.drawsBackground = false
            scrollView.hasVerticalScroller = true
            scrollView.hasHorizontalScroller = false
            scrollView.autohidesScrollers = true
            scrollView.scrollerStyle = .overlay

            textView.drawsBackground = false
            textView.isRichText = false
            textView.importsGraphics = false
            textView.allowsUndo = true
            textView.usesFindBar = true
            textView.isIncrementalSearchingEnabled = true
            // The Markdown Source is never rewritten (ADR-0002): no smart quotes,
            // dashes or text replacement. Spell check stays on; autocorrect follows
            // the system setting.
            textView.isAutomaticQuoteSubstitutionEnabled = false
            textView.isAutomaticDashSubstitutionEnabled = false
            textView.isAutomaticTextReplacementEnabled = false
            textView.isAutomaticLinkDetectionEnabled = false
            textView.isAutomaticDataDetectionEnabled = false
            textView.smartInsertDeleteEnabled = false
            textView.isContinuousSpellCheckingEnabled = true
            textView.isGrammarCheckingEnabled = false
            textView.isAutomaticSpellingCorrectionEnabled = NSSpellChecker.isAutomaticSpellingCorrectionEnabled
            textView.writingToolsBehavior = .complete

            textView.editorCoordinator = self
            parent.controller.nativeTextView = textView
            self.textView = textView
            self.scrollView = scrollView
            lastTextWidth = textView.bounds.width
            gutter.digits = LineNumbering.digits(forLineCount: lineNumbering(of: parent.text).count)
            applyTheme(to: textView)
            // The opening text is not an edit: no undo step.
            textView.textStorage?.setAttributedString(NSAttributedString(string: parent.text, attributes: theme.baseAttributes))
            textView.setSelectedRange(NSRange(location: 0, length: 0))
            textView.delegate = self

            highlighter = NativeHighlighter(textView: textView, theme: theme)
            highlighter?.highlightNow()

            let center = NotificationCenter.default
            for name in [Notification.Name.NSUndoManagerDidCloseUndoGroup, .NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
                center.addObserver(self, selector: #selector(undoStateChanged(_:)), name: name, object: undoManager)
            }
            scrollView.contentView.postsBoundsChangedNotifications = true
            center.addObserver(self, selector: #selector(boundsChanged(_:)), name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
            for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
                center.addObserver(self, selector: #selector(windowKeyChanged(_:)), name: name, object: nil)
            }
            textView.postsFrameChangedNotifications = true
            center.addObserver(self, selector: #selector(frameChanged(_:)), name: NSView.frameDidChangeNotification, object: textView)
            return scrollView
        }

        func update(from parent: NativeEditorView) {
            self.parent = parent
            let next = NativeEditorTheme(vars: parent.themeVars)
            if next != theme, let textView {
                if next.fontSize != theme.fontSize || next.lineHeight != theme.lineHeight {
                    // TextKit preserves a pixel offset while restyling reflows
                    // long paragraphs, which changes the line the user was reading.
                    scheduleReflowRestore(of: parent.controller.viewport)
                }
                theme = next
                gutter.theme = next
                applyTheme(to: textView)
                restyleAll(textView)
                highlighter?.theme = next
                highlighter?.highlightNow()
                textView.multiRefreshCarets()
            }
            if parent.showsLineNumbers != gutter.isVisible, let textView {
                gutter.isVisible = parent.showsLineNumbers
                applyGutterInsets(to: textView)
            }
            guard let textView,
                  !parent.text.utf16.elementsEqual(lastEditorText.utf16),
                  !hasPendingNativeUndoExternalBinding,
                  !isBindingSyncPending, !isApplyingRemoteEdit else { return }
            if ScratchSession.shared.isStaleSaveEcho(parent.text, in: textView.window) {
                isBindingSyncPending = true
                DispatchQueue.main.async { [weak self] in
                    guard let self, let textView = self.textView,
                          !self.hasPendingNativeUndoExternalBinding else { return }
                    self.isBindingSyncPending = false
                    let current = textView.string
                    self.lastEditorText = current
                    if !self.parent.text.utf16.elementsEqual(current.utf16) {
                        self.parent.text = current
                        ScratchSession.shared.noteCommittedEdit(in: textView.window, text: current)
                    }
                }
                return
            }
            replaceAll(with: parent.text, in: textView)
        }

        func tearDown() {
            cancelReflowRestore()
            debounceTask?.cancel()
            highlighter?.cancel()
            highlighter = nil
            // The find bar's finder outlives the text view unless the bar is
            // hidden and find support is turned off first. Find stays enabled
            // for the view's life.
            releaseFindSupport()
            NotificationCenter.default.removeObserver(self)
            textView?.delegate = nil
            textView?.editorCoordinator = nil
        }

        /// Hide the find bar and turn find support off so the text view's
        /// finder and its indicator are released with the view.
        private func releaseFindSupport() {
            guard let textView else { return }
            let hide = NSMenuItem()
            hide.tag = Int(NSTextFinder.Action.hideFindInterface.rawValue)
            textView.performFindPanelAction(hide)
            textView.isIncrementalSearchingEnabled = false
            textView.usesFindBar = false
            let scrollView = textView.enclosingScrollView
            scrollView?.isFindBarVisible = false
            scrollView?.findBarView = nil
        }

        func highlightNow() {
            highlighter?.highlightNow()
        }

        /// The theme's plain-text attributes, for text the editor inserts itself.
        var baseAttributes: [NSAttributedString.Key: Any] { theme.baseAttributes }

        /// An outside change (Scratch restore, a reload): one undoable edit.
        private func replaceAll(with text: String, in textView: NativeEditorTextView) {
            // A reload must never restore an anchor from its old viewport.
            cancelReflowRestore()
            // Identical reloads are not edits: preserve undo, selection affinity,
            // and the reader's viewport, including an off-screen primary.
            guard !textView.string.utf16.elementsEqual(text.utf16) else {
                lastEditorText = text
                return
            }
            isApplyingRemoteEdit = true
            defer { isApplyingRemoteEdit = false }
            let oldText = textView.string
            let primary = textView.validatedBacktickLogicalPrimary()
            var before = textView.multiSelectionSnapshot
            // Give each exact Source its own declaration. The changed Source
            // uses primary-plus-extras; its exact inverse may restore the old
            // native plural representation without reviving occurrence ownership.
            before.logicalPrimaryAfterTextEdit = primary
            before.textEditSource = primary == nil ? nil : oldText
            let attributes = theme.baseAttributes
            let after = before.mapped(to: text, primary: primary)
            let origin = textView.enclosingScrollView?.contentView.bounds.origin
            guard performReplacement(with: text, attributes: attributes, snapshot: after, in: textView) else { return }
            restoreViewport(origin, in: textView)
            // Neither snapshot is guessed from the other side's text: undo and
            // redo restore their exact complete selection structures.
            registerExternalReplacementUndo(
                oldText: oldText, oldSelection: before, oldOrigin: origin,
                newText: text, newSelection: after, in: textView
            )
        }

        private func registerExternalReplacementUndo(
            oldText: String,
            oldSelection: NativeEditorTextView.MultiSelectionSnapshot,
            oldOrigin: NSPoint?,
            newText: String,
            newSelection: NativeEditorTextView.MultiSelectionSnapshot,
            in textView: NativeEditorTextView
        ) {
            let currentOrigin = textView.enclosingScrollView?.contentView.bounds.origin
            let undoManager = textView.undoManager
            let ownsGroup = undoManager?.groupingLevel == 0
            if ownsGroup { undoManager?.beginUndoGrouping() }
            defer { if ownsGroup { undoManager?.endUndoGrouping() } }
            textView.undoManager?.registerUndo(withTarget: textView) { [weak self] textView in
                guard let self else { return }
                let atNewEndpoint = textView.string.utf16.elementsEqual(newText.utf16)
                let atOldEndpoint = textView.string.utf16.elementsEqual(oldText.utf16)
                // Canonical equality cannot choose an edit direction. Refuse
                // ambiguous endpoints rather than overwriting unrelated Source.
                guard atNewEndpoint != atOldEndpoint else { return }
                let fromNewText = atNewEndpoint
                guard self.performReplacement(
                    with: fromNewText ? oldText : newText,
                    attributes: self.theme.baseAttributes,
                    snapshot: fromNewText ? oldSelection : newSelection,
                    in: textView
                ) else { return }
                self.restoreViewport(fromNewText ? oldOrigin : currentOrigin, in: textView)
                // Reversing an inverse edit registers the other direction again.
                self.registerExternalReplacementUndo(
                    oldText: oldText, oldSelection: oldSelection, oldOrigin: oldOrigin,
                    newText: newText, newSelection: newSelection, in: textView
                )
            }
        }

        private func performReplacement(
            with text: String,
            attributes: [NSAttributedString.Key: Any],
            snapshot: NativeEditorTextView.MultiSelectionSnapshot,
            in textView: NativeEditorTextView
        ) -> Bool {
            isApplyingRemoteEdit = true
            defer { isApplyingRemoteEdit = false }
            textView.multiBreakTyping()
            let whole = NSRange(location: 0, length: (textView.string as NSString).length)
            textView.breakUndoCoalescing()
            let allowsUndo = textView.allowsUndo
            textView.allowsUndo = false
            multiSuppressAppKitUndo = true
            defer {
                multiSuppressAppKitUndo = false
                textView.allowsUndo = allowsUndo
                textView.breakUndoCoalescing()
            }
            guard textView.shouldChangeText(in: whole, replacementString: text) else { return false }
#if DEBUG
            guard acceptsExternalReplacement else { return false }
#endif
            // Capture the logical session before the Source changes, while
            // its term and last-added cursor refer to the current text.
            let restartSeed = textView.occurrenceSeedForExternalReplacement
            textView.textStorage?.replaceCharacters(in: whole, with: NSAttributedString(string: text, attributes: attributes))
            textView.didChangeText()
            // Centralize both the initial acceptance and explicit undo/redo:
            // the model must never remain at the opposite undo state while the
            // delegate suppresses the local-edit feedback path.
#if DEBUG
            nativeEditorTrace("REPLACEMENT phase:before-save modelSource:\(parent.text.debugDescription) nativeSource:\(textView.string.debugDescription) snapshot:\(snapshot.selections) primary:\(textView.selectedRange()) term:\(textView.occurrenceTerm ?? "nil") added:\(textView.occurrenceAdded) group:\(textView.undoManager?.groupingLevel ?? -1)")
#endif
            completeAcceptedReplacement(
                of: textView, snapshot: snapshot,
                occurrenceRestartSeed: restartSeed
            )
            return true
        }

        private func completeAcceptedReplacement(
            of textView: NativeEditorTextView,
            snapshot: NativeEditorTextView.MultiSelectionSnapshot,
            occurrenceRestartSeed: NativeEditorTextView.OccurrenceRestartSeed?
        ) {
#if DEBUG
            nativeEditorTrace("REPLACEMENT phase:begin currentSource:\(textView.string.debugDescription) modelSource:\(parent.text.debugDescription) snapshot:\(snapshot.selections) group:\(textView.undoManager?.groupingLevel ?? -1)")
#endif
            parent.text = textView.string
            lastEditorText = textView.string
            // Reflow belongs to the document version before either the initial
            // external edit or its undo/redo. Never apply that stale viewport.
            cancelReflowRestore()
            textView.multiRestoreAfterExternalReplacement(snapshot)
            // Snapshot restoration has already installed any valid Source-bound
            // selection declaration. Clear only the old occurrence session;
            // the pending seed is search state, not selection authority.
            textView.occurrenceSessionEndedByExternalReplacement(seed: occurrenceRestartSeed)
#if DEBUG
            nativeEditorTrace("REPLACEMENT phase:end currentSource:\(textView.string.debugDescription) modelSource:\(parent.text.debugDescription) range:\(textView.selectedRange()) term:\(textView.occurrenceTerm ?? "nil") added:\(textView.occurrenceAdded)")
#endif
            linesDidChange()
            highlighter?.highlightNow()
        }

        /// Keep the reader at the same document position, clamped by AppKit when
        /// the replacement shortens the content. Do not reveal an off-screen caret.
        private func restoreViewport(_ origin: NSPoint?, in textView: NativeEditorTextView) {
            guard let origin, let scrollView = textView.enclosingScrollView, let container = textView.textContainer else { return }
            textView.layoutManager?.ensureLayout(for: container)
            let proposed = NSRect(origin: origin, size: scrollView.contentView.bounds.size)
            scrollView.contentView.setBoundsOrigin(scrollView.contentView.constrainBoundsRect(proposed).origin)
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }

        private func applyTheme(to textView: NSTextView) {
            textView.font = theme.font
            textView.textColor = theme.foreground
            textView.insertionPointColor = theme.cursor
            textView.selectedTextAttributes = [.backgroundColor: theme.selection]
            textView.defaultParagraphStyle = theme.paragraphStyle
            textView.typingAttributes = theme.baseAttributes
            applyGutterInsets(to: textView)
            // NSTextView draws `placeholderAttributedString` while it is empty.
            guard textView.responds(to: NSSelectorFromString("setPlaceholderAttributedString:")) else { return }
            textView.setValue(
                NSAttributedString(string: NativeEditorView.placeholder, attributes: [
                    .font: theme.font,
                    .foregroundColor: theme.muted,
                    .paragraphStyle: theme.paragraphStyle,
                    .baselineOffset: theme.baselineOffset,
                ]),
                forKey: "placeholderAttributedString"
            )
        }

        /// Zoom or a theme change: font and line height for every run, colors after.
        /// Attribute-only, straight on the storage, so no undo step.
        private func restyleAll(_ textView: NSTextView) {
            guard let storage = textView.textStorage, storage.length > 0 else { return }
            storage.beginEditing()
            storage.addAttributes(theme.baseAttributes, range: NSRange(location: 0, length: storage.length))
            storage.endEditing()
        }

        // MARK: NSTextViewDelegate

        func undoManager(for view: NSTextView) -> UndoManager? {
            multiSuppressAppKitUndo ? nil : undoManager
        }

        /// Pushes a local edit into the document binding immediately. Quit cannot
        /// wait out the debounce, or the last keystrokes never reach the file.
        /// A binding that moved without a pending edit is an external reload the
        /// text view has not drawn yet; copying the view back would drop it.
        @discardableResult
        func flushPendingEdit() -> String? {
            let hadPending = isBindingSyncPending
            debounceTask?.cancel()
            isBindingSyncPending = false
            guard hadPending, let textView else { return nil }
            let newText = textView.string
            lastEditorText = newText
            // An undo that lands before the debounce leaves the binding as it was.
            // Marking that schedules an autosave of a file that did not change.
            if !parent.text.utf16.elementsEqual(newText.utf16) {
                parent.text = newText
                ScratchSession.shared.noteCommittedEdit(in: textView.window, text: newText)
            }
            // A SwiftUI binding may not deliver this write to an existing ContentView
            // value until the next update. A copy started now uses the committed Source.
            return newText
        }

        /// The document binding changed from outside the text view (a reload).
        func replaceBindingFromOutside(_ text: String) {
            parent.text = text
        }

#if DEBUG
        func markBindingStaleForTesting() {
            lastEditorText = "\u{0}"
        }

        /// A file write is not permission to bypass AppKit's change veto.
        /// Tests install a refusal here without replacing the real delegate.
        var acceptsExternalReplacement = true
        private(set) var nativeLiteralDelegateCallCount = 0
        private var debugTextProposalBatchDepth = 0
        private(set) var debugTextProposalHistory: [[DebugTextProposal]] = []
        struct DebugTextProposal: Equatable {
            let range: NSRange
            let replacement: String
        }
        func debugBeginTextProposalBatch() {
            if debugTextProposalBatchDepth == 0 { debugTextProposalHistory.append([]) }
            debugTextProposalBatchDepth += 1
        }
        func debugEndTextProposalBatch() {
            debugTextProposalBatchDepth -= 1
            if debugTextProposalBatchDepth == 0, debugTextProposalHistory.last?.isEmpty == true {
                debugTextProposalHistory.removeLast()
            }
        }
        var acceptsNativeBacktickForTesting = true

        /// The editor already owns this delegate; test-only refusal and counting
        /// makes the native input's one should-change decision directly observable.
        func textView(
            _ textView: NSTextView,
            shouldChangeTextIn affectedCharRange: NSRange,
            replacementString: String?
        ) -> Bool {
            // Record at the same real observation point that admits the edit:
            // one batch per actual delegate proposal, with its exact range and
            // replacement, rather than an inferred native or tick counter.
            let proposal = DebugTextProposal(
                range: affectedCharRange, replacement: replacementString ?? ""
            )
            if debugTextProposalBatchDepth > 0 {
                debugTextProposalHistory[debugTextProposalHistory.count - 1].append(proposal)
            } else {
                // Other real delegate calls remain observable as their own batches.
                debugTextProposalHistory.append([proposal])
            }
            if replacementString == "`" {
                nativeLiteralDelegateCallCount += 1
                return acceptsNativeBacktickForTesting
            }
            return true
        }
#endif

        func textDidChange(_ notification: Notification) {
            guard let textView, !isApplyingRemoteEdit else { return }
            recordLocalChange(in: textView)
        }

        private func recordLocalChange(in textView: NativeEditorTextView) {
            // A text edit invalidates the occurrence session's term and ranges.
            textView.occurrenceSessionEndedByExternalSelection()
            textView.splitSelectionDidMove()
            linesDidChange()
            refreshCurrentLine()
            if !textView.multiExtras.isEmpty {
                textView.setNeedsDisplay(textView.visibleRect)
                textView.multiRefreshCarets()
            }
            highlighter?.textDidChange()
            let newText = textView.string
            lastEditorText = newText
            #if DEBUG
            parent.controller.debugTextObserver?(newText)
            #endif
            debounceTask?.cancel()
            isBindingSyncPending = true
            debounceTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: NativeEditorView.editDebounceNanoseconds)
                guard !Task.isCancelled, let self else { return }
                self.isBindingSyncPending = false
                guard let textView = self.textView else { return }
                // Read the view, not the text captured when this edit started. An
                // undo before the debounce leaves that capture stale and the
                // binding already holding the restored text.
                let current = textView.string
                self.lastEditorText = current
                guard !self.parent.text.utf16.elementsEqual(current.utf16) else { return }
                self.parent.text = current
                ScratchSession.shared.noteCommittedEdit(in: textView.window, text: current)
            }
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let textView, !textView.multiApplying else { return }
            textView.splitSelectionDidMove()
            // Moving the caret can scroll on purpose; don't undo it when a
            // pending reflow finishes.
            cancelReflowRestore()
            refreshCurrentLine()
            textView.multiRefreshCarets()
            let count = textView.multiSelections.count
            if parent.controller.selectionCount != count { parent.controller.selectionCount = count }
            let ranges = textView.selectedRanges.map(\.rangeValue)
            let main = ranges.first ?? NSRange(location: 0, length: 0)
            parent.controller.cursorUTF16 = main.location
            let hasSelection = ranges.contains { $0.length > 0 }
            if parent.hasEditorSelection != hasSelection {
                parent.hasEditorSelection = hasSelection
            }
            let markdown = textView.string
            if ranges.count == 1, main.length > 0,
               let range = UTF16Selection.range(in: markdown, from: main.location, to: NSMaxRange(main)) {
                parent.selection = range
            } else if parent.selection != nil {
                parent.selection = nil
            }
        }

        @objc private func undoStateChanged(_ notification: Notification) {
            // Reconcile a real history edit whose delegate notification is late
            // or absent. Exact bytes leave a normalization-only reload alone.
            // This records no edit and adds no Undo/Redo registration.
            guard let textView else { return }
            if hasPendingNativeUndoExternalBinding {
                if pendingExternalBindingText == nil {
                    pendingExternalBindingText = parent.text
                }
                // The editor (not the historical lastEditorText snapshot) is
                // the authoritative native after-edit value at this boundary.
                commitPendingNativeUndoText(in: textView)
                return
            }
            if notification.name == .NSUndoManagerDidUndoChange || notification.name == .NSUndoManagerDidRedoChange,
               !isApplyingRemoteEdit, !isBindingSyncPending,
               parent.text.utf16.elementsEqual(lastEditorText.utf16),
               !textView.string.utf16.elementsEqual(lastEditorText.utf16) {
                recordLocalChange(in: textView)
            }
            if hasPendingNativeUndoExternalBinding {
                scheduleFlushPendingNativeUndoExternalBinding()
                return
            }
            // AppKit posts these mid-group; read the state once the edit is done.
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.hasPendingNativeUndoExternalBinding else { return }
                if self.parent.canRedo != self.undoManager.canRedo { self.parent.canRedo = self.undoManager.canRedo }
            }
        }

        /// Finish the actual pending binding update before allowing another one.
        /// A native Undo/Redo is an after-edit notification: reading the view at
        /// this checkpoint must never publish a pre-Undo snapshot.
        private func commitPendingNativeUndoText(in textView: NativeEditorTextView) {
            isBindingSyncPending = false
            debounceTask?.cancel()
            pendingExternalBindingTask?.cancel()
            let current = textView.string
            lastEditorText = current
            if !parent.text.utf16.elementsEqual(current.utf16) {
                parent.text = current
                ScratchSession.shared.noteCommittedEdit(in: textView.window, text: current)
            }
            if parent.canUndo != undoManager.canUndo { parent.canUndo = undoManager.canUndo }
            if parent.canRedo != undoManager.canRedo { parent.canRedo = undoManager.canRedo }
        }

        private func scheduleFlushPendingNativeUndoExternalBinding() {
            guard pendingExternalBindingTask == nil else { return }
            pendingExternalBindingTask = Task { @MainActor [weak self] in
                await Task.yield()
                self?.flushPendingNativeUndoExternalBinding()
            }
        }

        private func flushPendingNativeUndoExternalBinding() {
            guard let pendingText = pendingExternalBindingText,
                  parent.text.utf16.elementsEqual(pendingText.utf16) else { return }
            pendingExternalBindingText = nil
            pendingExternalBindingTask = nil
            if parent.canUndo != undoManager.canUndo { parent.canUndo = undoManager.canUndo }
            if parent.canRedo != undoManager.canRedo { parent.canRedo = undoManager.canRedo }
        }

        // MARK: Line numbers (#76)

        /// Everything left of the text, 0 with the gutter hidden.
        var gutterWidth: CGFloat { gutter.width }

        /// Logical lines of `text`, cached until the next edit.
        func lineNumbering(of text: String) -> LineNumbering {
            if let lines { return lines }
            let computed = LineNumbering(text)
            lines = computed
            return computed
        }

        /// After an edit: the numbers below it may change, and the gutter widens
        /// only when the line count gains a digit.
        private func linesDidChange() {
            lines = nil
            guard let textView else { return }
            let digits = LineNumbering.digits(forLineCount: lineNumbering(of: textView.string).count)
            if digits != gutter.digits {
                gutter.digits = digits
                applyGutterInsets(to: textView)
            } else {
                invalidateGutter()
            }
        }

        private func applyGutterInsets(to textView: NSTextView) {
            textView.textContainerInset = NSSize(width: gutter.containerInsetWidth, height: theme.insets.top)
            textView.needsDisplay = true
        }

        @objc private func frameChanged(_ notification: Notification) {
            if let textView {
                let width = textView.bounds.width
                if lastTextWidth == nil {
                    lastTextWidth = width
                } else if abs(width - (lastTextWidth ?? width)) > 0.5 {
                    // TextKit keeps the old pixel offset when wrapping changes. Keep
                    // the source line instead: it is the reader's actual position,
                    // and the Preview's Scroll Sync depends on it (ADR-0006).
                    scheduleReflowRestore(of: parent.controller.viewport)
                    lastTextWidth = width
                }
            }
            invalidateGutter()
            refreshCurrentLine()
            textView?.multiRefreshCarets()
        }

        private func scheduleReflowRestore(of anchor: EditorViewport) {
            if reflowAnchor == nil { reflowAnchor = anchor }
            reflowRestoreTask?.cancel()
            reflowRestoreTask = Task { @MainActor [weak self] in
                // One resize can emit several intermediate widths. Hold the
                // original source-line anchor until TextKit settles.
                try? await Task.sleep(for: .milliseconds(32))
                guard !Task.isCancelled else { return }
                self?.restoreViewportAfterWidthChange()
            }
        }

        private func restoreViewportAfterWidthChange() {
            guard let anchor = reflowAnchor else { return }
            reflowAnchor = nil
            reflowRestoreTask = nil
            lastTextWidth = textView?.bounds.width
            isApplyingReflowRestore = true
            defer { isApplyingReflowRestore = false }
            scroll(to: anchor)
            reportViewport()
        }

        private func cancelReflowRestore() {
            reflowRestoreTask?.cancel()
            reflowRestoreTask = nil
            reflowAnchor = nil
        }

        @objc private func windowKeyChanged(_ notification: Notification) {
            guard let window = notification.object as? NSWindow, window === textView?.window else { return }
            refreshCurrentLine()
            textView?.multiRefreshCarets()
        }

        func textViewWritingToolsWillBegin(_ textView: NSTextView) {
            (textView as? NativeEditorTextView)?.multiCollapse()
            DispatchQueue.main.async { [weak self] in self?.refreshCurrentLine() }
        }

        func textViewWritingToolsDidEnd(_ textView: NSTextView) {
            DispatchQueue.main.async { [weak self] in self?.refreshCurrentLine() }
        }

        // MARK: Scroll sync (ADR-0006)

        @objc private func boundsChanged(_ notification: Notification) {
            invalidateGutter()
            // A wheel/trackpad, scroller, keyboard or accessibility scroll must
            // beat a pending resize anchor. Only the anchor's own programmatic
            // scroll is exempt, so TextKit's restoration still completes.
            if reflowAnchor != nil && !isApplyingReflowRestore { cancelReflowRestore() }
            // At most one report per pass of the run loop: scroll events arrive
            // once per frame, so this matches `reportViewport` in editor.js
            // (requestAnimationFrame) without a display link to manage.
            guard !viewportScheduled else { return }
            viewportScheduled = true
            DispatchQueue.main.async { [weak self] in self?.reportViewport() }
        }

        private func reportViewport() {
            viewportScheduled = false
            guard let viewport = currentViewport(), viewport != parent.controller.viewport else { return }
            parent.controller.viewport = viewport
        }

        /// The first visible line and how far into it the top edge is, from the
        /// first layout fragment under the top of the visible rect.
        func currentViewport() -> EditorViewport? {
            guard let textView,
                  let layoutManager = textView.textLayoutManager,
                  let contentManager = layoutManager.textContentManager
            else { return nil }
            let length = (textView.string as NSString).length
            guard length > 0 else { return EditorViewport(topLine: 1, fraction: 0) }
            let y = max(0, textView.visibleRect.minY - textView.textContainerOrigin.y)
            guard let fragment = layoutManager.textLayoutFragment(for: CGPoint(x: 0, y: y)) else { return nil }
            let offset = contentManager.offset(from: layoutManager.documentRange.location, to: fragment.rangeInElement.location)
            let frame = fragment.layoutFragmentFrame
            let fraction = min(1, max(0, (y - frame.minY) / max(1, frame.height)))
            return EditorViewport(topLine: lineNumbering(of: textView.string).line(atUTF16: offset), fraction: fraction)
        }

        /// Scrolls so `line` (1-based) is at the top. Tests and the debug soak use it.
        func scrollToLine(_ line: Int) {
            // A deliberate jump supersedes any pending layout restoration.
            cancelReflowRestore()
            scroll(to: EditorViewport(topLine: line, fraction: 0))
        }

        private func scroll(to viewport: EditorViewport) {
            guard let textView,
                  let layoutManager = textView.textLayoutManager,
                  let contentManager = layoutManager.textContentManager
            else { return }
            let offset = lineNumbering(of: textView.string).start(ofLine: viewport.topLine)
            guard let location = contentManager.location(layoutManager.documentRange.location, offsetBy: offset)
            else { return }
            // A viewport-sized range stops short of an offscreen line after
            // reflow, leaving a stale, zero-height fragment at the last layout
            // boundary. Materialize the document before mapping its line to y.
            layoutManager.ensureLayout(for: layoutManager.documentRange)
            textView.sizeToFit()
            guard let fragment = layoutManager.textLayoutFragment(for: location) else { return }
            let frame = fragment.layoutFragmentFrame
            let target = NSPoint(
                x: 0,
                y: frame.minY + frame.height * viewport.fraction + textView.textContainerOrigin.y
            )
            textView.scroll(target)
        }
    }
}
#endif
