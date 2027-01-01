import AppKit
import SwiftUI

#if os(macOS)
/// The Editor Card's one heading-navigation action, not a shell-wide command router.
/// A native control keeps the icon's label and press action in AppKit's accessibility tree.
struct GoToHeadingButton: NSViewRepresentable {
    var foreground: Color = .primary
    func makeNSView(context: Context) -> NSButton {
        let button = GoToHeadingNativeButton(
            image: NSImage(systemSymbolName: "list.bullet.indent", accessibilityDescription: nil)!,
            target: context.coordinator,
            action: #selector(Coordinator.open(_:))
        )
        button.isBordered = false
        button.bezelStyle = .smallSquare
        button.imagePosition = .imageOnly
        button.controlSize = .small
        button.contentTintColor = .labelColor
        button.toolTip = "Go to Heading (⌘⇧O)"
        button.setAccessibilityElement(true)
        button.setAccessibilityRole(.button)
        button.setAccessibilityRoleDescription("button")
        button.setAccessibilityLabel("Go to Heading")
        button.setAccessibilityHelp("Find and jump to a Markdown heading. Command Shift O.")
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) {
        button.contentTintColor = NSColor(foreground)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    @MainActor
    final class Coordinator: NSObject {
        @objc func open(_ sender: NSButton) {
            guard let window = sender.window else { return }
            GoToHeadingCommands.open(in: window)
        }
    }
}
#endif

@MainActor
private final class GoToHeadingNativeButton: NSButton {
    override func accessibilityPerformPress() -> Bool {
        performClick(nil)
        return true
    }
}
