# Bare HTML on the clipboard, no style inlining

Copy as Rich Text writes Bare HTML (plus the Markdown source) and never inlines computed styles, so a paste takes on the destination's fonts and heading styles instead of looking like Skinny's preview. We rejected the inliner approach (an `inliner.js` running in the preview, as codeink does) because it bakes the preview's theme into every email and document, ties copy to the WebView, and fights Word/Outlook's own heading styles. Consequence: pasted code blocks are plain monospace without syntax colors. Revisit only if the paste matrix shows a Tier 1 Paste Target that falls apart without styles.

## Amendment: blockquotes carry their own indent and bar (2026-12)

The table grid was the first exception to "no styles": a 1px border so Word and Outlook draw one line. Blockquotes are the second. A bare `<blockquote>` pastes into Outlook and Teams as plain unindented text, so the quote is lost; the Preview's side bar comes from theme CSS that never reaches the clipboard. Each `<blockquote>` now carries one fixed inline style: a left margin, a 3px solid `#ccc` left border and left padding. It is structural, not themed: the same for every Theme, no fonts, no text color.
