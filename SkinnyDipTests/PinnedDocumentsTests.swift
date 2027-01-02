#if os(macOS) && DEBUG
import AppKit
import Testing
import MarkdownCore
@testable import SkinnyDip

extension ScratchSessionIsolation {
/// Pinned Documents (#136): closing a pinned Tab unpins it, quitting doesn't,
/// and Scratch Documents can't be pinned. These open real documents in the test
/// host and give `PinnedDocuments` a store of their own, so the app's pins are
/// never touched.
@MainActor
@Suite(.serialized)
struct PinnedDocumentsTests {
    @Test func closingAPinnedTabUnpinsIt() async throws {
        try await withPinnedFile { document, window, url, store, _ in
            #expect(PinnedDocuments.shared.isPinned(window))
            ScratchSession.shared.isTerminating = false
            document.close()
            try await Task.sleep(for: .milliseconds(50))
            #expect(!store.isPinned(url))
        }
    }

    @Test func quittingKeepsThePin() async throws {
        try await withPinnedFile { document, _, url, store, _ in
            ScratchSession.shared.isTerminating = true
            defer { ScratchSession.shared.isTerminating = false }
            document.close()
            try await Task.sleep(for: .milliseconds(50))
            #expect(store.isPinned(url))
        }
    }

    @Test func scratchDocumentsCannotBePinned() async throws {
        let store = Self.isolatedStore()
        let previous = PinnedDocuments.shared.store
        PinnedDocuments.shared.store = store
        defer { PinnedDocuments.shared.store = previous }
        let before = Set(NSApp.windows.map(ObjectIdentifier.init))
        DocumentTabs.newDocument(in: nil)
        let window = try #require(NSApp.windows.first {
            !before.contains(ObjectIdentifier($0)) && $0.windowController?.document is NSDocument
        })
        let document = try #require(window.windowController?.document as? NSDocument)
        defer {
            if let id = ScratchSession.shared.scratchID(for: document) { ScratchSession.shared.discardScratch(id: id) }
            document.close()
        }
        #expect(!PinnedDocuments.shared.canPin(window))
        PinnedDocuments.shared.toggle(window)
        #expect(store.urls.isEmpty)
    }

    @Test func pinningMovesTheTabToTheLeft() async throws {
        let store = Self.isolatedStore()
        let previous = PinnedDocuments.shared.store
        PinnedDocuments.shared.store = store
        defer { PinnedDocuments.shared.store = previous }
        let first = try Self.makeFile("first\n")
        let second = try Self.makeFile("second\n")
        let host = try await Self.open(first)
        let hostWindow = try #require(host.windowControllers.first?.window)
        let tab = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<NSDocument, Error>) in
            DocumentTabs.open([second], in: hostWindow, at: nil) {
                if let document = NSDocumentController.shared.document(for: second) {
                    continuation.resume(returning: document)
                } else {
                    continuation.resume(throwing: CocoaError(.fileReadUnknown))
                }
            }
        }
        defer {
            tab.close()
            host.close()
            try? FileManager.default.removeItem(at: first)
            try? FileManager.default.removeItem(at: second)
        }
        let tabWindow = try #require(tab.windowControllers.first?.window)
        let group = try #require(hostWindow.tabGroup)
        // Other suites can leave Tabs in this group; the new one is not first.
        #expect(group.windows.first !== tabWindow)

        PinnedDocuments.shared.toggle(tabWindow)

        #expect(group.windows.firstIndex { $0 === tabWindow } == 0)
        #expect(store.isPinned(second))
        PinnedDocuments.shared.toggle(tabWindow)
        #expect(!store.isPinned(second))
    }

    @Test func failedNewPinPresentsErrorWithoutChangingTabStateAndCanRetry() async throws {
        let suiteName = "PinnedDocumentsTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let bookmarks = ThrowingPinBookmarks()
        let store = PinStore(defaults: defaults, bookmarks: bookmarks)
        let pins = PinnedDocuments.shared
        let previousStore = pins.store
        let previousPresenter = pins.pinErrorPresenter
        pins.store = store
        var presentations: [(error: NSError, window: ObjectIdentifier)] = []
        pins.pinErrorPresenter = { error, window in
            presentations.append((error as NSError, ObjectIdentifier(window)))
        }
        defer {
            pins.pinErrorPresenter = previousPresenter
            pins.store = previousStore
        }

        let first = try Self.makeFile("first\n")
        let second = try Self.makeFile("second\n")
        let host = try await Self.open(first)
        let hostWindow = try #require(host.windowControllers.first?.window)
        let tab = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<NSDocument, Error>) in
            DocumentTabs.open([second], in: hostWindow, at: 0) {
                if let document = NSDocumentController.shared.document(for: second) {
                    continuation.resume(returning: document)
                } else {
                    continuation.resume(throwing: CocoaError(.fileReadUnknown))
                }
            }
        }
        defer {
            tab.close()
            host.close()
            try? FileManager.default.removeItem(at: first)
            try? FileManager.default.removeItem(at: second)
        }
        let tabWindow = try #require(tab.windowControllers.first?.window)
        let group = try #require(hostWindow.tabGroup)
        try store.pin(first)
        try await activateAndFocus(hostWindow)
        try await refreshForeground(hostWindow)

        let pinsBefore = store.urls
        let orderBefore = group.windows.map(ObjectIdentifier.init)
        #expect(orderBefore.first == ObjectIdentifier(tabWindow))
        let frontBefore = pins.front
        let selectedBefore = group.selectedWindow
        let documentURLBefore = tab.fileURL
        let failure = CocoaError(.fileWriteNoPermission)
        bookmarks.error = failure

        pins.toggle(tabWindow)

        #expect(presentations.count == 1)
        #expect(presentations.first?.error.domain == (failure as NSError).domain)
        #expect(presentations.first?.error.code == (failure as NSError).code)
        #expect(presentations.first?.window == ObjectIdentifier(tabWindow))
        // Returning from the seam exercises no dialog code; Captain verifies
        // actual presentation and dismissal. This branch itself changes no state.
        try await refreshForeground(hostWindow)
        #expect(store.urls == pinsBefore)
        #expect(group.windows.map(ObjectIdentifier.init) == orderBefore)
        #expect(group.selectedWindow === selectedBefore)
        #expect(pins.front == frontBefore)
        #expect(tab.fileURL == documentURLBefore)
        #expect(!store.isPinned(second))

        // Choosing the same existing Pin Tab command again reaches the same URL.
        bookmarks.error = nil
        pins.toggle(tabWindow)
        #expect(store.urls == pinsBefore + [second])
        #expect(store.isPinned(second))
        #expect(presentations.count == 1)
        let hostID = ObjectIdentifier(hostWindow)
        let expectedOrder = [hostID] + orderBefore.filter { $0 != hostID }
        #expect(group.windows.map(ObjectIdentifier.init) == expectedOrder)
        #expect(group.selectedWindow === tabWindow)

        // A deliberate change to the alert target before completion is not an
        // automatic selection to undo. This direct check makes no UI-pass claim.
        let originalResponder = hostWindow.firstResponder
        group.selectedWindow = tabWindow
        PinnedDocuments.restorePinFailureFocus(
            on: tabWindow,
            selected: hostWindow,
            group: group,
            sheet: nil,
            responder: originalResponder
        )
        #expect(group.selectedWindow === tabWindow)
    }

    @Test func pinFailureProvidesLocalizedFallbackAndRetryGuidance() {
        let generic = NSError(domain: "PinStoreTests", code: 41)
        let fallback = PinnedDocuments.pinFailure(generic)
        #expect(fallback.domain == generic.domain)
        #expect(fallback.code == generic.code)
        #expect(fallback.localizedDescription == "Couldn’t Pin Tab")
        #expect(fallback.localizedRecoverySuggestion == "Choose Pin Tab again to retry.")

        let specific = NSError(
            domain: "PinStoreTests", code: 42,
            userInfo: [NSLocalizedDescriptionKey: "The bookmark could not be created."]
        )
        #expect(PinnedDocuments.pinFailure(specific).localizedDescription == "The bookmark could not be created.")
        #expect(PinnedDocuments.pinFailure(specific).localizedRecoverySuggestion == "Choose Pin Tab again to retry.")

        let reason = NSError(
            domain: "PinStoreTests", code: 43,
            userInfo: [NSLocalizedFailureReasonErrorKey: "The security scope was denied."]
        )
        #expect(PinnedDocuments.pinFailure(reason).localizedDescription == reason.localizedDescription)

        let cocoa = NSError(domain: NSCocoaErrorDomain, code: CocoaError.fileWriteNoPermission.rawValue)
        #expect(PinnedDocuments.pinFailure(cocoa).localizedDescription == cocoa.localizedDescription)

        let unknownCocoa = NSError(domain: NSCocoaErrorDomain, code: 999_999)
        #expect(PinnedDocuments.pinFailure(unknownCocoa).localizedDescription == "Couldn’t Pin Tab")
    }

    @Test func frontPinFailureShowsAndDismissesAlertBeforeSameCommandRetry() async throws {
        try await exerciseProductionPinFailure(background: false)
    }

    @Test func backgroundPinFailureShowsAndDismissesAlertBeforeSameCommandRetry() async throws {
        try await exerciseProductionPinFailure(background: true)
    }

    // MARK: Helpers

    /// Invokes the production File or context-menu action, not a substituted alert.
    /// Announcement observations prove emission, not audible VoiceOver output.
    private func exerciseProductionPinFailure(background: Bool) async throws {
        let cause: Error = background
            ? NSError(domain: "PinStoreTests", code: 41)
            : CocoaError(.fileWriteNoPermission)
        let bookmarks = ThrowingPinBookmarks()
        let announcements = UnsafeMutablePointer<[String]>.allocate(capacity: 1)
        announcements.initialize(to: [])
        defer {
            announcements.deinitialize(count: 1)
            announcements.deallocate()
        }
        let notificationName = NSAccessibility.Notification.announcementRequested.rawValue as CFString
        var optionalAccessibilityObserver: AXObserver?
        #expect(AXObserverCreateWithInfoCallback(ProcessInfo.processInfo.processIdentifier, { _, _, _, info, refcon in
            guard let refcon,
                  let text = (info as NSDictionary)[NSAccessibility.NotificationUserInfoKey.announcement.rawValue] as? String else { return }
            pinAnnouncementLock.withLock {
                refcon.assumingMemoryBound(to: [String].self).pointee.append(text)
            }
        }, &optionalAccessibilityObserver) == .success, "AXObserver could not observe Pin Tab's real accessibility emission")
        let accessibilityObserver = try #require(optionalAccessibilityObserver)
        let application = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
        let source = AXObserverGetRunLoopSource(accessibilityObserver)
        defer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            AXObserverRemoveNotification(accessibilityObserver, application, notificationName)
        }
        #expect(AXObserverAddNotification(accessibilityObserver, application, notificationName, announcements) == .success,
                "AXObserver could not register the application's announcement notification")
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        func emittedAnnouncements() -> [String] {
            pinAnnouncementLock.withLock { announcements.pointee }
        }
        try await withPinnedFile(bookmarks: bookmarks) { _, hostWindow, pinnedURL, store, defaults in
            let url = try Self.makeFile(background ? "background" : "front")
            defer { try? FileManager.default.removeItem(at: url) }
            let document = try await Self.open(url, in: hostWindow, at: background ? 0 : nil)
            defer { document.close() }
            let window = try #require(document.windowControllers.first?.window)
            do {
                let group = try #require(window.tabGroup)
                #expect(group === hostWindow.tabGroup)
                let selected = background ? hostWindow : window
                let focusBefore = try await activateAndFocus(selected)
                try await refreshForeground(selected)
                let model = try #require(WindowTabModel.attached(to: hostWindow))
                let pinsBefore = store.urls
                let orderBefore = group.windows.map(ObjectIdentifier.init)
                let urlBefore = document.fileURL
                try #require(group.selectedWindow === selected, "the target Tab changed before Pin Tab was invoked")
                try #require(pinsBefore == [pinnedURL], "the isolated pin store was not initialized")
                if background {
                    try #require(orderBefore.first == ObjectIdentifier(window), "the background target was not first in pin order")
                }
                let expectedMessage = background
                    ? "Couldn’t Pin Tab"
                    : (cause as NSError).localizedDescription
                let retryGuidance = "Choose Pin Tab again to retry."

                // File's ShellCommands action calls toggleFront; TabStrip's menu
                // invokes this shared handler with the shell-attached model.
                // Menu-item wiring itself is outside this handler-level test.
                @MainActor func invokePinTab(
                    expectedSheet: NSWindow?,
                    expectedFocus: NSResponder? = nil,
                    expectedOrder: [ObjectIdentifier]
                ) async throws {
                    let requiredFocus = expectedFocus ?? focusBefore
                    try #require(store.urls == pinsBefore, "the failed-Pin store changed before the next invocation")
                    try #require(group.windows.map(ObjectIdentifier.init) == expectedOrder,
                                 "the Tab order changed before the next invocation")
                    try #require(document.fileURL == urlBefore, "the target document moved before the next invocation")
                    try #require(await Self.until {
                        let correctTarget = background
                            ? WindowTabModel.attached(to: hostWindow) === model
                            : DocumentTabs.frontDocumentTab() === window
                        let correctSheet = expectedSheet.map { sheet in
                            window.attachedSheet === sheet && sheet.isVisible
                                && sheet.sheetParent === window && window.sheets == [sheet]
                        } ?? (window.attachedSheet == nil
                            && NSApp.keyWindow === selected
                            && selected.firstResponder === requiredFocus)
                        return correctTarget && correctSheet && group.selectedWindow === selected
                    }, "Pin Tab's exact target, sheet, selection, or focus prerequisite was not met")
                    if background {
                        model.togglePin(ObjectIdentifier(window))
                    } else {
                        PinnedDocuments.shared.toggleFront()
                    }
                }
                func expectUnchangedSelectionAndOrder() {
                    #expect(store.urls == pinsBefore)
                    #expect(group.windows.map(ObjectIdentifier.init) == orderBefore)
                    #expect(group.selectedWindow === selected)
                    #expect(document.fileURL == urlBefore)
                }

                bookmarks.error = cause
                let completionGeneration = PinnedDocuments.shared.pinFailureFocusCompletionCount
                try await invokePinTab(expectedSheet: nil, expectedOrder: orderBefore)

                try #require(await Self.until {
                    guard let sheet = window.attachedSheet else { return false }
                    return sheet.isVisible && sheet.sheetParent === window
                }, "the production Pin Tab error sheet did not become visible on its target")
                let sheet = try #require(window.attachedSheet)
                #expect(sheet is NSPanel)
                #expect(sheet.sheetParent === window)
                #expect(sheet.isVisible)
                #expect(window.sheets == [sheet])
                if background { #expect(hostWindow.attachedSheet == nil) }
                let text = Self.textLabels(in: sheet)
                #expect(text.contains(expectedMessage))
                #expect(text.contains(retryGuidance))
                if !background {
                    #expect(expectedMessage != "Couldn’t Pin Tab")
                    #expect(expectedMessage == CocoaError(.fileWriteNoPermission).localizedDescription)
                }
                expectUnchangedSelectionAndOrder()
                let attempts = bookmarks.requests.count

                // AppKit queues noncritical sheets; it cannot be allowed to repeat
                // the bookmark attempt or queue a second alert behind the first.
                if !background { try #require(DocumentTabs.frontDocumentTab() === window) }
                try await invokePinTab(expectedSheet: sheet, expectedOrder: orderBefore)
                #expect(bookmarks.requests.count == attempts)
                #expect(window.attachedSheet === sheet)
                #expect(window.sheets == [sheet])
                expectUnchangedSelectionAndOrder()
                #expect(await Self.until { !emittedAnnouncements().isEmpty })
                #expect(emittedAnnouncements() == ["\(expectedMessage) \(retryGuidance)"])
                let dismissButton: NSButton = try #require(firstHostedView(in: sheet))
                #expect(dismissButton.isEnabled)

                // Use the real implicit OK control; NSAlert.buttons excludes it.
                dismissButton.performClick(nil)
                try #require(await Self.until {
                    window.attachedSheet == nil && !sheet.isVisible
                        && sheet.sheetParent == nil && window.sheets.isEmpty
                }, "Pin Tab's real alert control did not finish dismissing its sheet")
                try await Self.afterDeferredPinFailureCompletion(on: window, after: completionGeneration)
                #expect(window.sheets.isEmpty)
                try #require(await Self.until {
                    NSApp.keyWindow === selected && selected.firstResponder === focusBefore
                }, "the real OK control did not restore the original key window and editor")
                expectUnchangedSelectionAndOrder()

                // Only the injected bookmark failure changes. The same production
                // command performs the persisted retry after the sheet is entirely gone.
                bookmarks.error = nil
                try await invokePinTab(expectedSheet: nil, expectedOrder: orderBefore)
                #expect(bookmarks.requests.count == attempts + 1)
                try #require(store.urls == pinsBefore + [url], "the persisted retry must succeed before further Pin commands")
                #expect(store.isPinned(url))
                // A new store reads the isolated persisted defaults, not the live array.
                #expect(PinStore(defaults: defaults, bookmarks: bookmarks).resolveAll() == pinsBefore + [url])
                #expect(window.attachedSheet == nil)
                let targetID = ObjectIdentifier(window)
                let expectedOrder = [ObjectIdentifier(hostWindow), targetID] + orderBefore.filter {
                    $0 != ObjectIdentifier(hostWindow) && $0 != targetID
                }
                try #require(group.windows.map(ObjectIdentifier.init) == expectedOrder,
                             "the retry's Tab order must be correct before further Pin commands")
                try #require(group.selectedWindow === window,
                             "the retry's selected Tab must be correct before further Pin commands")
                #expect(emittedAnnouncements().count == 1)

                if background {
                    // Exercise a second real failure after the intact original
                    // automatic-selection/focus checks and successful retry above.
                    model.togglePin(ObjectIdentifier(window))
                    try #require(store.urls == pinsBefore, "the second failure requires the retry's new pin to be removed")
                    let focusForDeliberateSelection = try await activateAndFocus(selected)
                    try await refreshForeground(selected)
                    bookmarks.error = cause
                    let intentionalCompletionGeneration = PinnedDocuments.shared.pinFailureFocusCompletionCount
                    try await invokePinTab(
                        expectedSheet: nil,
                        expectedFocus: focusForDeliberateSelection,
                        expectedOrder: expectedOrder
                    )
                    try #require(await Self.until {
                        guard let sheet = window.attachedSheet else { return false }
                        return sheet.isVisible && sheet.sheetParent === window
                    }, "the deliberate-selection Pin error did not present on its target")
                    let intentionalSheet = try #require(window.attachedSheet)
                    #expect(group.selectedWindow === selected)
                    #expect(Self.textLabels(in: intentionalSheet).contains(expectedMessage))
                    #expect(Self.textLabels(in: intentionalSheet).contains(retryGuidance))

                    // Explicitly select the target to reach and dismiss its alert.
                    // Completion must neither reselect the original Tab nor restore
                    // its now-stale responder over this deliberate choice.
                    group.selectedWindow = window
                    window.makeKeyAndOrderFront(nil)
                    let intentionalFocus: NativeEditorTextView = try #require(firstHostedView(in: window))
                    _ = window.makeFirstResponder(intentionalFocus)
                    try #require(group.selectedWindow === window)
                    try #require(window.firstResponder === intentionalFocus,
                                 "the deliberate target's editor could not take focus")
                    #expect(window.attachedSheet === intentionalSheet)
                    let intentionalOK: NSButton = try #require(firstHostedView(in: intentionalSheet))
                    try #require(intentionalOK.isEnabled, "the intentional alert's OK control was not enabled")
                    intentionalOK.performClick(nil)
                    try #require(await Self.until {
                        window.attachedSheet == nil && !intentionalSheet.isVisible
                            && intentionalSheet.sheetParent == nil && window.sheets.isEmpty
                    }, "the deliberately selected Pin alert did not finish dismissing")
                    try await Self.afterDeferredPinFailureCompletion(
                        on: window,
                        after: intentionalCompletionGeneration
                    )
                    try #require(group.selectedWindow === window, "Pin alert completion undid the deliberate Tab selection")
                    #expect(await Self.until {
                        NSApp.keyWindow === window && window.firstResponder === intentionalFocus
                    }, "Pin alert completion restored a stale key window or responder")
                    #expect(store.urls == pinsBefore)
                    #expect(group.windows.map(ObjectIdentifier.init) == expectedOrder)
                    #expect(document.fileURL == urlBefore)
                    #expect(await Self.until { emittedAnnouncements().count >= 2 })
                    #expect(emittedAnnouncements() == [
                        "\(expectedMessage) \(retryGuidance)",
                        "\(expectedMessage) \(retryGuidance)",
                    ])
                }
            } catch {
                await Self.cleanUpPinErrorSheet(on: window)
                throw error
            }
            await Self.cleanUpPinErrorSheet(on: window)
        }
    }

    /// An unchanged published Bool cannot prove this scheduled refresh executed.
    /// The DEBUG observer exposes the completed refresh's generation and exact target.
    private func refreshForeground(_ window: NSWindow) async throws {
        let pins = PinnedDocuments.shared
        let generation = pins.frontRefreshCount
        pins.scheduleFrontRefresh()
        try #require(await Self.until {
            pins.frontRefreshCount > generation
                && pins.refreshedFrontWindow == ObjectIdentifier(window)
                && DocumentTabs.frontDocumentTab() === window
                && pins.front.canPin
                && pins.front.isPinned == pins.isPinned(window)
        }, "the scheduled foreground refresh did not complete for the exact target")
    }

    /// Establishes both native Tab selection and the File command's foreground target.
    /// A failed prerequisite throws instead of sending a Pin command to another Tab.
    /// The bounded changing-state trace separates an app/document activation failure
    /// from an absent/unready/refusing native Editor or attached Sheet; it never
    /// waives a prerequisite.
    @discardableResult
    private func activateAndFocus(_ window: NSWindow) async throws -> NSResponder? {
        let group = try #require(window.tabGroup)
        let runningApplication = NSRunningApplication.current
        var focusedEditor: NativeEditorTextView?
        var previousState: String?
        var observations: [String] = []
        var iteration = 0
        func identity(_ object: AnyObject?) -> String {
            object.map { String(describing: ObjectIdentifier($0)) + ":" + String(describing: type(of: $0)) } ?? "nil"
        }
        func observe(_ state: String) {
            guard state != previousState else { return }
            previousState = state
            observations.append(["iteration=", String(iteration), " ", state].joined())
            if observations.count > 12 { observations.removeFirst() }
        }
        let focused = await Self.until {
            iteration += 1
            let activationRequested = runningApplication.activate(options: [.activateAllWindows])
            group.selectedWindow = window
            window.makeKeyAndOrderFront(nil)
            focusedEditor = firstHostedView(in: window)
            let responderAccepted = focusedEditor.map { window.makeFirstResponder($0) } ?? false
            let frontWindow = DocumentTabs.frontDocumentWindow()
            let frontTab = DocumentTabs.frontDocumentTab()
            observe([
                "active=\(NSApp.isActive)",
                "activationRequested=\(activationRequested)",
                "runningActive=\(runningApplication.isActive)",
                "finishedLaunching=\(runningApplication.isFinishedLaunching)",
                "runningHidden=\(runningApplication.isHidden)",
                "frontmost=\(identity(NSWorkspace.shared.frontmostApplication))",
                "policy=\(NSApp.activationPolicy().rawValue)",
                "selected=\(group.selectedWindow === window)",
                "visible=\(window.isVisible)",
                "canBecomeKey=\(window.canBecomeKey)",
                "correctFront=\(frontTab === window)",
                "correctKey=\(NSApp.keyWindow === window)",
                "correctResponder=\(window.firstResponder === focusedEditor)",
                "responderAccepted=\(responderAccepted)",
                "editorAccepts=\(focusedEditor?.acceptsFirstResponder == true)",
                "editorAttached=\(focusedEditor?.window === window)",
                "editorCoordinatorPresent=\(focusedEditor?.editorCoordinator != nil)",
                "editorInGroup=\(focusedEditor?.window?.tabGroup === group)",
                "attachedSheet=\(identity(window.attachedSheet))",
                "attachedSheetVisible=\(window.attachedSheet?.isVisible == true)",
                "target=\(identity(window))",
                "key=\(identity(NSApp.keyWindow))",
                "main=\(identity(NSApp.mainWindow))",
                "frontWindow=\(identity(frontWindow))",
                "frontTab=\(identity(frontTab))",
                "firstResponder=\(identity(window.firstResponder))",
                "editor=\(identity(focusedEditor))",
            ].joined(separator: ";"))
            guard let focusedEditor else { return false }
            return NSApp.isActive
                && frontTab === window
                && NSApp.keyWindow === window
                && window.firstResponder === focusedEditor
        }
        try #require(
            focused,
            "the target Tab or editor could not become the foreground focus; last changing states: \(observations.joined(separator: " | "))"
        )
        return focusedEditor
    }

    /// Failure-path cleanup also uses the real control and waits for the sheet
    /// lifecycle; endSheet is the bounded final fallback for failed dismissal.
    private static func cleanUpPinErrorSheet(on window: NSWindow) async {
        guard let sheet = window.attachedSheet else { return }
        if let button: NSButton = firstHostedView(in: sheet) {
            button.performClick(nil)
        } else {
            Issue.record("Pin Tab's sheet had no OK control during cleanup")
            window.endSheet(sheet, returnCode: .abort)
        }
        if await until({ window.attachedSheet == nil && !sheet.isVisible }) { return }
        if let remaining = window.attachedSheet {
            window.endSheet(remaining, returnCode: .abort)
        }
        #expect(await until({ window.attachedSheet == nil && !sheet.isVisible }), "Pin Tab's cleanup left an alert attached")
    }

    private static func textLabels(in window: NSWindow) -> [String] {
        func find(_ view: NSView) -> [String] {
            let own = (view as? NSTextField).map { [$0.stringValue] } ?? []
            return own + view.subviews.flatMap(find)
        }
        return window.contentView.map(find)?.filter { !$0.isEmpty } ?? []
    }

    /// Sheet detachment does not prove its completion has run. Observe the actual
    /// deferred focus check for this exact alert before testing focus or retrying.
    private static func afterDeferredPinFailureCompletion(on window: NSWindow, after generation: Int) async throws {
        try #require(await until {
            PinnedDocuments.shared.pinFailureFocusCompletionCount > generation
                && PinnedDocuments.shared.pinFailureFocusCompletionWindow == ObjectIdentifier(window)
        }, "Pin Tab's deferred focus completion did not execute on its alert target")
    }

    /// All UI waits are bounded and return a failure instead of passing on timeout.
    private static func until(_ condition: @escaping () -> Bool, attempts: Int = 500) async -> Bool {
        for _ in 0..<max(1, attempts) {
            if condition() { return true }
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    private func withPinnedFile(
        bookmarks: PinBookmarking = PlainBookmarks(),
        _ body: @MainActor (NSDocument, NSWindow, URL, PinStore, UserDefaults) async throws -> Void
    ) async throws {
        let suiteName = "PinnedDocumentsTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = PinStore(defaults: defaults, bookmarks: bookmarks)
        let previous = PinnedDocuments.shared.store
        PinnedDocuments.shared.store = store
        defer { PinnedDocuments.shared.store = previous }
        let url = try Self.makeFile("pinned\n")
        defer { try? FileManager.default.removeItem(at: url) }
        let document = try await Self.open(url)
        defer { if !document.windowControllers.isEmpty { document.close() } }
        let window = try #require(document.windowControllers.first?.window)
        // The shell's close observer is what unpins; wait until it is attached.
        for _ in 0..<100 where WindowTabModel.attached(to: window) == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(WindowTabModel.attached(to: window) != nil)
        PinnedDocuments.shared.toggle(window)
        #expect(store.isPinned(url))
        try await body(document, window, url, store, defaults)
    }

    private static func isolatedStore() -> PinStore {
        PinStore(defaults: UserDefaults(suiteName: "PinnedDocumentsTests-\(UUID().uuidString)")!, bookmarks: PlainBookmarks())
    }

    private static func open(_ url: URL, in host: NSWindow, at index: Int?) async throws -> NSDocument {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<NSDocument, Error>) in
            DocumentTabs.open([url], in: host, at: index) {
                if let document = NSDocumentController.shared.document(for: url) {
                    continuation.resume(returning: document)
                } else {
                    continuation.resume(throwing: CocoaError(.fileReadUnknown))
                }
            }
        }
    }

    private static func makeFile(_ text: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pin-\(UUID().uuidString).md")
        try Data(text.utf8).write(to: url)
        return url
    }

    private static func open(_ url: URL) async throws -> NSDocument {
        try await withCheckedThrowingContinuation { continuation in
            NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { document, _, error in
                if let document {
                    continuation.resume(returning: document)
                } else {
                    continuation.resume(throwing: error ?? CocoaError(.fileReadUnknown))
                }
            }
        }
    }
}
}

private let pinAnnouncementLock = NSLock()

private final class ThrowingPinBookmarks: PinBookmarking {
    var error: Error?
    private(set) var requests: [URL] = []

    func bookmark(for url: URL) throws -> Data {
        requests.append(url)
        if let error { throw error }
        return Data(url.path.utf8)
    }

    func resolve(_ bookmark: Data) throws -> (url: URL, isStale: Bool) {
        (URL(fileURLWithPath: String(decoding: bookmark, as: UTF8.self)), false)
    }
}
#endif
