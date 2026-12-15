import Foundation
import HermesPush
import Testing

/// Stop Notifications on a gateway's page sticks: every check after it (the page's, the hourly
/// refresh, a new push address, a relaunch) leaves this device off that gateway's push list
/// (`docs/notifications.md` §1).
@Suite("Push stop")
struct PushSharedTests {
    private let suite = "push-stop-\(UUID().uuidString)"
    private let home = UUID()
    private let office = UUID()

    private func shared() -> PushShared {
        let shared = PushShared(suiteName: suite)
        shared.remember(installationID: "inst_home", appID: home, name: "Studio Mac")
        shared.remember(installationID: "inst_office", appID: office, name: "Office Mac")
        return shared
    }

    @Test func stoppingNotificationsKeepsThisDeviceOffTheGateway() {
        let shared = shared()
        #expect(shared.gatewayCheck(appID: home, hasToken: true, canNotify: true) == .register)

        shared.stopPush(appID: home)
        #expect(shared.gatewayCheck(appID: home, hasToken: true, canNotify: true) != .register)
        // After a relaunch too: the next launch reads the same defaults.
        let relaunched = PushShared(suiteName: suite)
        #expect(relaunched.gatewayCheck(appID: home, hasToken: true, canNotify: true) != .register)
        // The other gateway keeps this device.
        #expect(relaunched.gatewayCheck(appID: office, hasToken: true, canNotify: true) == .register)
    }

    @Test func stoppedGatewaysStayStoppedWithoutAPushAddressOrPermission() {
        let shared = shared()
        shared.stopPush(appID: home)
        #expect(shared.gatewayCheck(appID: home, hasToken: true, canNotify: true) == .stopped)
        #expect(shared.gatewayCheck(appID: home, hasToken: false, canNotify: false) == .stopped)
        #expect(shared.isPushStopped(appID: home))
        #expect(!shared.isPushStopped(appID: office))
    }

    @Test func setUpPutsThisDeviceBackOnTheGateway() {
        let shared = shared()
        shared.stopPush(appID: home)
        shared.resumePush(appID: home)
        #expect(!shared.isPushStopped(appID: home))
        #expect(shared.gatewayCheck(appID: home, hasToken: true, canNotify: true) == .register)
        #expect(!PushShared(suiteName: suite).isPushStopped(appID: home))
    }

    @Test func removingAStoppedGatewayForgetsItsStop() {
        let shared = shared()
        shared.stopPush(appID: home)
        shared.forget(appID: home)
        // Added again, it registers like any new gateway.
        #expect(PushShared(suiteName: suite).gatewayCheck(appID: home, hasToken: true, canNotify: true) == .register)
    }

    @Test func aStopMadeWhileACheckWaitsIsSeenWhenTheGatewayAnswers() {
        // `PushCenter.check` asks once before it calls the gateway and again once it answers.
        let shared = shared()
        #expect(shared.gatewayCheck(appID: home, hasToken: true, canNotify: true) == .register)
        shared.stopPush(appID: home)  // Stop Notifications while the register is on its way.
        #expect(PushShared(suiteName: suite).isPushStopped(appID: home))
    }

    @Test func setUpMadeWhileAStoppedCheckWaitsKeepsTheDeviceOn() {
        // A stopped check unregisters only while the stop still holds once the gateway answers.
        let shared = shared()
        shared.stopPush(appID: home)
        #expect(shared.gatewayCheck(appID: home, hasToken: true, canNotify: true) == .stopped)
        shared.resumePush(appID: home)  // Set Up… while its status is on its way.
        #expect(!PushShared(suiteName: suite).isPushStopped(appID: home))
    }

    @Test func leavingWithoutAStopKeepsNoMark() {
        // Leaving a gateway's list alone (as `forget` does before it clears the stop) keeps no mark.
        let shared = shared()
        shared.leavePush(appID: home)
        #expect(!shared.isPushStopped(appID: home))
        #expect(shared.gatewayCheck(appID: home, hasToken: true, canNotify: true) == .register)
    }

    @Test func theMacsStopHoldsUntilSetUp() {
        // The Mac never joins a push list: its check only asks, until the person stops the gateway.
        let shared = shared()
        #expect(shared.gatewayCheck(appID: home) == .status)

        shared.stopPush(appID: home)
        #expect(shared.gatewayCheck(appID: home) == .stopped)
        // After a relaunch too, and the other gateway keeps asking.
        let relaunched = PushShared(suiteName: suite)
        #expect(relaunched.gatewayCheck(appID: home) == .stopped)
        #expect(relaunched.gatewayCheck(appID: office) == .status)

        relaunched.resumePush(appID: home)
        #expect(PushShared(suiteName: suite).gatewayCheck(appID: home) == .status)
    }

