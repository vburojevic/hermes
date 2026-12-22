import Testing
@testable import HermesKit

@Suite("Review desk state")
struct ReviewDeskStateTests {
    private static let landscape = ReviewDeskState.Viewport(
        width: 1210,
        height: 834,
        isRegularWidth: true
    )

    private static let portrait = ReviewDeskState.Viewport(
        width: 834,
        height: 1210,
        isRegularWidth: true
    )

    private static let narrowTiled = ReviewDeskState.Viewport(
        width: 699,
        height: 600,
        isRegularWidth: true
    )

    private static let compactSplit = ReviewDeskState.Viewport(
        width: 472,
        height: 669,
        isRegularWidth: false
    )

    private static let turn4Anchor = ReviewDeskState.SourceTurnAnchor(
        turnID: "turn-4",
        turnNumber: 4,
        scrollAnchorID: "turn-4-passage",
        heldPassage: "Backoff now resets cleanly on network wake and cancels stale reconnect timers.",
        linkedBoardCardID: "142",
        linkedCheckpointID: "cp-8a4f2c"
    )

    private static let sampleDraft = ReviewDeskState.PreservedDraftChip(
        text: "Also verify wake backoff when VPN drops",
        selectionOffset: 39,
        attachmentCount: 1
    )!

    private static let sampleDecision = ReviewDeskState.ActiveDecision(
        id: "req-approve-42",
        summary: "Run git push",
        isFlagged: true
    )

    // MARK: - Landscape docking and column widths

    @Test func landscapeDocksBesideChatWithBalancedAndWidePresets() {
        var state = ReviewDeskState(
            viewport: Self.landscape,
            isPresented: true,
            preset: .balanced,
            sourceAnchor: Self.turn4Anchor
        )

        #expect(state.presentation == .docked(.balanced))
        #expect(state.presentation.hidesSidebar)
        #expect(state.presentation.showsColumnControls)
        #expect(state.columnMetrics == .init(chatWidth: 605, deskWidth: 605, isSplitSideBySide: true))
        #expect(state.keyboardHintSummary == "⌥⌘I Desk · ⌃⌘F Full · ⌘[ Source")

        let style = state.selectPreset(.wideDesk)
        #expect(style == .animated)
        #expect(state.presentation == .docked(.wideDesk))
        #expect(state.lastDockedPreset == .wideDesk)
        #expect(state.columnMetrics.isSplitSideBySide)
        #expect(abs(state.columnMetrics.deskWidth - 701.8) < 0.01)
        #expect(abs(state.columnMetrics.chatWidth - 508.2) < 0.01)
        #expect(abs((state.columnMetrics.chatWidth + state.columnMetrics.deskWidth) - 1210) < 0.001)

        state.selectPreset(.expand)
        #expect(state.presentation == .fullScreen)
        #expect(state.presentation.hidesSidebar)
        #expect(!state.presentation.showsColumnControls)
        #expect(state.columnMetrics == .init(chatWidth: 0, deskWidth: 1210, isSplitSideBySide: false))
        #expect(state.keyboardHintSummary == "⌃⌘F Dock · ⌘[ Source · Esc Close")

        // Without a source anchor, the return-to-source hint is omitted.
        state.updateSourceAnchor(nil)
        #expect(state.keyboardHintSummary == "⌃⌘F Dock · Esc Close")
        state.dockBesideChat()
        #expect(state.keyboardHintSummary == "⌥⌘I Desk · ⌃⌘F Full")
    }

