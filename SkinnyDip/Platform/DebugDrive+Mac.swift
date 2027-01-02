#if os(macOS) && DEBUG
import AppKit
import MarkdownCore

/// Debug builds only: the in-app drive script. Synthetic keyboard input and menu clicks from
/// outside the process never reach the editor, so an agent hands the app a JSON list of steps
/// and the app runs them on its own front document's editor, then writes what happened.
///
/// Launch with `SKINNYDIP_DRIVE=<steps>.json` (inside the sandbox container's tmp); `scripts/drive.sh`
/// does this. Results go to `<steps>.json.result.json`. Format: `.claude/skills/drive-app/SKILL.md`.

/// One step. `step` names the action; the other fields belong to specific actions.
struct DriveStep: Codable, Equatable {
    var step: String
    var text: String?
    var location: Int?
    var length: Int?
    var menu: String?
    var item: String?
    var key: String?
    var modifiers: [String]?
    var selector: String?
    var ms: Int?
    var expectedTopLine: Int?
    var width: Double?
    var height: Double?
    var path: String?
    /// Sender tag for the `selector` step (find panel actions read it).
    var tag: Int?
    /// Multi-Selection #119: caret offsets for the `multiCarets` step.
    var locations: [Int]?
    /// Tasks #135: the 1-based source line of the box the `clickTask` step clicks.
    var line: Int?
}

struct DriveScript: Codable, Equatable {
    var steps: [DriveStep]
    var quit: Bool = false

    private enum CodingKeys: String, CodingKey { case steps, quit }

    init(steps: [DriveStep], quit: Bool = false) {
        self.steps = steps
        self.quit = quit
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        steps = try container.decode([DriveStep].self, forKey: .steps)
        quit = try container.decodeIfPresent(Bool.self, forKey: .quit) ?? false
    }

    /// Accepts `{"steps": [...], "quit": true}` or a bare array of steps.
    static func parse(_ data: Data) throws -> DriveScript {
        let decoder = JSONDecoder()
        if let script = try? decoder.decode(DriveScript.self, from: data) { return script }
        return DriveScript(steps: try decoder.decode([DriveStep].self, from: data))
    }
}

struct DriveStepResult: Codable, Equatable {
    var index: Int
    var step: String
    var ok: Bool
    var error: String?
    var note: String?
    var text: String?
    var selection: [Int]?
    /// Every selected range, as [location, length] pairs (Multi-Selection).
    var selections: [[Int]]?
    var keyWindow: Bool?
    var firstResponder: String?
    var editorScroll: Double?
    var topLine: Int?
    var previewScroll: Double?
}

struct DriveResult: Codable, Equatable {
    var state = "running"
    var ok = true
    var error: String?
    var steps: [DriveStepResult] = []
}

enum DriveKey {
    static let known = ["command", "cmd", "shift", "option", "alt", "control", "ctrl"]

    static func flags(_ names: [String]) -> NSEvent.ModifierFlags? {
        var flags: NSEvent.ModifierFlags = []
        for name in names {
            switch name.lowercased() {
            case "command", "cmd": flags.insert(.command)
            case "shift": flags.insert(.shift)
            case "option", "alt": flags.insert(.option)
            case "control", "ctrl": flags.insert(.control)
            default: return nil
            }
        }
        return flags
    }

    /// The characters and key code for a key name: a single character, or `up` `down` `left` `right`
    /// `return` `tab` `escape` `delete` `space`. Key codes are ANSI-layout; AppKit matches key
    /// equivalents on characters.
    static func resolve(_ name: String) -> (characters: String, keyCode: UInt16)? {
        func special(_ code: UInt16, _ scalar: Int) -> (String, UInt16) {
            (String(UnicodeScalar(scalar)!), code)
        }
        switch name.lowercased() {
        case "up": return special(126, NSUpArrowFunctionKey)
        case "down": return special(125, NSDownArrowFunctionKey)
        case "left": return special(123, NSLeftArrowFunctionKey)
        case "right": return special(124, NSRightArrowFunctionKey)
        case "return", "enter": return ("\r", 36)
        case "tab": return ("\t", 48)
        case "escape", "esc": return ("\u{1B}", 53)
        case "delete", "backspace": return ("\u{7F}", 51)
        case "space": return (" ", 49)
        default: break
        }
        guard name.count == 1 else { return nil }
        let codes: [Character: UInt16] = [
            "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12,
            "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23,
            "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34,
            "p": 35, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47,
        ]
        let character = name.lowercased().first!
        return (String(character), codes[character] ?? 0)
    }
}

/// Runs a script. `window` finds the document window each step acts on, so tests can aim it at a harness.
@MainActor
final class DriveExecutor {
    private let window: () -> NSWindow?
    private(set) var result = DriveResult()
    private var savedPasteboard: String??
    private var malformedPasteboard: NSPasteboard?
    var onUpdate: ((DriveResult) -> Void)?

    init(window: @escaping () -> NSWindow?) {
        self.window = window
    }

    func run(_ script: DriveScript) async {
        for (index, step) in script.steps.enumerated() {
            var record = DriveStepResult(index: index, step: step.step, ok: true)
            do {
                try await perform(step, record: &record)
            } catch {
                record.ok = false
                record.error = "\(error)"
                result.ok = false
            }
            observe(into: &record)
            result.steps.append(record)
            onUpdate?(result)
        }
        restorePasteboard()
        malformedPasteboard?.releaseGlobally()
        malformedPasteboard = nil
        result.state = "done"
        onUpdate?(result)
    }