    @Test func removingAStoppedGatewayOnTheMacForgetsItsStop() {
        let shared = shared()
        shared.stopPush(appID: home)
        shared.forget(appID: home)
        #expect(PushShared(suiteName: suite).gatewayCheck(appID: home) == .status)
    }

    @Test func withoutAPushAddressOrPermissionTheCheckOnlyAsks() {
        let shared = shared()
        #expect(shared.gatewayCheck(appID: home, hasToken: false, canNotify: true) == .status)
        #expect(shared.gatewayCheck(appID: home, hasToken: true, canNotify: false) == .status)
    }

    /// A Bot's other chats reach the extension and the next launch per gateway, so a notice from
    /// one opens on Bots before Bot Mode connects (`docs/notifications.md` §3).
    @Test func botOtherChatsAreKeptPerGateway() {
        let shared = shared()
        #expect(shared.botOtherChats(gateway: home).isEmpty)
        shared.setBotOtherChats(["sess_cron": "researcher", "sess_helper": "default"], gateway: home)
        shared.setBotChats(["sess_researcher": "researcher"], gateway: home)

        let relaunched = PushShared(suiteName: suite)
        #expect(relaunched.botOtherChats(gateway: home) == ["sess_cron": "researcher", "sess_helper": "default"])
        #expect(relaunched.botChats(gateway: home) == ["sess_researcher": "researcher"])
        #expect(relaunched.botOtherChats(gateway: office).isEmpty)

        relaunched.setBotOtherChats([:], gateway: home)
        #expect(PushShared(suiteName: suite).botOtherChats(gateway: home).isEmpty)
    }
}

/// Check Again on a gateway's push row (`docs/notifications.md` §5): an Offline row asks its
/// connection to come back now, never past a Bot Mode stop.
@Suite("Push Check Again")
struct PushCheckAgainTests {
    typealias CheckAgain = PushShared.CheckAgain

    @Test func offlineAsksTheConnectionToReconnectFirst() {
        #expect(CheckAgain.decide(row: .offline, link: .down) == .reconnectFirst)
        // Back already, by the time of the tap: nothing to wait for.
        #expect(CheckAgain.decide(row: .offline, link: .online) == .recheck)
    }

    @Test func aBotModeStopIsLeftAlone() {
        // A refused sign-in or the gateway's address: Bot Mode's to fix, so nothing is asked of it.
        #expect(CheckAgain.decide(row: .offline, link: .stopped) == .leaveStop)
        #expect(CheckAgain.decide(row: .failed, link: .stopped) == .leaveStop)
        #expect(CheckAgain.decide(row: .notRegistered, link: .stopped) == .leaveStop)
    }

    @Test func failedAndNotRegisteredCheckAgainAtOnce() {
        #expect(CheckAgain.decide(row: .failed, link: .online) == .recheck)
        #expect(CheckAgain.decide(row: .notRegistered, link: .online) == .recheck)
        // Their gateway went away since: they still only check, which reads Offline.
        #expect(CheckAgain.decide(row: .failed, link: .down) == .recheck)
        #expect(CheckAgain.decide(row: .notRegistered, link: .down) == .recheck)
    }

    @Test func theWaitChecksOnceTheConnectionIsBackOrTheWaitEnds() {
        #expect(CheckAgain.step(generation: 1, current: 1, link: .down, waited: .seconds(1)) == .wait)
        #expect(CheckAgain.step(generation: 1, current: 1, link: .online, waited: .seconds(1)) == .check)
        // Still down when the wait ends: the check reads Offline again.
        #expect(CheckAgain.step(generation: 1, current: 1, link: .down, waited: CheckAgain.wait) == .check)
        // A sign-in refused on the way back: the check shows the stop.
        #expect(CheckAgain.step(generation: 1, current: 1, link: .stopped, waited: .zero) == .check)
        #expect(CheckAgain.wait >= .seconds(5) && CheckAgain.wait <= .seconds(10))
    }

    @Test func aStaleGenerationGivesUp() {
        // A second tap, leaving the page or removing the gateway moved the generation on.
        #expect(CheckAgain.step(generation: 1, current: 2, link: .online, waited: .seconds(1)) == .giveUp)
        #expect(CheckAgain.step(generation: 1, current: 2, link: .down, waited: .seconds(20)) == .giveUp)
    }
}
