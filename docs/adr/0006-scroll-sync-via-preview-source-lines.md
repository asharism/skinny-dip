# Scroll sync through Preview-only source-line anchors

Scroll sync moves into the MVP (it was deferred as hard to get right). It is **one-way**: scrolling the Editor scrolls the Preview to the matching place, and scrolling the Preview leaves the Editor alone. It is on by default, with a toggle in the Preview Card header.

The mapping is block by block. `PreviewHTML` adds `data-source-line="N"` (1-based) to each top-level block element: headings, paragraphs, lists, blockquotes, tables, code blocks and rules. N comes from swift-markdown's `SourceRange`. The Editor reports the first visible line. The Preview finds the last anchor at or above that line and the next anchor below it, interpolates between their offsets, and scrolls there.

The anchors are Preview-only, like `data-lang` (ADR-0004). `BareHTML`, and so Copy as Rich Text, never emits them, and a golden test proves that.

We rejected two-way sync for the MVP. With two scroll sources, each one moves the other, which needs guards against feedback loops and jitters on images and tables. The workflow is "write on the left, glance right". If two-way is missed, it can be added on top of the same anchors.

## Resizing keeps the reader's place

The Editor preserves the first visible source line, including its fractional line offset, while the window reflows. TextKit otherwise retains a pixel offset that can refer to different text after wrapping changes, which used to make Scroll Sync move the Preview away from the text being read. When the width changes, scroll to the anchor once TextKit layout settles and report the corrected viewport; complete layout before translating the source line to a new offset. Intermediate widths keep the original anchor. An explicit scroll, selection change, or external document replacement cancels a pending restoration.

The native-editor suite drives this with a hosted, resizable window. `resizeWindow`, `scrollEditor`, `assertViewport`, and the recorded viewport fields in DebugDrive allow the real SwiftUI window to verify the same behavior. The Preview continues to calculate its offset from source anchors; it does not restore its own scroll position after a resize while sync is on. Editor text zoom restores the same source-line and fractional anchor, while Preview zoom keeps Scroll Sync's existing source anchor.

## Preview zoom when Scroll Sync is off

Zooming reads the first intersecting **top-level** Preview block and its intra-block fraction, then restores that source identity after the font change. It does not use the whole document's scroll percentage. This read happens in the same JavaScript turn as applying the CSS zoom. Scroll Sync ON retains the existing `lastLine`/`lastFraction` interpolation.

`setZoom` captures and applies CSS synchronously, then returns without a Promise. The page owns its optional restore completion and handles rejection, so native WebKit execution never awaits late resources or the destruction of a WebContent process. Only tests observe this page-local completion. After immediate restoration, it awaits `document.fonts.ready` and incomplete images through the anchor, all within one 1500 ms budget shared with Printing's image limit. Images below the target do not delay it. Reading the target's actual post-resource rectangle commits and measures layout; no sleep is treated as readiness. An absent original block falls back to its source line or rendered ordinal, never nearest-pixel matching. With no block, the previous offset is clamped to the current scroll extent; zero-height blocks use fraction zero.

A newer Zoom, HTML render, or toggle to Scroll Sync invalidates pending restoration before it can overwrite the newer position. Page-local document identity and render/Zoom generations provide cancellation, with no native callback, persistent observer, or parser. Ownership is cleared after settlement or the resource deadline. `whenImagesLoaded` gains an optional through-block argument; its original document-wide behavior without that argument is unchanged.

## Consequences

- `PreviewHTML` and `BareHTML` differ in one more attribute. The existing test that checks "Preview equals Bare apart from `data-lang`" grows to cover `data-source-line`.
- The Preview's `render(html)` keeps the scroll position only while sync is off. While sync is on, the Editor's position wins after every render.
- Anchors sit on top-level blocks only, so a single 300-line list scrolls smoothly only by interpolation. That's acceptable for email-sized documents.
