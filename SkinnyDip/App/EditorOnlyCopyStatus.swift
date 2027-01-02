#if os(macOS)
import Combine
import MarkdownCore
import SwiftUI

@MainActor
final class EditorOnlyCopyStatusModel: ObservableObject {
    @Published private(set) var confirmation: String?
    @Published private(set) var omissions: [CopyOmission]?
    @Published private(set) var omissionsExpanded = false
    private let documentID: () -> UUID
    private let acceptsHTML: Bool
    private var subscription: AnyCancellable?
    private var failureSubscription: AnyCancellable?
    private var clearTask: Task<Void, Never>?
    /// A binding flush that belongs to the copy about to be written is not an
    /// independent later edit. Consume its invalidation once, whether it arrives
    /// during preparation or after CopyFeedback has posted its new omissions.
    private var preparedSource: String?

    init(documentID: @escaping () -> UUID, acceptsHTML: Bool = false) {
        self.documentID = documentID
        self.acceptsHTML = acceptsHTML
        subscription = NotificationCenter.default.publisher(for: .skinnyDipDidCopy)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] note in self?.receive(note) }
        failureSubscription = NotificationCenter.default.publisher(for: .skinnyDipCopyFailed)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] note in self?.receiveCopyFailure(note) }
    }

    private func receiveCopyFailure(_ notification: Notification) {
        // A failed retry must not leave a previous success or its omissions on
        // screen. A failure for another document, or a paste failure, changes none.
        guard notification.object as? UUID == documentID() else { return }
        confirmation = nil
        omissions = nil
        omissionsExpanded = false
        clearTask?.cancel()
    }

    private func receive(_ notification: Notification) {
        // Every successful copy of this document supersedes its omission report.
        // A plain ⌘C still has its existing Preview confirmation, not these details.
        guard let event = CopyFeedback.event(in: notification, documentID: documentID()) else { return }

        if event.kind == .markdown {
            omissions = nil
            omissionsExpanded = false
            return
        }
        guard event.kind == .richText || acceptsHTML && event.kind == .html else { return }
        confirmation = event.confirmation
        omissions = event.omissions.isEmpty ? nil : event.omissions
        omissionsExpanded = false
        clearTask?.cancel()
        clearTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_400_000_000)
            guard !Task.isCancelled else { return }
            self?.confirmation = nil
        }
    }

    func toggleOmissionDetails() {
        guard omissions != nil else { return }
        omissionsExpanded.toggle()
    }

    func dismissOmissions() {
        omissions = nil
        omissionsExpanded = false
    }

    func preparedForCopy(_ source: CopySource) -> CopySource {
        preparedSource = source.markdown
        return source
    }

    func sourceDidChange(_ markdown: String) {
        defer { preparedSource = nil }
        guard preparedSource != markdown else { return }
        dismissOmissions()
    }

    deinit { clearTask?.cancel() }
}

/// Visual confirmation for ⇧⌘C when the Preview's Copy button is hidden.
/// The document owns one model so the hidden Preview cannot steal its notices.
/// VoiceOver is already announced once by CopyFeedback; this is a quiet status,
/// not another control or an additional accessibility announcement.
struct EditorOnlyCopyStatus: View {
    @Environment(\.metrics) private var metrics
    let theme: ResolvedTheme
    @ObservedObject var model: EditorOnlyCopyStatusModel
    var receiver = "Editor"
    var showsConfirmation = true
    var body: some View {
        VStack(alignment: .trailing, spacing: metrics.chipPaddingV) {
            if let omissions = model.omissions {
                CopyOmissionNotice(
                    theme: theme,
                    omissions: omissions,
                    receiver: receiver,
                    expanded: model.omissionsExpanded,
                    onToggle: model.toggleOmissionDetails,
                    onDismiss: model.dismissOmissions
                )
                    .accessibilityIdentifier("SkinnyEditorCopyOmissionNotice")
            }
            if showsConfirmation, let confirmation = model.confirmation {
                Label(confirmation, systemImage: "checkmark")
                    .font(.system(size: metrics.captionFont, weight: .semibold))
                    .padding(.horizontal, metrics.chipPaddingH)
                    .frame(height: metrics.copyHeight)
                    .foregroundStyle(Color(theme.foreground))
                    .background(Color(theme.code), in: Capsule())
                    .overlay(Capsule().stroke(Color(theme.border), lineWidth: metrics.borderWidth))
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
                    .shadow(color: .black.opacity(0.1), radius: 3, y: 1)
                    .transition(.opacity.animation(.easeInOut(duration: 0.16)))
            }
        }
        .padding(.bottom, metrics.cardPadding + metrics.cardGap)
    }
}
#endif
