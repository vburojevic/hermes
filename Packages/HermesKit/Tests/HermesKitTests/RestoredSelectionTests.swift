import Testing
@testable import HermesKit

@Suite("Restored selection")
struct RestoredSelectionTests {
    @Test func botStillOnTheGatewayStaysSelected() {
        #expect(RestoredSelection.verdict(for: .bot("researcher"), botMode: true, listed: true, isLive: true) == .keep)
        #expect(RestoredSelection.verdict(for: .botChat("researcher", "s1"), botMode: true, listed: true, isLive: true) == .keep)
    }

    @Test func botGoneFromTheGatewayFallsBackToTheList() {
        #expect(RestoredSelection.verdict(for: .bot("researcher"), botMode: true, listed: false, isLive: true) == .fallBack)
        #expect(RestoredSelection.verdict(for: .botChat("researcher", nil), botMode: true, listed: false, isLive: true) == .fallBack)
    }

    @Test func waitsWhileTheRosterIsStillLoading() {
        // Nothing loaded yet.
        #expect(RestoredSelection.verdict(for: .bot("researcher"), botMode: true, listed: false, isLive: false) == .wait)
        // The device's copy from the last launch still names a Bot deleted since: only the
        // gateway's answer decides.
        #expect(RestoredSelection.verdict(for: .bot("researcher"), botMode: true, listed: true, isLive: false) == .wait)
        #expect(RestoredSelection.verdict(for: .botChat("researcher", "s1"), botMode: true, listed: true, isLive: false) == .wait)
    }

    @Test func gatewayWithoutBotModeFallsBackToTheList() {
        // No roster means Bot Mode isn't linked: no list is coming, so it never waits.
        #expect(RestoredSelection.verdict(for: .bot("researcher"), botMode: false, listed: false, isLive: false) == .fallBack)
        #expect(RestoredSelection.verdict(for: .botChat("researcher", "s1"), botMode: false, listed: false, isLive: false) == .fallBack)
    }

    @Test func otherScreensStay() {
        for item: SidebarItem in [.session("k"), .tasks, .skills, .group("room"), .project("p"), .board("p"), .allProjects] {
            #expect(RestoredSelection.botName(of: item) == nil)
            #expect(RestoredSelection.verdict(for: item, botMode: false, listed: false, isLive: false) == .keep)
        }
        #expect(RestoredSelection.botName(of: .botChat("ops", "s1")) == "ops")
    }
}
