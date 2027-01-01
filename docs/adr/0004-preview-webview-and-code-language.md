# Separate Preview web view and Preview-only code language hints

The live Preview (P3) uses its own `WKWebView` loading `preview.html`, separate from the CodeMirror editor web view (ADR-0003). The spike measured ~254 MB for one editor web stack; a second Preview web view adds memory but keeps the editor and Preview lifecycles independent, avoids reloading either pane on every keystroke, and sidesteps sharing one HTML page between two very different JS bundles.

Fenced code blocks render as plain `<pre><code>` in Bare HTML (ADR-0001), so highlight.js cannot rely on `class="language-swift"`. For Preview only, `PreviewHTML` adds a `data-lang` attribute on `<code>` when the fence names a language. Copy as Rich Text still uses `BareHTML`, so pasted code never carries language hints or syntax-color markup.

## Consequences

- Two WebKit content processes on Mac until a later optimization proves a shared process is worth the coupling.
- Preview syntax highlighting is cosmetic; paste fidelity stays unchanged.
- `preview.html` calls `render(html)` to swap body HTML and re-run highlight.js while preserving scroll position.

## Printing

Printing stays in the same known-to-WebKit page, in an off-screen web view so the live Preview's Theme and Zoom cannot affect paper output. Navigation, rendering, and remote images share a 15-second readiness deadline; a missing delegate callback, WebKit process termination, or unfinished render shows a retryable **Couldn’t Print** error. Process termination is distinct from intentional close or task cancellation, which stay silent. One in-flight request per document Window owns its off-screen `WKWebView` and `NSPrintOperation` until completion. A second ⌘P is a no-op rather than another unfinished load or Print panel. A remote image never blocks beyond that readiness deadline.

The asynchronous request stores the Window's identity independently and holds it weakly until printing. Window close cancels navigation, rendering, and image preparation before it can reach the Print panel; late completion clears the stored owner by key without depending on the closed Window. Preparation reacquires its printer weakly rather than retaining it across WebKit awaits. Cancelling stops loading and detaches the delegates, but WebKit can retain its own `WKWebView` while a non-cooperative in-page Promise never settles. The app releases its ownership; complete native WebView reclamation in that case remains an open WebKit lifecycle limitation.

### Remaining PDF test-process crash

The PDF tests serialize their process-wide AppKit print state, retain the operation and Preview through `didRun`, and use a locked synchronous callback instead of a cross-thread Swift continuation. All original PDF page, text, and header/footer assertions remain intact. This is defensive test isolation, not a claimed crash fix: clean `main` `38d6494` reproduces `EXC_BAD_ACCESS` in `objc_release` during autorelease drainage above `XCTWaiter` with the long-document → header/footer sequence, and the independent PR #146 head reproduced the same failure. After these changes a run passed all nine Print test functions in 1.3 seconds and the test process still failed during teardown with `headerAndFooterCanBeTurnedOff()` named as the crashing test. The released Objective-C object remains unidentified; larger WebKit print-harness investigation is still required.
