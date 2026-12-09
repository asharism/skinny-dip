# Paste matrix results

Each release: open `fixture.md`, Copy as Rich Text (⌘⇧C, whole document) with default settings, paste into each Paste Target, and record one row per target. Tier 1 failures block the release and become GitHub issues.

Legend: ✅ looks right, ⚠️ usable but off (note it), ❌ broken.

| Release | Target | Tier | Font follows target | Headings map to styles | Line breaks | Lists + nesting | Task list | Table + borders | Code | Links | Image | Notes |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| 0.1.4 | new Outlook | 1 | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | Reported working well overall (whole document and Preview selection); columns not checked one by one |
| 0.1.4 | Outlook for Mac | 1 | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | Reported working well overall (whole document and Preview selection); columns not checked one by one |
| 0.1.4 | Teams | 1 | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | Reported working well overall (whole document and Preview selection); columns not checked one by one |
| 0.1.4 | Word | 2 | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | Reported working well overall (whole document and Preview selection); columns not checked one by one |
| 0.1.4 | Gmail web | 2 | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | Reported working well overall (whole document and Preview selection); columns not checked one by one |
| 0.1.4 | Apple Mail | 2 | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | Reported working well overall (whole document and Preview selection); columns not checked one by one |
| 0.1.4 | Google Docs | 2 | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | Reported working well overall (whole document and Preview selection); columns not checked one by one |
| 0.2.0 | new Outlook | 1 | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | Reported release checklist completed (⌘⇧C whole document; plain ⌘C pastes literal Markdown); columns not checked one by one |
| 0.2.0 | Outlook for Mac | 1 | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | Reported release checklist completed (⌘⇧C whole document; plain ⌘C pastes literal Markdown); columns not checked one by one |
| 0.2.0 | Teams | 1 | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | Reported release checklist completed (⌘⇧C whole document; plain ⌘C pastes literal Markdown); columns not checked one by one |
| 0.6.0 | new Outlook | 1 | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | Reported Tier 1 pass for the Multi-Selection release; columns not checked one by one |
| 0.6.0 | Outlook for Mac | 1 | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | Reported Tier 1 pass for the Multi-Selection release; columns not checked one by one |
| 0.6.0 | Teams | 1 | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | Reported Tier 1 pass for the Multi-Selection release; columns not checked one by one |

## Pending manual checks

- **Blockquotes (#133):** each `<blockquote>` now carries an inline left margin, padding and a 3px solid `#ccc` left border. Not yet checked by hand: paste `fixture.md`'s quote into new Outlook, Outlook for Mac and Teams and confirm it keeps its indent and gray bar; then record it in the next release's rows.
