# Sublime Text 4215 selection soft undo: runtime probes

**Status:** observed runtime facts, not a parity specification
**Probe date / documentation access:** 2027-01-01
**Supersedes:** no prior report. This supplements [Editor fidelity benchmark](editor-fidelity-benchmark.md), whose macOS keymap evidence matches this installation.

## Bottom line

On the installed **Sublime Text Build 4215 (ST4)**, the exact wrapped-empty-caret sequence behaved as follows:

1. `cat one cat`, one empty upstream caret at **9**.
2. First `find_under_expand`: **`[[8, 11]]`**.
3. Second `find_under_expand`: **`[[0, 3], [8, 11]]`** (wrapped addition).
4. First `soft_undo`: **`[[8, 11]]`**.
5. Second `soft_undo`: **`[[9, 9]]`** — the original empty caret, **not** a caret derived from `8..<11`.

`find_all_under` took **one** `soft_undo` to restore its immediate single-selection predecessor in the probed sequence. Both Quick Add and Find All were reversed in reverse checkpoint order, even when the newest region preceded the existing regions in document order. None of those bounded operations changed the text.

The `View.sel()` API exposes **sorted, non-overlapping regions**, not a separately identified primary region. I report the last API element below but **do not identify it as the primary/focus region**. No mouse or physical-input behavior was tested.

## Sources and levels of evidence

### Primary local source

- Application: `/Applications/Sublime Text.app`; `CFBundleShortVersionString`: **Build 4215**, `CFBundleVersion`: **4215**.
- Executable: `/Applications/Sublime Text.app/Contents/MacOS/sublime_text`.
- Package: [`Default.sublime-package`](/Applications/Sublime%20Text.app/Contents/MacOS/Packages/Default.sublime-package), archive member `Default (OSX).sublime-keymap`.
- That member maps `super+u` → `soft_undo`, `super+shift+u` → `soft_redo`, `super+d` → `find_under_expand`, `super+k`, `super+d` → `find_under_expand_skip`, and `ctrl+super+g` → `find_all_under`.
- Its `Default (OSX).sublime-mousemap` maps plain single-click `super` → `drag_select` with `{"additive": true}` and `shift+super` → `drag_select` with `{"subtractive": true}`. Plain `alt` → `drag_select` with `{"by": "columns"}`. Thus this installation supports **⌘-click addition, ⇧⌘-click subtraction, and ⌥ column selection**; it does not establish that ⌥-click toggles a caret. Those are source facts only, not mouse-runtime results.
- `Default/find.py` includes `find_under_expand`, `find_under_expand_skip`, and `find_all_under` in the commands that clear incremental-find state. The actual commands are native application commands; that fragment does **not** define selection-history semantics.

Source hashes were captured under `.build/sublime-soft-undo-probe/source-hashes.json` (table below). Hashes do not publish or modify the application contents.

| Item | SHA-256 |
|---|---|
| Installed executable | `1b3821733210d98eca8f46d97d0919d6b05d5d80324854090a095298835bc66a` |
| `Default.sublime-package` | `777b0c9c45370c84f67b05f8206f1274b4d83de69698fa79cafd7fc1bca39ec6` |
| Archived macOS keymap | `ff95fa28499c82eb030f6359936bb6177f86f73be0ae4259943d2432fe11e010` |

### Official documentation

