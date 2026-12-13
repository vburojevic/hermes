import Testing
@testable import HermesKit

@Suite("Connection status placement")
struct ConnectionStatusPlacementTests {
    @Test func belowTheAccessibilitySizesItIsTheSubtitle() {
        let placement = ConnectionStatusPlacement(isAccessibilitySize: false, isSearching: false)
        #expect(placement == .subtitle)
        #expect(placement.showsSubtitle)
        #expect(!placement.showsRow)
        // A search leaves the subtitle as it was.
        #expect(ConnectionStatusPlacement(isAccessibilitySize: false, isSearching: true) == .subtitle)
    }

    @Test func atTheAccessibilitySizesItIsTheFirstRow() {
        let placement = ConnectionStatusPlacement(isAccessibilitySize: true, isSearching: false)
        #expect(placement == .row)
        #expect(placement.showsRow)
        // Never both: the subtitle would show the line cut off.
        #expect(!placement.showsSubtitle)
    }

    @Test func aSearchHidesTheRow() {
        let placement = ConnectionStatusPlacement(isAccessibilitySize: true, isSearching: true)
        #expect(placement == .hidden)
        #expect(!placement.showsRow)
        #expect(!placement.showsSubtitle)
    }
}

@Suite("Sidebar footer placement")
struct SidebarFooterPlacementTests {
    @Test func belowTheAccessibilitySizesTheFooterStaysPinned() {
        // The Duo's unfolded display and the iPad at the default size (`duoInnerLandscape`).
        #expect(SidebarFooterPlacement(isAccessibilitySize: false) == .pinned)
    }

    @Test func atTheAccessibilitySizesTheFooterIsTheLastRow() {
        // The Duo's unfolded display at AX5 had 15 of its 669 points left for the list.
        #expect(SidebarFooterPlacement(isAccessibilitySize: true) == .lastRow)
    }

    @Test func statesJoinTheListOnlyWhereTheFooterDoes() {
        // Drawn over the list at AX5, "Bots are offline" covered All Bots, New Bot and Tasks.
        #expect(SidebarFooterPlacement(isAccessibilitySize: true).showsStatesInList)
        #expect(!SidebarFooterPlacement(isAccessibilitySize: false).showsStatesInList)
    }
}
