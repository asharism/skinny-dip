#if os(macOS)
import AppKit
import MarkdownCore

/// The editor reads the theme variables the Preview gets
/// (`ResolvedTheme.cssVariables()` plus font size, inline padding and Zoom).
struct NativeEditorTheme: Equatable {
    var foreground: NSColor
    var muted: NSColor
    var cursor: NSColor
    var selection: NSColor
    /// The current-line band (#77), `ResolvedTheme.currentLine`.
    var currentLine: NSColor
    /// The line-number gutter's fill (`strip`) and its right-edge hairline (`border2`).
    var gutterBackground: NSColor
    var gutterBorder: NSColor
    var roles: [HighlightRole: NSColor]
    var fontSize: CGFloat
    var inlinePadding: CGFloat
    var zoom: CGFloat

    init(vars: [String: String]) {
        func color(_ key: String, _ fallback: NSColor) -> NSColor {
            vars[key].flatMap(Self.color(css:)) ?? fallback
        }
        foreground = color("--fg", .textColor)
        muted = color("--muted", .secondaryLabelColor)
        cursor = color("--cursor", .controlAccentColor)
        selection = color("--selection", .selectedTextBackgroundColor)
        currentLine = color("--current-line", NSColor.textColor.withAlphaComponent(0.05))
        gutterBackground = color("--gutter-bg", NSColor.textColor.withAlphaComponent(0.055))
        gutterBorder = color("--gutter-border", .separatorColor)
        let emphasis = color("--emphasis", foreground)
        roles = [
            .heading: color("--heading", foreground),
            .marker: color("--marker", muted),
            .emphasis: emphasis,
            .strong: emphasis,
            .link: color("--link", foreground),
            .code: color("--code", foreground),
            .quote: color("--quote", foreground),
        ]
        zoom = vars["--zoom"].flatMap(Self.number) ?? 1
        fontSize = vars["--editor-font-size"].flatMap(Self.number) ?? 13 * zoom
        inlinePadding = vars["--editor-inline-pad"].flatMap(Self.number) ?? 22
    }

    func color(for role: HighlightRole) -> NSColor {
        roles[role] ?? foreground
    }

    /// Commit Mono, bundled under Resources/fonts (SIL OFL) and registered
    /// through `ATSApplicationFontsPath`; SF Mono if it fails to load.
    var font: NSFont {
        font(bold: false, italic: false)
    }

    /// The editor font with the traits the highlighter gives `**strong**`,
    /// headings and `*emphasis*`. Every weight has the same advance width.
    func font(bold: Bool, italic: Bool) -> NSFont {
        let name = ["CommitMono-Regular", "CommitMono-Italic", "CommitMono-Bold", "CommitMono-BoldItalic"][
            (bold ? 2 : 0) + (italic ? 1 : 0)
        ]
        if let font = NSFont(name: name, size: fontSize) { return font }
        let mono = NSFont.monospacedSystemFont(ofSize: fontSize, weight: bold ? .bold : .regular)
        return italic ? NSFontManager.shared.convert(mono, toHaveTrait: .italicFontMask) : mono
    }

    /// Content padding: 8 above and 16 below, the inline padding at the sides.
    /// Fixed: Zoom scales only the text (ui-shell §6a).
    var insets: (horizontal: CGFloat, top: CGFloat, bottom: CGFloat) {
        (inlinePadding, 8, 16)
    }

    /// Line height 1.8, matching the Preview.
    var lineHeight: CGFloat { (fontSize * 1.8).rounded() }

    var paragraphStyle: NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        // With a positive baseline offset, TextKit 2 excludes the rounded
        // descent from the line fragment. Include it in the paragraph's
        // constraint so the resulting visual row still has `lineHeight`.
        let height = lineHeight + (-font.descender).rounded()
        style.minimumLineHeight = height
        style.maximumLineHeight = height
        return style
    }

    var baseAttributes: [NSAttributedString.Key: Any] {
        [
            .font: font,
            .foregroundColor: foreground,
            .paragraphStyle: paragraphStyle,
            .baselineOffset: baselineOffset,
        ]
    }

    /// With the descent included in the paragraph constraint, AppKit's glyph
    /// origin sits at the visual row's bottom. Raise the run so the font's
    /// ascent/descent are centered within that row.
    var baselineOffset: CGFloat {
        (lineHeight - font.ascender - font.descender) / 2
    }

    /// `#rrggbb`, `#rgb` or `rgba(r, g, b, a)`, as `RGBA.css` writes them.
    static func color(css: String) -> NSColor? {
        let text = css.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("#") { return NSColor(RGBA(hex: text)) }
        guard text.hasPrefix("rgb"), let open = text.firstIndex(of: "("), let close = text.lastIndex(of: ")") else {
            return nil
        }
        let parts = text[text.index(after: open)..<close]
            .split(separator: ",")
            .compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count >= 3 else { return nil }
        return NSColor(
            srgbRed: parts[0] / 255,
            green: parts[1] / 255,
            blue: parts[2] / 255,
            alpha: parts.count > 3 ? parts[3] : 1
        )
    }

    private static func number(_ text: String) -> CGFloat? {
        let digits = text.prefix { $0.isNumber || $0 == "." || $0 == "-" }
        return Double(digits).map { CGFloat($0) }
    }
}
#endif
