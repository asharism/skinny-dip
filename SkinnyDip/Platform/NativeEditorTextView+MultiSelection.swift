#if os(macOS)
import AppKit
import MarkdownCore

/// Multi-Selection (#119): empty carets and column typing on the native editor,
/// proved by the #115 spike. AppKit drops zero-length ranges from
/// `selectedRanges`, so extra carets live in `multiExtras` while the **primary**
/// stays in `selectedRange`; all-range selections (⌥-drag column, find's Select
/// All, ⌘D) stay in AppKit's `selectedRanges`. Extra carets are
/// `NSTextInsertionIndicator` subviews (the system caret view, so blinking stays
/// in sync); extra selected ranges are painted in `drawBackground`. Typing,
/// deleting and moving apply to every selection as one edit with one undo step
/// (ADR-0012's minimal-edit rule generalized to N spans).
extension NativeEditorTextView {
    // MARK: State

    /// True when our extra selections are live. AppKit still sees exactly one
    /// selection; marked text and Writing Tools collapse to it first.
    var multiActive: Bool {
        multiSelections.count > 1 && !hasMarkedText() && !isWritingToolsActive
    }

    /// Every selection in document order, flagging the primary. AppKit's own
    /// multiple ranges (⌥-drag column, find's Select All) count as they are;
    /// empty carets live in `multiExtras` because AppKit drops them.
    var multiSelections: [(range: NSRange, isPrimary: Bool)] {
        let ranges = selectedRanges.map(\.rangeValue)
        // A source-bound text declaration also covers a literal edit's
        // custom empty carets. In that case AppKit owns only its first caret.
        var primary = validatedOccurrenceLogicalPrimary(ranges: ranges)
        if primary == nil {
            primary = validatedTextEditLogicalPrimary(ranges: ranges)
        }
        if ranges.count > 1 || primary != nil {
            // AppKit's native primary is document-first. Only a separately
            // validated text or occurrence declaration may override its flag.
            let logical = ranges + multiExtras
            var flagged = logical.map { (range: $0, isPrimary: false) }
                .sorted { $0.range.location < $1.range.location }
            let nativePrimary = primary ?? selectedRange()
            // Only the first match is primary, including duplicate native ranges.
            if let index = flagged.firstIndex(where: { $0.range == nativePrimary }) {
                flagged[index].isPrimary = true
            } else if !flagged.isEmpty {
                flagged[flagged.count - 1].isPrimary = true
            }
            return flagged
        }
        var all = multiExtras.map { (range: $0, isPrimary: false) }
        all.append((range: selectedRange(), isPrimary: true))
        all.sort { $0.range.location < $1.range.location }
        return all
    }

    /// Clamped and merged selections for the edit math. Un-hooked AppKit
    /// selectors (⌘A, word deletes, …) can move the primary onto an extra or
    /// leave extras past the end after an external edit; spans must be
    /// disjoint and in bounds before they are applied.
    var multiSanitizedSelections: [(range: NSRange, isPrimary: Bool)] {
        multiClampedSelections(multiSelections)
    }

    /// Clamp candidate ranges to the current text, retaining primary status
    /// through the same merge rules as a Multi-Selection edit.
    func multiClampedSelections(_ selections: [(range: NSRange, isPrimary: Bool)]) -> [(range: NSRange, isPrimary: Bool)] {
        let length = (string as NSString).length
        let clamped = selections.map { sel -> (range: NSRange, isPrimary: Bool) in
            let loc = min(max(sel.range.location, 0), length)
            let end = min(max(NSMaxRange(sel.range), loc), length)
            return (NSRange(location: loc, length: end - loc), sel.isPrimary)
        }
        return multiMerge(clamped)
    }

    /// Esc, a plain click, marked text: back to the primary selection alone.
    func multiCollapse() {
        multiBreakTyping()
        multiExtras = []
    }

    func multiBreakTyping() { multiTypingSession = nil }

    /// Sets the full selection list, merging overlaps and touches. The primary
    /// stays in `selectedRange`; a merged selection keeps primary status if
    /// either part had it.
    func multiSetSelections(_ selections: [(range: NSRange, isPrimary: Bool)]) {
        // Ordinary Add/Select All and other complete outputs use native primary
        // semantics. Only an exact occurrence predecessor or validated native
        // custom-to-native restatement may install the bounded override.
        occurrenceSelectionOwner = nil
        let merged = multiMerge(selections)
        let wasApplying = multiApplying
        multiApplying = true
        if merged.allSatisfy({ $0.range.length > 0 }) {
            multiExtras = []
            setSelectedRanges(merged.map { NSValue(range: $0.range) }, affinity: .downstream, stillSelecting: false)
        } else {
            multiExtras = merged.filter { !$0.isPrimary }.map(\.range)
            let primary = merged.first(where: { $0.isPrimary })?.range ?? merged.last?.range ?? NSRange(location: 0, length: 0)
            setSelectedRange(primary)
        }
        multiApplying = wasApplying
        multiRefreshCarets()
        // The apply suppressed selection notifications; sync the bindings now.
        if !wasApplying {
            editorCoordinator?.textViewDidChangeSelection(Notification(name: NSTextView.didChangeSelectionNotification, object: self))
        }
    }

    /// AppKit exposes a canonical document-first native plural range order.
    /// Only a separately validated occurrence snapshot may carry a distinct
    /// logical primary; request order and occurrenceAdded are not identities.
    /// Other snapshots keep their historical primary.
    /// multiExtras and drawBackground support nonempty spans and empty carets.
    struct MultiSelectionSnapshot {
        var selections: [(range: NSRange, isPrimary: Bool)]
        var affinity: NSSelectionAffinity
        var usesNativeRanges = false
        // An ordinary Core text edit can serialize a verified occurrence
        // primary without also declaring occurrence session membership.
        // Its exact destination Source is captured with the edit, never read
        // back from unrelated native text later.
        var logicalPrimaryAfterTextEdit: NSRange?
        var textEditSource: String?

        func mapped(to source: String, primary: NSRange?) -> Self {
            let length = (source as NSString).length
            let clamped = selections.map { selection -> (range: NSRange, isPrimary: Bool) in
                let start = min(max(selection.range.location, 0), length)
                let end = min(max(NSMaxRange(selection.range), start), length)
                return (NSRange(location: start, length: end - start), selection.isPrimary)
            }
            guard let primary, primary.length > 0 else {
                return Self(selections: clamped, affinity: affinity, usesNativeRanges: usesNativeRanges)
            }
            let start = min(max(primary.location, 0), length)
            let mapped = NSRange(location: start, length: min(primary.length, length - start))
            return Self(
                selections: clamped, affinity: affinity, usesNativeRanges: false,
                logicalPrimaryAfterTextEdit: mapped, textEditSource: source
            )
        }
    }

