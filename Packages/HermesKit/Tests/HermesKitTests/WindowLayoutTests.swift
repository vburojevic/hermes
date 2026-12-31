import Testing
@testable import HermesKit

@Suite("Window layout")
struct WindowLayoutTests {
    private func layout(at width: Double) -> WindowLayout {
        var layout = WindowLayout()
        layout.resize(to: width)
        return layout
    }

    @Test func anUnmeasuredWindowCountsAsWide() {
        let layout = WindowLayout()
        #expect(!layout.isNarrow)
        #expect(!layout.inspectorOverlays)
        #expect(layout.docksSidebar)
    }

    @Test func theBoardOffersFilterWhereItsBarHasRoom() {
        #expect(WindowLayout.boardBarShowsFilter(isCompact: false, barIsVertical: false))
        #expect(!WindowLayout.boardBarShowsFilter(isCompact: true, barIsVertical: false))
        #expect(WindowLayout.boardBarShowsFilter(isCompact: true, barIsVertical: true))
        #expect(WindowLayout.boardBarShowsFilter(isCompact: false, barIsVertical: true))
    }

    @Test func theSidebarStepsAsideBelowSevenHundred() {
        #expect(layout(at: 700).docksSidebar)
        #expect(!layout(at: 700).isNarrow)
        #expect(layout(at: 699).isNarrow)
        #expect(!layout(at: 699).docksSidebar)
        #expect(!layout(at: 480).showsSidebar)
    }

    @Test func theInspectorOpensOverTheChatBelowEightFortyPoints() {
        #expect(layout(at: 839).inspectorOverlays)
        #expect(!layout(at: 840).inspectorOverlays)
        #expect(layout(at: 480).inspectorOverlays)
    }

    @Test func theButtonShowsTheSidebarOverANarrowWindow() {
        var layout = layout(at: 600)
        layout.toggleSidebar()
        #expect(layout.showsSidebarOver)
        #expect(layout.showsSidebar)
        #expect(!layout.docksSidebar)
        layout.toggleSidebar()
        #expect(!layout.showsSidebarOver)
    }

    @Test func pickingAChatPutsTheSidebarAway() {
        var layout = layout(at: 600)
        layout.toggleSidebar()
        layout.closeSidebarOver()
        #expect(!layout.showsSidebarOver)
    }

    @Test func growingBackPastTheCutoffDocksTheSidebar() {
        var layout = layout(at: 1000)
        layout.resize(to: 600)
        #expect(!layout.docksSidebar)
        layout.toggleSidebar()
        layout.resize(to: 701)
        // The sidebar over the chat goes; the one beside it comes back.
        #expect(!layout.showsSidebarOver)
        #expect(layout.docksSidebar)
    }

    @Test func aSidebarThePersonHidStaysHidden() {
        var layout = layout(at: 1000)
        layout.toggleSidebar()
        #expect(!layout.docksSidebar)
        layout.resize(to: 600)
        layout.resize(to: 1000)
        #expect(!layout.docksSidebar)
        #expect(!layout.showsSidebar)
        layout.toggleSidebar()
        #expect(layout.docksSidebar)
    }

    @Test func theSystemButtonCountsAsThePersonsChoice() {
        var layout = layout(at: 1000)
        layout.sidebarChanged(shown: false)
        #expect(layout.personHidSidebar)
        layout.resize(to: 600)
        layout.resize(to: 1000)
        #expect(!layout.docksSidebar)
        layout.sidebarChanged(shown: true)
        #expect(layout.docksSidebar)
    }

    @Test func aNarrowWindowIgnoresTheSplitViewsOwnReports() {
        var layout = layout(at: 600)
        // The split view hiding its sidebar as the window narrows is not the person's choice.
        layout.sidebarChanged(shown: false)
        layout.resize(to: 1000)
        #expect(layout.docksSidebar)
    }

    @Test func aReportThatMatchesChangesNothing() {
        var layout = layout(at: 1000)
        layout.sidebarChanged(shown: true)
        #expect(!layout.personHidSidebar)
    }

    @Test func theInspectorBesideTheChatCollapsesTheSidebarUnderFourteenHundred() {
        var layout = layout(at: 1000)
        layout.inspectorChanged(open: true)
        #expect(layout.inspectorHidSidebar)
        #expect(!layout.docksSidebar)
        layout.inspectorChanged(open: false)
        #expect(layout.docksSidebar)
    }

    @Test func aWideWindowKeepsTheSidebarBesideTheInspector() {
        var layout = layout(at: 1440)
        layout.inspectorChanged(open: true)
        #expect(layout.docksSidebar)
    }

