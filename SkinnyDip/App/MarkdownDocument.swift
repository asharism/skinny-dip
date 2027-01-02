import Foundation
import SwiftUI
import UniformTypeIdentifiers
import MarkdownCore

extension UTType {
    static let markdown = UTType(importedAs: "net.daringfireball.markdown")
}

/// A `.md` file. The text is the Markdown Source, read and written unchanged (ADR-0002).
struct MarkdownDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.markdown, .plainText]
    static let writableContentTypes: [UTType] = [.markdown]

    var source: String
    /// In memory only. Never written into the `.md` (ADR-0007).
    var scratchID: UUID?
    var pinnedTitle: String?
    var createdAt: Date
    /// Only set for a Source that was actually read from the Scratch store.
    /// A later SwiftUI update can change `source`; these remain the disk bytes.
    var storedMeta: ScratchMeta?
    var storedText: String?
    var reopenedFromClosed: Bool

    init(
        source: String = "",
        scratchID: UUID? = nil,
        pinnedTitle: String? = nil,
        createdAt: Date = Date(),
        storedMeta: ScratchMeta? = nil,
        storedText: String? = nil,
        reopenedFromClosed: Bool = false
    ) {
        self.source = source
        self.scratchID = scratchID
        self.pinnedTitle = pinnedTitle
        self.createdAt = createdAt
        self.storedMeta = storedMeta
        self.storedText = storedText
        self.reopenedFromClosed = reopenedFromClosed
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents,
              let source = String(data: data, encoding: .utf8)
        else { throw CocoaError(.fileReadCorruptFile) }
        self.source = source
        self.scratchID = nil
        self.pinnedTitle = nil
        self.createdAt = Date()
        self.storedMeta = nil
        self.storedText = nil
        self.reopenedFromClosed = false
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(source.utf8))
    }
}
