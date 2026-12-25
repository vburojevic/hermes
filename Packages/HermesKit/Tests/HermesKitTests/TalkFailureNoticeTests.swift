import Foundation
import Testing
@testable import HermesKit

/// The notice Talk shows when a live voice didn't start and Hermes Voice takes the call
/// (`docs/voice.md` §4.1a).
@Suite struct TalkFailureNoticeTests {
    @Test(arguments: [VoiceLiveEngine.grokLive, .elevenLabsLive, .geminiLive])
    func aMissingMicrophoneIsNamedAndOffersNoSetup(engine: VoiceLiveEngine) {
        let missing = AudioGraphError.inputUnavailable(
            InputDiagnostics(device: "Ada's AirPods", output: (0, 0), hardware: (48_000, 1), voiceProcessing: true))
        let fallback = Problem.liveFallback(missing, engine: engine)
        #expect(fallback.message == "The microphone isn't available. “Ada's AirPods” reports 0 Hz, 0 channels "
            + "(hardware: 48000 Hz, 1 channel). Using Hermes Voice instead.")
        #expect(fallback.action == nil)
    }

    @Test(arguments: [AudioGraphError.noInput, .inputChanging, .playerGone])
    func noAudioErrorBlamesTheService(error: AudioGraphError) {
        let fallback = Problem.liveFallback(error, engine: .grokLive)
        #expect(fallback.message == "\(Problem.voiceCause(error)) Using Hermes Voice instead.")
        #expect(!fallback.message.contains("Grok"))
        #expect(fallback.action == nil)
    }

    @Test func aRejectedKeyOffersToReplaceIt() {
        let named = Problem.liveFallback(
            VoiceLiveError.apiKeyRejected(message: "xAI rejected the key.", key: "VOICE_XAI_KEY"), engine: .grokLive)
        #expect(named.message == "xAI rejected the key. Using Hermes Voice for this call.")
        #expect(named.action == .replaceKey("VOICE_XAI_KEY"))

        let unnamed = Problem.liveFallback(
            VoiceLiveError.apiKeyRejected(message: "xAI rejected the key.", key: nil), engine: .grokLive)
        #expect(unnamed.action == .replaceKey(VoiceProviders.live(.grokLive).keys.first))
    }

    @Test func aMissingCredentialOffersSetup() {
        let fallback = Problem.liveFallback(BackendClient.Failure.http(503, "no Gemini API key"), engine: .geminiLive)
        #expect(fallback.message == "Live voice isn’t available: no Gemini API key. Using Hermes Voice instead.")
        #expect(fallback.action == .setUpLiveVoice)
    }

    @Test(arguments: [502, 400])
    func aRefusalKeepsHermessWords(status: Int) {
        let fallback = Problem.liveFallback(BackendClient.Failure.http(status, "Voice is off for this team."), engine: .grokLive)
        #expect(fallback.message == "Voice is off for this team. Using Hermes Voice instead.")
        #expect(fallback.action == .setUpLiveVoice)
    }

    @Test func aServiceThatDidntAnswerOrConnectOffersSetup() {
        let silent = Problem.liveFallback(VoiceLiveError.noAnswer(.grokLive), engine: .grokLive)
        #expect(silent.message == "Grok Voice didn't answer the call. Using Hermes Voice instead.")
        #expect(silent.action == .setUpLiveVoice)

        let wrongHost = Problem.liveFallback(VoiceLiveError.hostNotAllowed(.grokLive), engine: .grokLive)
        #expect(wrongHost.message == "Grok Voice answered with an address that isn't its service. Using Hermes Voice instead.")
        #expect(wrongHost.action == .setUpLiveVoice)

        let lost = Problem.liveFallback(URLError(.networkConnectionLost), engine: .grokLive)
        #expect(lost.message == "Grok Voice couldn’t connect. Using Hermes Voice instead.")
        #expect(lost.action == .setUpLiveVoice)
    }
}
