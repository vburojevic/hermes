import Foundation
import Testing
@testable import HermesKit

private func side(_ json: String) throws -> VoiceConfig.Side {
    VoiceConfig(json: try JSONValue.decode(Data(#"{"stt":{"mode":"relay"},"tts":\#(json)}"#.utf8))).tts
}

private let openAI = #"{"mode":"direct","wire":"openai-speech","provider":"openai","base_url":"https://api.openai.com/v1","api_key":"sk-test-1","model":"gpt-4o-mini-tts","voice":"nova","speed":1.25}"#
private let elevenLabs = #"{"mode":"direct","wire":"elevenlabs-tts","provider":"elevenlabs","base_url":"https://api.elevenlabs.io/v1","api_key":"xi-test-1","model":"eleven_flash_v2_5","voice":"voice-a"}"#
private let deepInfra = #"{"mode":"direct","wire":"openai-speech","provider":"deepinfra","base_url":"https://api.deepinfra.com/v1/openai","api_key":"di-test-1","model":"hexgrad/Kokoro-82M","voice":"af_bella"}"#
private let relay = #"{"mode":"relay","provider":"edge","reason":"provider edge has no client wire"}"#

@Suite("Voice previews")
struct VoicePreviewTests {
    private func route(
        _ voice: String, _ kind: VoicePreview.Kind, provider: String, saved: String?, direct: VoiceConfig.Side?
    ) -> VoicePreview.Route {
        VoicePreview.route(voice: voice, kind: kind, savedProvider: provider, savedVoice: saved, direct: direct, text: "Hi")
    }

    private func directRequest(_ route: VoicePreview.Route) -> VoicePreview.Request? {
        if case .direct(let request) = route { request } else { nil }
    }

    @Test func directProvidersPreviewAnyVoiceStraightFromTheProvider() throws {
        let request = try #require(directRequest(route("onyx", .replies, provider: "openai", saved: "nova", direct: try side(openAI))))
        #expect(request.url.absoluteString == "https://api.openai.com/v1/audio/speech")
        #expect(request.keyHeader == "Authorization")
        #expect(request.body["voice"]?.stringValue == "onyx")
        #expect(request.body["model"]?.stringValue == "gpt-4o-mini-tts")
        #expect(request.body["input"]?.stringValue == "Hi")
        #expect(request.body["speed"]?.doubleValue == 1.25)

        let eleven = try #require(directRequest(route("voice-b", .replies, provider: "elevenlabs", saved: "voice-a", direct: try side(elevenLabs))))
        #expect(eleven.url.absoluteString == "https://api.elevenlabs.io/v1/text-to-speech/voice-b")
        #expect(eleven.keyHeader == "xi-api-key")
        #expect(eleven.keyPrefix == "")
        #expect(eleven.body["model_id"]?.stringValue == "eleven_flash_v2_5")
        #expect(eleven.body["speed"] == nil)

        let deep = try #require(directRequest(route("am_adam", .replies, provider: "deepinfra", saved: nil, direct: try side(deepInfra))))
        #expect(deep.url.absoluteString == "https://api.deepinfra.com/v1/openai/audio/speech")
        #expect(deep.body["model"]?.stringValue == "hexgrad/Kokoro-82M")
    }

    @Test func theDefaultVoicePreviewsWithTheVoiceTheGatewayResolved() throws {
        let request = try #require(directRequest(route("", .replies, provider: "openai", saved: nil, direct: try side(openAI))))
        #expect(request.body["voice"]?.stringValue == "nova")
    }

    @Test func requestsCarryNoKeyUntilTheOneCall() throws {
        let request = try #require(directRequest(route("onyx", .replies, provider: "openai", saved: nil, direct: try side(openAI))))
        #expect(!String(describing: request).contains("sk-test"))
        let urlRequest = try request.urlRequest(key: "sk-test-1")
        #expect(urlRequest.httpMethod == "POST")
        #expect(urlRequest.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test-1")
        #expect(urlRequest.value(forHTTPHeaderField: "Content-Type") == "application/json")
        let body = try JSONValue.decode(try #require(urlRequest.httpBody))
        #expect(body["voice"]?.stringValue == "onyx")
        #expect(body["response_format"]?.stringValue == "wav")
    }

    @Test func speedIsHeldToWhatOpenAIAccepts() throws {
        let fast = try side(openAI.replacingOccurrences(of: #""speed":1.25"#, with: #""speed":9"#))
        #expect(directRequest(route("onyx", .replies, provider: "openai", saved: nil, direct: fast))?.body["speed"]?.doubleValue == 4)
        let normal = try side(openAI.replacingOccurrences(of: #""speed":1.25"#, with: #""speed":1"#))
        #expect(directRequest(route("onyx", .replies, provider: "openai", saved: nil, direct: normal))?.body["speed"] == nil)
    }

    @Test func relayProvidersPreviewTheSavedVoiceThroughTheGateway() throws {
        let relaySide = try side(relay)
        #expect(route("en-GB-RyanNeural", .replies, provider: "edge", saved: "en-GB-RyanNeural", direct: relaySide) == .gateway)
        #expect(route(" en-GB-RyanNeural ", .replies, provider: "edge", saved: "en-GB-RyanNeural", direct: nil) == .gateway)
        #expect(route("", .replies, provider: "edge", saved: nil, direct: nil) == .gateway)
        #expect(route("en-US-GuyNeural", .replies, provider: "edge", saved: "en-GB-RyanNeural", direct: relaySide)
            == .unavailable(.pickFirst))
    }

    @Test func aDirectSideForAnotherProviderIsNeverUsed() throws {
        // Voice-config read before the provider changed still describes OpenAI.
        let stale = try side(openAI)
        #expect(route("Jasper", .replies, provider: "kittentts", saved: "Jasper", direct: stale) == .gateway)
        #expect(route("Bella", .replies, provider: "kittentts", saved: "Jasper", direct: stale) == .unavailable(.pickFirst))
        #expect(route("cedar", .realtime, provider: "elevenlabs", saved: nil, direct: stale) == .unavailable(.realtimeNeedsOpenAI))
    }

    @Test func realtimeVoicesPreviewOnlyWhereOpenAISpeechHasThem() throws {
        let openAISide = try side(openAI)
        let marin = try #require(directRequest(route("marin", .realtime, provider: "openai", saved: "nova", direct: openAISide)))
        #expect(marin.body["voice"]?.stringValue == "marin")
        #expect(marin.body["model"]?.stringValue == VoicePreview.realtimePreviewModel)
        #expect(directRequest(route("cedar", .realtime, provider: "openai", saved: nil, direct: openAISide)) != nil)
        #expect(route("quartz", .realtime, provider: "openai", saved: nil, direct: openAISide) == .unavailable(.realtimeOnlyInTalk))
        #expect(route("marin", .realtime, provider: "deepinfra", saved: nil, direct: try side(deepInfra))
            == .unavailable(.realtimeNeedsOpenAI))
        #expect(route("marin", .realtime, provider: "elevenlabs", saved: nil, direct: try side(elevenLabs))
            == .unavailable(.realtimeNeedsOpenAI))
        #expect(route("marin", .realtime, provider: "edge", saved: nil, direct: nil) == .unavailable(.realtimeNeedsOpenAI))
    }

    @Test func providerErrorsKeepTheProvidersOwnWords() throws {
        #expect(VoicePreview.providerMessage(in: Data(#"{"error":{"message":"Invalid voice 'quartz'.\nMore"}}"#.utf8))
            == "Invalid voice 'quartz'.")
        #expect(VoicePreview.providerMessage(in: Data(#"{"detail":{"status":"voice_not_found","message":"Voice not found"}}"#.utf8))
            == "Voice not found")
        #expect(VoicePreview.providerMessage(in: Data(#"{"detail":"Unauthorized"}"#.utf8)) == "Unauthorized")
        #expect(VoicePreview.providerMessage(in: Data("<html>".utf8)) == nil)
        #expect(VoicePreview.providerMessage(in: Data(#"{"error":{"message":"  "}}"#.utf8)) == nil)
    }

    @Test func answersAreCheckedBeforeTheyPlay() throws {
        #expect(throws: VoicePreview.Failure.provider(status: 400, message: "Bad voice")) {
            try VoicePreview.audio(from: Data(#"{"error":{"message":"Bad voice"}}"#.utf8), status: 400, contentType: "application/json")
        }
        #expect(throws: VoicePreview.Failure.noAudio) {
            try VoicePreview.audio(from: Data(), status: 200, contentType: "audio/wav")
        }
        let audio = try VoicePreview.audio(from: Data("RIFF....WAVE".utf8), status: 200, contentType: nil)
        #expect(audio.fileExtension == "wav")
    }

    @Test func audioTypesPickTheFileExtension() {
        #expect(VoicePreview.fileExtension(contentType: "audio/wav", data: Data()) == "wav")
        #expect(VoicePreview.fileExtension(contentType: "audio/ogg; codecs=opus", data: Data()) == "ogg")
        #expect(VoicePreview.fileExtension(contentType: nil, data: Data("OggS".utf8)) == "ogg")
        #expect(VoicePreview.fileExtension(contentType: "audio/aac", data: Data()) == "m4a")
        #expect(VoicePreview.fileExtension(contentType: "audio/mpeg", data: Data([0xFF, 0xFB])) == "mp3")
        #expect(VoicePreview.fileExtension(contentType: nil, data: Data([0xFF, 0xFB])) == "mp3")
    }

    @Test func failuresSayWhatWentWrong() {
        let cause: (any Error) -> String = { _ in "The gateway didn't answer." }
        #expect(VoicePreview.failureText(VoicePreview.Failure.provider(status: 400, message: "Invalid voice"), provider: "OpenAI", cause: cause)
            == "Couldn't play the preview. OpenAI said: Invalid voice")
        #expect(VoicePreview.failureText(VoicePreview.Failure.provider(status: 401, message: nil), provider: "OpenAI", cause: cause)
            == "Couldn't play the preview. OpenAI didn't accept the gateway's key.")
        #expect(VoicePreview.failureText(VoicePreview.Failure.provider(status: 503, message: nil), provider: "OpenAI", cause: cause)
            .hasSuffix("(503)."))
        #expect(VoicePreview.failureText(VoicePreview.Failure.noAudio, provider: "ElevenLabs", cause: cause)
            == "Couldn't play the preview. ElevenLabs sent no audio.")
        #expect(VoicePreview.failureText(URLError(.timedOut), provider: "OpenAI", cause: cause)
            == "Couldn't play the preview. The gateway didn't answer.")
    }
}

