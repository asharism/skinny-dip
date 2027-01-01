#if os(macOS)
import Foundation

struct EditorViewport: Equatable {
    var topLine: Int
    var fraction: Double
}

/// Per-document link to the editor: the shell reads the cursor and viewport
/// the editor reports.
@MainActor
final class EditorController: ObservableObject {
    @Published var cursorUTF16 = 0
    /// Multi-Selection count (#119); the footer shows it while > 1.
    @Published var selectionCount = 1
    @Published var viewport = EditorViewport(topLine: 1, fraction: 0)
    /// Commit local text before a Preview rich/HTML copy reads the Source binding.
    weak var nativeTextView: NativeEditorTextView?
    func flushPendingEdit() { nativeTextView?.editorCoordinator?.flushPendingEdit() }
    /// Returns a just-committed local edit before its binding update reaches the shell.
    /// If there is no pending edit, preserve the binding's external-reload authority.
    func preparedSource(fallback: @autoclosure () -> String) -> String {
        nativeTextView?.editorCoordinator?.flushPendingEdit() ?? fallback()
    }

    /// FocusedValue Rich/HTML uses the same commit as a native selector. The live
    /// text view supplies the selection after a pending insertion; otherwise the
    /// FocusedValue's binding and selection remain authoritative after a reload.
    func preparedCopySource(fallback: CopySource) -> CopySource {
        guard let textView = nativeTextView,
              let markdown = textView.editorCoordinator?.flushPendingEdit()
        else { return fallback }
        let selection = textView.copySource().selection
        return CopySource(markdown: markdown, selection: selection, documentID: fallback.documentID)
    }
    #if DEBUG
    /// Soak harness (#62): the editor calls this with every text change it reports.
    var debugTextObserver: ((String) -> Void)?
    #endif
}
#endif
