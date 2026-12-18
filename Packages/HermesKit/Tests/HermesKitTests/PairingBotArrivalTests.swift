import Foundation
import Testing
@testable import HermesKit

@Suite("Pairing Bot arrival encore")
struct PairingBotArrivalTests {
    private let studioMacID = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
    private let homeServerID = UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!

    private let hermes = PairingBotArrival.Bot(id: "default", name: "Hermes", handle: "hermes")
    private let research = PairingBotArrival.Bot(id: "researcher", name: "Research Buddy", handle: "researcher")
    private let ops = PairingBotArrival.Bot(id: "ops", name: "Ops", handle: "ops")
    private let ada = PairingBotArrival.Bot(id: "ada", name: "Ada", handle: "ada")

    @Test func singleVisibleBotPlaysAnimatedEncoreOnRealTile() {
        var machine = PairingBotArrival()
        let outcome = machine.present(PairingBotArrival.Input(
            gatewayID: studioMacID,
            isFirstPairing: true,
            discoveredBots: [research],
            visibleBotIDs: [research.id, hermes.id]
        ))

        #expect(outcome == .singleVisible(bot: research, motion: .encore))
        #expect(machine.activeOutcome == outcome)
        #expect(machine.activeGatewayID == studioMacID)
        #expect(machine.hasConsumed(studioMacID))
        #expect(outcome.isAnimated)
        #expect(outcome.playsEncore)
        #expect(!outcome.usesStaticPresentation)
        #expect(outcome.showsAuraPulse)
        #expect(outcome.playsSuccessHaptic)
        #expect(outcome.highlightedBotIDs == [research.id])
        #expect(outcome.offscreenBots.isEmpty)
        #expect(outcome.offscreenJumpTarget == nil)
        #expect(!outcome.opensImmediately)
    }

    @Test func singleOffscreenBotShowsNamedBannerWithNoDummyTileHighlight() {
        var machine = PairingBotArrival()
        let outcome = machine.present(PairingBotArrival.Input(
            gatewayID: studioMacID,
            isFirstPairing: true,
            discoveredBots: [research],
            visibleBotIDs: [hermes.id, ops.id]
        ))

        #expect(outcome == .offscreenBanner(bot: research, motion: .encore))
        #expect(outcome.highlightedBotIDs.isEmpty)
        #expect(outcome.playsEncore)
        #expect(!outcome.usesStaticPresentation)
        #expect(!outcome.showsAuraPulse)
        #expect(outcome.playsSuccessHaptic)
        #expect(outcome.offscreenBots == [research])
        #expect(outcome.offscreenJumpTarget == research)
        #expect(outcome.botIDs == [research.id])
        #expect(machine.hasConsumed(studioMacID))
    }

    @Test func multiBotsAllVisibleHighlightsRealTilesWithoutPerRowAura() {
        let bots = [hermes, research, ops, ada]
        let outcome = PairingBotArrival.resolve(PairingBotArrival.Input(
            gatewayID: studioMacID,
            isFirstPairing: true,
            discoveredBots: bots,
            visibleBotIDs: Set(bots.map(\.id))
        ))

        #expect(outcome == .multiBots(bots: bots, visibleIDs: bots.map(\.id), motion: .encore))
        #expect(outcome.highlightedBotIDs == Set(bots.map(\.id)))
        #expect(outcome.playsEncore)
        #expect(!outcome.usesStaticPresentation)
        #expect(!outcome.showsAuraPulse)
        #expect(outcome.playsSuccessHaptic)
        #expect(outcome.offscreenBots.isEmpty)
        #expect(outcome.offscreenJumpTarget == nil)
    }