    @Test func dockingCutoffAndMinimumColumnWidthsStayBounded() {
        let exactCutoff = ReviewDeskState.Viewport(width: 700, height: 600, isRegularWidth: true)
        var state = ReviewDeskState(viewport: exactCutoff, isPresented: true, preset: .balanced)

        #expect(state.presentation == .docked(.balanced))
        // At 700 pt, minimum desk (380) + minimum chat (320) partition the window exactly.
        #expect(state.columnMetrics == .init(chatWidth: 320, deskWidth: 380, isSplitSideBySide: true))

        state.selectPreset(.wideDesk)
        #expect(state.columnMetrics == .init(chatWidth: 320, deskWidth: 380, isSplitSideBySide: true))

        // Below 700 pt collapses out of split view.
        state.updateViewport(Self.narrowTiled)
        #expect(state.presentation == .collapsedFormSheet)
        #expect(state.columnMetrics == .init(chatWidth: 699, deskWidth: 0, isSplitSideBySide: false))
    }

    @Test func squareAndUnmeasuredViewportsDoNotDockSideBySide() {
        let square = ReviewDeskState.Viewport(width: 834, height: 834, isRegularWidth: true)
        let squareState = ReviewDeskState(viewport: square, isPresented: true)
        #expect(squareState.presentation == .collapsedFormSheet)

        let invalid = ReviewDeskState.Viewport(
            width: .nan,
            height: -50,
            isRegularWidth: true,
            keyboardHeight: .infinity
        )
        let invalidState = ReviewDeskState(viewport: invalid, isPresented: true)
        #expect(invalidState.viewport.width == 0)
        #expect(invalidState.viewport.height == 0)
        #expect(invalidState.viewport.keyboardHeight == 0)
        #expect(invalidState.viewport.visibleHeight == 0)
        #expect(!invalidState.viewport.isSoftwareKeyboardVisible)
        #expect(invalidState.presentation == .collapsedFormSheet)
        #expect(invalidState.columnMetrics == .init(chatWidth: 0, deskWidth: 0, isSplitSideBySide: false))

        let clampedKeyboard = ReviewDeskState.Viewport(
            width: 834,
            height: 1210,
            isRegularWidth: true,
            keyboardHeight: 5000
        )
        #expect(clampedKeyboard.keyboardHeight == 1210)
        #expect(clampedKeyboard.visibleHeight == 0)
        #expect(clampedKeyboard.isSoftwareKeyboardVisible)
    }

    // MARK: - Preset transitions, keyboard up, and state preservation

    @Test func presetCycleAndSoftwareKeyboardPreserveAnchorPassageAndDraft() {
        var state = ReviewDeskState(
            viewport: Self.landscape,
            isPresented: true,
            preset: .balanced,
            sourceAnchor: Self.turn4Anchor,
            composerDraft: Self.sampleDraft,
            activeDecision: Self.sampleDecision,
            liveCallState: .minimized
        )

        // Raise the software keyboard mid-stream while keeping the full uncropped window height.
        let keyboardLandscape = ReviewDeskState.Viewport(
            width: 1210,
            height: 834,
            isRegularWidth: true,
            keyboardHeight: 292
        )
        state.updateViewport(keyboardLandscape)
        #expect(state.presentation == .docked(.balanced))
        #expect(state.viewport.isSoftwareKeyboardVisible)
        #expect(state.viewport.visibleHeight == 542)

        // Cycle 50/50 -> Wide Desk -> Expand -> Dock Beside Chat.
        state.selectPreset(.wideDesk)
        #expect(state.presentation == .docked(.wideDesk))

        state.selectPreset(.expand)
        #expect(state.presentation == .fullScreen)
        // Selecting expand again never overwrites the remembered docked preset.
        state.selectPreset(.expand)
        #expect(state.lastDockedPreset == .wideDesk)

        state.dockBesideChat()
        #expect(state.presentation == .docked(.wideDesk))
        #expect(state.sourceAnchor == Self.turn4Anchor)
        #expect(state.sourceAnchor?.isScrollLocked == true)
        #expect(state.sourceAnchor?.hasHeldPassage == true)
        #expect(state.composerDraft == Self.sampleDraft)
        #expect(state.activeDecision == Self.sampleDecision)
        #expect(state.liveCallState == .minimized)
    }

