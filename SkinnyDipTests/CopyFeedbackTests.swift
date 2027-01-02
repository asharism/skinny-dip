#if os(macOS)
import Foundation
import MarkdownCore
import SwiftUI
import Testing
@testable import SkinnyDip

@MainActor
struct CopyFeedbackTests {
    @Test func navigationDoesNotInventFeedbackForPlainCopyOrNoOmissions() {
        let id = UUID()
        let omissions = [CopyOmission(kind: .localImage, sourceLine: 2)]
        #expect(CopyFeedback.event(
            in: Notification(name: .skinnyDipDidCopy, userInfo: ["kind": "markdown", "documentID": id.uuidString, "omissions": omissions]),
            documentID: id
        )?.omissions.isEmpty == true)
        #expect(CopyFeedback.event(
            in: Notification(name: .skinnyDipDidCopy, userInfo: ["kind": "richText", "documentID": id.uuidString]),
            documentID: id
        )?.omissions.isEmpty == true)
    }

    @Test func richAndHTMLCopyCarryTheirExactOmissionAnalysis() {
        let id = UUID()
        let omissions = [CopyOmission(kind: .localImage, sourceLine: 2), CopyOmission(kind: .unsupportedLink, sourceLine: 7)]
        for kind in [CopyKind.richText, .html] {
            let event = CopyFeedback.event(
                in: Notification(name: .skinnyDipDidCopy, userInfo: ["kind": kind.rawValue, "documentID": id.uuidString, "omissions": omissions]),
                documentID: id
            )
            #expect(event?.confirmation == kind.confirmation)
            #expect(event?.omissions == omissions)
        }
    }

    @Test func omissionSummaryExplainsCountsAndAllDistinctSourceLines() {
        let summary = CopyOmissionSummary(omissions: [
            CopyOmission(kind: .localImage, sourceLine: 8),
            CopyOmission(kind: .unsupportedLink, sourceLine: 4),
            CopyOmission(kind: .localImage, sourceLine: 3),
            CopyOmission(kind: .localImage, sourceLine: 3),
        ])
        #expect(summary.lineCount == 3)
        #expect(summary.lines == [
            "3 images omitted → alt text · lines 3, 8",
            "1 unsupported link → text only · line 4",
        ])
        #expect(CopyOmissionSummary(omissions: []).lines.isEmpty)
    }

    @Test func nativeAccessibilityPressOpensAndDismissesTheActualDetails() async throws {
        let documentID = UUID()
        let model = EditorOnlyCopyStatusModel(documentID: { documentID })
        let theme = ThemeStore().resolved(
            mode: ThemeSelection.matchSystem,
            fixed: ThemeSelection.defaultLight,
            light: ThemeSelection.defaultLight,
            dark: ThemeSelection.defaultDark,
            systemIsDark: false
        )
        let view = NSHostingView(rootView: EditorOnlyCopyStatus(
            theme: theme,
            model: model,
            showsConfirmation: false
        ))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 200),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        defer { window.close() }
        window.orderFrontRegardless()
        let omissions = [CopyOmission(kind: .localImage, sourceLine: 2)]
        CopyFeedback.post(.richText, documentID: documentID, omissions: omissions)
        for _ in 0..<20 where model.omissions != omissions {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(model.omissions == omissions)
        view.layoutSubtreeIfNeeded()
        let disclosure = try #require(Self.copyAction(named: "What was simplified?", in: view))
        #expect(disclosure.accessibilityRole() == .button)
        #expect(disclosure.accessibilityIdentifier() == "SkinnyEditorCopyOmissionDisclosure")
        #expect(disclosure.accessibilityPerformPress())
        try await Task.sleep(for: .milliseconds(100))
        view.layoutSubtreeIfNeeded()
        let dismiss = try #require(Self.copyAction(named: "Dismiss copy simplification details", in: view))
        #expect(model.omissionsExpanded)
        #expect(disclosure.accessibilityValue() as? String == "Expanded, 1 source line")
        #expect(dismiss.accessibilityPerformPress())
        try await Task.sleep(for: .milliseconds(100))
        #expect(model.omissions == nil)
    }

    private static func copyAction(named label: String, in view: NSView) -> NSButton? {
        if let button = view as? NSButton, button.accessibilityLabel() == label { return button }
        return view.subviews.lazy.compactMap { copyAction(named: label, in: $0) }.first
    }

    @Test func manySourceLinesAreBoundedWithoutLosingConstructCounts() {
        let summary = CopyOmissionSummary(omissions: (1...200).map {
            CopyOmission(kind: .localImage, sourceLine: $0)
        })
        #expect(summary.lineCount == 200)
        #expect(summary.lines == ["200 images omitted → alt text · lines 1, 2, 3 … 198, 199, 200"])
    }

    @Test func editorOnlyConfirmationUsesRichCopyFeedbackOnly() {
        let id = UUID()
        let rich = CopyFeedback.message(
            in: Notification(name: .skinnyDipDidCopy, userInfo: ["kind": "richText", "documentID": id.uuidString]),
            documentID: id,
            kind: .richText
        )
        let plain = CopyFeedback.message(
            in: Notification(name: .skinnyDipDidCopy, userInfo: ["kind": "markdown", "documentID": id.uuidString]),
            documentID: id,
            kind: .richText
        )
        #expect(rich == CopyKind.richText.confirmation)
        #expect(plain == nil)
    }

    @Test func editorOnlyStatusFiltersKindAndDocumentAndExpires() async throws {
        let id = UUID()
        let status = EditorOnlyCopyStatusModel(documentID: { id })

        CopyFeedback.post(.markdown, documentID: id)
        CopyFeedback.post(.richText, documentID: UUID())
        try await Task.sleep(for: .milliseconds(50))
        #expect(status.confirmation == nil)

        CopyFeedback.post(.richText, documentID: id)
        for _ in 0..<20 where status.confirmation == nil {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(status.confirmation == "Copied rich text")

        for _ in 0..<30 where status.confirmation != nil {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(status.confirmation == nil)
    }

    @Test func editorOnlyStatusUsesTheCurrentScratchIdentity() async throws {
        let initial = UUID()
        let adopted = UUID()
        var current = initial
        let status = EditorOnlyCopyStatusModel(documentID: { current })

        CopyFeedback.post(.richText, documentID: adopted)
        try await Task.sleep(for: .milliseconds(50))
        #expect(status.confirmation == nil)

        current = adopted
        CopyFeedback.post(.richText, documentID: initial)
        try await Task.sleep(for: .milliseconds(50))
        #expect(status.confirmation == nil)

        CopyFeedback.post(.richText, documentID: adopted)
        for _ in 0..<20 where status.confirmation == nil {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(status.confirmation == "Copied rich text")
    }

    @Test func anotherDocumentCannotTriggerThisWindowsConfirmation() {
        #expect(CopyFeedback.message(
            in: Notification(name: .skinnyDipDidCopy, userInfo: ["kind": "richText", "documentID": UUID().uuidString]),
            documentID: UUID(),
            kind: .richText
        ) == nil)
    }

    @Test func omissionDetailsStayOptionalAndSurviveConfirmationExpiry() async throws {
        let id = UUID()
        let status = EditorOnlyCopyStatusModel(documentID: { id }, acceptsHTML: true)
        let expected = [CopyOmission(kind: .localImage, sourceLine: 3), CopyOmission(kind: .unsupportedLink, sourceLine: 7)]
        CopyFeedback.post(.richText, documentID: id, omissions: expected)
        for _ in 0..<20 where status.omissions == nil {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(status.omissions == expected)
        for _ in 0..<30 where status.confirmation != nil {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(status.confirmation == nil)
        #expect(status.omissions == expected)
        status.toggleOmissionDetails()
        #expect(status.omissionsExpanded)
        CopyFeedback.post(.richText, documentID: id, omissions: expected)
        try await Task.sleep(for: .milliseconds(50))
        #expect(!status.omissionsExpanded)
        status.toggleOmissionDetails()
        #expect(status.omissionsExpanded)
        CopyFeedback.post(.markdown, documentID: UUID(), omissions: expected)
        CopyFeedback.post(.html, documentID: UUID(), omissions: [CopyOmission(kind: .localImage, sourceLine: 99)])
        try await Task.sleep(for: .milliseconds(50))
        #expect(status.omissions == expected)
        status.dismissOmissions()
        #expect(status.omissions == nil)
        #expect(!status.omissionsExpanded)
    }

    @Test func copyFailureClearsStalePositiveFeedbackOnlyForItsDocument() async throws {
        let id = UUID()
        let other = UUID()
        let status = EditorOnlyCopyStatusModel(documentID: { id })
        let omissions = [CopyOmission(kind: .localImage, sourceLine: 3)]
        CopyFeedback.post(.richText, documentID: id, omissions: omissions)
        for _ in 0..<20 where status.confirmation == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(status.confirmation == CopyKind.richText.confirmation)
        #expect(status.omissions == omissions)
        status.toggleOmissionDetails()
        #expect(status.omissionsExpanded)

        CopyFailureStatus.post(documentID: other)
        PasteFailureStatus.post(documentID: id)
        try await Task.sleep(for: .milliseconds(50))
        #expect(status.confirmation == CopyKind.richText.confirmation)
        #expect(status.omissions == omissions)

        CopyFailureStatus.post(documentID: id)
        for _ in 0..<20 where status.confirmation != nil || status.omissions != nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(status.confirmation == nil)
        #expect(status.omissions == nil)
        #expect(!status.omissionsExpanded)
    }

    @Test func previewNoticesFollowCopiedResultsIncludingSelections() async throws {
        let id = UUID()
        let status = EditorOnlyCopyStatusModel(documentID: { id }, acceptsHTML: true)
        for _ in 0..<2 {
            CopyFeedback.post(.richText, documentID: id, omissions: [CopyOmission(kind: .localImage, sourceLine: 4)])
            try await Task.sleep(for: .milliseconds(50))
            #expect(status.omissions == [CopyOmission(kind: .localImage, sourceLine: 4)])
            CopyFeedback.post(.richText, documentID: id)
            try await Task.sleep(for: .milliseconds(50))
            #expect(status.omissions == nil)
            CopyFeedback.post(.html, documentID: id, omissions: [CopyOmission(kind: .unsupportedLink, sourceLine: 6)])
            try await Task.sleep(for: .milliseconds(50))
            #expect(status.omissions == [CopyOmission(kind: .unsupportedLink, sourceLine: 6)])
            status.dismissOmissions()
        }
        let editor = EditorOnlyCopyStatusModel(documentID: { id })
        CopyFeedback.post(.html, documentID: id, omissions: [CopyOmission(kind: .unsupportedLink, sourceLine: 6)])
        CopyFeedback.post(.markdown, documentID: id, omissions: [CopyOmission(kind: .localImage, sourceLine: 2)])
        try await Task.sleep(for: .milliseconds(50))
        #expect(editor.omissions == nil)
    }
}
#endif