    var multiSelectionSnapshot: MultiSelectionSnapshot {
        let ranges = selectedRanges.map(\.rangeValue)
        let primary = validatedTextEditLogicalPrimary(ranges: ranges)
        return MultiSelectionSnapshot(
            selections: multiSanitizedSelections,
            affinity: selectionAffinity,
            usesNativeRanges: selectedRanges.count > 1,
            logicalPrimaryAfterTextEdit: primary,
            textEditSource: primary == nil ? nil : string
        )
    }

    func multiSelectionSnapshotsEqual(_ lhs: MultiSelectionSnapshot, _ rhs: MultiSelectionSnapshot) -> Bool {
        let sourceMatches: Bool = {
            switch (lhs.textEditSource, rhs.textEditSource) {
            case (nil, nil): return true
            case let (before?, after?): return before.utf16.elementsEqual(after.utf16)
            default: return false
            }
        }()
        return lhs.affinity == rhs.affinity && lhs.usesNativeRanges == rhs.usesNativeRanges
            && lhs.logicalPrimaryAfterTextEdit == rhs.logicalPrimaryAfterTextEdit
            && sourceMatches
            && lhs.selections.elementsEqual(rhs.selections) {
                $0.range == $1.range && $0.isPrimary == $1.isPrimary
            }
    }

    /// Restore a complete snapshot and verify the physical representation that
    /// AppKit accepted. A validated native logical primary is distinct from
    /// AppKit's required document-first physical primary.
    @discardableResult
    func multiRestoreSelections(
        _ snapshot: MultiSelectionSnapshot, skipPrimaryAffinity: Bool = false,
        restoringOccurrencePrimary proof: OccurrenceLogicalPrimaryProof? = nil
    ) -> Bool {
#if DEBUG
        nativeEditorTrace("MULTI phase:restore-entry requestedAffinity:\(snapshot.affinity.rawValue) requested:\(snapshot.selections) skipPrimaryAffinity:\(skipPrimaryAffinity) native:\(snapshot.usesNativeRanges) \(debugNativeTraceState)")
#endif
        let merged = multiClampedSelections(snapshot.selections)
        let primaryIndex = merged.firstIndex(where: { $0.isPrimary }) ?? merged.indices.last
        let primary = primaryIndex.map { merged[$0] }
            ?? (range: NSRange(location: 0, length: 0), isPrimary: true)
        // An unflagged snapshot falls back to its last range as primary. Exclude
        // that exact index from extras instead of duplicating its false flag.
        let extras = merged.indices.filter { $0 != primaryIndex }.map { merged[$0].range }
        textEditLogicalPrimary = nil
        if let proof {
            guard !skipPrimaryAffinity, !hasMarkedText(), !isWritingToolsActive,
                  proof.source.utf16.elementsEqual(string.utf16), proof.declaredPrimary.length > 0,
                  validateExactOccurrencePrimitiveMembership(snapshot),
                  snapshot.selections.filter(\.isPrimary).map(\.range) == [proof.declaredPrimary]
            else { return false }
        } else {
            // A complete native setter keeps physical document-first primary
            // semantics unless an exact predecessor supplies identity proof.
            occurrenceSelectionOwner = nil
        }

        let wasApplying = multiApplying
        let wasOccurrenceApplying = occurrenceApplying
        multiApplying = true
        occurrenceApplying = true
        defer {
            occurrenceApplying = wasOccurrenceApplying
            multiApplying = wasApplying
            multiRefreshCarets()
            if !wasApplying && !wasOccurrenceApplying {
                editorCoordinator?.textViewDidChangeSelection(
                    Notification(name: NSTextView.didChangeSelectionNotification, object: self)
                )
            }
#if DEBUG
            nativeEditorTrace("MULTI phase:restore-exit requestedAffinity:\(snapshot.affinity.rawValue) requested:\(snapshot.selections) snapshotEqual:\(multiSelectionSnapshotsEqual(multiSelectionSnapshot, snapshot)) \(debugNativeTraceState)")
#endif
        }
        if snapshot.usesNativeRanges && merged.allSatisfy({ $0.range.length > 0 })
            // Empty custom selections are restored through their physical
            // primary and extras; AppKit cannot read them back as native plurals.
            && !(snapshot.logicalPrimaryAfterTextEdit != nil
                && merged.contains(where: { $0.range.length == 0 })) {
            let canonical = merged.sorted { $0.range.location < $1.range.location }
            guard Set(merged.map(\.range)).count == merged.count else { return false }
            setSelectedRanges(
                canonical.map { NSValue(range: $0.range) },
                affinity: snapshot.affinity, stillSelecting: false
            )
#if DEBUG
            nativeEditorTrace("MULTI phase:native-plural-readback \(debugNativeTraceState)")
#endif
            multiExtras = []
            guard selectedRanges.map(\.rangeValue) == canonical.map(\.range),
                  selectionAffinity == snapshot.affinity
            else { return false }
        } else if skipPrimaryAffinity,
                  // Existing ordinary closer skips keep their behavior. The
                  // marked exception applies only to a Core-proved destination.
                  (pendingMarkedBacktick == nil || markedBacktickSkipsAffinity(for: primary.range)) {
            setSelectedRange(primary.range)
            multiExtras = extras
#if DEBUG
            nativeEditorTrace("MULTI phase:skip-affinity-readback \(debugNativeTraceState)")
#endif
            guard selectedRange() == primary.range,
                  multiExtras == extras
            else { return false }
        } else {
            setSelectedRange(primary.range, affinity: snapshot.affinity, stillSelecting: false)
            multiExtras = extras
#if DEBUG
            nativeEditorTrace("MULTI phase:requested-affinity-readback requested:\(snapshot.affinity.rawValue) \(debugNativeTraceState)")
#endif
            if snapshot.affinity == .upstream && primary.range.length == 0,
               (selectedRange() != primary.range || selectionAffinity != .upstream) {
                // A matching range and affinity are already correct, even
                // when an extra or previous non-LF makes an assist ineligible.
                guard requestUpstreamHardLFProjectionAfterSetter(
                    range: primary.range, affinity: snapshot.affinity,
                    stillSelecting: false, admittingOwnedSnapshot: true
                ) == .retained else { return false }
            }
            guard selectedRange() == primary.range,
                  multiExtras == extras,
                  selectionAffinity == snapshot.affinity
            else { return false }
        }

        if let proof {
            return restoreOccurrenceLogicalPrimary(from: snapshot, declaredPrimary: proof.declaredPrimary)
        }
        if let primary = snapshot.logicalPrimaryAfterTextEdit {
            // Source/session cleanup happened in didChangeText. This is now a
            // selection-only handoff of one exact Core primary, never a session.
            return restoreTextEditLogicalPrimary(from: snapshot, declaredPrimary: primary)
        }
        return true
    }

    private func markedBacktickSkipsAffinity(for range: NSRange) -> Bool {
        guard markedKeyboardBacktickEvent == .owned,
              let accepted = pendingMarkedBacktick
        else { return false }
        return accepted.markerDestinations.contains(range)
    }