    @Test func initializingExpandedFallsBackToBalancedWhenDocking() {
        var state = ReviewDeskState(viewport: Self.landscape, isPresented: true, preset: .expand)
        #expect(state.presentation == .fullScreen)
        #expect(state.lastDockedPreset == .balanced)

        state.dockBesideChat()
        #expect(state.presentation == .docked(.balanced))
    }

    // MARK: - Portrait, narrow, compact, and AX5 collapse

    @Test func portraitCollapsePreservesPresetAnchorAndDraftAndRestoresOnLandscape() {
        var state = ReviewDeskState(
            viewport: Self.landscape,
            isPresented: true,
            preset: .wideDesk,
            sourceAnchor: Self.turn4Anchor,
            composerDraft: Self.sampleDraft
        )

        state.updateViewport(Self.portrait)
        #expect(state.presentation == .collapsedFormSheet)
        #expect(state.presentation.isCollapsed)
        #expect(state.presentation.coversChat)
        #expect(!state.presentation.hidesSidebar)
        #expect(!state.presentation.showsColumnControls)
        #expect(state.selectedPreset == .wideDesk)
        #expect(state.lastDockedPreset == .wideDesk)
        #expect(state.sourceAnchor == Self.turn4Anchor)
        #expect(state.composerDraft == Self.sampleDraft)

        // Rotating back restores Wide Desk beside chat without losing anything.
        state.updateViewport(Self.landscape)
        #expect(state.presentation == .docked(.wideDesk))
        #expect(state.sourceAnchor == Self.turn4Anchor)
        #expect(state.composerDraft == Self.sampleDraft)
    }

    @Test func portraitSoftwareKeyboardKeepsCollapsedSheetAndSingleDecisionBanner() {
        var state = ReviewDeskState(
            viewport: Self.portrait,
            isPresented: true,
            preset: .wideDesk,
            sourceAnchor: Self.turn4Anchor,
            composerDraft: Self.sampleDraft,
            activeDecision: Self.sampleDecision
        )

        // 11-inch iPad portrait (834 x 1210 and 834 x 1194) with a 388 pt keyboard drops
        // visibleHeight below width (822 and 806 < 834), yet docking must stay collapsed.
        let portrait1210Keyboard = ReviewDeskState.Viewport(
            width: 834,
            height: 1210,
            isRegularWidth: true,
            keyboardHeight: 388
        )
        state.updateViewport(portrait1210Keyboard)
        #expect(state.viewport.isSoftwareKeyboardVisible)
        #expect(state.viewport.visibleHeight == 822)
        #expect(state.viewport.visibleHeight < state.viewport.width)
        #expect(state.presentation == .collapsedFormSheet)
        #expect(state.decisionRouting.interactiveCardOwner == .chat)
        #expect(state.decisionRouting.interactiveCardCount == 1)
        #expect(state.decisionRouting.showsSingleDecisionBannerInDesk)
        #expect(state.decisionRouting.decisionBannerCount == 1)

        let portrait1194Keyboard = ReviewDeskState.Viewport(
            width: 834,
            height: 1194,
            isRegularWidth: true,
            keyboardHeight: 388
        )
        state.updateViewport(portrait1194Keyboard)
        #expect(state.viewport.isSoftwareKeyboardVisible)
        #expect(state.viewport.visibleHeight == 806)
        #expect(state.viewport.visibleHeight < state.viewport.width)
        #expect(state.presentation == .collapsedFormSheet)
        #expect(state.decisionRouting.interactiveCardOwner == .chat)
        #expect(state.decisionRouting.interactiveCardCount == 1)
        #expect(state.decisionRouting.showsSingleDecisionBannerInDesk)
        #expect(state.decisionRouting.decisionBannerCount == 1)
        #expect(state.sourceAnchor == Self.turn4Anchor)
        #expect(state.composerDraft == Self.sampleDraft)
    }

