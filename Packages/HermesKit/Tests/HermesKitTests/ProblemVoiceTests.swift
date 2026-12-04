import Foundation
import Testing
@testable import HermesKit

/// The voice rows (`docs/errors.md` §9): every failure names its cause in the app's words, never
/// the system's "The operation couldn't be completed", and Talk says "Can't reach" only when the
/// cause is the connection.
@Suite("Problem voice rows")
struct ProblemVoiceTests {
    private static let gateway = Problem.Context(host: "studio-mac", port: 8642, name: "Studio Mac", device: .iphone)

    // MARK: Causes

    @Test func aBusyMicrophoneNamesWhoHoldsIt() throws {
        let problem = try #require(Problem.audio(AudioCoordinatorError.busy(.talk), device: .iphone))
        #expect(problem.id == "voice.audioBusy")
        #expect(problem.headline == "A call is using the microphone")
        #expect(problem.fix == ["End it, then try again."])
        #expect(problem.actions == [.tryAgain])
        #expect(AudioCoordinatorError.busy(.recording).localizedDescription
            == "A voice message recording is using the microphone. End it, then try again.")
    }

    @Test func aSessionThatDidntStartSaysToRestartTheDevice() throws {
        let problem = try #require(Problem.audio(AudioCoordinatorError.sessionFailed("NSOSStatusErrorDomain 561017449"), device: .ipad))
        #expect(problem.headline == "The microphone didn't start")
        #expect(problem.fix == ["Try again; if it keeps failing, restart this iPad."])
        #expect(!(problem.explanation ?? "").contains("561017449"))
    }

    @Test func theAudioGraphSaysTheMicrophoneIsSwitching() throws {
        let problem = try #require(Problem.audio(AudioGraphError.inputChanging))
        #expect(problem.id == "voice.audioGraph")
        #expect(problem.cause == "It's switching to another device.")
        #expect(Problem.audio(URLError(.timedOut)) == nil)
    }

    @Test func theSystemsWordingNeverReachesTheCause() {
        let system = NSError(domain: "com.apple.coreaudio.avfaudio", code: -10868)
        #expect(Problem.voiceCause(system, device: .mac) == "The audio on this Mac stopped.")
        let speech = NSError(domain: "SFSpeechErrorDomain", code: 1)
        #expect(Problem.voiceCause(speech, device: .iphone) == "Speech recognition on this iPhone stopped.")
        #expect(Problem.voiceCause(AudioGraphError.noInput) == "The microphone isn't available.")
        #expect(Problem.voiceCause(AudioCoordinatorError.busy(.dictation)).hasPrefix("Dictation is using the microphone."))
    }

    // MARK: Talk

    @Test func talkSaysCantReachOnlyForAConnectionCause() {
        let offline = Problem.of(HermesError.unreachable(host: "studio-mac", reason: .offline), in: Self.gateway)
        let reach = Problem.talkOffline(cause: offline, bot: "Ada")
        #expect(reach.headline == "Can't reach Ada")
        #expect(reach.fallback == "What you said is kept as a draft.")

        let unknown = Problem.talkOffline(cause: nil, bot: "Ada")
        #expect(unknown.headline == "Can't reach Ada")
        #expect(unknown.cause == "Talk needs a connection to your gateway.")

        let key = Problem.of(HermesError.unauthorized, in: Self.gateway)
        let rejected = Problem.talkOffline(cause: key, bot: "Ada")
        #expect(rejected.headline == key.headline)
        #expect(!rejected.headline.contains("Can't reach"))
        #expect(rejected.fallback == "What you said is kept as a draft.")
        #expect(rejected.actions.first == .tryAgain || key.actions.contains(.tryAgain))
    }

    @Test func talkDrawsItsOwnMicrophoneButtons() {
        let problem = Problem.talkNoMicrophone(speaker: "Ada")
        #expect(problem.actions == [.openSettings(.app)])
        let shown = problem.withoutButtons
        #expect(shown.buttons.primary == nil)
        #expect(shown.headline == problem.headline)
        #expect(shown.cause == problem.cause)
        #expect(shown.status == "Microphone off")
        let key = Problem.talkOffline(cause: Problem.of(HermesError.unauthorized, in: Self.gateway), bot: "Ada")
        #expect(key.keepingActions { $0 != .editGateway }.actions.contains(.editGateway) == false)
    }

    @Test func talkStoppedCarriesItsCause() {
        let problem = Problem.talkStopped(cause: Problem.voiceCause(AudioGraphError.noInput))
        #expect(problem.message == "Talk stopped.")
        #expect(problem.cause == "The microphone isn't available.")
        #expect(problem.actions == [.tryAgain])
    }

    // MARK: Dictation and voice messages

    @Test func dictationNamesTheHolder() {
        #expect(Problem.dictationBusy(.talk).headline == "Dictation is off during a call")
        #expect(Problem.dictationBusy(.recording).headline == "Dictation is off while a voice message recording uses the microphone")
        #expect(Problem.dictationFailed(AudioCoordinatorError.busy(.recording)).id == "voice.dictationBusy")
        let failed = Problem.dictationFailed(AudioGraphError.noInput)
        #expect(failed.headline == "Dictation stopped")
        #expect(failed.cause == "The microphone isn't available.")
        let speech = Problem.dictationFailed(NSError(domain: "SFSpeechErrorDomain", code: 1), device: .mac)
        #expect(speech.cause == "Speech recognition on this Mac stopped.")
    }

    @Test func voiceMessageRowsSayWhatFailed() {
        let busy = Problem.messageStart(AudioCoordinatorError.busy(.talk))
        #expect(busy.id == "voice.messageBusy")
        #expect(busy.headline == "Can't record a voice message")
        #expect(busy.cause == "A call is using the microphone.")

        let start = Problem.messageStart(NSError(domain: "NSOSStatusErrorDomain", code: 1))
        #expect(start.headline == "Couldn't start recording")
        #expect(start.cause?.contains("couldn't be completed") == false)

        let keep = Problem.messageKeep(CocoaError(.fileWriteOutOfSpace))
        #expect(keep.headline == "Couldn't keep the voice message")
        #expect(keep.cause == "This device is out of space.")
        #expect(keep.fix == ["The recording is still here. Try again."])

        let device = Problem.messageStart(NSError(domain: "com.apple.coreaudio.avfaudio", code: -10868), device: .ipad)
        #expect(device.cause == "The audio on this iPad stopped.")

        #expect(Problem.messageEncode.headline == "Couldn't save the recording")
        #expect(Problem.messageNoWords.headline == "Can't send the voice message")
        #expect(Problem.messageNoWords.cause == "No words were heard in it, and this chat can only send words.")
        #expect(Problem.messageLimit.message == "Voice messages stop at 10 minutes.")
        #expect(Problem.messageLimit.fallback == "This one is ready to send.")
    }

    @Test func clipsSayWhyTheyDidntLoadOrPlay() {
        let load = Problem.clipLoad(HermesError.unreachable(host: "studio-mac", reason: .offline), in: Self.gateway)
        #expect(load.headline == "Couldn't load this voice message")
        #expect(load.cause != nil)
        #expect(load.actions == [.tryAgain])

        #expect(Problem.clipPlay(AudioCoordinatorError.busy(.talk)).cause == "A call is using the audio.")
        #expect(Problem.clipPlay(NSError(domain: "com.apple.coreaudio.avfaudio", code: 1685348671)).cause
            == "The file is damaged, or in a format this device can't play.")
    }

    @Test func lostWordsAreKeptToTryAgain() {
        let problem = Problem.transcribeLost(reason: "The gateway didn't answer.")
        #expect(problem.headline == "Couldn't transcribe it")
        #expect(problem.cause == "The gateway didn't answer.")
        #expect(problem.actions == [.tryAgain])
    }

    // MARK: Settings and "Hey Hermes"

    @Test func settingsNotesSayWhatHappened() {
        #expect(Problem.settingOffline(gateway: "Studio Mac").message == "Can't reach Studio Mac. Nothing changed.")
        #expect(Problem.settingNoBotMode().fix == ["Set up Bot Mode for this gateway in Settings."])
        let refused = Problem.settingRefused(GatewayRPCError(code: 4002, message: "unknown voice"), in: Self.gateway)
        #expect(refused.cause == "unknown voice")
        #expect(Problem.settingRefused(nil).fix == ["Check that Bot Mode is connected and try again."])
    }

    @Test func onlyAMissingMethodBlamesTheVersion() {
        #expect(Problem.isMissingMethod(GatewayRPCError(code: -32601, message: "Method not found")))
        #expect(!Problem.isMissingMethod(GatewayRPCError(code: 4002, message: "nope")))
        #expect(!Problem.isMissingMethod(URLError(.timedOut)))
    }

    @Test func heyHermesSaysWhyItIsntListening() {
        #expect(Problem.wakeFailed(cause: "The microphone is off for Hermes.").actions == [.tryAgain])
        #expect(Problem.wakeBusy(.talk) == "Paused while a call uses the microphone")
    }

    @Test func heyHermesFailuresReachSetup() throws {
        func wake(_ edit: (inout VoiceFacts) -> Void) throws -> SetupStatus {
            var facts = VoiceFacts()
            facts.wantsWake = true
            edit(&facts)
            return try #require(VoiceSetupRules.statuses(facts, device: "iPhone").last)
        }
        let failed = try wake {
            $0.wake = WakeState(enabled: true)
            $0.wakeFailure = "The microphone is off for Hermes."
        }
        #expect(failed.state == .limited)
        #expect(failed.detail == "The microphone is off for Hermes.")

        // Turned off on the gateway, Turn On is the fix, whatever the last start said.
        let off = try wake {
            $0.wake = WakeState(enabled: false)
            $0.wakeFailure = "The microphone is off for Hermes."
        }
        #expect(off.fix?.title == "Turn On")

        // A read that failed for another reason says so, without blaming the version.
        let unread = try wake { $0.wakeReadFailure = "Bot Mode didn't answer in time." }
        #expect(unread.state == .unknown)
        #expect(unread.detail?.contains("Bot Mode didn't answer in time.") == true)
        #expect(unread.detail?.contains("newer Hermes Agent") == false)
        #expect(try wake { _ in }.detail?.contains("newer Hermes Agent") == true)
    }
}