    /// External document replacement entry point used by NativeEditorView.
    /// Native edits call the general snapshot restorer directly.
    func multiRestoreAfterExternalReplacement(
        _ snapshot: MultiSelectionSnapshot
    ) -> Bool {
        multiRestoreSelections(snapshot)
    }

    private func multiMerge(_ selections: [(range: NSRange, isPrimary: Bool)]) -> [(range: NSRange, isPrimary: Bool)] {
        let sorted = selections.sorted { $0.range.location < $1.range.location }
        var result: [(range: NSRange, isPrimary: Bool)] = []
        for sel in sorted {
            if let last = result.last, sel.range.location <= NSMaxRange(last.range) {
                let upper = max(NSMaxRange(last.range), NSMaxRange(sel.range))
                result[result.count - 1] = (
                    NSRange(location: last.range.location, length: upper - last.range.location),
                    last.isPrimary || sel.isPrimary
                )
            } else {
                result.append(sel)
            }
        }
        return result
    }

    // MARK: One combined edit, one undo step

    struct MultiApplyOutcome {
        struct Inverse {
            let spans: [MultiSpan]
            let undoTarget: MultiSelectionSnapshot
            let destination: MultiSelectionSnapshot
        }
        var changed = false
        var destinationRestored: Bool?
        var inverse: Inverse?
    }

    struct MultiSpan {
        var range: NSRange
        var replacement: String
    }

    /// Maps an old-text offset into the new text after `spans`: shifts by the
    /// length deltas of the spans that end at or before it; an offset inside a
    /// replaced span lands at that span's new end.
    func multiOffsetInNewText(_ offset: Int, spans: [MultiSpan]) -> Int {
        var delta = 0
        for span in spans.sorted(by: { $0.range.location < $1.range.location }) {
            let length = (span.replacement as NSString).length
            if NSMaxRange(span.range) <= offset {
                delta += length - span.range.length
            } else if span.range.location < offset {
                return span.range.location + delta + length
            } else {
                break
            }
        }
        return offset + delta
    }

    /// Applies N spans against the old text as one change, bottom-up so earlier
    /// offsets stay valid, and registers one inverse edit so undo restores the
    /// text **and every selection**. AppKit's own text undo is skipped, as in
    /// `apply(_:)`. `coalesce` leaves the undo group open for typing runs.
    /// `redo` is the exact output of the edit registered by an inverse. Keeping
    /// it separate from the current caret makes an intervening closer skip a
    /// selection-only move, not an accidental rewrite of the recorded redo.
    /// The result reports an actual text application, not merely delegate acceptance.
    @discardableResult
    func multiApply(
        _ spans: [MultiSpan],
        after: [(range: NSRange, isPrimary: Bool)],
        undoable: Bool = true,
        coalesce: Bool = false,
        skipPrimaryAffinity: Bool = false,
        usesNativeRanges: Bool? = nil,
        redo: MultiSelectionSnapshot? = nil,
        afterSnapshot: MultiSelectionSnapshot? = nil,
        acceptedMarkedBacktick: AcceptedMarkedBacktick? = nil,
        preservingBacktickLogicalPrimary: Bool = false
    ) -> Bool {
#if DEBUG
        defer {
            nativeEditorTrace("MULTI phase:multiApply-exit \(debugNativeTraceState)")
        }
#endif
        let outcome = performMultiApply(
            spans, after: after, undoable: undoable, coalesce: coalesce,
            skipPrimaryAffinity: skipPrimaryAffinity,
            usesNativeRanges: usesNativeRanges, redo: redo,
            afterSnapshot: afterSnapshot, acceptedMarkedBacktick: acceptedMarkedBacktick,
            preservingBacktickLogicalPrimary: preservingBacktickLogicalPrimary
        )
        // performMultiApply has closed its suppression/application scope. An
        // immediately invoked test inverse therefore has its own operation.
        if let inverse = outcome.inverse {
            let target = inverse.undoTarget
            let redo = inverse.destination
            undoManager?.registerUndo(withTarget: self) { targetView in
                targetView.multiApply(
                    inverse.spans, after: target.selections,
                    redo: redo, afterSnapshot: target,
                    preservingBacktickLogicalPrimary: redo.logicalPrimaryAfterTextEdit != nil
                        || target.logicalPrimaryAfterTextEdit != nil
                )
            }
        }
        if let acceptedMarkedBacktick {
            // Text Undo is already registered above. Do not report exact
            // success for a marked edit whose destination failed readback.
#if DEBUG
            nativeEditorTrace("MARKED phase:multiApply-return result:\(outcome.changed && outcome.destinationRestored == true) changed:\(outcome.changed) destinationRestored:\(String(describing: outcome.destinationRestored)) inverseRegistered:\(outcome.inverse != nil) markerOnly:\(acceptedMarkedBacktick.markerOnly) \(debugNativeTraceState)")
#endif
            return outcome.changed && outcome.destinationRestored == true
        }
#if DEBUG
        nativeEditorTrace("MULTI phase:multiApply-return result:\(outcome.changed) destinationRestored:\(String(describing: outcome.destinationRestored)) inverseRegistered:\(outcome.inverse != nil) \(debugNativeTraceState)")
#endif
        return outcome.changed
    }

