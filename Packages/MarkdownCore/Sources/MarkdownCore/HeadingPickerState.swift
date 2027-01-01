import Foundation

/// The pure state of the small Go to Heading picker. It contains no AppKit,
/// Preview, or document mutations; only the selected source heading is returned.
public struct HeadingPickerState: Equatable, Sendable {
    public let outline: DocumentOutline
    public private(set) var query = ""
    public private(set) var selectedID: DocumentOutline.Heading.ID?

    public init(outline: DocumentOutline, viewportTopLine: Int) {
        self.outline = outline
        selectedID = outline.headings.first { $0.sourceLine >= viewportTopLine }?.id
            ?? outline.headings.last?.id
    }

    public var filteredHeadings: [DocumentOutline.Heading] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return outline.headings }
        return outline.headings.filter { $0.path.localizedCaseInsensitiveContains(query) }
    }

    public var selectedHeading: DocumentOutline.Heading? {
        filteredHeadings.first { $0.id == selectedID }
    }

    public mutating func updateQuery(_ query: String) {
        self.query = query
        let matches = filteredHeadings
        if !matches.contains(where: { $0.id == selectedID }) {
            selectedID = matches.first?.id
        }
    }

    /// Select a row by source-order identity, preserving the same model for clicks and VoiceOver.
    public mutating func selectHeading(id: DocumentOutline.Heading.ID) {
        selectedID = filteredHeadings.contains(where: { $0.id == id }) ? id : nil
    }

    /// Up/down selection is clamped. No wraparound means Return cannot jump
    /// from the last heading to an unrelated document start.
    public mutating func moveSelection(by delta: Int) {
        let matches = filteredHeadings
        guard !matches.isEmpty else {
            selectedID = nil
            return
        }
        guard let index = matches.firstIndex(where: { $0.id == selectedID }) else {
            selectedID = matches.first?.id
            return
        }
        let next = min(max(0, index + delta), matches.count - 1)
        selectedID = matches[next].id
    }
}
