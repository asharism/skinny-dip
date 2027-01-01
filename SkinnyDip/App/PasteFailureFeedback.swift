#if os(macOS)
import AppKit
import SwiftUI

enum PasteFailureStatus {
    static let message = "Can’t paste this content"

    static func post(documentID: UUID?) {
        NotificationCenter.default.post(name: .skinnyDipPasteFailed, object: documentID, userInfo: ["message": message])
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

/// A conversion failure belongs to the attempted Paste, never to menu availability.
/// Unlike clipboard copying, a failed paste leaves the document untouched.
struct PasteFailureFeedbackHost: ViewModifier {
    @Environment(\.metrics) private var metrics
    @State private var message: String?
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
        .onReceive(NotificationCenter.default.publisher(for: .skinnyDipPasteFailed)) { note in
            guard note.object as? UUID == documentID else { return }
            message = note.userInfo?["message"] as? String ?? PasteFailureStatus.message
            clearTask?.cancel()
            clearTask = Task {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                guard !Task.isCancelled else { return }
                message = nil
            }
        }
        .onDisappear { clearTask?.cancel() }
    }
}

extension View {
    func pasteFailureFeedback(documentID: UUID) -> some View { modifier(PasteFailureFeedbackHost(documentID: documentID)) }
}
#endif