    private func performMultiApply(
        _ spans: [MultiSpan],
        after: [(range: NSRange, isPrimary: Bool)],
        undoable: Bool,
        coalesce: Bool,
        skipPrimaryAffinity: Bool,
        usesNativeRanges: Bool?,
        redo: MultiSelectionSnapshot?,
        afterSnapshot: MultiSelectionSnapshot?,
        acceptedMarkedBacktick: AcceptedMarkedBacktick?,
        preservingBacktickLogicalPrimary: Bool
    ) -> MultiApplyOutcome {
        var before = multiSelectionSnapshot
        let preservingBacktickLogicalPrimary = preservingBacktickLogicalPrimary
            || redo?.logicalPrimaryAfterTextEdit != nil
            || afterSnapshot?.logicalPrimaryAfterTextEdit != nil
        // Capture the independently validated BEFORE identity at the shared
        // undoable-edit boundary, regardless of which ordinary key route won.
        // An explicit replay or accepted marked edit may supply its own proof;
        // an unadmitted marked composition must not become selection authority.
        let livePrimary = (!hasMarkedText() || preservingBacktickLogicalPrimary)
            ? validatedBacktickLogicalPrimary() : nil
        if let livePrimary {
            // Read the semantic primary BEFORE ordinary text-change lifecycle
            // cleanup erases its occurrence owner. This is not a session proof.
            before.logicalPrimaryAfterTextEdit = livePrimary
            before.textEditSource = string
        }
        var destination = afterSnapshot ?? MultiSelectionSnapshot(
            selections: after, affinity: before.affinity,
            usesNativeRanges: usesNativeRanges ?? before.usesNativeRanges
        )
        if acceptedMarkedBacktick != nil {
            destination.affinity = before.affinity
            destination.usesNativeRanges = before.usesNativeRanges
        }
        let isMarker = { (span: MultiSpan) in span.range.length == 0 && span.replacement.isEmpty }
        let markersOnly = spans.allSatisfy(isMarker)
        let logical = destination.selections.filter(\.isPrimary)
        if let livePrimary, afterSnapshot == nil,
           logical.count == 1,
           logical[0].range != destination.selections.map(\.range).min(by: {
               $0.location < $1.location
           }) {
            destination.logicalPrimaryAfterTextEdit = logical[0].range
            let mapped = TextEdit(
                spans: spans.map { TextEdit.Span(range: $0.range.location..<NSMaxRange($0.range), replacement: $0.replacement) },
                selections: destination.selections.map { $0.range.location..<NSMaxRange($0.range) },
                primaryIndex: destination.selections.firstIndex(where: \.isPrimary) ?? 0
            )
            destination.textEditSource = mapped.applied(to: EditorState(
                text: string, selection: livePrimary.location..<NSMaxRange(livePrimary)
            )).text
            destination.usesNativeRanges = after.allSatisfy { $0.0.length > 0 }
        }
        // No-op marker spans are never text proposals. Both an explicit
        // afterSnapshot and a literal replacement's old/new TextEdit can
        // carry a source-bound primary; all other native snapshots leave
        // these fields empty.
        guard !markersOnly || acceptedMarkedBacktick != nil else {
            multiRestoreSelections(destination, skipPrimaryAffinity: skipPrimaryAffinity)
#if DEBUG
            nativeEditorTrace("MULTI phase:return:selection-only \(debugNativeTraceState)")
#endif
            return MultiApplyOutcome()
        }
        if let acceptedMarkedBacktick, !markedBacktickPreconditionIsCurrent(acceptedMarkedBacktick) {
#if DEBUG
            nativeEditorTrace("MARKED phase:precondition-refused-before-apply expected:\(acceptedMarkedBacktick.snapshot) marked:\(acceptedMarkedBacktick.markedRange) \(debugNativeTraceState)")
#endif
            return MultiApplyOutcome()
        }
        // Ordinary textDidChange still ends occurrence session ownership.
        // Only the Core edit's serialized primary rides its exact restoration.
        let priorApplying = multiApplying
        let allowedUndo = allowsUndo
        let wasSuppressing = editorCoordinator?.multiSuppressAppKitUndo ?? false
        multiApplying = true
        allowsUndo = false
        editorCoordinator?.multiSuppressAppKitUndo = true
        var outcome = MultiApplyOutcome()
        defer {
            allowsUndo = allowedUndo
            editorCoordinator?.multiSuppressAppKitUndo = wasSuppressing
            multiApplying = priorApplying
            editorCoordinator?.textViewDidChangeSelection(
                Notification(name: NSTextView.didChangeSelectionNotification, object: self)
            )
#if DEBUG
            nativeEditorTrace("MULTI phase:perform-return changed:\(outcome.changed) destinationRestored:\(String(describing: outcome.destinationRestored)) inverseRegistered:\(outcome.inverse != nil) \(debugNativeTraceState)")
#endif
        }
        let ordered = spans.enumerated()
            .sorted { ($0.element.range.location, $0.offset) > ($1.element.range.location, $1.offset) }
            .map(\.element)
        if !markersOnly, !coalesce { breakUndoCoalescing() }
#if DEBUG
        if let acceptedMarkedBacktick {
            nativeEditorTrace("MARKED phase:preflight markerOnly:\(acceptedMarkedBacktick.markerOnly) expected:\(acceptedMarkedBacktick.snapshot.selections) live:\(multiSelections) frameCurrent:\(markedBacktickPreconditionIsCurrent(acceptedMarkedBacktick)) spans:\(spans)")
        }
#endif
        // Core skip destinations are selection data, never delegate proposals.
        let proposals = (acceptedMarkedBacktick == nil ? ordered : ordered.filter { !isMarker($0) })
            .filter { $0.range.length > 0 || !$0.replacement.isEmpty }
        guard markersOnly || !proposals.isEmpty else { return outcome }
        let sourceLength = (string as NSString).length
        guard proposals.allSatisfy({
            $0.range.location >= 0 && NSMaxRange($0.range) <= sourceLength
        }) else { return outcome }
        // Count proposals at their real delegate site. Marker/no-op spans do
        // not preflight, mutate text, compose inverse spans, or create Undo.
#if DEBUG
        if let acceptedMarkedBacktick {
            let beforeSelection = multiSelectionSnapshot
            guard multiSelectionSnapshotsEqual(beforeSelection, acceptedMarkedBacktick.snapshot)
            else {
                nativeEditorTrace("MARKED phase:preflight-snapshot-refused expected:\(acceptedMarkedBacktick.snapshot) \(debugNativeTraceState)")
                return outcome
            }
            debugBacktickOneTickNoOpMarkerCount += ordered.filter(isMarker).count
            debugBacktickOneTickLiteralProposalCount += proposals.count
        }
#endif

#if DEBUG
        // One synchronous preflight is one proposal batch, including every
        // refusal. Only the coordinator's real delegate supplies its contents.
        editorCoordinator?.debugBeginTextProposalBatch()
#endif
        let accepted = proposals.map {
#if DEBUG
            nativeEditorTrace("MARKED phase:proposal-before range:\($0.range) replacement:\($0.replacement.debugDescription) \(debugNativeTraceState)")
#endif
            let accepted = shouldChangeText(in: $0.range, replacementString: $0.replacement)
#if DEBUG
            nativeEditorTrace("MARKED phase:proposal-after range:\($0.range) replacement:\($0.replacement.debugDescription) accepted:\(accepted) \(debugNativeTraceState)")
#endif
            return accepted
        }
#if DEBUG
        editorCoordinator?.debugEndTextProposalBatch()
#endif
        guard accepted.allSatisfy({ $0 }) else {
#if DEBUG
            nativeEditorTrace("MARKED phase:delegate-refused accepted:\(accepted) \(debugNativeTraceState)")
#endif
            return outcome
        }
        if let acceptedMarkedBacktick {
#if DEBUG
            nativeEditorTrace("MARKED phase:before-unmark current:\(markedBacktickPreconditionIsCurrent(acceptedMarkedBacktick)) handling:\(isHandlingKeyDown) owned:\(markedKeyboardBacktickEvent == .owned) \(debugNativeTraceState)")
#endif
            guard markedBacktickPreconditionIsCurrent(acceptedMarkedBacktick),
                  isHandlingKeyDown, markedKeyboardBacktickEvent == .owned
            else { return outcome }
            // The accepted frame is evaluated once, then this single real
            // composition commit ends the mark. Nothing here is a speculative
            // pre-unmark setter. Revalidate source and both live identities.
            unmarkText()
            // Marker-only movement must not impose the old affinity on its
            // synthetic downstream destinations. Literal edits restore the
            // captured primary/extras/affinity before their Source mutation.
            let unmarkedCurrent = markedBacktickPreconditionIsCurrent(acceptedMarkedBacktick, unmarked: true)
#if DEBUG
            nativeEditorTrace("MARKED phase:unmarked sourceCurrent:\(unmarkedCurrent) \(debugNativeTraceState)")
#endif
            guard unmarkedCurrent,
                  acceptedMarkedBacktick.markerOnly || multiRestoreSelections(acceptedMarkedBacktick.snapshot)
            else {
#if DEBUG
                nativeEditorTrace("MARKED phase:restore-refused validSource:\(unmarkedCurrent) marked:\(markedRange()) expected:\(acceptedMarkedBacktick.snapshot.selections) live:\(multiSelections) native:\(selectedRanges.map(\.rangeValue)) extras:\(multiExtras) affinity:\(selectionAffinity.rawValue) text:\(string.debugDescription)")
#endif
                return outcome
            }
#if DEBUG
            nativeEditorTrace("MARKED phase:restored snapshotEqual:\(multiSelectionSnapshotsEqual(multiSelectionSnapshot, acceptedMarkedBacktick.snapshot)) validSource:\(markedBacktickPreconditionIsCurrent(acceptedMarkedBacktick, unmarked: true)) \(debugNativeTraceState)")
#endif
            if !acceptedMarkedBacktick.markerOnly {
                guard multiSelectionSnapshotsEqual(multiSelectionSnapshot, acceptedMarkedBacktick.snapshot),
                      markedBacktickPreconditionIsCurrent(acceptedMarkedBacktick, unmarked: true)
                else {
#if DEBUG
                    nativeEditorTrace("MARKED phase:readback-refused expected:\(acceptedMarkedBacktick.snapshot) live:\(multiSelectionSnapshot) marked:\(markedRange()) affinity:\(selectionAffinity.rawValue) text:\(string.debugDescription)")
#endif
                    return outcome
                }
            }
        }
        if markersOnly {
            // Admission above proves this frame exists for a marker-only edit.
            guard let acceptedMarkedBacktick else { return outcome }
            // Never replace an actual Core skip destination with the prior caret.
            outcome.destinationRestored = multiRestoreSelections(destination, skipPrimaryAffinity: true)
            guard multiSelections.map(\.range) == destination.selections.map(\.range),
                  multiSelections.filter(\.isPrimary).map(\.range) == destination.selections.filter(\.isPrimary).map(\.range),
                  markedBacktickPreconditionIsCurrent(acceptedMarkedBacktick, unmarked: true)
            else { return outcome }
            outcome.destinationRestored = true
            return outcome
        }
        guard let storage = textStorage else { return outcome }
        let liveSource = string as NSString
        guard proposals.allSatisfy({
            $0.range.location >= 0 && NSMaxRange($0.range) <= liveSource.length
        }) else { return outcome }
        var applied: [(span: MultiSpan, removed: String)] = []
        let attributes = editorCoordinator?.baseAttributes ?? typingAttributes
        for span in proposals {
            let old = liveSource.substring(with: span.range)
            storage.replaceCharacters(
                in: span.range,
                with: NSAttributedString(string: span.replacement, attributes: attributes)
            )
            applied.append((span, old))
            outcome.changed = true
        }
        didChangeText()
#if DEBUG
        nativeEditorTrace("MULTI phase:proposals-applied accepted:\(accepted) markedAccepted:\(acceptedMarkedBacktick != nil) \(debugNativeTraceState)")
#endif
        if !coalesce { breakUndoCoalescing() }
        if allowedUndo && undoable {
            var delta = 0
            var inverse: [MultiSpan] = []
            for (span, old) in applied.sorted(by: { $0.span.range.location < $1.span.range.location }) {
                let length = (span.replacement as NSString).length
                inverse.append(MultiSpan(
                    range: NSRange(location: span.range.location + delta, length: length),
                    replacement: old
                ))
                delta += length - span.range.length
            }
            // The inverse is registered after suppression ends. A selection
            // mismatch must not lose valid text Undo once Source has changed.
            outcome.inverse = MultiApplyOutcome.Inverse(
                spans: inverse, undoTarget: redo ?? before, destination: destination
            )
        }
        let primaryRange = destination.selections.first(where: \.isPrimary)?.range
            ?? destination.selections.last?.range
        let skippingMarkedAffinity = primaryRange.map {
            acceptedMarkedBacktick?.markerDestinations.contains($0) == true
        } ?? false
        outcome.destinationRestored = multiRestoreSelections(
            destination, skipPrimaryAffinity: skipPrimaryAffinity || skippingMarkedAffinity
        ) && (skippingMarkedAffinity
            ? multiSelectionSnapshot.usesNativeRanges == destination.usesNativeRanges
                && multiSelections.elementsEqual(destination.selections, by: {
                    $0.range == $1.range && $0.isPrimary == $1.isPrimary
                })
            : multiSelectionSnapshotsEqual(multiSelectionSnapshot, destination))
        return outcome
    }