@Suite("Voice profile")
struct VoiceProfileTests {
    private func json(_ text: String) throws -> JSONValue { try JSONValue.decode(Data(text.utf8)) }

    @Test func everyProviderWithAVoiceHasItsKey() {
        #expect(VoiceProfile.voiceKey(for: "openai") == "voice")
        #expect(VoiceProfile.voiceKey(for: "edge") == "voice")
        #expect(VoiceProfile.voiceKey(for: "kittentts") == "voice")
        #expect(VoiceProfile.voiceKey(for: "piper") == "voice")
        #expect(VoiceProfile.voiceKey(for: "elevenlabs") == "voice_id")
        #expect(VoiceProfile.voiceKey(for: "xai") == "voice_id")
        #expect(VoiceProfile.voiceKey(for: "minimax") == "voice_id")
        #expect(VoiceProfile.voiceKey(for: "mistral") == "voice_id")
        #expect(VoiceProfile.voiceKey(for: "neutts") == nil)
    }

    @Test func theSavedVoiceAndProviderAreRead() throws {
        let config = try json(#"{"tts":{"provider":" OpenAI ","openai":{"voice":"onyx"},"kittentts":{"voice":"Bella"},"elevenlabs":{"voice_id":"v1"},"edge":{"voice":" "}},"voice":{"gpt_live":{"voice":"cedar"}}}"#)
        let tts = config["tts"]
        #expect(VoiceProfile.provider(in: tts) == "openai")
        #expect(VoiceProfile.voice(in: tts, provider: "openai") == "onyx")
        #expect(VoiceProfile.voice(in: tts, provider: "kittentts") == "Bella")
        #expect(VoiceProfile.voice(in: tts, provider: "elevenlabs") == "v1")
        #expect(VoiceProfile.voice(in: tts, provider: "edge") == nil)
        #expect(VoiceProfile.realtimeVoice(in: config) == "cedar")
        #expect(VoiceProfile.provider(in: nil) == "edge")
        #expect(VoiceProfile.realtimeVoice(in: try json("{}")) == "marin")
    }

    @Test func speedIsReadTheWayEachProviderReadsIt() throws {
        let tts = try json(#"{"speed":1.5,"openai":{"speed":0.75},"minimax":{},"kittentts":{"speed":1.25}}"#)
        #expect(VoiceProfile.speed(in: tts, provider: "openai") == 0.75)
        #expect(VoiceProfile.speed(in: tts, provider: "edge") == 1.5)
        #expect(VoiceProfile.speed(in: tts, provider: "minimax") == 1)
        #expect(VoiceProfile.speed(in: tts, provider: "kittentts") == 1.25)
        #expect(VoiceProfile.speed(in: tts, provider: "elevenlabs") == 1.5)
        #expect(VoiceProfile.speed(in: nil, provider: "openai") == 1)
    }

    @Test func picksWriteTheKeysHermesReads() throws {
        #expect(VoiceProfile.realtimeVoicePartial("cedar") == (try json(#"{"voice":{"gpt_live":{"voice":"cedar"}}}"#)))
        #expect(VoiceProfile.providerPartial("kittentts") == (try json(#"{"tts":{"provider":"kittentts"}}"#)))
        #expect(VoiceProfile.voicePartial("Bella", provider: "kittentts") == (try json(#"{"tts":{"kittentts":{"voice":"Bella"}}}"#)))
        #expect(VoiceProfile.voicePartial("v2", provider: "elevenlabs") == (try json(#"{"tts":{"elevenlabs":{"voice_id":"v2"}}}"#)))
        #expect(VoiceProfile.voicePartial("x", provider: "neutts") == nil)
    }

    @Test func anEmptyVoiceSavesTheProvidersDefaultNeverAnEmptyName() throws {
        // Hermes reads `.get("voice", DEFAULT)`: a saved "" would be spoken with as a voice.
        #expect(VoiceProfile.voicePartial("", provider: "edge") == (try json(#"{"tts":{"edge":{"voice":"en-US-AriaNeural"}}}"#)))
        #expect(VoiceProfile.voicePartial("  ", provider: "elevenlabs")
            == (try json(#"{"tts":{"elevenlabs":{"voice_id":"pNInz6obpgDQGcFmaJgB"}}}"#)))
        #expect(VoiceProfile.voicePartial(" en-GB-SoniaNeural ", provider: "edge")
            == (try json(#"{"tts":{"edge":{"voice":"en-GB-SoniaNeural"}}}"#)))
        for provider in ["edge", "openai", "elevenlabs", "gemini", "xai", "minimax", "mistral", "deepinfra", "kittentts", "piper"] {
            let saved = try #require(VoiceProfile.savedVoice("", provider: provider))
            #expect(!saved.isEmpty, "\(provider)")
        }
        #expect(VoiceProfile.savedVoice("", provider: "neutts") == nil)
    }

    @Test func aPickedSpeedWinsOverAProvidersOwn() throws {
        let partial = VoiceProfile.speedPartial(1.25, provider: "openai")
        #expect(partial == (try json(#"{"tts":{"speed":1.25,"openai":{"speed":1.25}}}"#)))
        #expect(VoiceProfile.speedPartial(1.25, provider: "elevenlabs") == (try json(#"{"tts":{"speed":1.25}}"#)))
        // What the gateway reads after merging the pick over a speed `hermes setup` left behind.
        let merged = try json(#"{"speed":1.25,"openai":{"speed":1.25,"voice":"nova"}}"#)
        #expect(VoiceProfile.speed(in: merged, provider: "openai") == 1.25)
    }
}
