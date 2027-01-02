import MarkdownCore

/// Where the copy commands put their output. Each platform writes its own
/// pasteboard (`Clipboard+Mac.swift`, later `Clipboard+iOS.swift`); the
/// content always comes from MarkdownCore.
protocol Clipboard {
    /// Copy as Rich Text: Bare HTML plus the Markdown Source, never RTF (ADR-0001).
    /// False means any flavor or the overall pasteboard write failed.
    func write(_ payload: CopyPayload) -> Bool
    /// Copy as Markdown and Copy as HTML: plain text only; returns the write result.
    func write(plainText: String) -> Bool
}

enum ClipboardType {
    /// A private flavor carrying the Markdown Source of a Copy as Rich Text, so a
    /// paste back into Skinny can take the Markdown instead of converting HTML.
    static let skinnyDipMarkdown = "com.hitesh.SkinnyDip.markdown"
}