    private func markedBacktickPreconditionIsCurrent(
        _ accepted: AcceptedMarkedBacktick, unmarked: Bool = false
    ) -> Bool {
        let storageIsCurrent = textStorage.map { ObjectIdentifier($0) == accepted.storage } == true
        let coordinatorIsCurrent = editorCoordinator.map {
            ObjectIdentifier($0) == accepted.coordinator
        } == true
        guard string.utf16.elementsEqual(accepted.source.utf16),
              textStorage?.string.utf16.elementsEqual(accepted.source.utf16) == true,
              storageIsCurrent, coordinatorIsCurrent
        else { return false }
        if unmarked {
            return !hasMarkedText()
        }
        return hasMarkedText() && markedRange() == accepted.markedRange
            && multiSelectionSnapshotsEqual(multiSelectionSnapshot, accepted.snapshot)
    }

    // MARK: Typing

    /// A run of plain typing at unchanged carets is one undo step, like
    /// AppKit's typing coalescing. The session records what was inserted at
    /// each start caret; its undo deletes the accumulated runs in the final
    /// text and restores the start selections.
    final class MultiTypingSession {
        let start: [(range: NSRange, isPrimary: Bool)]
        var inserted: [String]

        init(start: [(range: NSRange, isPrimary: Bool)]) {
            self.start = start
            inserted = Array(repeating: "", count: start.count)
        }

        /// Where the carets must be now for the run to continue.
        func currentSelections() -> [(range: NSRange, isPrimary: Bool)] {
            var shift = 0
            return start.enumerated().map { index, sel in
                let length = (inserted[index] as NSString).length
                let caret = sel.range.location + shift + length
                shift += length
                return (NSRange(location: caret, length: 0), sel.isPrimary)
            }
        }

        /// Deletes everything the run inserted, in the final text's offsets.
        func inverseSpans() -> [MultiSpan] {
            var shift = 0
            return start.enumerated().map { index, sel in
                let length = (inserted[index] as NSString).length
                defer { shift += length }
                return MultiSpan(range: NSRange(location: sel.range.location + shift, length: length), replacement: "")
            }
        }
    }

