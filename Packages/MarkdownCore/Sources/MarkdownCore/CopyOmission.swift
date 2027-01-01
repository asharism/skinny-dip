/// A source construct that Copy as Rich Text simplifies in Bare HTML.
/// Read-only analysis: it never changes the Markdown Source or either clipboard flavor.
public struct CopyOmission: Sendable, Equatable {
    public enum Kind: Sendable {
        /// A non-http(s) image is represented by its alt text.
        case localImage
        /// A non-http(s)/mailto link is represented by its label.
        case unsupportedLink
    }

    public let kind: Kind
    /// The construct's one-based line in the original Markdown Source, including selections.
    public let sourceLine: Int

    public init(kind: Kind, sourceLine: Int) {
        self.kind = kind
        self.sourceLine = sourceLine
    }
}

/// Bare HTML plus the omissions noticed in the very same AST rendering.
/// `CopyAsHTML.text` exposes only `html`, retaining its original output.
public struct CopyHTMLOutput: Sendable, Equatable {
    public let html: String
    public let omissions: [CopyOmission]

    public init(html: String, omissions: [CopyOmission]) {
        self.html = html
        self.omissions = omissions
    }
}

/// Internal, because this is an analysis alongside the renderer's output, not
/// a second renderer or a parser of the already emitted HTML.
struct HTMLAnalysis {
    let html: String
    let omissions: [CopyOmission]
}
