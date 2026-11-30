#if os(macOS)
import AppKit

/// Intercepts Writing Tools menu actions so the editor can prepare its selection first (MarkEdit `Application.swift`).
final class SkinnyDipApplication: NSApplication {
    #if DEBUG
    /// Tests set this to false so `terminate` can run the quit save and return
    /// before `super.terminate`, which is where AppKit reviews unsaved documents.
    static var continuesTermination = true
    #endif

    /// AppKit reviews unsaved documents inside `super.terminate` before it asks the
    /// delegate. Scratches are saved and drafts settled first, so that review does
    /// not put up a save panel (ADR-0007). Edited user files are AppKit's.
    override func terminate(_ sender: Any?) {
        prepareForTermination()
        #if DEBUG
        guard Self.continuesTermination else { return }
        #endif
        super.terminate(sender)
    }

    /// The save `terminate` runs before AppKit's unsaved-document review.
    /// Tests call it (or `terminate` with `continuesTermination == false`) so
    /// they don't have to quit the test host.
    func prepareForTermination() {
        ScratchSession.shared.prepareForQuit()
    }

    override func sendAction(_ action: Selector, to target: Any?, from sender: Any?) -> Bool {
        if action == Self.showWritingToolsAction {
            Task { @MainActor in
                await EditorResponders.active()?.prepareWritingToolsSelection()
                try? await Task.sleep(nanoseconds: 100_000_000)
                super.sendAction(action, to: target, from: sender)
            }
            return true
        }
        return super.sendAction(action, to: target, from: sender)
    }

    private static let showWritingToolsAction = #selector(NSResponder.showWritingTools(_:))
}
#endif