    @Test func multiBotsPartiallyOffscreenHighlightsOnlyVisibleAndReportsNamedJump() {
        let bots = [hermes, research, ops, ada]
        let outcome = PairingBotArrival.resolve(PairingBotArrival.Input(
            gatewayID: studioMacID,
            isFirstPairing: true,
            discoveredBots: bots,
            visibleBotIDs: [hermes.id, ada.id, "unrelated-other-gateway-bot"]
        ))

        #expect(outcome == .multiBots(bots: bots, visibleIDs: [hermes.id, ada.id], motion: .encore))
        #expect(outcome.highlightedBotIDs == [hermes.id, ada.id])
        #expect(outcome.offscreenBots == [research, ops])
        #expect(outcome.offscreenJumpTarget == research)
        #expect(!outcome.showsAuraPulse)
    }

    @Test func multiBotsAllOffscreenHighlightsNoDummyCellsAndTargetsFirstBot() {
        let bots = [research, ops]
        let outcome = PairingBotArrival.resolve(PairingBotArrival.Input(
            gatewayID: studioMacID,
            isFirstPairing: true,
            discoveredBots: bots,
            visibleBotIDs: []
        ))

        #expect(outcome == .multiBots(bots: bots, visibleIDs: [], motion: .encore))
        #expect(outcome.highlightedBotIDs.isEmpty)
        #expect(outcome.offscreenBots == bots)
        #expect(outcome.offscreenJumpTarget == research)
    }

    @Test func gatewayOnlyPairingWithZeroBotsAvoidsFakeBotTile() {
        var machine = PairingBotArrival()
        let outcome = machine.present(PairingBotArrival.Input(
            gatewayID: studioMacID,
            isFirstPairing: true,
            discoveredBots: [],
            visibleBotIDs: []
        ))

        #expect(outcome == .gatewayOnly(motion: .encore))
        #expect(outcome.isCelebratory)
        #expect(outcome.playsEncore)
        #expect(!outcome.usesStaticPresentation)
        #expect(outcome.highlightedBotIDs.isEmpty)
        #expect(!outcome.showsAuraPulse)
        #expect(outcome.playsSuccessHaptic)
        #expect(outcome.botIDs.isEmpty)
        #expect(outcome.offscreenBots.isEmpty)
        #expect(machine.hasConsumed(studioMacID))
    }

    @Test func connectionFailurePreservesRetryWithoutFakeArrivalOrConsumingGateway() {
        var machine = PairingBotArrival()
        let errorText = "Gateway didn't answer within 10s (NSURLErrorDomain -1001)."
        let failed = machine.present(PairingBotArrival.Input(
            gatewayID: studioMacID,
            isFirstPairing: true,
            discoveredBots: [research],
            visibleBotIDs: [research.id],
            connectionError: "  \(errorText)  "
        ))

        #expect(failed == .failure(message: errorText))
        #expect(!failed.isCelebratory)
        #expect(!failed.isAnimated)
        #expect(!failed.usesStaticPresentation)
        #expect(!failed.playsEncore)
        #expect(!failed.showsAuraPulse)
        #expect(!failed.playsSuccessHaptic)
        #expect(failed.highlightedBotIDs.isEmpty)
        #expect(!machine.hasConsumed(studioMacID))

        // Dismissing a failure and succeeding on Try Again still plays the first-pairing arrival.
        machine.dismiss()
        #expect(machine.activeOutcome == .none)
        #expect(!machine.hasConsumed(studioMacID))

        let retry = machine.present(PairingBotArrival.Input(
            gatewayID: studioMacID,
            isFirstPairing: true,
            discoveredBots: [research],
            visibleBotIDs: [research.id]
        ))
        #expect(retry == .singleVisible(bot: research, motion: .encore))
        #expect(machine.hasConsumed(studioMacID))
    }

    @Test func blankConnectionErrorStillFailsInsteadOfFakingSuccess() {
        let outcome = PairingBotArrival.resolve(PairingBotArrival.Input(
            gatewayID: studioMacID,
            isFirstPairing: true,
            discoveredBots: [research],
            visibleBotIDs: [research.id],
            connectionError: "   \n  "
        ))

        #expect(outcome == .failure(message: PairingBotArrival.fallbackFailureMessage))
        #expect(!outcome.isCelebratory)
    }