    struct Failure: Error, CustomStringConvertible {
        var description: String
        init(_ description: String) { self.description = description }
    }

    private func editor() throws -> (window: NSWindow, textView: NativeEditorTextView) {
        guard let window = window() else { throw Failure("no document window") }
        guard let textView = Self.findEditor(in: window) else { throw Failure("no editor in the window") }
        return (window, textView)
    }

    static func findEditor(in window: NSWindow) -> NativeEditorTextView? {
        func find(_ view: NSView) -> NativeEditorTextView? {
            if let textView = view as? NativeEditorTextView { return textView }
            for child in view.subviews { if let found = find(child) { return found } }
            return nil
        }
        return window.contentView.flatMap(find)
    }

    private func observe(into record: inout DriveStepResult) {
        guard let window = window() else { return }
        record.keyWindow = window.isKeyWindow
        record.firstResponder = window.firstResponder.map { String(describing: type(of: $0)) }
        if let textView = Self.findEditor(in: window) {
            record.text = textView.string
            let range = textView.selectedRange()
            record.selection = [range.location, range.length]
            record.selections = textView.multiSelections.map { [$0.range.location, $0.range.length] }
            record.editorScroll = textView.enclosingScrollView.map { Double($0.contentView.bounds.origin.y) }
            record.topLine = textView.editorCoordinator?.currentViewport()?.topLine
        }
    }

    private func focusEditor() async throws {
        let (window, textView) = try editor()
        NSApp.activate()
        // Give a newly opened SwiftUI document time to publish its focus/key-window state.
        try await Task.sleep(for: .milliseconds(100))
        window.makeKeyAndOrderFront(nil)
        guard window.makeFirstResponder(textView) else { throw Failure("editor refused first responder") }
    }