    /// Handles an insert at every selection. Returns false to leave the insert
    /// to the existing single-selection path.
    func multiInsertText(
        _ string: Any, replacementRange: NSRange, preservingBacktickLogicalPrimary: Bool = false
    ) -> Bool {
        guard multiActive,
              replacementRange.location == NSNotFound || replacementRange == selectedRange(),
              let text = (string as? String) ?? (string as? NSAttributedString)?.string,
              !text.isEmpty
        else { return false }
        let selections = multiSanitizedSelections
        let spans = selections.map { MultiSpan(range: $0.range, replacement: text) }
        let after: [(range: NSRange, isPrimary: Bool)] = selections.map { selection in
            // Replacing a nonempty selection leaves the caret after its new
            // bytes, including preceding edits' shifts. Mapping its old upper
            // bound instead can collapse onto the replacement's start. Empty
            // input keeps the existing insertion mapping.
            let location = selection.range.length == 0
                ? multiOffsetInNewText(NSMaxRange(selection.range), spans: spans)
                : multiOffsetInNewText(selection.range.location, spans: spans) + text.utf16.count
            return (NSRange(location: location, length: 0), selection.isPrimary)
        }

        if let session = multiTypingSession,
           session.currentSelections().elementsEqual(selections, by: { $0.range == $1.range && $0.isPrimary == $1.isPrimary }) {
            guard multiApply(spans, after: after, undoable: false, coalesce: true) else { return true }
            for index in session.inserted.indices { session.inserted[index] += text }
            return true
        }
        multiBreakTyping()
        if selections.allSatisfy({ $0.range.length == 0 }) {
            let session = MultiTypingSession(start: selections)
            guard multiApply(spans, after: after, undoable: false, coalesce: true) else { return true }
            session.inserted = Array(repeating: text, count: selections.count)
            undoManager?.registerUndo(withTarget: self) { [session] textView in
                textView.multiBreakTyping()
                let spans = session.inverseSpans()
                // An external edit (autocorrect) may have rewritten the typed
                // text; only undo while every span still holds the run's text.
                let ns = textView.string as NSString
                let intact = zip(spans, session.inserted).allSatisfy { span, inserted in
                    NSMaxRange(span.range) <= ns.length && ns.substring(with: span.range) == inserted
                }
                guard intact else { return }
                textView.multiApply(spans, after: session.start)
            }
            multiTypingSession = session
        } else {
            // Physical-first ordinary native ranges use the native projection.
            // The semantic-primary reader checks the complete snapshot in performMultiApply.
            let beforeSnapshot = preservingBacktickLogicalPrimary
                ? validatedBacktickLogicalPrimary().map { _ in multiSelectionSnapshot } : nil
            var destination: MultiSelectionSnapshot?
            if var literal = beforeSnapshot {
                let edit = TextEdit(
                    spans: selections.map {
                        TextEdit.Span(range: $0.range.location..<NSMaxRange($0.range), replacement: text)
                    },
                    selections: after.map { $0.range.location..<NSMaxRange($0.range) },
                    primaryIndex: after.firstIndex(where: \.isPrimary) ?? 0
                )
                let destinations = edit.selections
                let primary = edit.primaryIndex
                let primaryRange = destinations[primary]
                if primaryRange != destinations.min(by: { $0.lowerBound < $1.lowerBound }) {
                    // Serialize only a nonphysical identity accepted before the
                    // literal edit. The collapsed carets need a custom physical
                    // primary plus extras, never AppKit's plural projection.
                    literal.selections = zip(destinations, after).map { destination, selection in
                        (NSRange(location: destination.lowerBound, length: destination.count), selection.isPrimary)
                    }
                    literal.logicalPrimaryAfterTextEdit = NSRange(location: primaryRange.lowerBound, length: primaryRange.count)
                    literal.textEditSource = edit.applied(to: EditorState(text: self.string, selection: 0..<0)).text
                    literal.usesNativeRanges = false
                    destination = literal
                }
            }
            _ = multiApply(
                spans, after: after,
                usesNativeRanges: destination == nil ? nil : false,
                afterSnapshot: destination,
                preservingBacktickLogicalPrimary: destination != nil || preservingBacktickLogicalPrimary
            )
        }
        return true
    }

    // MARK: Deleting

    override func deleteBackward(_ sender: Any?) {
        guard multiActive else {
            multiBreakTyping()
            if performBacktick({ MarkdownEditing.deleteBackwardBacktick(in: $0) }) { return }
            super.deleteBackward(sender)
            return
        }
        multiBreakTyping()
        if performBacktick({ MarkdownEditing.deleteBackwardBacktick(in: $0) }) { return }
        let ns = string as NSString
        var spans: [MultiSpan] = []
        var after: [(range: NSRange, isPrimary: Bool)] = []
        for sel in multiSanitizedSelections {
            if sel.range.length > 0 {
                spans.append(MultiSpan(range: sel.range, replacement: ""))
                after.append((NSRange(location: sel.range.location, length: 0), sel.isPrimary))
            } else if sel.range.location > 0 {
                let composed = ns.rangeOfComposedCharacterSequence(at: sel.range.location - 1)
                spans.append(MultiSpan(range: composed, replacement: ""))
                after.append((NSRange(location: composed.location, length: 0), sel.isPrimary))
            } else {
                after.append(sel)
            }
        }
        after = after.map { (NSRange(location: multiOffsetInNewText($0.range.location, spans: spans), length: 0), $0.isPrimary) }
        multiApply(spans, after: after)
    }

    override func deleteForward(_ sender: Any?) {
        guard multiActive else {
            multiBreakTyping()
            super.deleteForward(sender)
            return
        }
        multiBreakTyping()
        let ns = string as NSString
        var spans: [MultiSpan] = []
        var after: [(range: NSRange, isPrimary: Bool)] = []
        for sel in multiSanitizedSelections {
            if sel.range.length > 0 {
                spans.append(MultiSpan(range: sel.range, replacement: ""))
                after.append((NSRange(location: sel.range.location, length: 0), sel.isPrimary))
            } else if sel.range.location < ns.length {
                let composed = ns.rangeOfComposedCharacterSequence(at: sel.range.location)
                spans.append(MultiSpan(range: composed, replacement: ""))
                after.append((NSRange(location: sel.range.location, length: 0), sel.isPrimary))
            } else {
                after.append(sel)
            }
        }
        after = after.map { (NSRange(location: multiOffsetInNewText($0.range.location, spans: spans), length: 0), $0.isPrimary) }
        multiApply(spans, after: after)
    }

    // MARK: Moving