    @Test func reconnectNeverReplaysArrivalEncore() {
        var machine = PairingBotArrival()
        let reconnect = machine.present(PairingBotArrival.Input(
            gatewayID: studioMacID,
            isFirstPairing: false,
            discoveredBots: [research],
            visibleBotIDs: [research.id]
        ))

        #expect(reconnect == .none)
        #expect(reconnect.opensImmediately)
        #expect(machine.activeOutcome == .none)
        #expect(machine.hasConsumed(studioMacID))

        // Even a subsequent mistaken first-pairing signal for that gateway cannot replay.
        let repeatSignal = machine.present(PairingBotArrival.Input(
            gatewayID: studioMacID,
            isFirstPairing: true,
            discoveredBots: [research],
            visibleBotIDs: [research.id]
        ))
        #expect(repeatSignal == .none)

        // A reconnect failure for an already-paired gateway stays `.none` (handled by roster UI).
        let reconnectError = machine.present(PairingBotArrival.Input(
            gatewayID: homeServerID,
            isFirstPairing: false,
            discoveredBots: [ops],
            visibleBotIDs: [ops.id],
            connectionError: "NSURLErrorDomain -1009"
        ))
        #expect(reconnectError == .none)
    }

    @Test func consumedGatewayNeverReplaysOnForegroundRosterRefreshOrRelaunch() {
        var machine = PairingBotArrival()
        let first = machine.present(PairingBotArrival.Input(
            gatewayID: studioMacID,
            isFirstPairing: true,
            discoveredBots: [research],
            visibleBotIDs: [research.id]
        ))
        #expect(first == .singleVisible(bot: research, motion: .encore))

        // Roster refresh while still visible does not replay.
        let rosterRefresh = machine.present(PairingBotArrival.Input(
            gatewayID: studioMacID,
            isFirstPairing: true,
            discoveredBots: [research],
            visibleBotIDs: [research.id]
        ))
        #expect(rosterRefresh == .none)
        #expect(machine.activeOutcome == first)

        // Dismiss, then simulate scene foregrounding and reconnect.
        machine.dismiss()
        #expect(machine.activeOutcome == .none)

        let foreground = machine.present(PairingBotArrival.Input(
            gatewayID: studioMacID,
            isFirstPairing: true,
            discoveredBots: [research],
            visibleBotIDs: [research.id]
        ))
        #expect(foreground == .none)
        #expect(machine.activeOutcome == .none)

        // Restore persisted IDs on next launch (ignoring malformed values).
        let persisted = machine.consumedGatewayIDStrings + ["not-a-uuid"]
        var relaunched = PairingBotArrival(consumedGatewayIDStrings: persisted)
        #expect(relaunched.hasConsumed(studioMacID))
        #expect(relaunched.consumedGatewayIDStrings == [studioMacID.uuidString])

        let nextLaunch = relaunched.present(PairingBotArrival.Input(
            gatewayID: studioMacID,
            isFirstPairing: true,
            discoveredBots: [research],
            visibleBotIDs: [research.id]
        ))
        #expect(nextLaunch == .none)
    }

    @Test func skipOrImmediateReentryOpensAtZeroMsAndPreventsReplay() {
        var machine = PairingBotArrival()
        let skipped = machine.present(PairingBotArrival.Input(
            gatewayID: studioMacID,
            isFirstPairing: true,
            discoveredBots: [research],
            visibleBotIDs: [research.id],
            userSkipped: true
        ))

        #expect(skipped == .none)
        #expect(skipped.opensImmediately)
        #expect(machine.activeOutcome == .none)
        #expect(machine.hasConsumed(studioMacID))

        // Roster load arriving later for the skipped gateway never revives the arrival.
        let later = machine.present(PairingBotArrival.Input(
            gatewayID: studioMacID,
            isFirstPairing: true,
            discoveredBots: [research],
            visibleBotIDs: [research.id]
        ))
        #expect(later == .none)
    }