    private func perform(_ step: DriveStep, record: inout DriveStepResult) async throws {
        switch step.step {
        case "setText":
            try await focusEditor()
            let textView = try editor().textView
            guard let text = step.text else { throw Failure("setText needs `text`") }
            let whole = NSRange(location: 0, length: (textView.string as NSString).length)
            textView.insertText(text, replacementRange: whole)
            textView.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
            // Synthetic input must reach the Source binding before a subsequent
            // copy or tab switch; user typing reaches it on the debounce.
            textView.editorCoordinator?.flushPendingEdit()
            try await Task.sleep(for: .milliseconds(250))
        case "select":
            let textView = try editor().textView
            guard let location = step.location, let length = step.length else { throw Failure("select needs `location` and `length`") }
            let range = NSRange(location: location, length: length)
            guard NSMaxRange(range) <= (textView.string as NSString).length else { throw Failure("range outside the text") }
            textView.setSelectedRange(range)
            try await Task.sleep(for: .milliseconds(250))
        case "selectTab":
            // The Tabs menus guard on a key window. Drive the native tab group
            // itself in this non-key DEBUG harness, then assert its selection.
            try editor().textView.editorCoordinator?.flushPendingEdit()
            guard let oneBased = step.line, oneBased > 0,
                  let group = DocumentTabs.frontDocumentWindow()?.tabGroup,
                  oneBased <= group.windows.count else {
                throw Failure("selectTab needs a native tab number in `line`")
            }
            let selected = group.windows[oneBased - 1]
            group.selectedWindow = selected
            selected.makeKeyAndOrderFront(nil)
            guard group.selectedWindow === selected,
                  let selectedEditor = Self.findEditor(in: selected) else {
                throw Failure("native tab selection did not publish an Editor")
            }
            record.note = "native tab \(oneBased): \(selectedEditor.string)"
            try await Task.sleep(for: .milliseconds(300))
        case "multiCarets":
            try await focusEditor()
            let textView = try editor().textView
            guard let locations = step.locations else { throw Failure("multiCarets needs `locations`") }
            let length = (textView.string as NSString).length
            guard locations.allSatisfy({ $0 >= 0 && $0 <= length }) else { throw Failure("caret outside the text") }
            textView.multiExtras = locations.map { NSRange(location: $0, length: 0) }
        case "focusEditor":
            try await focusEditor()
        case "headingShortcut":
            guard let menu = NSApp.mainMenu?.items.first(where: { $0.submenu?.title == "View" })?.submenu,
                  let item = menu.items.first(where: { $0.title == "Go to Heading…" }) else {
                throw Failure("missing View > Go to Heading…")
            }
            let expected: NSEvent.ModifierFlags = [.command, .shift]
            guard item.keyEquivalent == "o", item.keyEquivalentModifierMask == expected else {
                throw Failure("expected ⌘⇧O; got \(item.keyEquivalent), \(item.keyEquivalentModifierMask)")
            }
            record.note = "Real View menu shortcut ⌘⇧O; enabled=\(item.isEnabled)"
        case "headingCommand":
            let window = try editor().window
            guard GoToHeadingCommands.isAvailable(in: window) else { throw Failure("document window is unavailable") }
            GoToHeadingCommands.open(in: window)
            record.note = "Explicit focused-document seam; not a claim of foreground keystroke delivery"
        case "headingRouting":
            let (window, textView) = try editor()
            record.note = "document=\(window.windowNumber), key=\(window.isKeyWindow), appActive=\(NSApp.isActive), policy=\(NSApp.activationPolicy().rawValue), appKey=\(NSApp.keyWindow?.windowNumber ?? -1), selected=\(DocumentCommands.focusedDocumentWindow(window)?.windowNumber ?? -1), available=\(GoToHeadingCommands.isAvailable(in: window)), active=\(EditorResponders.active(in: window) === textView), globalActive=\(EditorResponders.active() === textView)"
        case "headingFilter":
            let textView = try editor().textView
            guard let picker = textView.headingPicker, let text = step.text else { throw Failure("open Go to Heading and supply filter text") }
            picker.searchField.stringValue = text
            textView.headingPickerSearch(picker.searchField)
        case "headingState":
            let textView = try editor().textView
            guard let picker = textView.headingPicker else { throw Failure("Go to Heading is not open") }
            let labels = (0..<picker.tableView.numberOfRows).compactMap { row in
                picker.tableView.rowView(atRow: row, makeIfNecessary: true)?.accessibilityLabel()
            }
            record.note = "Filter document headings: \(picker.searchField.stringValue); rows: \(picker.tableView.numberOfRows); selected: \(picker.tableView.selectedRow); empty: \(picker.emptyLabel.isHidden ? "no" : picker.emptyLabel.stringValue); \(labels.joined(separator: " | "))"
        case "clickEditorAction":
            let window = try editor().window
            guard let name = step.item, let content = window.contentView else {
                throw Failure("missing accessible Editor action context")
            }
            guard let button = Self.accessibleButton(named: name, in: content) else {
                throw Failure("no accessible Editor action \(name); native: \(Self.nativeAccessibilityLabels(in: content))")
            }
            guard button.accessibilityPerformPress() else { throw Failure("accessibility rejected \(name)") }
            try await Task.sleep(for: .milliseconds(150))
        case "focusHelp":
            let panel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 360, height: 180),
                styleMask: [.titled], backing: .buffered, defer: false
            )
            panel.title = "Command routing test"
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
            try await Task.sleep(for: .milliseconds(1))
            panel.close()
        case "focusPreview":
            let window = try editor().window
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            guard let preview = Self.findPreview(in: window) else { throw Failure("no Preview in the window (hidden?)") }
            guard window.makeFirstResponder(preview) else { throw Failure("Preview refused first responder") }
        case "togglePreview":
            let window = try editor().window
            NotificationCenter.default.post(name: .togglePreview, object: window)
            try await Task.sleep(for: .milliseconds(300))
        case "scrollEditor":
            guard let line = step.line else { throw Failure("scrollEditor needs `line`") }
            try editor().textView.editorCoordinator?.scrollToLine(line)
        case "resizeWindow":
            guard let width = step.width, let height = step.height else { throw Failure("resizeWindow needs `width` and `height`") }
            let window = try editor().window
            window.setContentSize(NSSize(width: width, height: height))
            try await Task.sleep(for: .milliseconds(300))
        case "previewScroll":
            let window = try editor().window
            guard let preview = Self.findPreview(in: window) as? PreviewWebView else { throw Failure("no Preview in the window (hidden?)") }
            if let line = step.line {
                _ = try await preview.callAsyncJavaScript("return syncToLine(line)", arguments: ["line": line], contentWorld: .page)
                try await Task.sleep(for: .milliseconds(100))
            }
            let scroll = try await preview.callAsyncJavaScript("return scrollRoot().scrollTop", contentWorld: .page)
            record.note = "preview scroll \(String(describing: scroll))"
            if let scroll = scroll as? NSNumber { record.previewScroll = scroll.doubleValue }
        case "togglePreviewZoom":
            let window = try editor().window
            NotificationCenter.default.post(name: .togglePreviewZoom, object: window)
            try await Task.sleep(for: .milliseconds(300))
        case "clickTask":
            // Clicks the box in the page, so the page's own click handler and
            // the `toggleTask` message path run, as a mouse click would.
            let window = try editor().window
            guard let line = step.line else { throw Failure("clickTask needs `line`") }
            guard let preview = Self.findPreview(in: window) as? PreviewWebView else { throw Failure("no Preview in the window (hidden?)") }
            let found = try await preview.callAsyncJavaScript(
                "const box = document.querySelector(`[data-task-line=\"${line}\"]`); if (!box) return false; box.click(); return true;",
                arguments: ["line": line],
                contentWorld: .page
            ) as? Bool
            guard found == true else { throw Failure("no Task box for line \(line) in the Preview") }
            try await Task.sleep(for: .milliseconds(100))
            let width = Self.findEditorWidth(in: window)
            record.note = "clicked; editor width \(width)"
        case "previewTaskSemantics":
            let window = try editor().window
            guard let preview = Self.findPreview(in: window) as? PreviewWebView else { throw Failure("no Preview in the window (hidden?)") }
            guard let json = try await preview.callAsyncJavaScript(
                "return JSON.stringify([...document.querySelectorAll('[data-task-line]')].map(box => ({line: Number(box.dataset.taskLine), role: box.getAttribute('role'), checked: box.getAttribute('aria-checked'), focused: document.activeElement === box})))",
                contentWorld: .page
            ) as? String else { throw Failure("could not read Preview Tasks") }
            record.note = json
        case "spaceTask":
            let window = try editor().window
            guard let preview = Self.findPreview(in: window) as? PreviewWebView else { throw Failure("no Preview in the window (hidden?)") }
            guard let line = step.line else { throw Failure("spaceTask needs `line`") }
            let found = try await preview.callAsyncJavaScript(
                "const box = document.querySelector(`[data-task-line=\"${line}\"]`); if (!box) return false; box.focus(); const down = new KeyboardEvent('keydown', {key: ' ', code: 'Space', bubbles: true, cancelable: true}); if (box.dispatchEvent(down)) return false; const up = new KeyboardEvent('keyup', {key: ' ', code: 'Space', bubbles: true, cancelable: true}); box.dispatchEvent(up); return true;",
                arguments: ["line": line], contentWorld: .page
            ) as? Bool
            guard found == true else { throw Failure("Space did not reach a Preview Task") }
            try await Task.sleep(for: .milliseconds(200))
        case "previewHTML":
            let window = try editor().window
            guard let preview = Self.findPreview(in: window) as? PreviewWebView else { throw Failure("no Preview in the window (hidden?)") }
            let html = try await preview.callAsyncJavaScript(
                "return document.getElementById('content').innerHTML", contentWorld: .page
            ) as? String
            record.note = html
        case "copyOmissionState":
            let window = try editor().window
            record.note = try await Self.copyOmissionState(in: window)
            if let item = step.item,
               let expected = try JSONSerialization.jsonObject(with: Data(item.utf8)) as? [String: Any],
               let actual = try JSONSerialization.jsonObject(with: Data((record.note ?? "").utf8)) as? [String: Any] {
                for (key, value) in expected {
                    guard (actual[key] as? NSObject)?.isEqual(value as? NSObject) == true else {
                        throw Failure("copyOmissionState \(key) expected \(value), got \(String(describing: actual[key]))")
                    }
                }
            }
        case "previewSelect":
            let window = try editor().window
            guard let preview = Self.findPreview(in: window) as? PreviewWebView else { throw Failure("no Preview in the window (hidden?)") }
            let selected = try await preview.callAsyncJavaScript(
                "const block = document.querySelector('#content > [data-source-line]'); if (!block) return false; const range = document.createRange(); range.selectNodeContents(block); const selection = window.getSelection(); selection.removeAllRanges(); selection.addRange(range); return selectedSourceLines();",
                contentWorld: .page
            )
            guard selected != nil else { throw Failure("no Preview block selected") }
            // A real WebKit selection, then the normal Copy responder; no Source edit.
            window.makeFirstResponder(preview)
            try await Task.sleep(for: .milliseconds(100))
        case "copyPreview":
            let window = try editor().window
            guard let preview = Self.findPreview(in: window) as? PreviewWebView else { throw Failure("no Preview in the window (hidden?)") }
            guard let item = step.item, item == "rich" || item == "html" else { throw Failure("copyPreview needs `item: rich` or `html`") }
            window.makeFirstResponder(preview)
            // A previous copy must not satisfy this probe if the new copy is incomplete.
            NSPasteboard.general.clearContents()
            _ = await preview.copySelection(item == "rich" ? .richText : .html).value
            guard NSPasteboard.general.string(forType: .string) != nil else { throw Failure("Preview copy did not write the pasteboard") }
        case "assertEditorHitTesting":
            let window = try editor().window
            let editor = try editor().textView
            guard let editorScroll = editor.enclosingScrollView,
                  let clip = editorScroll.superview,
                  let hit = window.contentView?.hitTest(clip.convert(NSPoint(x: clip.bounds.midX, y: clip.bounds.midY), to: nil))
            else { throw Failure("could not hit-test Editor") }
            guard hit === clip || hit.isDescendant(of: editorScroll) else { throw Failure("empty notice area intercepted Editor: \(type(of: hit))") }
            record.note = "Editor hit: \(type(of: hit))"
        case "scratchCloseStoreFailure":
            let (window, textView) = try editor()
            textView.editorCoordinator?.flushPendingEdit()
            var id: UUID?
            for _ in 0..<100 {
                let document = window.windowController?.document as? NSDocument
                id = document.flatMap { ScratchSession.shared.scratchID(for: $0) }
                if id != nil { break }
                window.contentView?.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(20))
            }
            guard let id else { throw Failure("document never registered its Scratch identity") }
            ScratchSession.shared.failingScratchSaves.insert(id)
            record.note = id.uuidString
        case "allowScratchCloseStore":
            let (window, _) = try editor()
            guard let document = window.windowController?.document as? NSDocument,
                  let id = ScratchSession.shared.scratchID(for: document)
            else { throw Failure("front document is not a Scratch") }
            ScratchSession.shared.failingScratchSaves.remove(id)
        case "newScratchCloseRecoveryDraft":
            guard let source = step.text else { throw Failure("newScratchCloseRecoveryDraft needs text") }
            // Use the ordinary Source-queue command in the actual front document
            // window; it must not silently adopt and replace an existing draft.
            try await focusEditor()
            let (window, _) = try editor()
            guard ScratchSession.shared.newTabWithText(source, in: window) else {
                throw Failure("front document refused a new Scratch with supplied Source")
            }
            record.note = "requested ordinary Scratch open: \(source)"
        case "closeScratchWindow":
            let window = try editor().window
            window.closeDocumentWindow()
            try await Task.sleep(for: .milliseconds(300))
        case "scratchCloseRecoveryButton":
            let window = try editor().window
            guard let item = step.item,
                  let content = window.contentView,
                  let button = Self.accessibleButton(named: item, in: content),
                  button.accessibilityPerformPress()
            else { throw Failure("missing or unpressable recovery button \(step.item ?? "?")") }
            try await Task.sleep(for: .milliseconds(300))
            record.note = item
        case "scratchCloseRecoveryState":
            record.note = try scratchCloseRecoveryState()
        case "menu":
            try await focusEditor()
            guard let menu = step.menu, let item = step.item else { throw Failure("menu needs `menu` and `item`") }
            record.note = try performMenu(menu, item)
        case "menuState":
            guard let menu = step.menu, let item = step.item else { throw Failure("menuState needs `menu` and `item`") }
            record.note = try menuState(menu, item)
        case "copyRich":
            let textView = try editor().textView
            let (markdown, selection) = textView.copySource()
            let expected = CopyAsMarkdown.text(for: markdown, selection: selection)
            textView.skinnyDipCopyRichText(nil)
            try await Task.sleep(for: .milliseconds(100))
            record.note = "editor rich copy: correct Markdown and HTML"
            guard NSPasteboard.general.string(forType: .string) == expected,
                  NSPasteboard.general.data(forType: .html) != nil
            else { throw Failure("rich editor command did not write the expected Markdown and HTML") }
        case "key":
            let hasModifiers = step.modifiers?.isEmpty == false
            // Once a native picker owns focus, Arrow/Return/Escape must reach its
            // field editor, not refocus the underlying document and dismiss it.
            let pickerOpen = try editor().textView.headingPicker != nil
            if hasModifiers || !pickerOpen { try await focusEditor() }
            guard let key = step.key else { throw Failure("key needs `key`") }
            record.note = try sendKey(key, modifiers: step.modifiers ?? [])
        case "selector":
            try await focusEditor()
            guard let name = step.selector else { throw Failure("selector needs `selector`") }
            let selector = Selector(name)
            let sender: Any? = step.tag.map { _ in NSMenuItem(title: "", action: nil, keyEquivalent: "") } ?? nil
            if let item = sender as? NSMenuItem, let tag = step.tag { item.tag = tag }
            // Tagged actions (find panel) need the sender; without a key window
            // NSApp.sendAction cannot route them, so perform directly.
            if step.tag != nil, let window = window(), window.firstResponder?.tryToPerform(selector, with: sender) == true {
                record.note = "handled by the focused responder (tagged sender)"
            } else if NSApp.sendAction(selector, to: nil, from: sender) {
                record.note = "handled"
            } else if let window = window(), window.firstResponder?.tryToPerform(selector, with: sender) == true {
                record.note = "handled by the window's responder chain (window not key)"
            } else {
                throw Failure("no responder handled \(name)")
            }
        case "externalReplace":
            let (_, textView) = try editor()
            guard let source = step.text else { throw Failure("externalReplace needs `text`") }
            guard let coordinator = textView.editorCoordinator else { throw Failure("editor binding is unavailable") }
            // The same production path taken by Scratch restore/file reload,
            // without using a shared filesystem or the user's real documents.
            coordinator.replaceBindingFromOutside(source)
        case "pasteMalformedArchive":
            let textView = try editor().textView
            let pasteboard = NSPasteboard(name: .init("SkinnyDipDrive.\(UUID().uuidString)"))
            malformedPasteboard?.releaseGlobally()
            malformedPasteboard = pasteboard
            pasteboard.clearContents()
            pasteboard.setData(Data([0, 159, 146, 150]), forType: .webArchive)
            textView.pasteboard = pasteboard
            textView.insertMarkdownFromPasteboard(plain: false)
        case "setPasteboard":
            guard let text = step.text else { throw Failure("setPasteboard needs `text`") }
            if savedPasteboard == nil { savedPasteboard = .some(NSPasteboard.general.string(forType: .string)) }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        case "wait":
            try await Task.sleep(for: .milliseconds(step.ms ?? 100))
        case "snapshot":
            guard let path = step.path else { throw Failure("snapshot needs `path`") }
            await DebugSnapshot.capture(to: URL(fileURLWithPath: path))
            guard FileManager.default.fileExists(atPath: path) else { throw Failure("no snapshot written to \(path)") }
        case "simulatePrintFailure":
            PreviewPrinter.performPrint = { _, _, _, _ in
                throw PreviewPrinter.Failure.readinessTimeout
            }
        case "printDocument":
            // Drive a particular document Window for feedback validation without
            // requiring a real key-equivalent event. Shortcut routing has its own test.
            let (window, editor) = try editor()
            PreviewPrinter.print(markdown: editor.string, title: window.title, window: window)
        case "simulatePrintPreparationFailure":
            PreviewPrinter.performPrint = { _, _, _, _ in
                throw NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError)
            }
        case "restorePrint":
            PreviewPrinter.resetPrintHook()
        case "readSheets":
            let window = try editor().window
            func labels(in view: NSView) -> [String] {
                ([(view as? NSTextField)?.stringValue] + view.subviews.flatMap(labels(in:))).compactMap { $0 }.filter { !$0.isEmpty }
            }
            let context = "document key=\(window.isKeyWindow); app key=\(NSApp.keyWindow?.windowNumber ?? -1); main=\(NSApp.mainWindow?.windowNumber ?? -1); document=\(window.windowNumber)"
            let descriptions = (window.attachedSheet.map { [$0] } ?? window.sheets).map { "\(type(of: $0)): \(labels(in: $0.contentView ?? NSView()))" }
            record.note = "\(context); \(descriptions.joined(separator: " | "))"
        case "clickSheetButton":
            let window = try editor().window
            guard let sheet = window.attachedSheet ?? window.sheets.first,
                  let button = sheet.contentView.flatMap(Self.findButton(in:)) else {
                throw Failure("no Print feedback button")
            }
            record.note = button.title
            button.performClick(nil)
        case "dumpText":
            break
        case "assertViewport":
            let textView = try editor().textView
            let line = textView.editorCoordinator?.currentViewport()?.topLine
            guard line == step.expectedTopLine else {
                throw Failure("expected Editor top line \(String(describing: step.expectedTopLine)); got \(line.map(String.init) ?? "unknown")")
            }
        default:
            throw Failure("unknown step \(step.step)")
        }
    }

    private func scratchCloseRecoveryState() throws -> String {
        let window = try editor().window
        guard let content = window.contentView else { throw Failure("no document content") }
        content.layoutSubtreeIfNeeded()
        let document = window.windowController?.document as? NSDocument
        let id = document.flatMap { ScratchSession.shared.scratchID(for: $0) }
        let pasteboard = NSPasteboard.general
        let text = pasteboard.string(forType: .string)
        var state: [String: Any] = [
            "visible": !Self.accessibleElements(identifier: "SkinnyScratchCloseRecovery", in: content).isEmpty,
            "hasRecovery": ScratchSession.shared.closeRecovery(for: window) != nil,
            "contentIsDocumentView": window.windowController?.window === window,
            "windowIsVisible": window.isVisible,
            "scratchWindows": (window.tabGroup?.windows ?? [window]).map { candidate in
                let document = candidate.windowController?.document as? NSDocument
                return [
                    "hasRecovery": ScratchSession.shared.closeRecovery(for: candidate) != nil,
                    "scratchID": document.flatMap { ScratchSession.shared.scratchID(for: $0) }?.uuidString ?? "<nil>",
                    "isEditorWindow": candidate === window,
                ]
            },
            // Reopen normally targets NSApp.keyWindow. In this non-key Drive harness
            // that can be a separate native group rather than the surviving Tab.
            "windowGroups": DebugSnapshot.describeWindows(),
            "copyButton": Self.accessibleButton(named: "Copy a Copy", in: content) != nil,
            "retryButton": Self.accessibleButton(named: "Retry Close", in: content) != nil,
            "editorSource": Self.findEditor(in: window)?.string ?? "<no Editor>",
            "inNativeTabGroup": window.tabGroup?.windows.contains { $0 === window } == true,
            "dirty": document?.isDocumentEdited ?? false,
            "recentlyClosed": id.map { scratchID in ScratchSession.shared.recentlyClosed.contains { $0.id == scratchID } } ?? false,
            "plainText": text ?? "<no plain text>",
            "plainTextIsUTF8": text.flatMap { $0.data(using: .utf8) } == pasteboard.data(forType: .string),
            "hasHTML": pasteboard.data(forType: .html) != nil,
            "storeLocation": ScratchSession.shared.store.root.path,
        ]
        if let id {
            state["scratchID"] = id.uuidString
            state["storedSource"] = (try? ScratchSession.shared.store.open())?.first { $0.id == id }?.text ?? "<no Scratch store entry>"
        }
        return String(data: try JSONSerialization.data(withJSONObject: state, options: [.sortedKeys]), encoding: .utf8)!
    }

    private func menuState(_ menuTitle: String, _ itemTitle: String) throws -> String {
        guard let main = NSApp.mainMenu else { throw Failure("no main menu") }
        guard let top = main.items.first(where: { $0.title == menuTitle }), let submenu = top.submenu else {
            throw Failure("no menu \(menuTitle); have \(main.items.map(\.title))")
        }
        // AppKit installs late SwiftUI command targets in applicationWillUpdate
        // before validating a menu, rather than treating a transient nil target as unavailable.
        NSApp.updateWindows()
        submenu.delegate?.menuNeedsUpdate?(submenu)
        submenu.update()
        guard let item = submenu.items.first(where: { $0.title == itemTitle }) else {
            throw Failure("no item \(itemTitle) in \(menuTitle); have \(submenu.items.map(\.title))")
        }
        return "\(itemTitle): \(item.isEnabled ? "enabled" : "disabled")"
    }

    private static func findButton(in view: NSView) -> NSButton? {
        if let button = view as? NSButton { return button }
        for child in view.subviews { if let found = findButton(in: child) { return found } }
        return nil
    }

    private func performMenu(_ menuTitle: String, _ itemTitle: String) throws -> String {
        guard let main = NSApp.mainMenu else { throw Failure("no main menu") }
        guard let top = main.items.first(where: { $0.title == menuTitle }), let submenu = top.submenu else {
            throw Failure("no menu \(menuTitle); have \(main.items.map(\.title))")
        }
        // SwiftUI applies a command's state when its menu is about to open.
        NSApp.updateWindows()
        submenu.delegate?.menuNeedsUpdate?(submenu)
        submenu.update()
        guard let index = submenu.items.firstIndex(where: { $0.title == itemTitle }) else {
            throw Failure("no item \(itemTitle) in \(menuTitle); have \(submenu.items.map(\.title))")
        }
        let item = submenu.items[index]
        guard item.isEnabled else { throw Failure("\(menuTitle) > \(itemTitle) is disabled") }
        submenu.performActionForItem(at: index)
        return "performed \(menuTitle) > \(itemTitle)"
    }

    /// Dispatches as `NSApplication.sendEvent` does for a key down: the window's key equivalents,
    /// then the main menu, then the first responder's `keyDown`.
    private static func nativeAccessibilityLabels(in content: NSView) -> String {
        var labels: [String] = []
        var visited: Set<ObjectIdentifier> = []
        var count = 0
        func find(_ element: NSAccessibilityProtocol, depth: Int) {
            guard depth < 64 else { return }
            count += 1
            if let object = element as? NSObject {
                guard visited.insert(ObjectIdentifier(object)).inserted else { return }
            }
            if element.accessibilityRole() == .button {
                labels.append([
                    element.accessibilityLabel(),
                    element.accessibilityValue() as? String,
                    element.accessibilityIdentifier(),
                ].compactMap { $0 }.joined(separator: "/"))
            }
            for child in element.accessibilityChildren() ?? [] {
                if let child = child as? NSAccessibilityProtocol { find(child, depth: depth + 1) }
            }
            if let view = element as? NSView {
                for child in view.subviews { find(child, depth: depth + 1) }
            }
        }
        find(content, depth: 0)
        return "elements=\(count), buttons=\(labels.joined(separator: " | "))"
    }

    static func accessibleButton(named name: String, in view: NSView) -> NSAccessibilityProtocol? {
        accessibleButton(named: name, in: view as NSAccessibilityProtocol)
    }

    private static func accessibleButton(named name: String, in element: NSAccessibilityProtocol) -> NSAccessibilityProtocol? {
        var visited = Set<ObjectIdentifier>()
        let hostWindow = (element as? NSView)?.window
        func find(_ element: NSAccessibilityProtocol, depth: Int) -> NSAccessibilityProtocol? {
            guard depth < 64,
                  let object = element as? NSObject,
                  visited.insert(ObjectIdentifier(object)).inserted else { return nil }
            // SwiftUI can retain accessibility children whose AppKit views have
            // already been detached. They are not live document actions.
            if let view = element as? NSView {
                guard view.window === hostWindow, !view.isHiddenOrHasHiddenAncestor else { return nil }
            }
            if element.accessibilityLabel() == name, element.accessibilityRole() == .button {
                return element
            }
            let children = element.accessibilityChildren() ?? []
            for child in children {
                guard let child = child as? NSAccessibilityProtocol else { continue }
                if let result = find(child, depth: depth + 1) { return result }
            }
            // Visit AppKit descendants too: SwiftUI overlay hosts can expose a
            // partial accessibilityChildren array while their native subtree holds
            // the disclosure's actual accessible controls.
            if let view = element as? NSView {
                for child in view.subviews {
                    if let result = find(child, depth: depth + 1) { return result }
                }
            }
            return nil
        }
        return find(element, depth: 0)
    }

    static func accessibleElements(identifier: String, in element: NSAccessibilityProtocol) -> [NSAccessibilityProtocol] {
        var found: [NSAccessibilityProtocol] = []
        var visited = Set<ObjectIdentifier>()
        let hostWindow = (element as? NSView)?.window
        func find(_ element: NSAccessibilityProtocol) {
            guard let object = element as? NSObject,
                  visited.insert(ObjectIdentifier(object)).inserted else { return }
            if let view = element as? NSView {
                guard view.window === hostWindow, !view.isHiddenOrHasHiddenAncestor else { return }
            }
            if element.accessibilityIdentifier() == identifier { found.append(element) }
            let children = element.accessibilityChildren() ?? []
            for child in children {
                if let child = child as? NSAccessibilityProtocol { find(child) }
            }
            if let view = element as? NSView {
                for child in view.subviews { find(child) }
            }
        }
        find(element)
        return found
    }

    private static func copyOmissionState(in window: NSWindow) async throws -> String {
        // Feedback is delivered on the main queue before SwiftUI redraws.
        try await Task.sleep(for: .milliseconds(150))
        guard let content = window.contentView else {
            throw Failure("no document content")
        }
        content.layoutSubtreeIfNeeded()
        content.displayIfNeeded()
        var state: [String: Any] = [
            "preview": accessibleElements(identifier: "SkinnyPreviewCopyOmissionDisclosure", in: content).count,
            "editor": accessibleElements(identifier: "SkinnyEditorCopyOmissionDisclosure", in: content).count,
            "disclosure": accessibleButton(named: "What was simplified?", in: content) == nil ? 0 : 1,
            "hide": accessibleButton(named: "Hide copy simplification details", in: content) == nil ? 0 : 1,
            "dismiss": accessibleButton(named: "Dismiss copy simplification details", in: content) == nil ? 0 : 1,
        ]
        for (receiver, prefix) in [("Editor", "editor"), ("Preview", "preview")] {
            guard let view = accessibleElements(identifier: "Skinny\(receiver)CopyOmissionDisclosure", in: content).first as? NSView else { continue }
            let hit = content.hitTest(view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: content))
            state["\(prefix)NoticeFrame"] = NSStringFromRect(view.convert(view.bounds, to: window.contentView))
            state["\(prefix)Visible"] = !view.isHiddenOrHasHiddenAncestor && (hit === view || hit?.isDescendant(of: view) == true || hit.map { view.isDescendant(of: $0) } == true)
        }

        if let preview = findPreview(in: window) as? PreviewWebView {
            state["previewFrame"] = NSStringFromRect(preview.frame)
            state["previewSource"] = preview.markdown
            state["editorSource"] = PreviewWebView.editor(in: window)?.string
            state["editorVisible"] = PreviewWebView.editor(in: window)?.isHiddenOrHasHiddenAncestor == false
            if let scroll = try? await preview.callAsyncJavaScript("return scrollRoot().scrollTop", contentWorld: .page) as? Double {
                state["previewScroll"] = scroll
            }
            if let range = try? await preview.callAsyncJavaScript("return selectedSourceLines()", contentWorld: .page) {
                state["previewSelection"] = String(describing: range)
            }
        }
        let pasteboard = NSPasteboard.general
        if let text = pasteboard.string(forType: .string) { state["plainText"] = text }
        if let html = pasteboard.data(forType: .html) { state["htmlBytes"] = html.base64EncodedString() }
        let data = try JSONSerialization.data(withJSONObject: state)
        return String(data: data, encoding: .utf8) ?? "{}"
    }

    private func sendKey(_ name: String, modifiers: [String]) throws -> String {
        guard let flags = DriveKey.flags(modifiers) else { throw Failure("modifiers are \(DriveKey.known)") }
        guard let (characters, keyCode) = DriveKey.resolve(name) else { throw Failure("unknown key \(name)") }
        let documentWindow = try editor().window
        let hasModifiers = flags.contains(.command) || flags.contains(.control) || flags.contains(.option)
        let pickerOpen = try editor().textView.headingPicker != nil
        let window = !hasModifiers && pickerOpen ? (NSApp.keyWindow ?? documentWindow) : documentWindow
        let shifted = flags.contains(.shift) ? characters.uppercased() : characters
        guard let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: shifted,
            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode
        ) else { throw Failure("could not build the key event") }
        if window.performKeyEquivalent(with: event) { return "window.performKeyEquivalent" }
        if NSApp.mainMenu?.performKeyEquivalent(with: event) == true { return "mainMenu.performKeyEquivalent" }
        window.firstResponder?.keyDown(with: event)
        return "keyDown to first responder"
    }

    private static func findEditorWidth(in window: NSWindow) -> Double {
        guard let editor = PreviewWebView.editor(in: window) else { return -1 }
        return Double(editor.enclosingScrollView?.frame.width ?? editor.frame.width)
    }

    private static func findPreview(in window: NSWindow) -> NSView? {
        func find(_ view: NSView) -> NSView? {
            if view is PreviewWebView, !view.isHiddenOrHasHiddenAncestor { return view }
            for child in view.subviews { if let found = find(child) { return found } }
            return nil
        }
        return window.contentView.flatMap(find)
    }

    private func restorePasteboard() {
        guard let saved = savedPasteboard else { return }
        NSPasteboard.general.clearContents()
        if let string = saved { NSPasteboard.general.setString(string, forType: .string) }
        savedPasteboard = nil
    }
}

