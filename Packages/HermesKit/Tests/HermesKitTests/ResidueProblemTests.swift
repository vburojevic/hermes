import Foundation
import Testing
@testable import HermesKit

/// The rows the earlier passes left for later: the chat banner's one button, sentence case for
/// headlines that start with a stand-in, the composer's refusals and a plugin pin that's gone
/// (`docs/errors.md` §5, §10.1, §11, §12).
@Suite("Problems left for later")
struct ResidueProblemTests {
    private static let gateway = Problem.Context(host: "mac-studio.local", port: 8642, name: "Studio", device: .iphone)

    // MARK: The chat banner (docs/setup.md §1)

    @Test func theBannerOffersTheFixFirstThenCheckAgain() {
        // A rejected key is fixed in the gateway's editor.
        #expect(Problem.of(HermesError.unauthorized, in: Self.gateway).bannerAction == .editGateway)
        // A device setting is fixed in Settings, on the pane for the cause.
        #expect(Problem.of(HermesError.unreachable(host: "h", reason: .localNetworkDenied), in: Self.gateway).bannerAction
            == .openSettings(.localNetwork))
        // A name that wasn't found is a state to check again, never Retry.
        #expect(Problem.of(HermesError.unreachable(host: "h", reason: .nameNotFound), in: Self.gateway).bannerAction
            == .checkAgain)
    }

    @Test func aRowWithNoBannerActionFallsBackToCheckAgain() {
        #expect(Problem.attachTooLarge(name: "a.mov").actions.isEmpty)
        #expect(Problem.attachTooLarge(name: "a.mov").bannerAction == .checkAgain)
    }

    // MARK: Sentence case

    @Test func aHeadlineThatStartsWithTheStandInIsSentenceCased() {
        let unnamed = Problem.of(HermesError.unauthorized, in: Problem.Context())
        #expect(unnamed.headline == "The gateway didn't accept the key")
        #expect(unnamed.message == "The gateway didn't accept the key.")
    }

    @Test func aHostKeepsItsOwnCase() {
        let host = Problem.of(HermesError.unreachable(host: "mac-studio.local", reason: .nameNotFound),
                              in: Problem.Context(host: "mac-studio.local", port: 8642, device: .iphone))
        #expect(host.headline == "Can't find mac-studio.local")
        #expect(Problem.sentenceCased("studio.local didn't answer") == "studio.local didn't answer")
    }

    // MARK: The composer (§10.1)

    @Test func refusalsBotModeLiftsOfferSetUpBotMode() {
        #expect(Problem.attachNoPictures().actions == [.setUpBotMode])
        #expect(Problem.attachNotText(name: "a.zip").actions == [.setUpBotMode])
    }

    @Test func theCantAttachAlertSaysEachRefusalOnce() {
        let message = Problem.attachMessage([
            Problem.attachNotText(name: "a.zip"),
            Problem.attachNoPictures(),
            Problem.attachNoPictures(),
        ])
        #expect(message == """
            “a.zip” isn't text, and this chat can only send text files and PDFs. Turn on Bot Mode to send any file.
            This chat can't send pictures. Turn on Bot Mode to send them.
            """)
    }

    // MARK: Permissions (§12)

    @Test func theMicrophoneRowNamesHermesAndTheWayToTurnItOn() {
        let problem = Problem.talkNoMicrophone(speaker: "Studio", path: "In Settings → Apps → Hermes, turn on Microphone.")
        #expect(problem.headline == "Microphone is off for Hermes")
        #expect(problem.fix == ["In Settings → Apps → Hermes, turn on Microphone."])
        #expect(problem.actions == [.openSettings(.app)])
    }

    // MARK: Plugins (§11)

    @Test func aPinThatsGoneOffersTheAppsOwnUpdateOnTheMac() {
        let failure = PluginInstallFailure(message: "Git commit 'abc123' could not be fetched: not our ref")
        #expect(failure.reason == .revisionGone)
        #if os(macOS)
        #expect(failure.actions == [.checkForUpdates, .tryAgain, .copyDetails])
        #else
        #expect(failure.actions == [.tryAgain, .copyDetails])
        #endif
        #expect(Problem.pluginInstall(failure, gateway: "Studio").actions == failure.actions)

        let unreachable = PluginInstallFailure(message: "Could not download the plugin")
        #expect(unreachable.actions == [.tryAgain, .copyDetails])
    }
}