    @Test func compactAndAccessibilitySizesCollapseWithFullHeightAndStackedControls() {
        var state = ReviewDeskState(viewport: Self.compactSplit, isPresented: true)
        #expect(state.presentation == .collapsedCompactSheet(startsLarge: false))
        #expect(!state.viewport.stacksControlsVertically)

        let compactAx5 = ReviewDeskState.Viewport(
            width: 472,
            height: 669,
            isRegularWidth: false,
            isAccessibilitySize: true
        )
        state.updateViewport(compactAx5)
        #expect(state.presentation == .collapsedCompactSheet(startsLarge: true))
        #expect(state.viewport.stacksControlsVertically)

        let portraitAx5 = ReviewDeskState.Viewport(
            width: 834,
            height: 1210,
            isRegularWidth: true,
            isAccessibilitySize: true
        )
        state.updateViewport(portraitAx5)
        #expect(state.presentation == .collapsedFormSheet)
        #expect(state.viewport.stacksControlsVertically)
    }

    // MARK: - Single-decision-instance invariant

    @Test func singleDecisionInstanceInvariantHoldsAcrossEveryPresentation() {
        var state = ReviewDeskState(viewport: Self.landscape, isPresented: false)
        #expect(state.decisionRouting.decisionID == nil)
        #expect(state.decisionRouting.interactiveCardOwner == nil)
        #expect(state.decisionRouting.interactiveCardCount == 0)
        #expect(state.decisionRouting.decisionBannerCount == 0)

        state.setActiveDecision(Self.sampleDecision)

        // Hidden: single interactive card in chat, no desk banner.
        #expect(state.decisionRouting.interactiveCardOwner == .chat)
        #expect(state.decisionRouting.interactiveCardCount == 1)
        #expect(!state.decisionRouting.showsSingleDecisionBannerInDesk)
        #expect(!state.decisionRouting.hasOccludedDecisionInChat)

        // Docked 50/50 and Wide Desk: card stays in chat beside desk, zero duplicates, no banner.
        state.open(anchor: Self.turn4Anchor, preset: .balanced)
        #expect(state.decisionRouting.interactiveCardOwner == .chat)
        #expect(state.decisionRouting.interactiveCardCount == 1)
        #expect(state.decisionRouting.decisionBannerCount == 0)
        #expect(!state.decisionRouting.hasOccludedDecisionInChat)

        state.selectPreset(.wideDesk)
        #expect(state.decisionRouting.interactiveCardOwner == .chat)
        #expect(state.decisionRouting.interactiveCardCount == 1)
        #expect(state.decisionRouting.decisionBannerCount == 0)

        // Full screen: still single card in chat (now occluded), never duplicated in desk.
        state.selectPreset(.expand)
        #expect(state.decisionRouting.interactiveCardOwner == .chat)
        #expect(state.decisionRouting.interactiveCardCount == 1)
        #expect(state.decisionRouting.decisionBannerCount == 0)
        #expect(state.decisionRouting.hasOccludedDecisionInChat)

        // Portrait collapse: strictly one interactive card in chat + one single-decision banner.
        state.updateViewport(Self.portrait)
        #expect(state.presentation == .collapsedFormSheet)
        #expect(state.decisionRouting.interactiveCardOwner == .chat)
        #expect(state.decisionRouting.interactiveCardCount == 1)
        #expect(state.decisionRouting.showsSingleDecisionBannerInDesk)
        #expect(state.decisionRouting.decisionBannerCount == 1)
        #expect(state.decisionRouting.hasOccludedDecisionInChat)

        // Narrow tiled (< 700 pt) and compact Split View keep the exact same invariant.
        state.updateViewport(Self.narrowTiled)
        #expect(state.decisionRouting.interactiveCardOwner == .chat)
        #expect(state.decisionRouting.interactiveCardCount == 1)
        #expect(state.decisionRouting.decisionBannerCount == 1)

        state.updateViewport(Self.compactSplit)
        #expect(state.decisionRouting.interactiveCardOwner == .chat)
        #expect(state.decisionRouting.interactiveCardCount == 1)
        #expect(state.decisionRouting.decisionBannerCount == 1)

        // Re-delivering the same decision during layout stays strictly one instance.
        state.setActiveDecision(Self.sampleDecision)
        #expect(state.decisionRouting.interactiveCardCount == 1)
        #expect(state.decisionRouting.decisionBannerCount == 1)
    }