    @Test func closingTheInspectorLeavesASidebarThePersonHidHidden() {
        var layout = layout(at: 1000)
        layout.toggleSidebar()
        layout.inspectorChanged(open: true)
        #expect(!layout.inspectorHidSidebar)
        layout.inspectorChanged(open: false)
        #expect(!layout.docksSidebar)
    }

    @Test func theInspectorOverTheChatLeavesTheSidebarBeside() {
        var layout = layout(at: 760)
        layout.inspectorChanged(open: true)
        #expect(!layout.inspectorHidSidebar)
        #expect(layout.docksSidebar)
    }

    @Test func narrowingWithTheInspectorOpenKeepsTheSidebarAwayUntilItCloses() {
        var layout = layout(at: 1000)
        layout.inspectorChanged(open: true)
        layout.resize(to: 760)
        #expect(layout.inspectorOverlays)
        #expect(!layout.docksSidebar)
        layout.inspectorChanged(open: false)
        #expect(layout.docksSidebar)
    }

    @Test func showingTheSidebarBesideTheInspectorKeepsItThere() {
        var layout = layout(at: 1000)
        layout.inspectorChanged(open: true)
        layout.toggleSidebar()
        #expect(layout.docksSidebar)
        #expect(!layout.personHidSidebar)
    }

    @Test func narrowingUnderFourteenHundredWithTheInspectorBesideCollapsesTheSidebar() {
        var layout = layout(at: 1440)
        layout.inspectorChanged(open: true)
        #expect(layout.docksSidebar)
        layout.resize(to: 1000)
        #expect(!layout.docksSidebar)
        layout.inspectorChanged(open: false)
        #expect(layout.docksSidebar)
    }

    @Test func theInspectorMovingBesideTheChatCollapsesTheSidebar() {
        var layout = layout(at: 600)
        layout.inspectorChanged(open: true)
        layout.resize(to: 900)
        #expect(!layout.inspectorOverlays)
        #expect(!layout.docksSidebar)
    }

    @Test func aSidebarShownBesideTheInspectorStaysThroughAResize() {
        var layout = layout(at: 1000)
        layout.inspectorChanged(open: true)
        layout.toggleSidebar()
        layout.resize(to: 990)
        #expect(layout.docksSidebar)
    }

    @Test func theInspectorOverTheChatPutsTheSidebarOverItAway() {
        var layout = layout(at: 600)
        layout.toggleSidebar()
        layout.inspectorChanged(open: true)
        #expect(!layout.showsSidebarOver)
    }

    // MARK: Where the iPhone and iPad sidebar rests

    @Test func aWindowTallerThanWideRestsWithTheSidebarAway() {
        #expect(WindowLayout.restsSidebarHidden(width: 820, height: 1180))  // iPad, portrait
        #expect(WindowLayout.restsSidebarHidden(width: 669, height: 951))  // iPhone Duo inner, portrait
        #expect(WindowLayout.restsSidebarHidden(width: 1000, height: 1001))
        #expect(!WindowLayout.restsSidebarHidden(width: 1000, height: 1000))
        #expect(!WindowLayout.restsSidebarHidden(width: 1001, height: 1000))
    }

    @Test func aWideWindowUnderSevenHundredPointsRestsWithTheSidebarAway() {
        #expect(WindowLayout.restsSidebarHidden(width: 699, height: 600))
        #expect(!WindowLayout.restsSidebarHidden(width: 700, height: 600))
        #expect(!WindowLayout.restsSidebarHidden(width: 700, height: 700))
        #expect(WindowLayout.restsSidebarHidden(width: 700, height: 701))
    }

    @Test func aLandscapeWindowKeepsTheSidebarBesideTheDetail() {
        #expect(!WindowLayout.restsSidebarHidden(width: 1180, height: 820))  // iPad, landscape
        #expect(!WindowLayout.restsSidebarHidden(width: 951, height: 669))  // iPhone Duo inner, landscape
        #expect(!WindowLayout.restsSidebarHidden(width: 1366, height: 1024))
    }

    // MARK: Where a call goes

    private func talk(_ width: Double, _ height: Double, regularWidth: Bool, compactHeight: Bool)
        -> WindowLayout.TalkArrangement {
        WindowLayout.talkArrangement(width: width, height: height, isRegularWidth: regularWidth,
                                     isCompactHeight: compactHeight)
    }

