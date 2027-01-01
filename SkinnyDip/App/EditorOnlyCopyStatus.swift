#if os(macOS)
import Combine
import MarkdownCore
import SwiftUI

@MainActor
final class EditorOnlyCopyStatusModel: ObservableObject {
    @Published private(set) var confirmation: String?
    private let documentID: () -> UUID
    private var subscription: AnyCancellable?
    private var clearTask: Task<Void, Never>?

    init(documentID: @escaping () -> UUID) {
        self.documentID = documentID
        subscription = NotificationCenter.default.publisher(for: .skinnyDipDidCopy)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] note in self?.receive(note) }
    }

    private func receive(_ notification: Notification) {
        guard let message = CopyFeedback.message(
            in: notification, documentID: documentID(), kind: .richText
        ) else { return }
        confirmation = message
        clearTask?.cancel()
        clearTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_400_000_000)
            guard !Task.isCancelled else { return }
            self?.confirmation = nil
        }
    }

    deinit { clearTask?.cancel() }
}

/// Visual confirmation for ⇧⌘C when the Preview's Copy button is hidden.
/// VoiceOver is already announced once by CopyFeedback; this is a quiet status,
/// not another control or an additional accessibility announcement.
struct EditorOnlyCopyStatus: View {
    @Environment(\.metrics) private var metrics
    let theme: ResolvedTheme
    @StateObject private var model: EditorOnlyCopyStatusModel

    init(theme: ResolvedTheme, document: Binding<MarkdownDocument>, localID: UUID) {
        self.theme = theme
        // The initially local ID can be replaced when a Scratch Document is adopted or saved.
        // Consult only the Binding here; do not capture the View's StateObject in its own closure.
        _model = StateObject(wrappedValue: EditorOnlyCopyStatusModel(documentID: {
            document.wrappedValue.scratchID ?? localID
        }))
    }

    var body: some View {
        ZStack {
            if let confirmation = model.confirmation {
                Label(confirmation, systemImage: "checkmark")
                    .font(.system(size: metrics.captionFont, weight: .semibold))
                    .padding(.horizontal, metrics.chipPaddingH)
                    .frame(height: metrics.copyHeight)
                    .foregroundStyle(Color(theme.foreground))
                    .background(Color(theme.code), in: Capsule())
                    .overlay(Capsule().stroke(Color(theme.border), lineWidth: metrics.borderWidth))
                    .shadow(color: .black.opacity(0.1), radius: 3, y: 1)
                    .padding(.bottom, metrics.cardPadding + metrics.cardGap)
                    .transition(.opacity.animation(.easeInOut(duration: 0.16)))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }
}
#endif