@MainActor
enum DebugDrive {
    private static var task: Task<Void, Never>?

    static func installIfRequested() {
        guard let path = ProcessInfo.processInfo.environment["SKINNYDIP_DRIVE"], !path.isEmpty else { return }
        task = Task { @MainActor in await runFile(URL(fileURLWithPath: path)) }
    }

    private static func window(opening path: String) -> NSWindow? {
        let wanted = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
        return NSApp.windows.first { window in
            guard let document = window.windowController?.document as? NSDocument,
                  let url = document.fileURL else { return false }
            return url.standardizedFileURL.resolvingSymlinksInPath().path == wanted
        }
    }

    private static func runFile(_ url: URL) async {
        let resultURL = URL(fileURLWithPath: url.path + ".result.json")
        func write(_ result: DriveResult) {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let data = try? encoder.encode(result) { try? data.write(to: resultURL, options: .atomic) }
        }
        let script: DriveScript
        do {
            script = try DriveScript.parse(try Data(contentsOf: url))
        } catch {
            write(DriveResult(state: "done", ok: false, error: "cannot read \(url.path): \(error)"))
            return
        }
        // Wait for a document window whose editor is wired up. `--open` names the
        // file in a sidecar; drive that window even if a restored Tab is in front.
        let openedPath = (try? String(contentsOf: URL(fileURLWithPath: url.path + ".open"), encoding: .utf8))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        var target: NSWindow?
        for _ in 0..<120 {
            if let openedPath, let window = Self.window(opening: openedPath),
               let editor = DriveExecutor.findEditor(in: window), editor.editorCoordinator != nil {
                window.makeKeyAndOrderFront(nil)
                target = window
                break
            }
            if openedPath == nil, let window = DocumentTabs.frontDocumentTab(),
               let editor = DriveExecutor.findEditor(in: window), editor.editorCoordinator != nil {
                target = window
                break
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
        guard let target else {
            let which = openedPath.map { " for \($0)" } ?? ""
            write(DriveResult(state: "done", ok: false, error: "no editor window\(which) after 60 s"))
            if script.quit { NSApp.terminate(nil) }
            return
        }
        // Let the window settle (restore, tab strip) before the first step.
        try? await Task.sleep(for: .seconds(1))
        // `--open` pins the script to that file's window. Otherwise follow whichever
        // Tab is in front, including one the script itself just opened.
        let executor = DriveExecutor {
            openedPath == nil ? DocumentTabs.frontDocumentTab() : target
        }
        executor.onUpdate = { write($0) }
        await executor.run(script)
        if script.quit {
            try? await Task.sleep(for: .milliseconds(300))
            NSApp.terminate(nil)
        }
    }
}
#endif
