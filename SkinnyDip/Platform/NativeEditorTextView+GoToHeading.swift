#if os(macOS)
import AppKit
import MarkdownCore

extension NativeEditorTextView {
    /// A selection-only navigation, deliberately not an Editing Command.
    func goToHeading(_ heading: DocumentOutline.Heading) {
        let offset = DocumentOutline.normalizedCaret(in: string, utf16Offset: heading.utf16Offset)
        editorCoordinator?.flushPendingEdit()
        multiCollapse()
        headingPicker?.dismiss()
        headingPicker = nil
        window?.makeFirstResponder(self)
        setSelectedRange(NSRange(location: offset, length: 0))
        // This is an Editor scroll, not a Preview scroll. Preview Scroll Sync
        // observes the same Editor viewport when (and only when) it is enabled.
        scrollRangeToVisible(NSRange(location: offset, length: 0))
        updateInsertionPointStateAndRestartTimer(true)
    }

    @objc func presentHeadingPicker(_ sender: Any?) {
        if let headingPicker {
            headingPicker.dismiss()
            return
        }
        // No silent no-op: the popover explicitly reports an unheaded document.
        let picker = GoToHeadingViewController(
            outline: DocumentOutline(markdown: string),
            viewportTopLine: editorCoordinator?.currentViewport()?.topLine ?? 1,
            minimumWidth: min(480, max(300, bounds.width * 0.65)),
            onChoose: { [weak self] in self?.goToHeading($0) }
        )
        picker.onDismiss = { [weak self] in
            guard let self else { return }
            self.headingPicker = nil
            self.window?.makeFirstResponder(self)
        }
        headingPicker = picker
        let screenRect = firstRect(forCharacterRange: selectedRange(), actualRange: nil)
        let anchor = window.map { convert($0.convertFromScreen(screenRect), from: nil) } ?? bounds
        picker.present(relativeTo: anchor, of: self)
    }

    @objc func headingPickerSearch(_ sender: Any?) {
        guard let field = sender as? NSSearchField, field === headingPicker?.searchField else { return }
        headingPicker?.filter(nil)
    }

    @objc func headingPickerDown(_ sender: Any?) { _ = headingPicker?.keyDown("down") }
    @objc func headingPickerUp(_ sender: Any?) { _ = headingPicker?.keyDown("up") }
    @objc func headingPickerAccept(_ sender: Any?) { _ = headingPicker?.keyDown("return") }
    @objc func headingPickerCancel(_ sender: Any?) { _ = headingPicker?.keyDown("escape") }
}

