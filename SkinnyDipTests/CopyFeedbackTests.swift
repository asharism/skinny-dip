#if os(macOS)
import Foundation
import Testing
@testable import SkinnyDip

@MainActor
struct CopyFeedbackTests {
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
}
#endif