- [Multiple Selection with the Keyboard](https://www.sublimetext.com/docs/multiple_selection_with_the_keyboard.html) documents multiple carets/selections, “Quick Add Next,” “Find All,” and using **Undo Selection** to step backwards after adding lines or Quick Add Next. It does not specify original-caret checkpoints, internal ordering/primary state, undo exhaustion, or invalidation.
- [Sublime Text API Reference](https://www.sublimetext.com/docs/api_reference.html) is the source for the `View`, `Selection`, and `Region` APIs used here. Its `Selection` contract is **“Maintains a set of sorted non-overlapping Regions.”** This is why an array index must not be silently treated as the most recently added or primary region.

Documentation and keymaps establish supported commands and API contracts. The tables below are distinct runtime measurements of this Build 4215 installation.

## Execution and isolation

### Verified method

The successful probe used:

- Actual installed executable path reported by `sublime.executable_path()`; no substituted engine or simulated algorithm.
- A newly created **HOME under this worktree’s ignored `.build/sublime-soft-undo-probe/`**. Runtime-reported packages and state paths were under that HOME: `.build/sublime-soft-undo-probe/home/Library/Application Support/Sublime Text/{Packages,Local}`.
- `--multiinstance --background --debug` on that executable. A `sandbox-exec` seatbelt profile denied writes to the real `~/Library/Application Support/Sublime Text` and `~/Library/Caches/Sublime Text` paths. It allowed ordinary default operations elsewhere.
- Build 4215’s bundled Python **3.14.6** plugin host on macOS **27.4**, OS build **26D5036l**, **arm64**. A per-isolated-HOME `Packages/User/.python-version` selected `3.14`. Safe Mode disables its 3.3 host, so `plugin_loaded()` was deferred until the 3.14 host was ready.
- A plugin scheduled with `sublime.set_timeout(..., 200)`; fresh scratch `View`s from `Window.new_file()`; direct `View.run_command(...)` and the documented `View.sel()` / `sublime.Region(a, b)` API. `Selection.xpos()` is not relevant to these offsets and was not used.
- `view.sel().clear()` and `view.sel().add(...)` established the stated initial selection. `view.run_command("append", {"characters": text})` only established fixture text; a fresh scratch buffer starts at `[0, 0]`. There were no pre-existing documents, preferences, or session data in the successful probe HOME.

Every operation was synchronously invoked and immediately snapshotted within the callback. This is **application-side API evidence**, not a physical keyboard/IME/accessibility or foreground-UI claim. The probe did not synthesize keyboard shortcuts; command names were invoked directly. No Skinny production/test code or native/Xcode test queue was touched.

### Raw evidence

All paths below are **relative to this worktree** and intentionally ignored by `.gitignore`; they are reproducibility evidence, not additional source files in the commit.

| Artifact | Contents |
|---|---|
| `.build/sublime-soft-undo-probe/selection_soft_undo_probe_first.py` | Probe used for the initial successful run. Metadata was edited afterward to avoid relying on an unproven extra environment variable; command mechanics are unchanged. |
| `.build/sublime-soft-undo-probe/results-main.json` | Byte-preserved raw results of that run: 4 probes, 32 steps, status `ok`. Contains every before/after region `(a, b)`, selected text, whole-buffer text and SHA-256, `change_count`, return value, and region multiset delta. |
| `.build/sublime-soft-undo-probe/home-console.log` | Startup using the real installed executable and redirected paths. |
| `.build/sublime-soft-undo-probe/protect-primary.sb` | Write-deny guard for the principal’s Sublime data/cache paths. |
| `.build/sublime-soft-undo-probe/source-hashes.json` | Exact hashes and code-signing identity. |
| `official-*.txt` in the same directory | Plain-text captures of cited official documentation, accessed 2027-01-01. |

To repeat, replace `<probe>` with the absolute ignored probe directory and use a **new** `<probe>/HOME` whose `Packages/User` contains that script plus `.python-version` containing `3.14`:

```sh
ST_PROBE_PROFILE=full HOME="<probe>/HOME" \
  sandbox-exec -f "<probe>/protect-primary.sb" \
  "/Applications/Sublime Text.app/Contents/MacOS/sublime_text" \
  --multiinstance --background --debug
```

The script writes `results.json` under `<probe>`. The archived `results-main.json` is the retained original output. Run only with redirected HOME and a primary-data write guard. The flags/probe dependencies below limit what a repeat proves.

### Isolation boundaries

An initial documented Safe Mode launch failed before plugins loaded. Its console showed `safe mode, disabling python 3.3`; the ignored 3.14 host was active but the new User plugin was not yet loaded when that process stalled. I did not reuse it for semantic results. Cleanup targeted only its test-owned paths and process.

Copying/modifying the application’s bundle for preloaded instrumentation failed code-signature checks. That route was abandoned and the copied bundle removed. The successful path instead ran the unmodified installed executable with redirected HOME and the explicit write guard. No installed app resource was modified. `guard` and confirmed runtime paths, rather than the absence of a user session alone, protect the principal’s Sublime state.

A later attempt to repeat the run in another fresh HOME did not yield an isolated result: its startup diagnostics referenced the principal’s installed Package Control path, and it generated no `results-validation.json`. That failed attempt is not semantic evidence for this report. All probe launches have stopped and probe-owned processes are gone. Only the retained run whose recorded executable, packages and state paths establish redirect-and-guard isolation supplies the findings below. The original metadata’s additional `CFFIXED_USER_HOME` assertion is not relied upon. Existing Sublime preference/session contents were not read for research or used to derive results. No repair or replacement of the principal’s state was attempted, and the successful reported runtime was prevented from writing its primary data/cache paths.

## Observed settings and find-mode limitation

The fresh scratch view reported:

```text
word_separators = ./\()"'-:,.;<>~!@#$%^&*|+=[]{}`~?
sub_word_separators = _
find_selected_text = false
regex_auto_escape = true
auto_find_in_selection = false
```

`find_under_expand`, `find_under_expand_skip`, and `find_all_under` were invoked with no command arguments. The Find panel was neither opened nor altered. **The underlying literal/regular-expression control state was not read.** Consequently the literal characters `cat` in these fixtures must not be described as a separately verified literal-search/regex-off setup. They also cannot distinguish literal `cat` from an escaped matching regular expression. Whole-word, case-variant, punctuation-pattern and other separator behavior were not established. `regex_auto_escape: true` is an observed preference value, not proof of the native Quick Find control state.

## 1. Empty caret, wrapped Quick Add, two soft undos

Exact initial fixture: `cat one cat`. Offset **9** is inside the second `cat` (`8 ≤ 9 < 11`; `11` is its end). All region pairs are forward `[a, b]`; `[9, 9]` is the original **empty/upstream** caret, not the ten-character range `0..<9`.

| Step | Exact operation (after fixture creation) | Resulting complete `View.sel()` array | Last API element |
|---:|---|---|---|
| setup | `view.run_command("append", {"characters": "cat one cat"})` | `[[0, 0]]` | `[0, 0]` |
| setup | `view.sel().clear(); view.sel().add(sublime.Region(9, 9))` | `[[9, 9]]` | `[9, 9]` |
| 1 | `view.run_command("find_under_expand", {})` | `[[8, 11]]` | `[8, 11]` |
| 2 | `view.run_command("find_under_expand", {})` | `[[0, 3], [8, 11]]` | `[8, 11]` |
| 3 | `view.run_command("soft_undo", {})` | `[[8, 11]]` | `[8, 11]` |
| 4 | `view.run_command("soft_undo", {})` | `[[9, 9]]` | `[9, 9]` |
| 5 | `view.run_command("soft_redo", {})` | `[[8, 11]]` | `[8, 11]` |
| 6 | `view.run_command("soft_redo", {})` | `[[0, 3], [8, 11]]` | `[8, 11]` |
| 7 | `view.run_command("soft_redo", {})` | `[[0, 3], [8, 11]]` | `[8, 11]` |

**Text invariant:** every selection operation above, including two undos and three redos, left the text exactly `cat one cat` (UTF-8 SHA-256 `1618bd73ef818ccb2b8262b18fcb1141b58e1031df0e580820e3d469cf220448`) and left `change_count` at **1**. Only initial `append` changed text (`""` → `cat one cat`).

**Answers:** **yes**, the first soft undo restored only `8..<11`; **yes**, the second restored the original caret **9**, not an offset derived by tracking or removing `8..<11`. The effective history retained that empty-caret predecessor. This probe cannot distinguish whether the direct setter itself inserted that checkpoint or the next Quick Add captured its input state; it does prove restoration of the state before either Quick Add.

The two `soft_redo` calls exactly reversed the two undos. A third redo left the same regions in this sequence, consistent with exhausted redo states. It does **not** test redo after an intervening edit or selection replacement.

## 2. Find All from one known selection

Exact initial fixture: `cat one cat cat` (three matches), initial range `[[0, 3]]`.

| Operation | Resulting complete `View.sel()` array | Last API element | Text / `change_count` |
|---|---|---|---|
| `view.sel().clear(); view.sel().add(sublime.Region(0, 3))` | `[[0, 3]]` | `[0, 3]` | `cat one cat cat` / 1 |
| `view.run_command("find_all_under", {})` | `[[0, 3], [8, 11], [12, 15]]` | `[12, 15]` | unchanged / 1 |
| `view.run_command("soft_undo", {})` | `[[0, 3]]` | `[0, 3]` | unchanged / 1 |

**Answer:** **one checkpoint / one `soft_undo`** restored the exact single-selection predecessor `[[0, 3]]`. Text was unchanged, SHA-256 `091ce1d89e7a6cbd0554808ce48e0be6cbd6deca30609ac1fbb439eeebf13b74`.

### Deliberate extra boundary probe

A second `soft_undo` after restoring that predecessor changed the scratch buffer from `cat one cat cat` to `""`, changed `change_count` from 1 to 2, and left `[[0, 0]]`. The following `soft_redo` restored `cat one cat cat`, `[[0, 3]]`, `change_count` 3; another restored the three-range selection with no text change.

Therefore **soft undo can fall through to buffer edit history after selection states are exhausted** in this runtime/API sequence. This is not text mutation by `find_all_under` or by the first selection undo. This extra boundary is a directly observed result; it is not a general model of native text-undo coalescing.

## 3. Quick Add with document-order divergence

Exact initial fixture: `cat one cat dog cat`, initial selection `[8, 11]`. Later `16..<19` is added first; the next addition wraps to earlier `0..<3`.

| Operation | Resulting complete `View.sel()` array | Last API element | Text unchanged? |
|---|---|---|---|
| `view.sel().clear(); view.sel().add(sublime.Region(8, 11))` | `[[8, 11]]` | `[8, 11]` | yes |
| `view.run_command("find_under_expand", {})` | `[[8, 11], [16, 19]]` | `[16, 19]` | yes |
| `view.run_command("find_under_expand", {})` | `[[0, 3], [8, 11], [16, 19]]` | `[16, 19]` | yes |
| `view.run_command("soft_undo", {})` | `[[8, 11], [16, 19]]` | `[16, 19]` | yes |
| `view.run_command("soft_undo", {})` | `[[8, 11]]` | `[8, 11]` | yes |
| `view.run_command("soft_redo", {})` | `[[8, 11], [16, 19]]` | `[16, 19]` | yes |
| `view.run_command("soft_redo", {})` | `[[0, 3], [8, 11], [16, 19]]` | `[16, 19]` | yes |

The fixture remained `cat one cat dog cat`, SHA-256 `0c0a92d432cd134cf42db1729bbee8b2c928b0058688e4e528ba43b1e96f2b5c`, at `change_count` 1 throughout.

The wrapped `0..<3` addition is removed by the first undo even though it is **not the last API element**. The second undo then removes `16..<19`, leaving the predecessor. This directly rules out treating the sorted last API entry as “the region just added” for this wrapped sequence. The ordered region payload itself is document-sorted/non-overlapping; it does not preserve addition chronology. **Primary/focus restoration is therefore unresolved, not implied by these arrays.**

`find_under_expand_skip` / Quick Skip was not needed to answer checkpoint count and was **not probed**; it remains later scope as requested.

## 4. Extra-caret toggle / mouse boundary

Direct API behavior was observed separately, from `[[0, 3]]` in `cat one cat`:

| Operation | Resulting complete `View.sel()` array | Text unchanged? |
|---|---|---|
| `view.sel().add(sublime.Region(8, 11))` | `[[0, 3], [8, 11]]` | yes |
| `view.sel().subtract(sublime.Region(8, 11))` | `[[0, 3]]` | yes |
| `view.run_command("soft_undo", {})` | `[[0, 0]]` | **no: text became `""`; `change_count` 1 → 2** |

In this sequence the direct `Selection.add` / `subtract` mutations exposed no intervening selection-undo checkpoint before edit history. Their behavior must not be ascribed to native mouse toggling.

I did **not** invoke `drag_select` with a fabricated mouse position or synthesize mouse events. The source mousemap establishes actual modifier bindings, but does not prove click hit-testing, removal of an existing caret at the clicked point, column behavior, or corresponding selection-history checkpoints. **The extra-caret toggle could not be established through the sampled documented selection API.** This is an evidence limitation, not proof that no API route exists.

## Explicit unknowns — do not carry forward as facts

- Which region native Sublime treats as the primary/focus, and whether undo/redo restores a separate primary identity. `View.sel()` and its last element do not answer that.
- Exact literal/regex Find-panel flags, other find modes/settings, non-literal matching, case behavior, partial matches and whole-word off behavior. The ordinary `cat` values above intentionally leave these unproven.
- Command behavior in a real window when commands are delivered across event-loop turns instead of the synchronous main-callback sampling used by the retained run. `--background` and threaded plug-in execution are runtime differences, not unreported production approximations.
- General history invalidation after a separate edit or external selection replacement, and redo invalidation after such intervention. Only the specific extra-soft-undo boundary and direct add/subtract sequence above were measured.
- Physical mouse hit-testing/toggling and hardware keys, IME or accessibility behavior. None was exercised.
- Quick Skip, reversed selections, column typing, line additions, non-empty start-caret variants, scroll restoration and other commands.
- Whether these results carry across different Sublime builds, macOS versions, user settings, sessions or application configurations. There is no general Sublime/Skinny parity claim beyond the recorded Build 4215 sequences.

## Bounded implication for later Skinny work (not implementation)

A future test can require this exact recorded payload restoration: for the wrapped sequence, undo restores the entire prior selection **including the original empty caret** on the second step; Find All restores its single predecessor in one step; wrapped addition order must not be inferred from the sorted last region. Keep text and selection edits in the observed soft-undo boundary as separate test cases. Any focus/primary anchor, mouse-toggle, find-mode or invalidation requirement needs its own new evidence rather than extrapolation from this report.