    /// Runs one of AppKit's own move selectors at every selection, so word,
    /// line-end and vertical moves keep AppKit semantics (wrap rows, composed
    /// characters). Selection-change side effects are suppressed while it runs;
    /// the primary is scrolled into view at the end.
    func multiMove(_ move: (Any?) -> Void) -> Bool {
        guard multiActive else { return false }
        multiBreakTyping()
        let selections = multiSanitizedSelections
        var results: [(range: NSRange, isPrimary: Bool)] = []
        multiApplying = true
        for sel in selections {
            setSelectedRange(sel.range)
            move(nil)
            results.append((selectedRange(), sel.isPrimary))
        }
        multiApplying = false
        multiSetSelections(results)
        if let primary = multiSelections.first(where: { $0.isPrimary }) {
            scrollRangeToVisible(primary.range)
        }
        return true
    }

    /// The smart line-start rule (⌘←, #95) at every selection, pure.
    func multiMoveLineStart(extending: Bool) -> Bool {
        guard multiActive else { return false }
        multiBreakTyping()
        let text = string
        let results = multiSanitizedSelections.map { sel -> (range: NSRange, isPrimary: Bool) in
            let target = MarkdownEditing.smartLineStart(caret: sel.range.lowerBound, in: text)
            if extending {
                let anchor = sel.range.upperBound
                return (NSRange(location: min(target, anchor), length: abs(anchor - target)), sel.isPrimary)
            }
            return (NSRange(location: target, length: 0), sel.isPrimary)
        }
        multiSetSelections(results)
        if extending {
            multiApplying = true
            setSelectedRange(selectedRange(), affinity: .upstream, stillSelecting: false)
            multiApplying = false
        }
        if let primary = multiSelections.first(where: { $0.isPrimary }) {
            scrollRangeToVisible(primary.range)
        }
        return true
    }

    override func moveLeft(_ sender: Any?) {
        if !multiMove({ super.moveLeft($0) }) { super.moveLeft(sender) }
    }

    override func moveRight(_ sender: Any?) {
        if !multiMove({ super.moveRight($0) }) { super.moveRight(sender) }
    }

    override func moveLeftAndModifySelection(_ sender: Any?) {
        if !multiMove({ super.moveLeftAndModifySelection($0) }) { super.moveLeftAndModifySelection(sender) }
    }

    override func moveRightAndModifySelection(_ sender: Any?) {
        if !multiMove({ super.moveRightAndModifySelection($0) }) { super.moveRightAndModifySelection(sender) }
    }

    override func moveWordLeft(_ sender: Any?) {
        if !multiMove({ super.moveWordLeft($0) }) { super.moveWordLeft(sender) }
    }

    override func moveWordRight(_ sender: Any?) {
        if !multiMove({ super.moveWordRight($0) }) { super.moveWordRight(sender) }
    }

    override func moveWordLeftAndModifySelection(_ sender: Any?) {
        if !multiMove({ super.moveWordLeftAndModifySelection($0) }) { super.moveWordLeftAndModifySelection(sender) }
    }

    override func moveWordRightAndModifySelection(_ sender: Any?) {
        if !multiMove({ super.moveWordRightAndModifySelection($0) }) { super.moveWordRightAndModifySelection(sender) }
    }

    override func moveUp(_ sender: Any?) {
        if !multiMove({ super.moveUp($0) }) { super.moveUp(sender) }
    }

    override func moveDown(_ sender: Any?) {
        if !multiMove({ super.moveDown($0) }) { super.moveDown(sender) }
    }

    override func moveUpAndModifySelection(_ sender: Any?) {
        if !multiMove({ super.moveUpAndModifySelection($0) }) { super.moveUpAndModifySelection(sender) }
    }

    override func moveDownAndModifySelection(_ sender: Any?) {
        if !multiMove({ super.moveDownAndModifySelection($0) }) { super.moveDownAndModifySelection(sender) }
    }

    override func moveToEndOfLine(_ sender: Any?) {
        if !multiMove({ super.moveToEndOfLine($0) }) { super.moveToEndOfLine(sender) }
    }

    override func moveToEndOfLineAndModifySelection(_ sender: Any?) {
        if !multiMove({ super.moveToEndOfLineAndModifySelection($0) }) { super.moveToEndOfLineAndModifySelection(sender) }
    }

    override func moveToRightEndOfLine(_ sender: Any?) {
        if !multiMove({ super.moveToRightEndOfLine($0) }) { super.moveToRightEndOfLine(sender) }
    }

    override func moveToRightEndOfLineAndModifySelection(_ sender: Any?) {
        if !multiMove({ super.moveToRightEndOfLineAndModifySelection($0) }) { super.moveToRightEndOfLineAndModifySelection(sender) }
    }

    override func moveToBeginningOfDocument(_ sender: Any?) {
        if !multiMove({ super.moveToBeginningOfDocument($0) }) { super.moveToBeginningOfDocument(sender) }
    }

    override func moveToBeginningOfDocumentAndModifySelection(_ sender: Any?) {
        if !multiMove({ super.moveToBeginningOfDocumentAndModifySelection($0) }) { super.moveToBeginningOfDocumentAndModifySelection(sender) }
    }

    override func moveToEndOfDocument(_ sender: Any?) {
        if !multiMove({ super.moveToEndOfDocument($0) }) { super.moveToEndOfDocument(sender) }
    }

    override func moveToEndOfDocumentAndModifySelection(_ sender: Any?) {
        if !multiMove({ super.moveToEndOfDocumentAndModifySelection($0) }) { super.moveToEndOfDocumentAndModifySelection(sender) }
    }

    // MARK: Collapse rules

    /// ⌘A and the word/line deletes are not multi-selection aware in the
    /// spike: collapse to the primary first so no stale extra survives.
    override func selectAll(_ sender: Any?) {
        if multiSelections.count > 1 { multiCollapse() }
        super.selectAll(sender)
    }

    override func deleteWordBackward(_ sender: Any?) {
        if multiSelections.count > 1 { multiCollapse() }
        super.deleteWordBackward(sender)
    }

    override func deleteWordForward(_ sender: Any?) {
        if multiSelections.count > 1 { multiCollapse() }
        super.deleteWordForward(sender)
    }

    override func deleteToBeginningOfLine(_ sender: Any?) {
        if multiSelections.count > 1 { multiCollapse() }
        super.deleteToBeginningOfLine(sender)
    }

    override func deleteToEndOfLine(_ sender: Any?) {
        if multiSelections.count > 1 { multiCollapse() }
        super.deleteToEndOfLine(sender)
    }

