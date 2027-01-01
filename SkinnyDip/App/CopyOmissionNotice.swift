#if os(macOS)
import AppKit
import MarkdownCore
import SwiftUI

/// A read-only explanation of what the just-copied Bare HTML simplified.
/// The Markdown Source and clipboard are not changed by this presentation.
struct CopyOmissionSummary {
    let omissions: [CopyOmission]
    let lineCount: Int

    init(omissions: [CopyOmission]) {
        self.omissions = omissions
        lineCount = Set(omissions.map(\.sourceLine)).count
    }

    var lines: [String] {
        guard !omissions.isEmpty else { return [] }
        return [CopyOmission.Kind.localImage, .unsupportedLink].compactMap { kind in
            let lines = Set(omissions.filter { $0.kind == kind }.map(\.sourceLine)).sorted()
            guard !lines.isEmpty else { return nil }
            let count = omissions.filter { $0.kind == kind }.count
            let sourceLines = "\(lines.count == 1 ? "line" : "lines") \(Self.describe(lines))"
            return switch kind {
            case .localImage:
                "\(count) \(count == 1 ? "image" : "images") omitted → alt text · \(sourceLines)"
            case .unsupportedLink:
                "\(count) unsupported \(count == 1 ? "link" : "links") → text only · \(sourceLines)"
            }
        }
    }

    /// Keep a large document's details to three bounded text rows. Counts and the
    /// reported line set come from the complete analysis, not this presentation.
    private static func describe(_ lines: [Int]) -> String {
        guard lines.count > 6 else { return lines.map(String.init).joined(separator: ", ") }
        return "\(lines.prefix(3).map(String.init).joined(separator: ", ")) … \(lines.suffix(3).map(String.init).joined(separator: ", "))"
    }
}

/// A real AppKit action keeps disclosure/ dismissal available to native
/// accessibility as well as SwiftUI, including in a sandboxed document host.
@MainActor
private struct CopyOmissionAction: NSViewRepresentable {
    let title: String
    let imageName: String
    let accessibilityLabel: String
    let accessibilityValue: String?
    let accessibilityHint: String?
    let accessibilityIdentifier: String
    let fontSize: CGFloat
    let foreground: RGBA
    let action: () -> Void

    func makeNSView(context: Context) -> CopyOmissionActionButton {
        let button = CopyOmissionActionButton(title: title, target: nil, action: nil)
        button.onPress = action
        button.isBordered = false
        button.bezelStyle = .inline
        button.imagePosition = title.isEmpty ? .imageOnly : .imageLeading
        update(button)
        return button
    }

    func updateNSView(_ button: CopyOmissionActionButton, context: Context) {
        button.onPress = action
        update(button)
    }

    private func update(_ button: NSButton) {
        button.title = title
        button.font = .systemFont(ofSize: fontSize, weight: .semibold)
        button.contentTintColor = NSColor(foreground)
        let configuration = NSImage.SymbolConfiguration(pointSize: fontSize, weight: .semibold)
        button.image = NSImage(systemSymbolName: imageName, accessibilityDescription: accessibilityLabel)?
            .withSymbolConfiguration(configuration)
        button.imagePosition = title.isEmpty ? .imageOnly : .imageLeading
        button.toolTip = accessibilityHint ?? accessibilityLabel
        button.setAccessibilityElement(true)
        button.setAccessibilityIdentifier(accessibilityIdentifier)
        button.setAccessibilityRole(.button)
        button.setAccessibilityRoleDescription("button")
        button.setAccessibilityLabel(accessibilityLabel)
        button.setAccessibilityValue(accessibilityValue)
        button.setAccessibilityHelp(accessibilityHint)
        button.invalidateIntrinsicContentSize()
    }
}

@MainActor
final class CopyOmissionActionButton: NSButton {
    var onPress: () -> Void = {}

    override func sendAction(_ action: Selector?, to target: Any?) -> Bool {
        // A disclosure replaces its own hosting subtree. Do not tear that subtree
        // down inside AppKit's tracking/accessibility action call.
        performOmissionAction()
        return true
    }

    override func accessibilityPerformPress() -> Bool {
        // performClick expects a live, active mouse-tracking window. Accessibility
        // activation must also reach this app's non-key document test window.
        performOmissionAction()
        return true
    }

    private func performOmissionAction() {
        let onPress = self.onPress
        Task { @MainActor in onPress() }
    }
}

/// Optional, local disclosure in the existing Copy Feedback, not a document warning.
struct CopyOmissionNotice: View {
    @Environment(\.metrics) private var metrics
    let theme: ResolvedTheme
    let omissions: [CopyOmission]
    let receiver: String
    let expanded: Bool
    let onToggle: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        let summary = CopyOmissionSummary(omissions: omissions)
        VStack(alignment: .leading, spacing: metrics.chipPaddingV) {
            HStack(spacing: metrics.chipPaddingV) {
                CopyOmissionAction(
                    title: "What was simplified?",
                    imageName: expanded ? "chevron.down" : "info.circle",
                    accessibilityLabel: expanded ? "Hide copy simplification details" : "What was simplified?",
                    accessibilityValue: "\(expanded ? "Expanded" : "Collapsed"), \(summary.lineCount) source \(summary.lineCount == 1 ? "line" : "lines")",
                    accessibilityHint: "Shows image and link omissions for this copy.",
                    accessibilityIdentifier: "Skinny\(receiver)CopyOmissionDisclosure",
                    fontSize: metrics.captionFont,
                    foreground: theme.foreground,
                    action: onToggle
                )
                .fixedSize()
                if expanded {
                    Spacer(minLength: 0)
                    CopyOmissionAction(
                        title: "",
                        imageName: "xmark",
                        accessibilityLabel: "Dismiss copy simplification details",
                        accessibilityValue: nil,
                        accessibilityHint: "Dismiss simplification details for this copy.",
                        accessibilityIdentifier: "Skinny\(receiver)CopyOmissionDismissal",
                        fontSize: metrics.captionFont,
                        foreground: theme.foreground,
                        action: onDismiss
                    )
                    .fixedSize()
                }
            }
            if expanded {
                ForEach(summary.lines, id: \.self) { line in
                    Text(line)
                        .font(.system(size: metrics.captionFont))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(line.replacingOccurrences(of: "→", with: "copied as"))
                }
            }
        }
        .foregroundStyle(Color(theme.foreground))
        .padding(.horizontal, metrics.chipPaddingH)
        .padding(.vertical, metrics.chipPaddingV)
        .frame(maxWidth: expanded ? 360 : nil, alignment: .leading)
        .background(Color(theme.card), in: RoundedRectangle(cornerRadius: metrics.copyRadius))
        .overlay(RoundedRectangle(cornerRadius: metrics.copyRadius).stroke(Color(theme.border), lineWidth: metrics.borderWidth))
        .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
        .accessibilityIdentifier("SkinnyCopyOmissionNotice")
    }
}
#endif
