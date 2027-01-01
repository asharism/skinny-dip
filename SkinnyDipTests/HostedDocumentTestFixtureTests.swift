#if os(macOS) && DEBUG
import AppKit
import Testing
@testable import SkinnyDip

extension ScratchSessionIsolation {
/// Bounded owned-fixture probes, not a hosted-suite timing or stress suite.
@MainActor
@Suite(.serialized)
struct HostedDocumentTestFixtureTests {
    @Test func twoSameTitledGuidesCannotCrossTheirOwnersGroups() async throws {
        let first = HostedDocumentTestFixture()
        let second = HostedDocumentTestFixture()
        defer { #expect(first.closeOwnedDocuments()); #expect(second.closeOwnedDocuments()) }
        let original = try await first.makeHost(text: "First original\n")
        _ = try await second.makeHost(text: "Second original\n")
        let foreignWindow = try #require(second.group?.windows.first)
        #expect(foreignWindow.tabGroup !== original.window.tabGroup)

        // This older candidate has exactly the guide's title and text. It must
        // not satisfy discovery for the next opening in a different group.
        #expect(second.openGuide(in: foreignWindow))
        let foreign = try await second.waitForGuide()
        #expect(first.openGuide(in: original.window))
        let guide = try await first.waitForGuide()

        #expect(first.contains(guide.document))
        #expect(!second.contains(guide.document))
        #expect(guide.document !== foreign.document)
        #expect(ScratchSession.shared.scratchID(for: guide.document) != ScratchSession.shared.scratchID(for: foreign.document))
        #expect(foreign.editor.string == MarkdownQuickReferenceCommand.source)
        #expect(foreign.window.tabGroup === foreignWindow.tabGroup)
        #expect(await first.tearDown())
        #expect(await second.tearDown())
    }

    @Test func teardownAfterBodyFailureClosesReplacedGuideAndDiscardsItsIdentity() async throws {
        let fixture = HostedDocumentTestFixture()
        defer { #expect(fixture.closeOwnedDocuments()) }
        var firstDocument: NSDocument?
        var guideDocument: NSDocument?
        var guideID: UUID?
        do {
            let original = try await fixture.makeHost(text: "Original\n")
            #expect(fixture.openGuide(in: original.window))
            let guide = try await fixture.waitForGuide()
            firstDocument = original.document
            guideDocument = guide.document
            guideID = ScratchSession.shared.scratchID(for: guide.document)
            throw IntentionalBodyFailure()
        } catch is IntentionalBodyFailure {}

        #expect(await fixture.tearDown())
        #expect(firstDocument?.windowControllers.isEmpty == true)
        #expect(guideDocument?.windowControllers.isEmpty == true)
        let id = try #require(guideID)
        #expect(!(try ScratchSession.shared.store.open()).contains { $0.id == id })
        #expect(!ScratchSession.shared.unflushed.contains(id))
    }

    @Test func teardownResolvesAPendingGuideWithoutAWindow() async throws {
        var pendingGuidesBeforeTeardown = 0
        let fixture = HostedDocumentTestFixture()
        defer { #expect(fixture.closeOwnedDocuments()) }
        do {
            let original = try await fixture.makeHost(text: "Original\n")
            #expect(fixture.queueGuide(in: original.window))
            // Let the normal deferred callback run, but intentionally do not wait
            // for its replacement window or Scratch binding. Teardown owns both.
            try await Task.sleep(for: .milliseconds(20))
            pendingGuidesBeforeTeardown = fixture.pendingGuides
            #expect(fixture.documents.count == 1)
            throw IntentionalBodyFailure()
        } catch is IntentionalBodyFailure {}

        #expect(await fixture.tearDown())
        #expect(pendingGuidesBeforeTeardown == 1)
        #expect(fixture.documents.count >= 2)
        #expect(fixture.documents.values.allSatisfy { $0.windowControllers.isEmpty })
        #expect(fixture.scratchIDs.allSatisfy { id in
            !ScratchSession.shared.unflushed.contains(id)
        })
    }
}

private struct IntentionalBodyFailure: Error {}
}
#endif