    @Test func resolvingDecisionChecksRequestIDBeforeClearing() {
        var state = ReviewDeskState(
            viewport: Self.portrait,
            isPresented: true,
            activeDecision: Self.sampleDecision
        )

        let resolvedStale = state.resolveDecision(id: "stale-req-1")
        #expect(!resolvedStale)
        #expect(state.activeDecision == Self.sampleDecision)
        #expect(state.decisionRouting.interactiveCardCount == 1)
        #expect(state.decisionRouting.decisionBannerCount == 1)

        let resolvedMatch = state.resolveDecision(id: Self.sampleDecision.id)
        #expect(resolvedMatch)
        #expect(state.activeDecision == nil)
        #expect(state.decisionRouting.interactiveCardCount == 0)
        #expect(state.decisionRouting.decisionBannerCount == 0)
    }

    // MARK: - Minimized Talk callPill coexistence

    @Test func minimizedCallPillStaysReachableWithoutDuplicationAcrossLayouts() {
        var state = ReviewDeskState(viewport: Self.landscape, isPresented: false, liveCallState: .inactive)
        #expect(state.callPillPlacement == .hidden)
        #expect(state.callPillCount == 0)

        // Minimized call sits at the top of chat when desk is hidden or docked beside chat.
        state.updateLiveCall(.minimized)
        #expect(state.callPillPlacement == .chatTopInset)
        #expect(state.callPillCount == 1)

        state.open(anchor: Self.turn4Anchor, preset: .balanced)
        #expect(state.callPillPlacement == .chatTopInset)
        #expect(state.callPillCount == 1)

        state.selectPreset(.wideDesk)
        #expect(state.callPillPlacement == .chatTopInset)
        #expect(state.callPillCount == 1)

        // Expanding to full screen moves the single pill into the full-screen desk header.
        state.selectPreset(.expand)
        #expect(state.callPillPlacement == .fullScreenDeskHeader)
        #expect(state.callPillCount == 1)

        // Collapsing to portrait keeps one pill in chat without duplicating in the sheet.
        state.updateViewport(Self.portrait)
        #expect(state.callPillPlacement == .chatTopInset)
        #expect(state.callPillCount == 1)

        // Returning to landscape full screen puts it back in the full-screen header.
        state.updateViewport(Self.landscape)
        #expect(state.callPillPlacement == .fullScreenDeskHeader)
        #expect(state.callPillCount == 1)

        // Expanding Talk hides the minimized pill everywhere.
        state.updateLiveCall(.expanded)
        #expect(state.callPillPlacement == .hidden)
        #expect(state.callPillCount == 0)
    }

    // MARK: - External keyboard commands (⌥⌘I, ⌃⌘F, ⌘[, Esc)

    @Test func toggleDeskShortcutOpensAndClosesWhileResettingExpandedPreset() {
        var state = ReviewDeskState(
            viewport: Self.landscape,
            isPresented: false,
            preset: .wideDesk,
            sourceAnchor: Self.turn4Anchor,
            composerDraft: Self.sampleDraft
        )

        let opened = state.handle(.toggleDesk)
        #expect(opened == .init(effect: .deskOpened(.docked(.wideDesk)), transition: .animated, didChangePresentation: true))
        #expect(state.isPresented)

        _ = state.handle(.toggleFullScreen)
        #expect(state.presentation == .fullScreen)

        // Closing via ⌥⌘I preserves draft/anchor and resets selected preset to lastDockedPreset.
        let closed = state.handle(.toggleDesk)
        #expect(closed == .init(effect: .deskClosed, transition: .animated, didChangePresentation: true))
        #expect(!state.isPresented)
        #expect(state.selectedPreset == .wideDesk)
        #expect(state.sourceAnchor == Self.turn4Anchor)
        #expect(state.composerDraft == Self.sampleDraft)

        // Reopening via ⌥⌘I docks beside chat in Wide Desk rather than covering the screen.
        let reopened = state.handle(.toggleDesk)
        #expect(reopened.effect == .deskOpened(.docked(.wideDesk)))
    }

