#if os(macOS)
import AppKit
import MarkdownCore
import SwiftUI

/// Document-scoped recovery after a final Scratch store failure. This deliberately
/// does not hold Markdown: the existing Editor and ScratchSession.Live remain truth.
@MainActor
final class ScratchCloseRecovery: ObservableObject {
    weak var window: NSWindow?
    let scratchID: UUID?
    @Published private(set) var copied = false
    @Published private(set) var copyFailed = false

    init(window: NSWindow? = nil, scratchID: UUID? = nil) {
        self.window = window
        self.scratchID = scratchID
    }

    func bind(_ window: NSWindow) {
        self.window = window
    }

    func noteFailedStore() {
        copied = false
        copyFailed = false
    }

    /// Only local plain UTF-8 text. No HTML, file panel, file write or destination app.
    func copyACopy(markdown: String) {
        guard window != nil else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        copied = pasteboard.setString(markdown, forType: .string)
        copyFailed = !copied
    }

    /// An explicit, bounded attempt through the same actual close preparation.
    func retryClose() {
        ScratchSession.shared.retryClose(self)
    }
}

/// Already resolved against one document window. A failed Tab never shows
/// another document's recovery; this view holds no Markdown model.
struct ScratchCloseRecoveryView: View {
    @ObservedObject var model: ScratchCloseRecovery
    let theme: ResolvedTheme
    let markdown: () -> String

    var body: some View {
        if let window = model.window {
            ScratchCloseRecoveryBanner(model: model, window: window, theme: theme, markdown: markdown)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// AppKit actions and container remain accessible when this document's native
/// window is not key, as the existing native copy-notice actions do.
@MainActor
private struct ScratchCloseRecoveryBanner: NSViewRepresentable {
    @ObservedObject var model: ScratchCloseRecovery
    let window: NSWindow
    let theme: ResolvedTheme
    let markdown: () -> String

    func makeNSView(context: Context) -> ScratchCloseRecoveryNativeBanner {
        let view = ScratchCloseRecoveryNativeBanner(theme: theme)
        update(view)
        return view
    }

    func updateNSView(_ view: ScratchCloseRecoveryNativeBanner, context: Context) {
        update(view)
    }

    private func update(_ view: ScratchCloseRecoveryNativeBanner) {
        view.theme = theme
        view.copyFailed = model.copyFailed
        view.copied = model.copied
        // Models and the actual document window may both change while AppKit
        // retains this native view. Rebind both existing actions on every update.
        view.copyAction = { [weak model, markdown] in
            guard let model, model.window != nil else { return }
            model.copyACopy(markdown: markdown())
        }
        view.retryAction = { [weak model] in model?.retryClose() }
        view.isHidden = model.window !== window
    }
}

private final class ScratchCloseRecoveryNativeBanner: NSStackView {
    var copyAction: () -> Void = {}
    var retryAction: () -> Void = {}
    var theme: ResolvedTheme {
        didSet {
            layer?.backgroundColor = NSColor(theme.card).cgColor
            labels.forEach { $0.textColor = NSColor(theme.foreground) }
        }
    }
    var copyFailed = false { didSet { updateReceipt() } }
    var copied = false { didSet { updateReceipt() } }
    private let labels: [NSTextField]
    private let receipt = NSTextField(labelWithString: "")

    init(theme: ResolvedTheme) {
        self.theme = theme
        let heading = NSTextField(labelWithString: "Latest changes aren’t stored")
        heading.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        let message = NSTextField(wrappingLabelWithString: "Skinny couldn’t write this Scratch. This Tab and its Markdown are still here. Copy a backup, fix the storage problem, then try closing again.")
        message.font = .systemFont(ofSize: NSFont.systemFontSize)
        labels = [heading, message]
        receipt.font = .systemFont(ofSize: NSFont.smallSystemFontSize)

        super.init(frame: .zero)
        orientation = .horizontal
        alignment = .centerY
        spacing = 12
        edgeInsets = NSEdgeInsets(top: 12, left: 16, bottom: 12, right: 16)
        wantsLayer = true
        layer?.backgroundColor = NSColor(theme.card).cgColor
        setAccessibilityElement(true)
        setAccessibilityIdentifier("SkinnyScratchCloseRecovery")
        setAccessibilityRole(.group)
        setAccessibilityLabel("Scratch close recovery")

        let icon = NSImageView(image: NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = .systemOrange
        icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 20, weight: .regular)
        icon.setAccessibilityElement(false)
        addArrangedSubview(icon)

        let text = NSStackView(views: [heading, message, receipt])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 4
        text.setContentHuggingPriority(.defaultLow, for: .horizontal)
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addArrangedSubview(text)
        addArrangedSubview(makeButton(title: "Copy a Copy", identifier: "SkinnyScratchCloseRecoveryCopy", prominent: false, action: { [weak self] in self?.copyAction() }))
        addArrangedSubview(makeButton(title: "Retry Close", identifier: "SkinnyScratchCloseRecoveryRetryClose", prominent: true, action: { [weak self] in self?.retryAction() }))
        labels.forEach { $0.textColor = NSColor(theme.foreground) }
        updateReceipt()
    }

    required init?(coder: NSCoder) { nil }

    private func makeButton(title: String, identifier: String, prominent: Bool, action: @escaping () -> Void) -> NSButton {
        let button = ScratchCloseRecoveryButton(title: title, target: nil, action: nil)
        button.onPress = action
        button.bezelStyle = .rounded
        button.controlSize = .regular
        button.isBordered = true
        button.contentTintColor = prominent ? .controlAccentColor : nil
        button.toolTip = title
        button.setAccessibilityElement(true)
        button.setAccessibilityIdentifier(identifier)
        button.setAccessibilityLabel(title)
        button.setAccessibilityRole(.button)
        button.setAccessibilityRoleDescription("button")
        button.setContentHuggingPriority(.defaultLow, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        return button
    }

    private func updateReceipt() {
        receipt.stringValue = copyFailed
            ? "The plain-text copy failed. Your Editor is unchanged; try copying again."
            : copied ? "Exact Markdown copied as plain text. The latest changes still aren’t stored." : ""
        receipt.textColor = NSColor(theme.foreground)
        // This arranged view stays in the text stack; hiding it preserves the
        // stack's ownership while the latest copy/close state redraws.
        receipt.isHidden = receipt.stringValue.isEmpty
        invalidateIntrinsicContentSize()
    }
}

private final class ScratchCloseRecoveryButton: NSButton {
    var onPress: () -> Void = {}

    override func sendAction(_ action: Selector?, to target: Any?) -> Bool {
        press()
        return true
    }

    override func accessibilityPerformPress() -> Bool {
        press()
        return true
    }

    private func press() {
        // A native accessibility press is synchronous, as its contract says.
        // Deferring recovery would let callers observe a stale copy or close.
        onPress()
    }
}
#endif