    @Test func explicitSkipDismissesActiveArrivalImmediately() {
        var machine = PairingBotArrival()
        _ = machine.present(PairingBotArrival.Input(
            gatewayID: studioMacID,
            isFirstPairing: true,
            discoveredBots: [research],
            visibleBotIDs: [research.id]
        ))
        #expect(machine.activeOutcome == .singleVisible(bot: research, motion: .encore))

        machine.skip(gatewayID: studioMacID)
        #expect(machine.activeOutcome == .none)
        #expect(machine.activeGatewayID == nil)
        #expect(machine.hasConsumed(studioMacID))
    }

    @Test(arguments: ["reduceMotion", "lowPowerMode", "pausesDecorativeMotion"])
    func reducedMotionAndLowPowerSelectStaticArrivalAcrossAllCelebratoryStates(_ reason: String) {
        func flags() -> (reduceMotion: Bool, lowPower: Bool, paused: Bool) {
            switch reason {
            case "reduceMotion": (true, false, false)
            case "lowPowerMode": (false, true, false)
            default: (false, false, true)
            }
        }
        let flag = flags()

        let single = PairingBotArrival.resolve(PairingBotArrival.Input(
            gatewayID: studioMacID,
            isFirstPairing: true,
            discoveredBots: [research],
            visibleBotIDs: [research.id],
            reduceMotion: flag.reduceMotion,
            lowPowerMode: flag.lowPower,
            pausesDecorativeMotion: flag.paused
        ))
        #expect(single == .singleVisible(bot: research, motion: .static))
        #expect(single.usesStaticPresentation)
        #expect(!single.isAnimated)
        #expect(!single.playsEncore)
        #expect(!single.showsAuraPulse)
        #expect(!single.playsSuccessHaptic)
        #expect(single.highlightedBotIDs == [research.id])

        let offscreen = PairingBotArrival.resolve(PairingBotArrival.Input(
            gatewayID: studioMacID,
            isFirstPairing: true,
            discoveredBots: [research],
            visibleBotIDs: [],
            reduceMotion: flag.reduceMotion,
            lowPowerMode: flag.lowPower,
            pausesDecorativeMotion: flag.paused
        ))
        #expect(offscreen == .offscreenBanner(bot: research, motion: .static))
        #expect(offscreen.usesStaticPresentation)
        #expect(!offscreen.playsEncore)
        #expect(!offscreen.playsSuccessHaptic)
        #expect(offscreen.highlightedBotIDs.isEmpty)

        let multi = PairingBotArrival.resolve(PairingBotArrival.Input(
            gatewayID: studioMacID,
            isFirstPairing: true,
            discoveredBots: [hermes, research],
            visibleBotIDs: [hermes.id],
            reduceMotion: flag.reduceMotion,
            lowPowerMode: flag.lowPower,
            pausesDecorativeMotion: flag.paused
        ))
        #expect(multi == .multiBots(bots: [hermes, research], visibleIDs: [hermes.id], motion: .static))
        #expect(multi.usesStaticPresentation)
        #expect(!multi.playsEncore)
        #expect(!multi.showsAuraPulse)
        #expect(!multi.playsSuccessHaptic)
        #expect(multi.highlightedBotIDs == [hermes.id])
        #expect(multi.offscreenJumpTarget == research)

        let gatewayOnly = PairingBotArrival.resolve(PairingBotArrival.Input(
            gatewayID: studioMacID,
            isFirstPairing: true,
            discoveredBots: [],
            visibleBotIDs: [],
            reduceMotion: flag.reduceMotion,
            lowPowerMode: flag.lowPower,
            pausesDecorativeMotion: flag.paused
        ))
        #expect(gatewayOnly == .gatewayOnly(motion: .static))
        #expect(gatewayOnly.usesStaticPresentation)
        #expect(!gatewayOnly.playsEncore)
        #expect(!gatewayOnly.playsSuccessHaptic)
    }

