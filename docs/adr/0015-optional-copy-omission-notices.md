# Copy omissions can be explained after a rich/HTML copy

Follows ADR-0001's Source-based, bare-HTML renderer and ADR-0002's rule that an app never rewrites Markdown Source. BareHTML has two intentional simplifications:

- A local or otherwise unsupported image destination becomes its alt text; the image is not embedded or fetched.
- An `http(s)` or `mailto` link remains clickable, but another link scheme keeps only its label.

Those outputs can surprise a user expecting an image or a hyperlink. Copy Rich Text (including a Preview selection) and Copy HTML therefore expose an optional **What was simplified?** disclosure beside the existing document-scoped Copy Feedback. It reports the count and original one-based Markdown source lines for each kind, then can be dismissed. Ordinary ⌘C and omission-free copies have no omission disclosure.

`CopyAsRichText` and `CopyAsHTML` derive omissions in the same AST visitor and at the same safety decision that emits the actual bare HTML. Selection Copy analyzes the exact selected Markdown before adding inherited reference definitions, so definitions are not counted a second time and locations stay in the original Source. Joined Multi-Selection copy maps rendered lines back through the selected ranges, including inserted newline separators. It never guesses a global Source line for a separate fragment.

Copy Feedback is scoped by document identity. With Preview hidden, the Editor-only confirmation can expand and dismiss the same details. With Preview visible, its Copy Split button retains the existing announcement and supplies a standard, labeled VoiceOver-accessible action for the disclosure. The omission text is explanatory only: Source, Undo, bare HTML, Markdown plain text, and every pasteboard byte remain unchanged. Dismissing details does not need to remove the copy confirmation early.

There is no always-on document warning, modal sheet, network access, image asset handling, local-destination paste verification, new persistence, or Paste behavior change.

We considered and rejected:

- An HTML classifier: it would drift from the renderer's actual omissions and could misclassify ordinary text.
- Warning on every edit or ordinary Copy: unnecessary interruption when no rich-copy omission occurs.
- Automatically fetching images or rewriting unsupported destinations: violates the paste-safety contract and changes what the user asked to copy.

## Consequences

Core tests cover the omission matrix, exact AST source locations, reference links, duplicate constructs, Selection Copy, Multi-Selection mappings, and byte-equivalence of existing copy output. Native tests cover the real selectors, document-scoped feedback and dismissal. Built-app and accessibility-action checks cover Editor-only and Preview-visible details locally; no external destination application or physical VoiceOver audition is implied.
