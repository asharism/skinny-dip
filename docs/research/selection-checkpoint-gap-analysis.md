# Selection-checkpoint design: Split, Quick Add and Select All Occurrences

**Document status:** implementation-ready design/gap analysis only; no product or test code changed, and no new runtime assertions.
**Research branch:** `research/sublime-selection-soft-undo`
**Code reviewed:** pinned `origin/main` at `bdf070eb` (#163), including `gh issue comment --issue 161 --text` (`a791e52`). This document's parent research commit is based on `e88c0fb`; no rebase, merge or advance of #161 was performed.
**Read-only conflict preview:** #161 is an unmerged draft with head exactly `03a7d67f736bd28327382fa89cedd9c369e0c8b9`, cumulative review base `bdf070eb` and head tree `9d92e2eb69c3d34d217a8667937604ed2cda92e1`. `pr_status` on 2027-01-01 reported CLEAN/MERGEABLE, no checks and no review. #162/R6 were not inspected or changed.

## Decision

Extend the existing **native owner**, `NativeEditorTextView`, with a small operation-owned selection-checkpoint stack. Reuse the existing `MultiSelectionSnapshot` adapter rather than adding a parallel lossy range history or a new `MarkdownCore` history abstraction. Pure Core functions continue to produce edits/selection outputs; the native action executes one logical editing gesture and records its predecessor.

Apply checkpoints only to:

1. one logical **Split Selection into Lines** (⇧⌘L outside an occurrence session);
2. each **semantic Quick Add Next** (⌘D) that changes the occurrence selection, including the first lone-caret expansion;
3. one **Select All Occurrences** action (⌃⌘G, ⇧⌘L with an active/available occurrence term).

Use one undoable occurrence-selection stack, returning the exact predecessor per semantic action. Keep Split's existing one-entry slot. Exhaustion means no change; do **not** fall through to text undo or add a new global Undo/Redo mechanism. Explicit text-edit undo behavior is outside this brief.

### Observed current behavior versus bounded Sublime evidence

The following Skinny behavior follows from current code and existing test expectations; it is **not** a fresh native test run in this research task.

| Case | Current Skinny at reviewed main | Bounded Build 4215 observation | Required bounded behavior |
|---|---|---|---|
| Split, undo once | Works with complete `MultiSelectionSnapshot`: original UTF-16 selections, primary and affinity. Existing in-memory and UTF-16 tests cover this. Matches **provenance**, not measured Sublime parity. | Official selection docs add carets by logical line, not visual wrap; no custom Skinny Split runtime equivalence was probed. | Preserve existing logical-line output and functioning one-step restore; migrate the existing checkpoint's equality guard to shared source/epoch guards. |
| Quick Add, wrapped third addition | `occurrenceAdded` holds the last added range, so undo removes that addition rather than the greatest document location. Native nonempty-range coverage says selection order stays unchanged. | Starting `[[8,11],[16,19]]`, wrap to `0..<3`, undo yields `[[8,11],[16,19]]`. | Pop the predecessor captured before that particular addition. In the baseline two-add scenario: `0..<3` disappears first; a second undo removes `8..<11`; a third returns the exact `9..<9` caret. |
| Quick Add from a lone empty caret | First ⌘D expands the word using only `setSelectedRanges`, then returns **without an `occurrenceAdded` entry** (`Occurrences.swift:30–35`). At the next addition, undo removes that new range, leaving the expanded `8..<11`; the next undo has nothing left. | Entered `[[9,9]]`; after two adds `[[0,3],[8,11]]`; undo then undo restored `[[9,9]]`. | Capture the empty caret before the first expansion; that becomes the last predecessor returned. The already-observed original-caret case fails current Skinny's history coverage. |
| One Find All / Select All | `occurrenceAdded = matches`; per-selection undo removes `occurrenceAdded.last` (`0..<3` in the `cat one cat` probe). With the Sublime original `[[0,3]]` and the candidate `[0,4,8]`, the native keep/drop algorithm retains nonempty `4..<7`, `8..<11` and a nonzero span; removing the earlier `0..<3` leaves a new empty `0..<0`. List construction makes `4..<7` the fallback primary and `8..<11` an extra. This is an exact code-path gap, not a native run in this research task or inference about Sublime primary. | Find All went from `[[0,3]]` to `[[0,3],[4,7],[8,11]]`, then one selection undo returned exactly `[[0,3]]`. | Treat one Find All as one atomic selection action: one undo returns the entire pre-action snapshot, including original ownership, primary and affinity. Do not require one undo per match. |
| Split an existing native multi-selection | Current Core/native path retains the complete output and existing one-step snapshot. | No corresponding Build 4215 full-Skinny snapshot was probed. | Preserve existing tests and behavior; no extra expansion/line algorithm changes. |
| Extra/native/custom empty selections | Split snapshots preserve them. Quick Add's `occurrenceAdded` intentionally does **not** count empty extras as occurrence additions; its per-selection undo cannot restore an arbitrary snapshot's primary/affinity. Find All replaces selected native ranges. | Sublime's `view.sel()` did not expose stable ownership metadata or a native/custom-extra distinction. | Preserve Skinny's stronger invariant; never describe this as a Sublime-proven primary API behavior. |

Bounded recommendation: implement the small shared snapshot/checkpoint machinery in native, add the missing Quick Add entry and atomic Find All entry, and **reuse rather than replace the existing working Split snapshot expectation**.

## Existing seams and proposed narrow additions

### The narrow shared seam

The working ownership boundary is already present:

- `NativeEditorTextView+MultiSelection.swift:101–141` defines the `MultiSelectionSnapshot`, its `mapped(toUTF16Length:)` by `multiClampedSelections`, and `multiRestoreAfterExternalReplacement(_:)`.
- `multiSetSelections` sanitizes AppKit/external input; `multiRestoreAfterExternalReplacement` deliberately bypasses re-sanitizing/restating primary through `multiSetSelections` so **historical primary** wins over AppKit-first order and `multiExtras` can hold nonempty ownership.
- `multiRestoreAfterExternalReplacement` uses `setSelectedRange` to reenter AppKit, sets `startingSelectionAffinity`/`startingSelectionAffinityAlwaysUpstream`, restores `multiExtras`, saves/restores native internal flags, and explicitly calls `textViewDidChangeSelection` afterwards. Preserve this path.
- `SplitSelection.swift` and `SplitSelectionTests` cover pure logical-line span/primary/affinity mapping. `Occurrences.swift` covers matching, ordered expansion to a sole matching range, boundaries, and wrapping. These functions are already sufficient; no new Core checkpoint model or occurrence-match algorithm is warranted.
- `Occurrences.swift` has the focused gate `validateMenuItem`; `SkinnyDipUndoSelection` is sent by `MultiSelection.swift`'s `keyDown` path and the app routing in `SelectionCommands.swift`. Keep that routing.

The smallest shared addition is conceptually an `OccurrenceSelectionCheckpoint` owned beside `occurrenceTerm`/`occurrenceAdded`:

```swift
// Illustrative intent, not new code submitted here.
struct OccurrenceSelectionCheckpoint {
    let snapshot: MultiSelectionSnapshot
    let source: SourceIdentity
    let restoredSelections: [(range: NSRange, isPrimary: Bool)]
    let affinity: NSSelectionAffinity
    let occurrenceTerm: String?
    let occurrenceWholeWord: Bool
    let occurrenceAdded: [NSRange]
}
final class OccurrenceSelectionHistory { /* inactive source/session + snapshot FIFO */ }
```

Prefer a small `OccurrenceSelectionSession` value/class preserving the term, whole-word flag, addition indices **and** snapshot FIFO together, rather than adding independent arrays whose lengths can diverge. If retaining the existing fields to minimize integration conflict, define a single native helper that clears and captures the entire group atomically. The optional term/`nil` session is meaningful: undoing the first action must be able to return to a dormant session. Represent any existing-session phase explicitly if adding a phase model; `occurrenceAdded.isEmpty` is not an inactive-session test. An `addedIndex` predecessor can be represented by `ArraySlice(occurrenceAdded.dropLast())` without requiring a mutable index. In either representation, the snapshot—not `occurrenceAdded.last`—decides the selection to restore.

A checkpoint contains the source identity, whole snapshot before the action, the expected after-operation full selection/affinity, and the complete occurrence-session state **before** that action. At undo, restore the entire old snapshot and old occurrence state. Store the after-state before applying so an external selection action with identical-looking fields cannot be accepted as an atomic continuation. Compare ranges, explicit `isPrimary`, **all affinity**, and the expected session epoch/source. Do not compare only `selectedRanges` or only the last added range.

The action owner must capture immediately before applying a changing semantic step, not in a generic setter. The selection setter override needs a suppression guard because `multiSetSelections` and `multiRestoreAfterExternalReplacement` recursively call the native setter. The outer action owns exactly one history push; nested `setSelectedRange`/`setSelectedRanges` must not clear or push it.

Use a narrow apply helper (name indicative) rather than duplicating this lifecycle:

```swift
occurrencePerformSelectionChange(
    expectedBefore: ...,
    after: ...,
    previousSession: ...,
    apply: { ... }
)
```

It checks that the current full state is the intended predecessor, records one checkpoint, applies under a **depth/restorable suppression guard**, and restores the old boolean/count even on failure. An incrementing nesting depth is safest if a narrow counter fits current style; preserve any existing `occurrenceApplying` boolean with `defer`/previous-value restoration. Do not use an always-false assignment that can accidentally clear an outer native restoration guard.

`skinnyDipUndoSelection` first tries `occurrenceUndoSelection()`, which checks and pops at most one checkpoint; if no occurrence restore applies, it runs the existing Split restore. `validateMenuItem` for Undo Selection becomes `splitSelectionCanRestore || occurrenceSelectionCanUndo`. This retains the current routing and does not hook generic command instrumentation.

### Which direct writes remain?

The existing **seams** stay intact:

- `NativeEditorTextView+MultiSelection.swift` remains the one selection setter/sanitizer and full native snapshot/restoration adapter;
- `NativeEditorTextView+SplitSelection.swift` remains the logical Split output/path;
- `MarkdownEditing.splitSelectionSpans`, `occurrences(for:)`/`occurrenceTerm`/`nextOccurrence` remain pure Core logic;
- `NativeEditorView+Mac.swift` remains the one external-replacement/commit and selection-feedback path;
- `SelectionCommands.swift` remains app-level semantic routing.

The new selection-history logic belongs only with occurrence/session state and its apply/restoration helper, not in arbitrary setters, menu routing, Core models, or generic edit combines. Do not register selection actions with `UndoManager`, change multi-typing or `multiApply`, or interfere with `NSUndoManager` grouping.

## Checkpoint lifecycle and exact expectations

### Nonempty Quick Add start

For `cat one cat dog cat`, selecting `cat` at `8..<11`:

1. First-changing ⌘D: predecessor `[[8,11]]`; result includes that original plus new `[[16,19]]`. Preserve Skinny's **new selection is primary** contract; the Sublime probe does not establish Skinny primary semantics.
2. Second-changing ⌘D: predecessor `[[8,11,false],[16,19,true]]`; one wrapped semantic addition `[[0,3],[8,11],[16,19]]` with Skinny's new addition `0..<3` explicitly primary.
3. First Undo Selection inputs `[[8,11,false],[16,19,true]] / downstream` and wrapped post `[[0,3,false],[8,11,false],[16,19,true]]`, returning exactly `[[8,11,false],[16,19,true]] / downstream`. The primary is restored from the checkpoint, not from index `-1` or a Sublime primary observation.
4. Next Undo Selection inputs `[[8,11,true]] / downstream` and returns exactly this snapshot; only **Skinny's** explicit primary thus moves from the wrapped next's anchor to `16..<19`, then to `8..<11`.
5. When no action remains, leave selection, text, Source and remaining history unchanged. Do not consume text undo or save/re-execute predecessor matching.

If the candidate after-state is byte/field-identical to its complete predecessor, or no term can be acquired, return before clearing/replacing the session or pushing history. Do not call a setter just to normalize identical state. Otherwise compare after clamping/merging; a Core candidate existing range that only overlaps a retained **nonempty** selection may merge and must be counted as a state change with the exact pre-merge snapshot restored later. New-appends must be compared after construction, not inferred from the matcher's return being non-null.

Skinny's documented Core behavior searches after its explicit primary/new addition and wraps while excluding duplicates. The resulting document-sorted multi-selection is **not** an insertion history. `occurrenceAdded` remains useful to the session, but is no longer the sole source of checkpoint order. When Core returns an already-existing match/overlap, only the merged/native constraint is applied; do not invent a semantic addition merely because the matcher loop wrapped.

### Lone empty caret

For `cat one cat`, exact Skinny test start `NSRange(location: 9, length: 0)`:

- after lone-caret ⌘D: `[[8,11]]` (existing behavior);
- after second ⌘D: `[[0,3],[8,11]]` (existing matching behavior);
- after first Undo Selection: exactly `[[8,11]]` with its original affinity;
- after second Undo Selection: **exactly `[[9,9]]`**, with its original affinity and native primary ownership (the sole empty caret); not a derived midpoint, start, end or `[8,11]` caret;
- text and text-undo availability unchanged throughout the selection action/restoration sequence.

The empty-caret baseline may coexist with session metadata representing no match *added*. Do not use `occurrenceAdded.isEmpty` to erase the caret predecessor. One-action permission and session-start permissions are separate questions.

### Select All Occurrences

If pre-Find-All is `[[0,3]]`, ⟨post⟩ is `[[0,3],[4,7],[8,11]]`. Exactly one Undo Selection restores `[[0,3]]`, not `[0,0,4,8]`, not only `[[4,7],[8,11]]`, and not sequential deletions of ranges. The old term, whole-word decision and old session history are restored.

For any nonempty starting matches, explicitly retain the old range even when the new Select All includes it. When Select All starts from a lone empty caret, acquire matching ranges without leaving the bare caret as an extra; then a single Undo Selection restores that exact bare caret. That empty-caret Select All case is a design projection, **not** a Sublime observed claim.

When there is no moving/changing action or there are zero matches, return early **before** changing the checkpoint FIFO or its predecessor-to-current link. Disconnecting a session is not equivalent to finding zero matches. Already recorded historical actions must remain available in their current source/session when a new Select All or Quick Add resolves no additional unique occurrence.

### Split

The existing one-step `splitSelectionHistory` already takes a complete `MultiSelectionSnapshot`; its restoration currently compares current clamped selections and affinity. Keep its output and direct restore behavior but route the history clear/restore through the shared source/session invalidation guards. A Core-produced output (`SplitSelectionEdit`) must never be recovered with `Caret(0..<0)`: deriving `[0,0]` from `UTF16Selection.caret` only applies to the remote caret fallback, not a native source-replacement action.

Current behavior already satisfies logical-line Split, complete original state preservation and one-step native restoration in the covered unchanged-text tests. No code change to line-span selection or line-order sorting is recommended. No-ops must preserve an earlier usable Split predecessor if it still qualifies under the existing validity rules; the first changed state must not overwrite itself.

## Guards and invalidation

### Source identity, epochs and exact restoration

Add the narrowest viable source token, not a general model rewrite: a native owned `SourceIdentity` associated with the current `documentID` and incremented on each **accepted external whole-Source replacement**. Captures include that identity and the existing occurrence-session epoch/active flag. An `ObjectIdentifier` of the view alone is insufficient because a view serves reopened documents and reloads.

Reset the native selection histories on document-source reset and after accepted external replacement, through the existing `NativeEditorView.Coordinator` seams: establish the identity in `makeScrollView`, observe `documentID` changes in `update(from:)`, and advance it only at an accepted replacement. An exact no-op external replacement must preserve a still-valid history; a real replacement invalidates it. Refused whole replacements must leave history and source epoch untouched (`shouldChangeText`/debug `acceptsExternalReplacement`).

Checkpoint restoration must:

1. validate current source and active occurrence epoch;
2. validate all recorded UTF-16 bounds and the expected current after-state, after mapping through the existing clamp/merge/normalization semantics;
3. validate session metadata/expected selection epoch without silently accepting a same-offset but different primary/affinity or ownership state;
4. restore using the existing full `MultiSelectionSnapshot`/primary path;
5. restore predecessor occurrence state and remove exactly the one popped checkpoint;
6. preserve no text mutation, no coalescing, no `UndoManager` registration, and explicit `textViewDidChangeSelection` feedback.

A failed same-kind restore must not clear a different still-valid history type without a real source/edit/selection event. A stale snapshot may safely be discarded when its epoch/source mismatch is proven; do not guess textual offsets after edits.

### Every invalidation route

`occurrenceSessionEndedByExternalSelection()` is currently central to resetting term/additions/collapsed range; `setSelectedRanges`, `setSelectedRange`, `textDidChange`, `replaceAll`, caret movement/collapse, and `completeAcceptedReplacement` all participate. It is the right existing centralized route to **also invalidate occurrence history**, but only for unrelated external/current epoch transitions—not as an unconditional wipe called by each one of its own actions.

Preserve the rule that identical native restatements and nested setter callbacks do not count as external selection input. `setSelectedRange`, `setSelectedRanges` and `multiRestoreAfterExternalReplacement` must preserve the outer suppression flag during recursive setter work. `textViewDidChangeSelection` currently checks `multiApplying`; occurrence own apply/restoration must still send its existing explicit feedback to avoid SwiftUI visible-state drift. `splitSelectionDidMove` must remain consistent with those owner transitions and preserve only still-valid snapshots.

This brief makes **no claim** of directly observed Skinny `shouldChangeText`/`didChangeText` timing on #161. Its own author says commit `03a7d67` is behaviorally unverified due to the serialized native queue requiring a native lease. That queue was not used here.

## Focused regression inventory

### Pure MarkdownCore: reuse, no new checkpoint machinery

Existing tests already cover `splitSelectionSpans` empty document/caret-only, whole-line coverage, first/last line carets, reversed selected ranges, `startingAffinity == .downstream`, multiple input ranges/fathers, dedup/reorder/large-UTF16 and newline/UTF-16 behavior. `OccurrenceTests` cover literal matching in code, composed-character equality, `occurrenceTerm` word/bare-caret selection, wrapped and duplicate additions, plus selection/to-edit bridging/inverse.

Keep these tests; no new general history-model tests belong in Core. If semantic output gaps are found, add **only pure matching/ordering fixtures** to `OccurrenceTests`, e.g. an explicitly encodable non-document-order primary with full UTF-16 fields and a no-op return after matcher exhaustion. Do not duplicate the native snapshot tests as public-API Core history tests.

### Native: existing Split evidence, retained

Retained in `SplitSelectionEditorTests`:

- basic Split/cores/native output, no-op single-caret behavior and one-selection `skipsUndoRecording` (lines 175–176);
- empty document and multibyte UTF-16 snapshots;
- nonempty `multiExtras`, non-document-order historical nonfirst primary, affinity, and a moved Core-action path (line 219 onward);
- external selection movement, typed character, rejected remote edit, accepted whole-source reload, native text undo and multi-undo integration;
- empty/trailing exclusive empty lines, last logical line, wrapped-long-paragraph no-op, actual ⇧⌘L/⌘U key routing.

These are reviewed-existing expectations, not native evidence newly executed for this document.

### New occurrence regression file(s), prescribed rather than executed

Prefer a new `OccurrenceSelectionCheckpointEditorTests.swift` for history ownership/source/session cases to keep the existing `OccurrenceEditorTests` (#160/#161 conflict point) small, with matching-only additions in `OccurrenceTests` if needed. Use the existing test-side `NativeEditorHarness`, **not** new physical/mouse instrumentation. The follow-up implementer must obtain the native serialized queue through Chief of Staff/native lease before running them.

**Quick Add / wrapped undo**

- `cat one cat dog cat`, selected `8..<11`, two nexts wraps to `0..<3`, then undo returns `8..<11` primary + `16..<19` extra; second undo returns original `8..<11`—not a bare `8..<8`. Verify complete native state and UTF-16 check through `NSMaxRange`/mapped public selections.
- `cat one cat`, empty `9..<9` then two nexts `[[0,3],[8,11]]`; two undos `[[8,11]]`, then **exact `9..<9`**. Include `.downstream`/baseline as in existing probe and an explicit native affinity capture.
- A stored baseline with nonempty custom extras (`[cat|8–11, caret 4, caret 12]`) restores those exact extras and primary, not only occurrence-added ranges. Use programmatic `multiSetSelections`, explicitly excluding any mouse claim.
- A pure-Find-All session with no prior additions followed by a changing Quick Add gets one new predecessor; the first undo returns the full Select-All output, a subsequent undo returns the original Select-All predecessor. It must not synthesize a Fake Split fallback `caret 0`.

**One-step Select All and no-op retention**

- `cat one cat` from `0..<3` → `[[0,3],[4,7],[8,11]]`; one undo exactly restores `0..<3` including ownership/affinity. Current code's `[0,0]`-style result is the specific regression case.
- Start Select All from reversed `3..<0` and, separately, an empty `1..<1`; one undo restores exact respective snapshot. The empty-start projection is not attributed to Sublime.
- Repeating Quick Add with all matches selected or repeating identical Select All changes no visible state/affinity/session/no-op history and does not register text undo. The preceding meaningful checkpoint stays available and restores its exact predecessor once.
- A second Select All with an already-open session captures its own full predecessor, including the open session's state. A subsequent identical repeat is a no-op and records no extra checkpoint. After the changing Select All, one undo returns that captured predecessor rather than reusing the much older session-start snapshot.
- Nonempty overlap merges restore the exact pre-attempt snapshot for every subsequent undo; one failed/no-op overlap or acquisition outside a word does not clear a still-valid predecessor.

**Invalidation and session isolation**

- An exact zero-semantic-change external replacement performs no new source identity advance, notification-driven type-state clearing or checkpoint removal. A real replacement always invalidates old source/epoch captures and can restore only the native snapshot returned by its own text-undo history, not a selection checkpoint. Also test a genuine selection restatement without changed offsets/affinity: it retains history even when the platform emits a notification.
- Undo/redo **from another Source action** at controlled edit epochs cannot resurrect an old full selection snapshot or paired term/added state. Test stale epoch, not just stale range.
- `sourceIsCurrent` is false after changing `documentID` or accepted whole-Source reload even if text and ranges are identical. A refused external replacement preserves current history. No stale roster leaks into another document.
- A current exact restore retains the original primary among several nonempty native ranges, downstream affinity and nonempty/empty extras. Affinity must not be inferred from document order; primary must not be inferred from `occurrenceAdded.last`.
- Exhaustion does nothing. It does not call `super.undo`, register a text undo, change `canUndo/canRedo`, or enter Find. No redo requirement is added for selection-history in this increment.
- Apply the new history's clear only to its own occurrence invalidate/session route and existing Split relation. Split and occurrence valid histories must not accidentally clobber one another through shared setters.
- Retain the existing full Split test suite and occurrence matching/primary tests, and the in-window native text/multiselection undo integration in `NativeEditorTests`.

## #161 dependency and conflict preview

Inspected the exact requested `03a7d67` tree only. Its **one-commit delta** includes `NativeEditorTextView+EditingCommands.swift`, `NativeEditorTextView+Wrap.swift`, `BacktickEditorTests.swift` and `NativeEditorTests.swift`; its **cumulative base-to-head delta** includes 10 files, including `Occurrences.swift` (+113), `MultiSelection.swift` (+97), `NativeEditorView+Mac.swift` (+35) and `OccurrenceEditorTests.swift` (+147). Split sources/tests are not in that cumulative delta. The unrelated final-commit file list must not be mistaken for the PR's complete occurrence dependency boundary.

The native work that matters to this proposal in the exact cumulative #161 candidate is:

- Add Next begins from `multiSanitizedSelections` and keeps custom extras on session restart. Its `multiSetSelections` route preserves Skinny's primary contract rather than reading only `selectedRange()`.
- After an external replacement, a restarted first Add Next may itself add a match. Empty extras remain in the full selection but do not populate `occurrenceAdded`; only pre-existing nonempty matches do. This is intentionally different from legacy main's empty session `occurrenceAdded = [start.range]` behavior.
- Selection setters compare the full incoming/reconstructed primary-and-extra selection and affinity. Identical restatements temporarily suppress session invalidation using previous-value restoration around `super`. This is the recursive-setter seam to reuse/compose with the bounded history apply helper, not a reason for a second generic setter mechanism.
- `NativeEditorView+Mac.swift` also adds test-only edit accounting and full-replacement logging. No native run has demonstrated these #161 candidate behaviors; don't call them main-current passes.

These candidate changes leave the same bounded history need, but materially change initial-session capture and restatement handling. A new Core history abstraction or overlapping generic setter redesign on top is unnecessary.

Its final commit also has a line-ending-only normalization at EOF in `MultiSelection.swift`; preserve the common ancestor's file ending deliberately to avoid a no-content integration conflict. The known live GitHub state of this exact PR is draft and mergeable, not an integration guarantee. Later revisions can still change seams.

**Integration requirements**

- Do not absorb `03a7d67` or rebase #161 here. The follow-up native implementation should target current main after integration instructions from Chief of Staff/native lease.
- Keep new occurrence history fields/helpers away from #161's marked-text and `keyDown` portions when feasible, without bypassing those existing protections. This design adds **no caret/add-subtract checkpoints**.
- Coordinate edits to `Occurrences`/`NativeEditorView` with #161's **cumulative** session/restatement and replacement changes. New tests should use a separate checkpoint-history file, rather than duplicating `OccurrenceEditorTests`' test-scoped helper cases. Do not borrow #161's unrelated input handling or general edit-history changes into this independent design patch.
- Re-merge-validate against the true integrated #161 head before an implementation PR. #161's PR body explicitly records no native execution; do not carry forward its intended behavior as verified device evidence.

## Scope exclusions and evidence limits

- No generic selection setters/history redesign; no global Undo/Redo or text-undo changes.
- No direct caret/add-subtract checkpoints, Backtick closer-skip behavior, Find panel/literal/search-mode changes, Quick Skip, column selection, physical mouse behavior, or generic command instrumentation.
- No performance, non-macOS or product-wide Sublime-parity claim.
- The report preserves Skinny's own explicit native primary, full UTF-16 ranges, `.downstream` affinity and native-vs-extra ownership as stronger product requirements. Build 4215's exposed ordered selection array cannot prove a primary.
- Literal/regex state remains unresolved in the Sublime evidence, even though the chosen lowercase `cat` is the same under either mode. It does not license a Skinny Find/settings change.
- Sublime's initial empty-caret checkpoint is directly observed in one retained scripted run. An independent repeat was invalid due to a normal-session contamination risk and was excluded/restored; this remains an evidence limitation. No Core↔Sublime mapping of external selection assignment or invalidation is claimed.
- This new brief makes **no fresh Skinny runtime claim**. Current-gap statements above derive from exact current code/test inspection; the future native implementer must run the listed regressions under the appropriate lease before claiming green behavior.

## Recommended bounded implementation order

1. Add source/session metadata and complete-checkpoint capture at the two existing native occurrence action entry points; use setter suppression only inside the apply helper. Reuse `MultiSelectionSnapshot`.
2. Add one Quick Add predecessor for each real semantic change, including the existing first lone-caret expansion. Add one predecessor per successful Find All action. Preserve no-op history.
3. Route one Undo Selection through complete checkpoint restoration, restoring old occurrence metadata simultaneously; otherwise retain the current Split behavior.
4. Add narrowly targeted Core matching tests only if necessary, then new native history tests without reorganizing existing ones. Preserve current Split and occurrence tests.
5. Under a future authorized native lease, run focused Core and native tests, then the existing Multi-Selection/Native undo integration. Compare #161's actual merged head for direct setter/session overlaps; never claim a physical mouse or complete Sublime-parity result.

**Minimum release boundary:** logical Split protection, wrapped Quick Add undo and exact initial lone-caret restoration, atomic one-step Find All restoration, complete native selection state and source/epoch/no-op guards. Anything beyond those boundaries is a separate requirement rather than an implied convenience of the new checkpoint stack.

## Source map

- [Build 4215 runtime evidence](sublime-selection-soft-undo-runtime.md) — authoritative captured command/selection evidence, including wrapped-arithmetic, one-step Find All and limitations.
- [Editor-fidelity benchmark](editor-fidelity-benchmark.md) — prior contract research, but not a replacement for the captured Build 4215 runtime results.
- [ADR-0012, Editing Commands](../adr/0012-editing-commands.md) — focused edit application and inverse routing; not a license for global text-undo changes.
- [ADR-0013, Multi-Selection on NSTextView](../adr/0013-multi-selection-on-nstextview.md) — strongest product invariant and real-compatibility boundary.
- Reviewed main `bdf070eb`: `SkinnyDip/Platform/NativeEditorTextView+MultiSelection.swift`, `+Occurrences.swift`, `+SplitSelection.swift`, `+Mac.swift`, `NativeEditorView+Mac.swift`, `SkinnyDip/App/SelectionCommands.swift`, `Packages/MarkdownCore/Sources/MarkdownCore/MarkdownEditing/Occurrences.swift`, `SplitSelection.swift` and `MultiSelection.swift`; their named `Occurrence`, `MultiSelection`, `SplitSelection`, `OccurrenceEditor` and `SplitSelectionEditor` tests.
- Read-only dependency: `gh issue comment --issue 159 --text` at `03a7d67f736bd28327382fa89cedd9c369e0c8b9`, tree `9d92e2eb69c3d34d217a8667937604ed2cda92e1`, read through its cumulative `bdf070eb...03a7d67` tree and own PR status. No code from it was adopted or written to the working tree.