    /// IME and dictation: collapse to the primary selection first, then let
    /// AppKit own the marked text.
    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        if (!hasMarkedText() || markedKeyboardBacktickEvent != .owned || pendingMarkedBacktick == nil),
           multiSelections.count > 1 { multiCollapse() }
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
    }

    // MARK: Drawing

    /// Extra carets as system insertion indicators: blinking stays in sync
    /// with the primary caret at every Zoom level, and they scroll with the
    /// text because they are subviews of the text view.
    func multiRefreshCarets() {
        let carets = multiExtras.filter { $0.length == 0 }
        // Only our own indicators: AppKit may keep its own subviews.
        var reuse = multiIndicators
        var kept: [NSTextInsertionIndicator] = []
        let focused = window?.isKeyWindow == true && window?.firstResponder === self
        for caret in carets {
            guard let rect = multiCaretRect(at: caret.location) else { continue }
            let indicator: NSTextInsertionIndicator
            if let existing = reuse.popLast() {
                indicator = existing
            } else {
                indicator = NSTextInsertionIndicator(frame: .zero)
                addSubview(indicator)
            }
            indicator.frame = NSRect(x: rect.minX, y: rect.minY, width: max(2, rect.width), height: rect.height)
            indicator.color = insertionPointColor
            indicator.displayMode = focused ? .automatic : .hidden
            kept.append(indicator)
        }
        reuse.forEach { $0.removeFromSuperview() }
        multiIndicators = kept
    }

    /// The caret rect in text view coordinates, from TextKit 2 layout.
    func multiCaretRect(at offset: Int) -> NSRect? {
        guard let layoutManager = textLayoutManager,
              let contentManager = layoutManager.textContentManager,
              let location = contentManager.location(layoutManager.documentRange.location, offsetBy: offset)
        else { return nil }
        let range = NSTextRange(location: location)
        var frame: NSRect?
        layoutManager.enumerateTextSegments(in: range, type: .selection, options: []) { _, segmentFrame, _, _ in
            frame = segmentFrame
            return false
        }
        let origin = textContainerOrigin
        if let frame, frame.height > 0 {
            return frame.offsetBy(dx: origin.x, dy: origin.y)
        }
        // End of document or an empty trailing line: the segment has no height;
        // take the line fragment row the location belongs to.
        guard let fragment = layoutManager.textLayoutFragment(for: location) else { return nil }
        let inParagraph = contentManager.offset(from: fragment.rangeInElement.location, to: location)
        var row = fragment.textLineFragments.first?.typographicBounds ?? .zero
        for line in fragment.textLineFragments where line.characterRange.location <= inParagraph {
            row = line.typographicBounds
        }
        let fragmentFrame = fragment.layoutFragmentFrame
        return NSRect(
            x: fragmentFrame.minX + row.minX + origin.x,
            y: fragmentFrame.minY + row.minY + origin.y,
            width: 2,
            height: row.height
        )
    }

    /// Extra selected ranges, painted under the text in `drawBackground`.
    func multiDrawExtraSelections(in rect: NSRect) {
        guard !multiExtras.isEmpty else { return }
        let color = (selectedTextAttributes[.backgroundColor] as? NSColor) ?? .selectedTextBackgroundColor
        color.setFill()
        for sel in multiExtras where sel.length > 0 {
            for selectionRect in multiSelectionRects(for: sel) where selectionRect.intersects(rect) {
                selectionRect.intersection(rect).fill()
            }
        }
    }

    func multiSelectionRects(for range: NSRange) -> [NSRect] {
        guard let layoutManager = textLayoutManager,
              let contentManager = layoutManager.textContentManager,
              let start = contentManager.location(layoutManager.documentRange.location, offsetBy: range.location),
              let end = contentManager.location(start, offsetBy: range.length),
              let textRange = NSTextRange(location: start, end: end)
        else { return [] }
        let origin = textContainerOrigin
        var rects: [NSRect] = []
        layoutManager.enumerateTextSegments(in: textRange, type: .selection, options: []) { _, frame, _, _ in
            rects.append(frame.offsetBy(dx: origin.x, dy: origin.y))
            return true
        }
        return rects
    }

    // MARK: Caret above / below (⌥⌘↑ / ⌥⌘↓)

    /// The shortcuts, matched like the line and occurrence commands.
    static let multiCaretShortcuts: [(key: String, modifiers: NSEvent.ModifierFlags, action: Selector)] = [
        (String(UnicodeScalar(NSUpArrowFunctionKey)!), [.command, .option], #selector(skinnyDipAddCaretAbove(_:))),
        (String(UnicodeScalar(NSDownArrowFunctionKey)!), [.command, .option], #selector(skinnyDipAddCaretBelow(_:))),
    ]

    static func multiCaretCommand(for event: NSEvent) -> Selector? {
        guard event.type == .keyDown, let key = event.charactersIgnoringModifiers else { return nil }
        let flags = event.modifierFlags.intersection([.command, .option, .shift, .control])
        return multiCaretShortcuts.first { $0.key == key && $0.modifiers == flags }?.action
    }

    @objc func skinnyDipAddCaretAbove(_ sender: Any?) { addCaret(vertical: -1) }
    @objc func skinnyDipAddCaretBelow(_ sender: Any?) { addCaret(vertical: 1) }

    /// Adds a caret on the line above/below the primary at the same column,
    /// clamped to that line's length. The new caret becomes primary.
    private func addCaret(vertical: Int) {
        guard !hasMarkedText(), !isWritingToolsActive else { return }
        let primary = selectedRange()
        guard let rect = multiCaretRect(at: primary.location) else { return }
        let point = NSPoint(x: rect.minX, y: rect.midY + CGFloat(vertical) * rect.height)
        let index = characterIndexForInsertion(at: point)
        guard index != NSNotFound else { return }
        occurrenceSessionEndedByExternalSelection()
        var selections = multiSelections.map { (range: $0.range, isPrimary: false) }
        selections.append((NSRange(location: index, length: 0), true))
        multiSetSelections(selections)
        scrollRangeToVisible(NSRange(location: index, length: 0))
    }

    // MARK: ⌥-click adds / removes a caret

    override func mouseDown(with event: NSEvent) {
        multiClickLocation = nil
        if event.modifierFlags.contains(.option) {
            multiClickLocation = convert(event.locationInWindow, from: nil)
            multiClickRangesBefore = selectedRanges.map(\.rangeValue)
        } else if !multiExtras.isEmpty {
            multiCollapse()
        }
        super.mouseDown(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        guard let point = multiClickLocation else { return }
        multiClickLocation = nil
        // A drag made a column selection: keep AppKit's result.
        guard selectedRanges.map(\.rangeValue) == multiClickRangesBefore else { return }
        multiToggleCaret(atViewPoint: point)
    }

    /// ⌥-click on an existing extra caret removes it; elsewhere it adds one.
    /// Split out so tests can drive it without AppKit's modal mouse tracking.
    func multiToggleCaret(atViewPoint point: NSPoint) {
        let index = characterIndexForInsertion(at: point)
        guard index != NSNotFound else { return }
        let caret = NSRange(location: index, length: 0)
        var selections = multiSelections
        if let existing = selections.firstIndex(where: { $0.range == caret && !$0.isPrimary }) {
            selections.remove(at: existing)
        } else if !selections.contains(where: { $0.range == caret }) {
            selections.append((caret, false))
        }
        occurrenceSessionEndedByExternalSelection()
        multiSetSelections(selections)
    }
}
#endif