    @Test func aRegularWidthWindowWiderThanTallFloatsTheCall() {
        #expect(talk(1180, 820, regularWidth: true, compactHeight: false) == .panel)  // iPad, landscape
        #expect(talk(951, 669, regularWidth: true, compactHeight: false) == .panel)  // iPhone Duo inner, landscape
        #expect(talk(956, 440, regularWidth: true, compactHeight: true) == .panel)  // a large iPhone, landscape
    }

    @Test func aTallWindowGivesTheCallTheWholeScreen() {
        #expect(talk(820, 1180, regularWidth: true, compactHeight: false) == .stacked)  // iPad, portrait
        #expect(talk(669, 951, regularWidth: true, compactHeight: false) == .stacked)  // iPhone Duo inner, portrait
        #expect(talk(466, 678, regularWidth: false, compactHeight: false) == .stacked)  // iPhone Duo outer
        #expect(talk(472, 669, regularWidth: false, compactHeight: false) == .stacked)  // a Split View half
        #expect(talk(402, 874, regularWidth: false, compactHeight: false) == .stacked)  // iPhone
        #expect(talk(1000, 1000, regularWidth: true, compactHeight: false) == .stacked)
    }

    @Test func aShortWindowPutsTheFaceBesideTheWords() {
        #expect(talk(678, 466, regularWidth: false, compactHeight: true) == .sideBySide)  // iPhone Duo outer, landscape
        #expect(talk(874, 402, regularWidth: false, compactHeight: true) == .sideBySide)  // iPhone, landscape
    }

    @Test func aWideCompactWidthWindowIsNotAPanel() {
        // A compact-width window wider than tall (a narrow iPad window) stays full screen.
        #expect(talk(700, 500, regularWidth: false, compactHeight: false) == .stacked)
    }

