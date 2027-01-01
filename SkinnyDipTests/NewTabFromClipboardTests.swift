#if os(macOS) && DEBUG
import AppKit
import MarkdownCore
import Testing
@testable import SkinnyDip

/// File ▸ New Tab from Clipboard: the same conversion as Paste as Markdown,
/// never an edit to the current document or a second clipboard-write policy.
@MainActor
@Suite(.serialized)
struct NewTabFromClipboardTests {
    @Test func skinnyMarkdownBecomesAnOrdinaryScratchDocumentWithoutAnUndoSource() throws {
        let pasteboard = privatePasteboard()
        defer { pasteboard.clearContents(); pasteboard.releaseGlobally() }
        let source = "# Existing\r\n\r\n*literal Markdown*\r\n"
        try set(pasteboard, flavors: [.skinnyDipMarkdown: Data(source.utf8)])
        let before = snapshot(pasteboard)
        var opened: [(window: NSWindow?, index: Int?)] = []

        #expect(NewTabFromClipboardCommand.canPaste(pasteboard: pasteboard))
        #expect(ScratchSession.shared.newTabFromClipboard(
            contents: pasteboard.pasteContents, in: nil,
            openDocument: { opened.append(($0, $1)) }
        ))
        let document = ScratchSession.shared.makeNewDocument()

        #expect(document.source == "# Existing\n\n*literal Markdown*\n")
        #expect(document.pinnedTitle == nil)
        #expect(DocumentTitle.suggested(from: document.source) == "Existing")
        #expect(document.scratchID != nil)
        #expect(opened.count == 1)
        #expect(opened[0].window == nil)
        #expect(opened[0].index == nil)
        #expect(snapshot(pasteboard) == before)
    }

    @Test func externalHTMLUsesTheExistingMarkdownConversion() throws {
        let pasteboard = privatePasteboard()
        defer { pasteboard.clearContents(); pasteboard.releaseGlobally() }
        try set(pasteboard, flavors: [.html: Data("<h2>Weekly</h2><ul><li>Ready <strong>now</strong></li></ul>".utf8)])
        let before = snapshot(pasteboard)
        var openings = 0

        #expect(ScratchSession.shared.newTabFromClipboard(
            contents: pasteboard.pasteContents, in: nil,
            openDocument: { _, _ in openings += 1 }
        ))
        let document = ScratchSession.shared.makeNewDocument()

        #expect(document.source == "## Weekly\n\n- Ready **now**")
        #expect(openings == 1)
        #expect(snapshot(pasteboard) == before)
    }

    @Test func styledPlainTextAndRTFUseExistingFallbacksAndNormalizeNewlines() throws {
        for html in ["<div style=\"white-space: pre-wrap;\"># *unchanged*\r\nSecond</div>"] {
            let pasteboard = privatePasteboard()
            defer { pasteboard.clearContents(); pasteboard.releaseGlobally() }
            try set(pasteboard, flavors: [
                .html: Data(html.utf8),
                .string: Data("# *unchanged*\r\nSecond".utf8),
            ])
            let before = snapshot(pasteboard)
            #expect(ScratchSession.shared.newTabFromClipboard(contents: pasteboard.pasteContents, in: nil, openDocument: { _, _ in }))
            #expect(ScratchSession.shared.makeNewDocument().source == "# *unchanged*\nSecond")
            #expect(snapshot(pasteboard) == before)
        }

        let rtf = try #require(NSAttributedString(string: "Rich\rText").rtf(from: NSRange(location: 0, length: NSAttributedString(string: "Rich\rText").length), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]))
        let pasteboard = privatePasteboard()
        defer { pasteboard.clearContents(); pasteboard.releaseGlobally() }
        try set(pasteboard, flavors: [.rtf: rtf])
        let before = snapshot(pasteboard)
        #expect(ScratchSession.shared.newTabFromClipboard(contents: pasteboard.pasteContents, in: nil, openDocument: { _, _ in }))
        #expect(ScratchSession.shared.makeNewDocument().source == "Rich\nText")
        #expect(snapshot(pasteboard) == before)
    }

    @Test func applicationUpdateInstallsAndValidatesTheActualFileTarget() throws {
        let file = try #require(NSApp.mainMenu?.items.first { $0.title == "File" }?.submenu)
        let item = try #require(file.items.first { $0.title == NewTabFromClipboardCommand.title })
        let savedTarget = item.target
        let savedAction = item.action
        let savedEnabled = item.isEnabled
        defer {
            item.target = savedTarget
            item.action = savedAction
            item.isEnabled = savedEnabled
        }
        // Model the late SwiftUI Commands assembly seen before applicationWillUpdate.
        item.target = nil
        item.isEnabled = false

        NSApp.updateWindows()
        file.delegate?.menuNeedsUpdate?(file)
        file.update()

        let adapter = NewTabFromClipboardMenuAdapter.shared
        #expect(item.target === adapter, "The real application-update lifecycle must install the native target")
        #expect(item.action == Selector(("newTabFromClipboard:")))
        // Read-only comparison: this lifecycle test does not mutate the global board.
        #expect(item.isEnabled == NewTabFromClipboardMenuAdapter.validate(item))
    }

    @Test func installedFileActionUsesThePrivateClipboardForItsAdjacentDocument() async throws {
        let original = try await makeHostedDocument(text: "Original *document*\n", selected: NSRange(location: 0, length: 8))
        let group = try #require(original.window.tabGroup)
        group.selectedWindow = original.window
        let file = try #require(NSApp.mainMenu?.items.first { $0.title == "File" }?.submenu)
        let item = try #require(file.items.first { $0.title == NewTabFromClipboardCommand.title })
        let savedTarget = item.target
        let savedAction = item.action
        let savedEnabled = item.isEnabled
        let pasteboard = privatePasteboard()
        let adapter = NewTabFromClipboardMenuAdapter(pasteboard: pasteboard, window: original.window)
        defer {
            item.target = savedTarget
            item.action = savedAction
            item.isEnabled = savedEnabled
            pasteboard.clearContents()
            pasteboard.releaseGlobally()
        }
        try set(pasteboard, flavors: [.skinnyDipMarkdown: Data("# Imported\n\n- first\n- second\n".utf8)])
        let before = snapshot(pasteboard)
        item.target = adapter // Board injection only; not an application-lifecycle claim.
        item.action = Selector(("newTabFromClipboard:"))
        item.isEnabled = false
        file.update()

        #expect(item.isEnabled)
        #expect(item.target === adapter)
        let action = try #require(item.action)
        #expect(NSApp.sendAction(action, to: item.target, from: item))
        for _ in 0..<40 where hostedEditor(in: group.windows.first { $0 !== original.window }) == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        let newWindow = try #require(group.windows.first { $0 !== original.window })
        #expect(hostedEditor(in: newWindow)?.string == "# Imported\n\n- first\n- second\n")
        #expect(group.selectedWindow === newWindow)
        #expect(original.editor.string == "Original *document*\n")
        #expect(original.editor.selectedRange() == NSRange(location: 0, length: 8))
        #expect(snapshot(pasteboard) == before)
    }

    @Test func fileMenuHasOnlyTheIntendedMenuCommand() throws {
        let file = try #require(NSApp.mainMenu?.items.first { $0.title == "File" }?.submenu)
        let item = try #require(file.items.first { $0.title == NewTabFromClipboardCommand.title })
        #expect(item.keyEquivalent.isEmpty)
        #expect(file.items.filter { $0.title == NewTabFromClipboardCommand.title }.count == 1)
    }

    @Test(arguments: [
        PasteboardContents(skinnyDipMarkdown: " "),
        PasteboardContents(html: "<div>x</div>"),
        PasteboardContents(skinnyDipMarkdown: "*literal*"),
        PasteboardContents(html: "<div style=\"font-family: monospace\"><span>ignored</span></div>", plainText: "Not Markdown \u{221E}"),
        PasteboardContents(html: "<div style=\"font-family: monospace\">x</div>"),
        PasteboardContents(html: "<div></div>"),
        PasteboardContents(plainText: "Text"),
        PasteboardContents(),
    ]) func conversionMatchesPasteAsMarkdownExactly(contents: PasteboardContents) {
        var opened = 0
        let result = ScratchSession.shared.newTabFromClipboard(contents: contents, in: nil, openDocument: { _, _ in opened += 1 })
        #expect(result == (PasteAsMarkdown.text(for: contents) != nil))
        #expect(opened == (result ? 1 : 0))
        if result { #expect(ScratchSession.shared.makeNewDocument().source == PasteAsMarkdown.text(for: contents)) }
    }

    @Test func fileMenuAvailabilityTracksFlavorsButConversionRemainsTheGuard() async throws {
        let file = try #require(NSApp.mainMenu?.items.first { $0.title == "File" }?.submenu)
        let pasteboard = privatePasteboard()
        defer { pasteboard.clearContents(); pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        let item = try #require(file.items.first { $0.title == NewTabFromClipboardCommand.title })
        NewTabFromClipboardMenuAdapter.shared.installIfPresent()
        #expect(!NewTabFromClipboardMenuAdapter.validate(item, pasteboard: pasteboard))
        #expect(!NewTabFromClipboardCommand.perform(pasteboard: pasteboard, in: nil))

        // Availability is not conversion success: invalid advertised bytes
        // must still be rejected by the real command, not opened as a tab.
        try set(pasteboard, flavors: [.webArchive: Data([0, 159, 146, 150])])
        #expect(NewTabFromClipboardMenuAdapter.validate(item, pasteboard: pasteboard))
        #expect(!NewTabFromClipboardCommand.perform(pasteboard: pasteboard, in: nil))
    }

    @Test(arguments: [
        PasteboardContents(skinnyDipMarkdown: " \t\r\n"),
        PasteboardContents(html: "<div> \n </div>"),
        PasteboardContents(plainText: " \r\n"),
        PasteboardContents(),
    ]) func emptyAndWhitespaceContentDoesNotOpen(contents: PasteboardContents) {
        var openings = 0
        #expect(!ScratchSession.shared.newTabFromClipboard(contents: contents, in: nil, openDocument: { _, _ in openings += 1 }))
        #expect(openings == 0)
        #expect(ScratchSession.shared.makeNewDocument().source.isEmpty)
    }

    @Test func unusableAdvertisedFlavorCanEnableTheMenuButCannotOpenATab() throws {
        let pasteboard = privatePasteboard()
        defer { pasteboard.clearContents(); pasteboard.releaseGlobally() }
        try set(pasteboard, flavors: [.webArchive: Data([0, 159, 146, 150])])
        let before = snapshot(pasteboard)
        var openings = 0
        #expect(NewTabFromClipboardCommand.canPaste(pasteboard: pasteboard))
        #expect(!ScratchSession.shared.newTabFromClipboard(contents: pasteboard.pasteContents, in: nil, openDocument: { _, _ in openings += 1 }))
        #expect(openings == 0)
        #expect(ScratchSession.shared.makeNewDocument().source.isEmpty)
        #expect(snapshot(pasteboard) == before)
    }

    @Test func clipboardCommandCreatesAnAdjacentIndependentSelectedScratchWithoutTouchingTheSource() async throws {
        let original = try await makeHostedDocument(text: "Original document\n", selected: NSRange(location: 4, length: 8))
        let second = try await makeHostedDocument(text: "Second tab\n", in: original.window)
        let originalDocumentID = try #require(ScratchSession.shared.scratchID(for: original.document))
        let originalUndoManager = original.editor.undoManager
        let group = try #require(original.window.tabGroup)
        group.selectedWindow = original.window
        let originalWindowCount = group.windows.count
        let pasteboard = privatePasteboard()
        defer { pasteboard.clearContents(); pasteboard.releaseGlobally() }
        try set(pasteboard, flavors: [.skinnyDipMarkdown: Data("# Imported\r\n\r\nFrom clipboard\r\n".utf8)])
        let pasteboardBefore = snapshot(pasteboard)
        DocumentCommandWindowState.shared.refreshClipboardAvailability()
        #expect(NewTabFromClipboardCommand.perform(pasteboard: pasteboard, in: original.window))
        #expect(snapshot(pasteboard) == pasteboardBefore)
        for _ in 0..<40 where hostedEditor(in: group.windows.first(where: { $0 !== original.window && $0 !== second.window })) == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        let newWindow = try #require(group.windows.first { $0 !== original.window && $0 !== second.window })
        let newEditor = try #require(hostedEditor(in: newWindow))
        let newDocument = try #require(newWindow.windowController?.document as? NSDocument)
        try await Task.sleep(for: .milliseconds(100))
        let newScratchID = try #require(ScratchSession.shared.scratchID(for: newDocument))

        #expect(group.windows.count == originalWindowCount + 1)
        let originalIndex = try #require(group.windows.firstIndex(of: original.window))
        let newIndex = try #require(group.windows.firstIndex(of: newWindow))
        #expect(newIndex == originalIndex + 1)
        #expect(group.selectedWindow === newWindow)
        #expect(original.editor.string == "Original document\n")
        #expect(original.editor.selectedRange() == NSRange(location: 4, length: 8))
        #expect(ScratchSession.shared.scratchID(for: original.document) == originalDocumentID)
        #expect(original.document.fileURL == nil)
        #expect(newDocument.fileURL == nil)
        #expect(newScratchID != originalDocumentID)
        #expect(newEditor !== original.editor)
        #expect(newEditor.undoManager !== originalUndoManager)
        #expect(newEditor.undoManager?.canUndo == false)
        #expect(newEditor.string == "# Imported\n\nFrom clipboard\n")
        #expect(newWindow.title == "Imported")
        #expect(hostedPreview(in: newWindow)?.markdown == newEditor.string)
        #expect(snapshot(pasteboard) == pasteboardBefore)

        // An advertised flavor does not permit an empty conversion to open a tab.
        let unusable = privatePasteboard()
        defer { unusable.clearContents(); unusable.releaseGlobally() }
        try set(unusable, flavors: [.html: Data("<div> \r\n </div>".utf8)])
        let unusableBefore = snapshot(unusable)
        let windowsBeforeRejection = group.windows
        #expect(NewTabFromClipboardCommand.canPaste(pasteboard: unusable))
        #expect(!NewTabFromClipboardCommand.perform(pasteboard: unusable, in: original.window))
        #expect(group.windows == windowsBeforeRejection)
        #expect(original.editor.selectedRange() == NSRange(location: 4, length: 8))
        #expect(original.editor.string == "Original document\n")
        #expect(snapshot(unusable) == unusableBefore)

        group.selectedWindow = original.window
        ScratchSession.shared.duplicate(window: original.window)
        try await Task.sleep(for: .milliseconds(100))
        #expect(group.windows.count == originalWindowCount + 2)
        #expect(group.selectedWindow === group.windows[originalIndex + 1])
        #expect(hostedEditor(in: group.windows[originalIndex + 1])?.string == "Original document\n")
        #expect(group.windows[originalIndex + 1].title == "Original document copy")
    }

    private func privatePasteboard() -> NSPasteboard {
        NSPasteboard(name: .init("NewTabFromClipboardTests.\(UUID().uuidString)"))
    }
}

private struct HostedDocument {
    let document: NSDocument
    let window: NSWindow
    let editor: NativeEditorTextView
}

@MainActor
private func makeHostedDocument(text: String, in host: NSWindow? = nil, selected: NSRange = NSRange(location: 0, length: 0)) async throws -> HostedDocument {
    let existing = Set(NSDocumentController.shared.documents.map(ObjectIdentifier.init))
    DocumentTabs.newDocument(in: host)
    for _ in 0..<60 {
        try await Task.sleep(for: .milliseconds(20))
        if let document = NSDocumentController.shared.documents.first(where: { !existing.contains(ObjectIdentifier($0)) }),
           let window = document.windowControllers.compactMap(\.window).first,
           let editor = hostedEditor(in: window), editor.editorCoordinator != nil {
            if !text.isEmpty {
                editor.insertText(text, replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
                editor.setSelectedRange(selected)
            }
            editor.editorCoordinator?.flushPendingEdit()
            try await Task.sleep(for: .milliseconds(30))
            return HostedDocument(document: document, window: window, editor: editor)
        }
    }
    Issue.record("the real document host did not publish its native Editor")
    throw CancellationError()
}

@MainActor
private func hostedEditor(in window: NSWindow?) -> NativeEditorTextView? { firstView(in: window) }

@MainActor
private func hostedPreview(in window: NSWindow?) -> PreviewWebView? { firstView(in: window) }

@MainActor
private func firstView<T: NSView>(in window: NSWindow?) -> T? {
    func find(_ view: NSView?) -> T? {
        guard let view else { return nil }
        if let found = view as? T { return found }
        for child in view.subviews { if let found = find(child) { return found } }
        return nil
    }
    return find(window?.contentView)
}

private struct PasteboardSnapshot: Equatable {
    var flavors: [String: Data]
    var changeCount: Int
}

@MainActor
private func snapshot(_ pasteboard: NSPasteboard) -> PasteboardSnapshot {
    let flavors = Dictionary(uniqueKeysWithValues: (pasteboard.types ?? [])
        .map { ($0.rawValue, pasteboard.data(forType: $0) ?? Data()) })
    return PasteboardSnapshot(flavors: flavors, changeCount: pasteboard.changeCount)
}

@MainActor
private func set(_ pasteboard: NSPasteboard, flavors: [NSPasteboard.PasteboardType: Data]) throws {
    let item = NSPasteboardItem()
    for (type, data) in flavors { item.setData(data, forType: type) }
    pasteboard.clearContents()
    #expect(pasteboard.writeObjects([item]))
}
#endif