    @Test func independentGatewaysConsumeSeparatelyAndBackgroundReconnectPreservesActiveCard() {
        var machine = PairingBotArrival()
        machine.markConsumed([homeServerID])

        let first = machine.present(PairingBotArrival.Input(
            gatewayID: studioMacID,
            isFirstPairing: true,
            discoveredBots: [research],
            visibleBotIDs: [research.id]
        ))
        #expect(first == .singleVisible(bot: research, motion: .encore))

        // Background reconnect of another already-paired gateway must not dismiss Studio Mac's card.
        let otherReconnect = machine.present(PairingBotArrival.Input(
            gatewayID: homeServerID,
            isFirstPairing: false,
            discoveredBots: [ops],
            visibleBotIDs: [ops.id]
        ))
        #expect(otherReconnect == .none)
        #expect(machine.activeGatewayID == studioMacID)
        #expect(machine.activeOutcome == first)

        // Forgetting a deleted gateway removes its consumed record.
        machine.forget(gatewayID: studioMacID)
        #expect(!machine.hasConsumed(studioMacID))
        #expect(machine.activeGatewayID == nil)
        #expect(machine.activeOutcome == .none)
        #expect(machine.hasConsumed(homeServerID))
    }

    @Test func viewportUpdateWhileActiveRevealsTileWithoutReplayingMotionOrHaptic() {
        var machine = PairingBotArrival()
        let initial = machine.present(PairingBotArrival.Input(
            gatewayID: studioMacID,
            isFirstPairing: true,
            discoveredBots: [research],
            visibleBotIDs: []
        ))
        #expect(initial == .offscreenBanner(bot: research, motion: .encore))
        #expect(!initial.usesStaticPresentation)

        // Tapping Show scrolls Research Buddy into view: disarms encore replay while keeping
        // normal-motion presentation (never flipping into Reduce Motion static mode).
        machine.updateVisibleBots([research.id], for: studioMacID)
        #expect(machine.activeOutcome == .singleVisible(bot: research, motion: .settled))
        #expect(machine.activeOutcome.highlightedBotIDs == [research.id])
        #expect(machine.activeOutcome.isAnimated)
        #expect(!machine.activeOutcome.usesStaticPresentation)
        #expect(!machine.activeOutcome.playsEncore)
        #expect(!machine.activeOutcome.showsAuraPulse)
        #expect(!machine.activeOutcome.playsSuccessHaptic)

        // Scrolling it back offscreen keeps normal-motion mode without replaying encore effects.
        machine.updateVisibleBots([], for: studioMacID)
        #expect(machine.activeOutcome == .offscreenBanner(bot: research, motion: .settled))
        #expect(machine.activeOutcome.isAnimated)
        #expect(!machine.activeOutcome.usesStaticPresentation)
        #expect(!machine.activeOutcome.playsEncore)

        // Updating visibility for another gateway does nothing.
        machine.updateVisibleBots([research.id], for: homeServerID)
        #expect(machine.activeOutcome == .offscreenBanner(bot: research, motion: .settled))

        // Multi-Bot arrival preserves `.encore` on an unchanged viewport and settles on scroll
        // without switching into Reduce Motion static mode.
        let multi = machine.present(PairingBotArrival.Input(
            gatewayID: homeServerID,
            isFirstPairing: true,
            discoveredBots: [hermes, research, ops],
            visibleBotIDs: [hermes.id]
        ))
        #expect(multi == .multiBots(bots: [hermes, research, ops], visibleIDs: [hermes.id], motion: .encore))

        machine.updateVisibleBots([hermes.id], for: homeServerID)
        #expect(machine.activeOutcome == multi)

        machine.updateVisibleBots([research.id, ops.id], for: homeServerID)
        #expect(machine.activeOutcome == .multiBots(bots: [hermes, research, ops], visibleIDs: [research.id, ops.id], motion: .settled))
        #expect(machine.activeOutcome.isAnimated)
        #expect(!machine.activeOutcome.usesStaticPresentation)
        #expect(!machine.activeOutcome.playsEncore)
        #expect(!machine.activeOutcome.playsSuccessHaptic)
        #expect(machine.activeOutcome.offscreenJumpTarget == hermes)

        // Under Reduce Motion, viewport updates keep `.static` so the static presentation persists.
        var reduced = PairingBotArrival()
        let reducedInitial = reduced.present(PairingBotArrival.Input(
            gatewayID: studioMacID,
            isFirstPairing: true,
            discoveredBots: [research],
            visibleBotIDs: [],
            reduceMotion: true
        ))
        #expect(reducedInitial == .offscreenBanner(bot: research, motion: .static))
        #expect(reducedInitial.usesStaticPresentation)

        reduced.updateVisibleBots([research.id], for: studioMacID)
        #expect(reduced.activeOutcome == .singleVisible(bot: research, motion: .static))
        #expect(reduced.activeOutcome.usesStaticPresentation)
        #expect(!reduced.activeOutcome.isAnimated)
        #expect(!reduced.activeOutcome.showsAuraPulse)
        #expect(!reduced.activeOutcome.playsSuccessHaptic)
    }