    @Test func theAccessibilitySizesCondenseTheFullScreenCall() {
        let style = WindowLayout.TalkScreenStyle(arrangement: .stacked, needsRoom: false, isAccessibilitySize: true)
        #expect(style == WindowLayout.TalkScreenStyle(compactFace: true, showsHint: false, captionLines: 2,
                                                      showsButtonLabels: false))
        let beside = WindowLayout.TalkScreenStyle(arrangement: .sideBySide, needsRoom: false, isAccessibilitySize: true)
        #expect(beside.captionLines == 2)
        #expect(!beside.showsButtonLabels)
    }

    @Test func theLargerTextSizesKeepTheWholeCall() {
        let style = WindowLayout.TalkScreenStyle(arrangement: .stacked, needsRoom: false, isAccessibilitySize: false)
        #expect(style == WindowLayout.TalkScreenStyle(compactFace: false, showsHint: true, captionLines: nil,
                                                      showsButtonLabels: true))
    }

    @Test func theFaceBesideTheWordsIsAlwaysCompact() {
        let style = WindowLayout.TalkScreenStyle(arrangement: .sideBySide, needsRoom: false, isAccessibilitySize: false)
        #expect(style.compactFace)
        #expect(style.showsHint)
        #expect(style.showsButtonLabels)
    }

    @Test func aCardOrAnAskShrinksTheFace() {
        #expect(WindowLayout.TalkScreenStyle(arrangement: .stacked, needsRoom: true, isAccessibilitySize: false).compactFace)
    }

    @Test func theHelperBarShrinksTheFace() {
        // With the subagent bar alone the call uses the compact face, so the top bar and the
        // controls stay inside the safe area on the iPhone 17 Pro (`docs/voice.md` §4.5).
        #expect(WindowLayout.TalkScreenStyle(arrangement: .stacked, needsRoom: false, isAccessibilitySize: false,
                                             hasHelperBar: true).compactFace)
        // Without the bar the call keeps the large face as before.
        #expect(!WindowLayout.TalkScreenStyle(arrangement: .stacked, needsRoom: false, isAccessibilitySize: false)
            .compactFace)
        #expect(!WindowLayout.TalkScreenStyle(arrangement: .stacked, needsRoom: false, isAccessibilitySize: false,
                                              hasHelperBar: false).compactFace)
        // While the bar shows the call also trims 24 pt of its own gaps (14 above the words,
        // 10 before the bar), so the bar's 10 pt gap above the call buttons, the top bar and the
        // control labels stay inside the safe area with the Live Voice notice too; without the
        // bar both are as before.
        let plain = WindowLayout.TalkScreenStyle(arrangement: .stacked, needsRoom: false, isAccessibilitySize: false)
        #expect(plain.callTopGap == 26)
        #expect(plain.callSpacingMin == 12)
        let bar = WindowLayout.TalkScreenStyle(arrangement: .stacked, needsRoom: false, isAccessibilitySize: false,
                                               hasHelperBar: true)
        #expect(bar.callTopGap == 0)
        #expect(bar.callSpacingMin == 2)
        let compact = WindowLayout.TalkScreenStyle(arrangement: .stacked, needsRoom: true, isAccessibilitySize: false)
        #expect(compact.callTopGap == 14)
        #expect(compact.callSpacingMin == 12)
        let barCompact = WindowLayout.TalkScreenStyle(arrangement: .stacked, needsRoom: true, isAccessibilitySize: false,
                                                      hasHelperBar: true)
        #expect(barCompact.callTopGap == 0)
        #expect(barCompact.callSpacingMin == 2)
        #expect((compact.callTopGap + compact.callSpacingMin) - (barCompact.callTopGap + barCompact.callSpacingMin) == 24)
    }

    @Test func aCardBesideTheFaceTakesTheHintsAndThePillsRoom() {
        func style(_ arrangement: WindowLayout.TalkArrangement, card: Bool) -> WindowLayout.TalkScreenStyle {
            .init(arrangement: arrangement, needsRoom: card, showsCard: card, isAccessibilitySize: false)
        }
        #expect(!style(.sideBySide, card: true).showsHint)
        #expect(!style(.sideBySide, card: true).showsTranscriptPill)
        #expect(style(.sideBySide, card: false).showsTranscriptPill)
        #expect(style(.stacked, card: true).showsHint)
        #expect(style(.stacked, card: true).showsTranscriptPill)
    }

    @Test func thePanelIsNotCondensed() {
        let style = WindowLayout.TalkScreenStyle(arrangement: .panel, needsRoom: false, isAccessibilitySize: true)
        #expect(style.showsButtonLabels)
        #expect(style.captionLines == nil)
    }

    // MARK: Where the Inspector opens

    private func inspector(_ width: Double, _ height: Double, regularWidth: Bool, accessibility: Bool = false)
        -> WindowLayout.InspectorPlacement {
        WindowLayout.inspectorPlacement(width: width, height: height, isRegularWidth: regularWidth,
                                        isAccessibilitySize: accessibility)
    }

    @Test func aRegularWidthLandscapeWindowPutsTheInspectorBesideTheChat() {
        #expect(inspector(1180, 820, regularWidth: true) == .column)  // iPad, landscape
        #expect(inspector(951, 669, regularWidth: true) == .column)  // iPhone Duo inner, landscape
        #expect(inspector(951, 669, regularWidth: true, accessibility: true) == .column)
    }

    @Test func aRegularWidthPortraitWindowCentersTheInspector() {
        #expect(inspector(820, 1180, regularWidth: true) == .formSheet)  // iPad, portrait
        #expect(inspector(669, 951, regularWidth: true) == .formSheet)  // iPhone Duo inner, portrait
        #expect(inspector(699, 600, regularWidth: true) == .formSheet)  // under 700 pt
        #expect(inspector(700, 600, regularWidth: true) == .column)
    }

    @Test func aCompactWidthWindowOpensTheInspectorFromTheBottom() {
        #expect(inspector(466, 678, regularWidth: false) == .sheet(startsLarge: false))  // iPhone Duo outer
        #expect(inspector(678, 466, regularWidth: false) == .sheet(startsLarge: false))  // iPhone Duo outer, landscape
        #expect(inspector(472, 669, regularWidth: false) == .sheet(startsLarge: false))  // a Split View half
        #expect(inspector(402, 874, regularWidth: false) == .sheet(startsLarge: false))  // iPhone
    }

    @Test func aNarrowInspectorColumnFoldsNewTabIntoMore() {
        #expect(WindowLayout.inspectorFoldsNewTab(columnWidth: 951 * 0.6))  // iPhone Duo inner, landscape
        #expect(WindowLayout.inspectorFoldsNewTab(columnWidth: 405))  // the design's Duo column
        #expect(WindowLayout.inspectorFoldsNewTab(columnWidth: 380))  // the column's narrowest
    }

    @Test func anIPadInspectorColumnKeepsNewTabInTheBar() {
        #expect(!WindowLayout.inspectorFoldsNewTab(columnWidth: 600))  // iPad, landscape
        #expect(!WindowLayout.inspectorFoldsNewTab(columnWidth: 720))
        #expect(!WindowLayout.inspectorFoldsNewTab(columnWidth: 0))  // not measured yet
    }

    @Test func theAccessibilitySizesOpenTheInspectorSheetAtFullHeight() {
        #expect(inspector(466, 678, regularWidth: false, accessibility: true) == .sheet(startsLarge: true))
        #expect(inspector(669, 951, regularWidth: true, accessibility: true) == .formSheet)
    }
}