    @Test func toggleFullScreenShortcutRespectsDockedAndCollapsedRules() {
        var state = ReviewDeskState(viewport: Self.landscape, isPresented: false, preset: .balanced)

        // Ignored while desk is closed.
        let closedOutcome = state.handle(.toggleFullScreen)
        #expect(closedOutcome == .init(effect: .ignored, transition: .animated, didChangePresentation: false))

        // Open in Wide Desk, toggle to Expand, then toggle back to Wide Desk.
        state.open(anchor: Self.turn4Anchor, preset: .wideDesk)
        let expanded = state.handle(.toggleFullScreen)
        #expect(expanded == .init(effect: .presetChanged(.expand, .fullScreen), transition: .animated, didChangePresentation: true))

        let redocked = state.handle(.toggleFullScreen)
        #expect(redocked == .init(effect: .presetChanged(.wideDesk, .docked(.wideDesk)), transition: .animated, didChangePresentation: true))

        // In portrait or narrow (< 700 pt), ⌃⌘F never breaks the single-sheet collapse invariant.
        state.updateViewport(Self.portrait)
        let portraitOutcome = state.handle(.toggleFullScreen)
        #expect(portraitOutcome == .init(effect: .ignored, transition: .animated, didChangePresentation: false))
        #expect(state.presentation == .collapsedFormSheet)

        state.updateViewport(Self.narrowTiled)
        let narrowOutcome = state.handle(.toggleFullScreen)
        #expect(narrowOutcome.effect == .ignored)
        #expect(state.presentation == .collapsedFormSheet)
    }

