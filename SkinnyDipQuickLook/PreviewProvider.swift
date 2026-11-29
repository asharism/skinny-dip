import Foundation
import MarkdownCore
import QuickLookUI

/// Data-based Quick Look preview. Reads a prefix of the file and returns HTML;
/// the page itself is built in MarkdownCore.
/// `@objc(PreviewProvider)` is the class `NSExtensionPrincipalClass` finds
/// behind the `$(PRODUCT_MODULE_NAME).` prefix.
@objc(PreviewProvider)
final class PreviewProvider: QLPreviewProvider, QLPreviewingController {
    private static let contentSize = CGSize(width: 800, height: 1000)

    func providePreview(for request: QLFilePreviewRequest) async throws -> QLPreviewReply {
        let url = request.fileURL
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        let data = try Self.readPrefix(of: url, maxBytes: QuickLookPage.byteLimit + 4)
        let source = QuickLookPage.source(from: data)
        let page = QuickLookPage.html(
            markdown: source.text,
            truncated: source.truncated,
            css: try Self.textResource(named: "theme", ext: "css"),
            light: try Self.theme("paper"),
            dark: try Self.theme("ink"),
            script: try Self.textResource(named: "highlight.min", ext: "js")
        )
        let html = Data(page.utf8)
        return QLPreviewReply(dataOfContentType: .html, contentSize: Self.contentSize) { reply in
            reply.stringEncoding = .utf8
            return html
        }
    }

    /// The first `maxBytes` only. A multi-megabyte file is not read whole.
    private static func readPrefix(of url: URL, maxBytes: Int) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        return try handle.read(upToCount: maxBytes) ?? Data()
    }

    private static func textResource(named name: String, ext: String) throws -> String {
        guard let url = Bundle(for: PreviewProvider.self).url(forResource: name, withExtension: ext) else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        return try String(contentsOf: url, encoding: .utf8)
    }

    private static func theme(_ name: String) throws -> ResolvedTheme {
        guard let url = Bundle(for: PreviewProvider.self).url(forResource: name, withExtension: "json") else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        let file = try JSONDecoder().decode(ThemeFile.self, from: Data(contentsOf: url))
        return file.resolve()
    }
}