/// A native, per-document heading popover. The Editor owns navigation on dismissal.
@MainActor final class GoToHeadingViewController: NSViewController, NSPopoverDelegate, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    private(set) var state: HeadingPickerState
    private(set) var searchField = NSSearchField()
    private(set) var tableView = NSTableView()
    private(set) var emptyLabel = NSTextField(labelWithString: "No headings in this document")
    var onDismiss: (() -> Void)?
    private let minimumWidth: CGFloat
    private let onChoose: (DocumentOutline.Heading) -> Void
    private var popover: NSPopover?

    init(outline: DocumentOutline, viewportTopLine: Int, minimumWidth: CGFloat = 300, onChoose: @escaping (DocumentOutline.Heading) -> Void) {
        state = HeadingPickerState(outline: outline, viewportTopLine: viewportTopLine)
        self.minimumWidth = minimumWidth
        self.onChoose = onChoose
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func loadView() {
        let content = NSView(frame: NSRect(x: 0, y: 0, width: minimumWidth, height: 320))
        searchField.placeholderString = "Go to Heading"
        searchField.sendsSearchStringImmediately = true
        searchField.target = self
        searchField.action = #selector(filter(_:))
        searchField.delegate = self
        searchField.setAccessibilityLabel("Filter document headings")
        searchField.setAccessibilityHelp("Type to filter. Up and Down select headings. Return navigates to the Markdown source. Escape returns to the Editor without changing it.")
        searchField.translatesAutoresizingMaskIntoConstraints = false
        let scroll = NSScrollView()
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("heading"))
        column.width = minimumWidth - 4
        tableView.addTableColumn(column)
        tableView.style = .fullWidth
        tableView.headerView = nil
        tableView.rowHeight = 48
        tableView.intercellSpacing = NSSize(width: 0, height: 1)
        tableView.target = self
        tableView.doubleAction = #selector(chooseSelected)
        tableView.dataSource = self
        tableView.delegate = self
        tableView.setAccessibilityLabel("Document headings")
        tableView.setAccessibilityHelp("Choose a heading and press Return. Escape returns to the Editor without changing the Markdown.")
        scroll.documentView = tableView
        emptyLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.alignment = .center
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(searchField)
        content.addSubview(scroll)
        content.addSubview(emptyLabel)
        NSLayoutConstraint.activate([
            searchField.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            searchField.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            searchField.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 4),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -4),
            scroll.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 8),
            scroll.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -8),
            emptyLabel.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
        ])
        view = content
        reload()
    }

    func present(relativeTo rect: NSRect, of view: NSView) {
        loadViewIfNeeded()
        let popover = NSPopover()
        popover.contentViewController = self
        popover.contentSize = NSSize(width: minimumWidth, height: 320)
        popover.behavior = .semitransient
        popover.delegate = self
        popover.show(relativeTo: rect, of: view, preferredEdge: .maxY)
        self.popover = popover
        view.window?.makeFirstResponder(searchField)
    }

    func popoverDidClose(_ notification: Notification) {
        popover = nil
        onDismiss?()
    }

    func dismiss() {
        guard popover != nil else { return }
        popover?.close()
        popover = nil
        onDismiss?()
    }

    @objc func filter(_ sender: Any?) {
        loadViewIfNeeded()
        state.updateQuery(searchField.stringValue)
        reload()
    }

    var rows: [NSTableCellView] {
        guard !state.filteredHeadings.isEmpty else { return [] }
        if let visible = tableView.enclosingScrollView {
            let first = max(0, tableView.row(at: visible.contentView.bounds.origin))
            let last = min(numberOfRows(in: tableView) - 1, tableView.row(at: NSPoint(x: 0, y: NSMaxY(visible.contentView.bounds))))
            if last >= first { return (first...last).compactMap { tableView.view(atColumn: 0, row: $0, makeIfNecessary: true) as? NSTableCellView } }
        }
        // Non-window unit harnesses have no visible clip-view rectangle. Fetch
        // the same cells the table will render without inventing a second model.
        return (0..<tableView.numberOfRows).compactMap {
            tableView(self.tableView, viewFor: nil, row: $0) as? NSTableCellView
        }
    }

    private func reload() {
        tableView.reloadData()
        if let id = state.selectedID,
           let selected = state.filteredHeadings.firstIndex(where: { $0.id == id }) {
            tableView.selectRowIndexes(IndexSet(integer: selected), byExtendingSelection: false)
            tableView.scrollRowToVisible(selected)
        } else {
            tableView.selectRowIndexes(IndexSet(), byExtendingSelection: false)
        }
        emptyLabel.stringValue = state.outline.headings.isEmpty ? "No headings in this document" : "No matching headings"
        emptyLabel.isHidden = !state.filteredHeadings.isEmpty
        tableView.isHidden = state.filteredHeadings.isEmpty
        tableView.layoutSubtreeIfNeeded()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { state.filteredHeadings.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let heading = state.filteredHeadings[row]
        let duplicate = state.outline.headings.filter { $0.title == heading.title }.count > 1
        let cell = NSTableCellView()
        let title = NSTextField(labelWithString: heading.title)
        title.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
        title.lineBreakMode = .byTruncatingTail
        let context = duplicate ? "\(heading.level == 1 ? "Top level" : heading.path)  ·  Line \(heading.sourceLine)" : "Level \(heading.level)"
        let breadcrumb = NSTextField(labelWithString: context)
        breadcrumb.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        breadcrumb.textColor = .secondaryLabelColor
        breadcrumb.lineBreakMode = .byTruncatingMiddle
        title.translatesAutoresizingMaskIntoConstraints = false
        breadcrumb.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(title)
        cell.addSubview(breadcrumb)
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 10),
            title.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -10),
            title.topAnchor.constraint(equalTo: cell.topAnchor, constant: 6),
            breadcrumb.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            breadcrumb.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -10),
            breadcrumb.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 2),
        ])
        // Every row is unique to VoiceOver, even when several titles are equal.
        cell.setAccessibilityElement(false)
        cell.setAccessibilityLabel(Self.accessibilityLabel(for: heading))
        return cell
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        guard let heading = state.filteredHeadings[safe: row] else { return nil }
        let rowView = tableView.makeView(withIdentifier: NSUserInterfaceItemIdentifier("HeadingRow"), owner: self) as? NSTableRowView ?? NSTableRowView()
        rowView.identifier = NSUserInterfaceItemIdentifier("HeadingRow")
        rowView.setAccessibilityElement(true)
        rowView.setAccessibilityRole(.row)
        rowView.setAccessibilityLabel(Self.accessibilityLabel(for: heading))
        return rowView
    }

    private static func accessibilityLabel(for heading: DocumentOutline.Heading) -> String {
        "\(heading.title), level \(heading.level), \(heading.path), line \(heading.sourceLine)"
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard tableView.selectedRow >= 0,
              let heading = state.filteredHeadings[safe: tableView.selectedRow] else { return }
        state.selectHeading(id: heading.id)
        tableView.scrollRowToVisible(tableView.selectedRow)
    }

    @objc func chooseSelected() { _ = keyDown("return") }

    /// Text-field command keys arrive through the field editor's delegate.
    @discardableResult func keyDown(_ key: String) -> Bool {
        loadViewIfNeeded()
        switch key {
        case "up": state.moveSelection(by: -1)
        case "down": state.moveSelection(by: 1)
        case "return":
            guard let heading = state.selectedHeading else { return true }
            onChoose(heading)
            return true
        case "escape": dismiss(); return true
        default: return false
        }
        reload()
        return true
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSStandardKeyBindingResponding.moveUp(_:)): return keyDown("up")
        case #selector(NSStandardKeyBindingResponding.moveDown(_:)): return keyDown("down")
        case #selector(NSStandardKeyBindingResponding.insertNewline(_:)): return keyDown("return")
        case #selector(NSStandardKeyBindingResponding.cancelOperation(_:)): return keyDown("escape")
        default: return false
        }
    }
}

private extension Array {
    subscript(safe index: Index) -> Element? { indices.contains(index) ? self[index] : nil }
}
#endif
