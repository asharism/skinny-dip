#if os(macOS)
import AppKit
import SwiftUI

enum PasteFailureStatus {
    static let message = "Can’t paste this content"

    static func post(documentID: UUID?) {
        FailureFeedback.post(message, documentID: documentID, name: .skinnyDipPasteFailed)
    }
}

enum CopyFailureStatus {
    static let message = "Copy failed. Try again."

    static func post(documentID: UUID?) {
        FailureFeedback.post(message, documentID: documentID, name: .skinnyDipCopyFailed)
    }
}

/// The one visual host and one explicit VoiceOver announcement shared by copy
/// and paste failures at the document shell, including a maximized Preview.
/// This is not an additional automatic announcement.
private enum FailureFeedback {
    static func post(_ message: String, documentID: UUID?, name: Notification.Name) {
        NotificationCenter.default.post(name: name, object: documentID, userInfo: ["message": message])
        NSAccessibility.post(
            element: NSApp as Any,
            notification: .announcementRequested,
            userInfo: [
                .announcement: message,
                .priority: NSAccessibilityPriorityLevel.high.rawValue,
            ]
        )
    }
}

extension Notification.Name {
    static let skinnyDipCopyFailed = Notification.Name("skinnyDipCopyFailed")
}

/// A copy or paste failure belongs to the attempted document, never to menu
/// availability. The existing host presents the typed message for that document.
struct PasteFailureFeedbackHost: ViewModifier {
    @Environment(\.metrics) private var metrics
    @State private var message: String?
    @State private var isCopyFailure = false
    @State private var clearTask: Task<Void, Never>?
    let documentID: UUID

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            if let message {
                Text(message)
                    .font(.system(size: metrics.captionFont, weight: .medium))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.bottom, 16)
                    // The explicit announcement avoids reading this transient view twice.
                    .accessibilityHidden(true)
            }
        }
        .onReceive(
            NotificationCenter.default.publisher(for: .skinnyDipPasteFailed)
                .merge(with: NotificationCenter.default.publisher(for: .skinnyDipCopyFailed))
        ) { note in
            guard note.object as? UUID == documentID else { return }
            isCopyFailure = note.name == .skinnyDipCopyFailed
            let fallback = isCopyFailure ? CopyFailureStatus.message : PasteFailureStatus.message
            message = note.userInfo?["message"] as? String ?? fallback
            clearTask?.cancel()
            clearTask = Task {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                guard !Task.isCancelled else { return }
                message = nil
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .skinnyDipDidCopy)) { note in
            // A successful retry supersedes its copy error, not a paste error or
            // a different document's failure. This clears state, not another
            // accessibility announcement.
            guard isCopyFailure,
                  CopyFeedback.message(in: note, documentID: documentID) != nil
            else { return }
            message = nil
            isCopyFailure = false
            clearTask?.cancel()
        }
        .onDisappear { clearTask?.cancel() }
    }
}

extension View {
    func pasteFailureFeedback(documentID: UUID) -> some View { modifier(PasteFailureFeedbackHost(documentID: documentID)) }
}
#endif