    @Test func returnToSourceShortcutRevealsSourceTurnAcrossModes() {
        var state = ReviewDeskState(viewport: Self.landscape, isPresented: true, preset: .balanced)

        // Without a source anchor, ⌘[ is ignored.
        let missingAnchorReturn = state.handle(.returnToSource)
        #expect(missingAnchorReturn.effect == .ignored)

        state.updateSourceAnchor(Self.turn4Anchor)
        state.updateComposerDraft(text: Self.sampleDraft.text, selectionOffset: Self.sampleDraft.selectionOffset, attachmentCount: 1)

        // Already docked beside chat: keeps desk docked and focuses source turn.
        let dockedReturn = state.handle(.returnToSource)
        #expect(dockedReturn == .init(
            effect: .returnedToSource(Self.turn4Anchor, .docked(.balanced)),
            transition: .animated,
            didChangePresentation: false
        ))

        // Expanded full screen: docks beside chat so the source turn is visible.
        state.selectPreset(.wideDesk)
        state.selectPreset(.expand)
        let fullScreenReturn = state.handle(.returnToSource)
        #expect(fullScreenReturn == .init(
            effect: .returnedToSource(Self.turn4Anchor, .docked(.wideDesk)),
            transition: .animated,
            didChangePresentation: true
        ))
        #expect(state.presentation == .docked(.wideDesk))

        // Collapsed portrait sheet: dismisses the sheet to reveal the source turn in chat.
        state.updateViewport(Self.portrait)
        let collapsedReturn = state.handle(.returnToSource)
        #expect(collapsedReturn == .init(
            effect: .returnedToSource(Self.turn4Anchor, .hidden),
            transition: .animated,
            didChangePresentation: true
        ))
        #expect(!state.isPresented)
        #expect(state.composerDraft == Self.sampleDraft)

        // When already hidden, ⌘[ still focuses the source turn without changing presentation.
        let hiddenReturn = state.handle(.returnToSource)
        #expect(hiddenReturn == .init(
            effect: .returnedToSource(Self.turn4Anchor, .hidden),
            transition: .animated,
            didChangePresentation: false
        ))
    }

    @Test func returnToSourceFromCollapsedSheetAfterExpandResetsToLastDockedPreset() {
        var state = ReviewDeskState(
            viewport: Self.landscape,
            isPresented: true,
            preset: .wideDesk,
            sourceAnchor: Self.turn4Anchor,
            composerDraft: Self.sampleDraft
        )

        state.selectPreset(.expand)
        #expect(state.presentation == .fullScreen)
        #expect(state.lastDockedPreset == .wideDesk)

        state.updateViewport(Self.portrait)
        #expect(state.presentation == .collapsedFormSheet)

        let collapsedReturn = state.handle(.returnToSource)
        #expect(collapsedReturn == .init(
            effect: .returnedToSource(Self.turn4Anchor, .hidden),
            transition: .animated,
            didChangePresentation: true
        ))
        #expect(!state.isPresented)
        #expect(state.selectedPreset == .wideDesk)

        // Rotating back to landscape and reopening with ⌥⌘I docks beside chat in Wide Desk.
        state.updateViewport(Self.landscape)
        let reopened = state.handle(.toggleDesk)
        #expect(reopened == .init(
            effect: .deskOpened(.docked(.wideDesk)),
            transition: .animated,
            didChangePresentation: true
        ))
        #expect(state.presentation == .docked(.wideDesk))
        #expect(state.sourceAnchor == Self.turn4Anchor)
        #expect(state.composerDraft == Self.sampleDraft)
    }

    @Test func escapeClosesOpenDeskAndIsIgnoredWhenHidden() {
        var state = ReviewDeskState(viewport: Self.landscape, isPresented: false)
        let hiddenClose = state.handle(.closeDesk)
        #expect(hiddenClose.effect == .ignored)

        state.open(anchor: Self.turn4Anchor, preset: .wideDesk)
        state.selectPreset(.expand)
        let outcome = state.handle(.closeDesk)
        #expect(outcome == .init(effect: .deskClosed, transition: .animated, didChangePresentation: true))
        #expect(!state.isPresented)
        #expect(state.selectedPreset == .wideDesk)
    }

    // MARK: - Reduce Motion / Low Power Mode and metadata helpers

    @Test func reduceMotionAndLowPowerModeUseInstantZeroMsTransitions() {
        let reducedLandscape = ReviewDeskState.Viewport(
            width: 1210,
            height: 834,
            isRegularWidth: true,
            prefersInstantTransitions: true
        )
        var state = ReviewDeskState(
            viewport: reducedLandscape,
            isPresented: true,
            preset: .balanced,
            sourceAnchor: Self.turn4Anchor,
            composerDraft: Self.sampleDraft
        )

        let presetTransition = state.selectPreset(.wideDesk)
        let fullScreenOutcome = state.handle(.toggleFullScreen)
        let returnOutcome = state.handle(.returnToSource)
        #expect(state.transitionStyle == .instant)
        #expect(presetTransition == .instant)
        #expect(fullScreenOutcome.transition == .instant)
        #expect(returnOutcome.transition == .instant)
        #expect(state.sourceAnchor == Self.turn4Anchor)
        #expect(state.composerDraft == Self.sampleDraft)
    }

    @Test func sourceAnchorAndPreservedDraftChipMetadataFormatting() {
        let numbered = ReviewDeskState.SourceTurnAnchor(turnID: "t4", turnNumber: 4, heldPassage: "  line one  ")
        #expect(numbered.turnTitle == "Turn 4")
        #expect(numbered.returnButtonTitle == "Back to Turn 4")
        #expect(numbered.scrollAnchorID == "t4")
        #expect(numbered.heldPassage == "line one")

        let unnumbered = ReviewDeskState.SourceTurnAnchor(turnID: "tx", heldPassage: "   \n ")
        #expect(unnumbered.turnTitle == "Source turn")
        #expect(unnumbered.returnButtonTitle == "Back to source")
        #expect(!unnumbered.hasHeldPassage)

        #expect(ReviewDeskState.PreservedDraftChip(text: "   \n  ", attachmentCount: 0) == nil)

        let attachmentOnly = ReviewDeskState.PreservedDraftChip(text: "", attachmentCount: 2)
        #expect(attachmentOnly?.previewText() == "2 attachments kept")

        let longDraft = ReviewDeskState.PreservedDraftChip(
            text: "Also verify\nwake backoff when VPN drops across sleep cycles",
            selectionOffset: 999
        )
        #expect(longDraft?.selectionOffset == longDraft?.text.utf16.count)
        #expect(longDraft?.previewText(maxCharacters: 24) == "Also verify wake backoff…")

        var state = ReviewDeskState(viewport: Self.landscape, sourceAnchor: numbered)
        state.updateHeldPassage("New held quote")
        #expect(state.sourceAnchor?.heldPassage == "New held quote")
        state.updateComposerDraft(text: "   ")
        #expect(state.composerDraft == nil)
    }
}