    @Test func settleEncoreDisarmsOneShotEffectsWithoutFlippingStaticPresentation() {
        var machine = PairingBotArrival()
        _ = machine.present(PairingBotArrival.Input(
            gatewayID: studioMacID,
            isFirstPairing: true,
            discoveredBots: [research],
            visibleBotIDs: [research.id]
        ))
        #expect(machine.activeOutcome.showsAuraPulse)
        #expect(machine.activeOutcome.playsSuccessHaptic)

        machine.settleEncore()
        #expect(machine.activeOutcome == .singleVisible(bot: research, motion: .settled))
        #expect(machine.activeOutcome.isAnimated)
        #expect(!machine.activeOutcome.usesStaticPresentation)
        #expect(!machine.activeOutcome.playsEncore)
        #expect(!machine.activeOutcome.showsAuraPulse)
        #expect(!machine.activeOutcome.playsSuccessHaptic)

        var reduced = PairingBotArrival()
        _ = reduced.present(PairingBotArrival.Input(
            gatewayID: homeServerID,
            isFirstPairing: true,
            discoveredBots: [],
            visibleBotIDs: [],
            lowPowerMode: true
        ))
        reduced.settleEncore()
        #expect(reduced.activeOutcome == .gatewayOnly(motion: .static))
        #expect(reduced.activeOutcome.usesStaticPresentation)
    }

    @Test func deduplicatesBotsDropsBlankIDsAndBridgesBotProfile() {
        let profile = BotProfile(json: .object([
            "name": .string("research-buddy"),
            "display_name": .string("Research Buddy"),
        ]))
        let bridged = PairingBotArrival.Bot(profile)
        #expect(bridged.id == "research-buddy")
        #expect(bridged.name == "Research Buddy")
        #expect(bridged.handle == "research-buddy")

        let leadingAt = PairingBotArrival.Bot(id: "ops", name: "", handle: " @ops ")
        #expect(leadingAt.handle == "ops")
        #expect(leadingAt.name == "ops")

        let blank = PairingBotArrival.Bot(id: "   ", name: "Ghost", handle: "ghost")
        let duplicate = PairingBotArrival.Bot(id: research.id, name: "Duplicate", handle: "dup")

        let outcome = PairingBotArrival.resolve(PairingBotArrival.Input(
            gatewayID: studioMacID,
            isFirstPairing: true,
            discoveredBots: [blank, research, duplicate],
            visibleBotIDs: [research.id]
        ))
        #expect(outcome == .singleVisible(bot: research, motion: .encore))
    }
}