@Suite("Review desk source turn")
struct ReviewDeskSourceTurnTests {
    private static let rows: [TranscriptItem] = [
        .user(UserEntry(id: "u1", text: "Fix the reconnect")),
        .assistant(AssistantTurn(id: "t1", answer: "Looked at it.")),
        .user(UserEntry(id: "u2", text: "Now the backoff")),
        .assistant(AssistantTurn(id: "t2", answer: "Backoff now resets\n\ncleanly on network wake.")),
    ]

    @Test func findsTheReplyByItsChangesKeyAndNumbersIt() {
        let anchor = ReviewDeskState.SourceTurnAnchor.changes("t2", in: Self.rows, countsFromStart: true)
        #expect(anchor?.turnID == "t2")
        #expect(anchor?.scrollAnchorID == "t2")
        #expect(anchor?.turnNumber == 2)
        #expect(anchor?.returnButtonTitle == "Back to Turn 2")
        #expect(anchor?.heldPassage == "Backoff now resets cleanly on network wake.")
        #expect(anchor?.isScrollLocked == false)
    }

    @Test func leavesTheNumberOutWhileEarlierMessagesAreUnloaded() {
        let anchor = ReviewDeskState.SourceTurnAnchor.changes("t1", in: Self.rows, countsFromStart: false)
        #expect(anchor?.turnNumber == nil)
        #expect(anchor?.turnTitle == "Source turn")
    }

    @Test func aMissingReplyHasNoAnchor() {
        #expect(ReviewDeskState.SourceTurnAnchor.changes("gone", in: Self.rows, countsFromStart: true) == nil)
    }

    @Test func aLongAnswerIsCutAtAWord() {
        let long = String(repeating: "word ", count: 60)
        let rows: [TranscriptItem] = [.assistant(AssistantTurn(id: "t", answer: long))]
        let passage = ReviewDeskState.SourceTurnAnchor.changes("t", in: rows, countsFromStart: true)?.heldPassage
        #expect(passage?.hasSuffix("word…") == true)
        #expect((passage?.count ?? 0) <= ReviewDeskState.SourceTurnAnchor.passageLimit + 1)
    }

    @Test func thePassageDropsTheAnswersMarkdown() {
        let answer = "Here's what I found about **Swift 6.4** and `@concurrent`.\n\n## Highlights\n- Region isolation"
        let rows: [TranscriptItem] = [.assistant(AssistantTurn(id: "t", answer: answer))]
        let passage = ReviewDeskState.SourceTurnAnchor.changes("t", in: rows, countsFromStart: true)?.heldPassage
        #expect(passage == "Here's what I found about Swift 6.4 and @concurrent. Highlights • Region isolation")
    }

    @Test func anEmptyAnswerHoldsNoPassage() {
        let rows: [TranscriptItem] = [.assistant(AssistantTurn(id: "t", answer: "  \n "))]
        let anchor = ReviewDeskState.SourceTurnAnchor.changes("t", in: rows, countsFromStart: true)
        #expect(anchor?.hasHeldPassage == false)
    }
}
