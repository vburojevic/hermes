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
        _ voice: String, provider: String, saved: String?, direct: VoiceConfig.Side?
    ) -> VoicePreview.Route {
        VoicePreview.route(voice: voice, savedProvider: provider, savedVoice: saved, direct: direct, text: "Hi")
    }

    private func directRequest(_ route: VoicePreview.Route) -> VoicePreview.Request? {
        if case .direct(let request) = route { request } else { nil }
    }

    @Test func directProvidersPreviewAnyVoiceStraightFromTheProvider() throws {
        let request = try #require(directRequest(route("onyx", provider: "openai", saved: "nova", direct: try side(openAI))))
        #expect(request.url.absoluteString == "https://api.openai.com/v1/audio/speech")
        #expect(request.keyHeader == "Authorization")
        #expect(request.body["voice"]?.stringValue == "onyx")
        #expect(request.body["model"]?.stringValue == "gpt-4o-mini-tts")
        #expect(request.body["input"]?.stringValue == "Hi")
        #expect(request.body["speed"]?.doubleValue == 1.25)

        let eleven = try #require(directRequest(route("voice-b", provider: "elevenlabs", saved: "voice-a", direct: try side(elevenLabs))))
        #expect(eleven.url.absoluteString == "https://api.elevenlabs.io/v1/text-to-speech/voice-b")
        #expect(eleven.keyHeader == "xi-api-key")
        #expect(eleven.keyPrefix == "")
        #expect(eleven.body["model_id"]?.stringValue == "eleven_flash_v2_5")
        #expect(eleven.body["speed"] == nil)

        let deep = try #require(directRequest(route("am_adam", provider: "deepinfra", saved: nil, direct: try side(deepInfra))))
        #expect(deep.url.absoluteString == "https://api.deepinfra.com/v1/openai/audio/speech")
        #expect(deep.body["model"]?.stringValue == "hexgrad/Kokoro-82M")
    }

    @Test func theDefaultVoicePreviewsWithTheVoiceTheGatewayResolved() throws {
        let request = try #require(directRequest(route("", provider: "openai", saved: nil, direct: try side(openAI))))
        #expect(request.body["voice"]?.stringValue == "nova")
    }

    @Test func requestsCarryNoKeyUntilTheOneCall() throws {
        let request = try #require(directRequest(route("onyx", provider: "openai", saved: nil, direct: try side(openAI))))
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
        #expect(directRequest(route("onyx", provider: "openai", saved: nil, direct: fast))?.body["speed"]?.doubleValue == 4)
        let normal = try side(openAI.replacingOccurrences(of: #""speed":1.25"#, with: #""speed":1"#))
        #expect(directRequest(route("onyx", provider: "openai", saved: nil, direct: normal))?.body["speed"] == nil)
    }

    @Test func relayProvidersPreviewTheSavedVoiceThroughTheGateway() throws {
        let relaySide = try side(relay)
        #expect(route("en-GB-RyanNeural", provider: "edge", saved: "en-GB-RyanNeural", direct: relaySide) == .gateway)
        #expect(route(" en-GB-RyanNeural ", provider: "edge", saved: "en-GB-RyanNeural", direct: nil) == .gateway)
        #expect(route("", provider: "edge", saved: nil, direct: nil) == .gateway)
        #expect(route("en-US-GuyNeural", provider: "edge", saved: "en-GB-RyanNeural", direct: relaySide)
            == .pickFirst)
    }

    @Test func aDirectSideForAnotherProviderIsNeverUsed() throws {
        // Voice-config read before the provider changed still describes OpenAI.
        let stale = try side(openAI)
        #expect(route("Jasper", provider: "kittentts", saved: "Jasper", direct: stale) == .gateway)
        #expect(route("Bella", provider: "kittentts", saved: "Jasper", direct: stale) == .pickFirst)
    }

    @Test func providerErrorsKeepTheProvidersOwnWords() throws {
        #expect(VoicePreview.providerMessage(in: Data(#"{"error":{"message":"Invalid voice 'quartz'.\nMore"}}"#.utf8))
            == "Invalid voice 'quartz'.")
        #expect(VoicePreview.providerMessage(in: Data(#"{"detail":{"status":"voice_not_found","message":"Voice not found"}}"#.utf8))
            == "Voice not found")
        #expect(VoicePreview.providerMessage(in: Data(#"{"detail":"Unauthorized"}"#.utf8)) == "Unauthorized")
        #expect(VoicePreview.providerMessage(in: Data("<html>".utf8)) == nil)
        #expect(VoicePreview.providerMessage(in: Data(#"{"error":{"message":"  "}}"#.utf8)) == nil)
        #expect(VoicePreview.providerMessage(in: Data(#"{"error":{"message":"  \n Bad voice"}}"#.utf8)) == "Bad voice")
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
        #expect(VoicePreview.failureText(VoicePreview.Failure.refused(message: "Voice not found"), provider: "ElevenLabs", cause: cause)
            == "Couldn't play the preview. ElevenLabs said: Voice not found")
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

// MARK: - Live Voice

private let whisper = #"{"mode":"direct","wire":"openai-multipart","provider":"openai","base_url":"https://api.openai.com/v1","api_key":"sk-test-2","model":"whisper-1"}"#
private let elevenVoice = "nPczCjzI2devNBz1zQrb"

@Suite("Live Voice preview routes")
struct LiveVoicePreviewRouteTests {
    private func route(
        _ voice: String, _ engine: VoiceLiveEngine, _ credential: VoicePreview.Credential? = .apiKey,
        chosen: String? = nil, sides: [VoiceConfig.Side] = [], allowLocalHosts: Bool = false
    ) -> VoicePreview.LiveRoute {
        VoicePreview.liveRoute(
            voice: voice, engine: engine, credential: credential, chosenVoice: chosen, sides: sides,
            allowLocalHosts: allowLocalHosts, text: "Hi")
    }

    private func request(_ route: VoicePreview.LiveRoute) -> VoicePreview.Request? {
        if case .direct(let request) = route { request } else { nil }
    }

    @Test(arguments: ["marin", "cedar"]) func speechTwinsPreviewWithAnyOpenAIKey(_ voice: String) throws {
        // Replies are spoken by OpenAI: its key, without the speed replies are read at.
        let replies = try #require(request(route(voice, .gptLive, sides: [try side(openAI)])))
        #expect(replies.body["voice"]?.stringValue == voice)
        #expect(replies.body["model"]?.stringValue == "gpt-4o-mini-tts")
        #expect(replies.body["speed"] == nil)
        // Replies are spoken by someone else, and the OpenAI key is the one that writes speech down.
        let transcription = try #require(request(route(voice, .gptLive, sides: [try side(elevenLabs), try side(whisper)])))
        #expect(transcription.url.absoluteString == "https://api.openai.com/v1/audio/speech")
        #expect(transcription.body["model"]?.stringValue == "gpt-4o-mini-tts")
        // The key alone is enough: GPT-Live itself doesn't have to be set up.
        #expect(request(route(voice, .gptLive, nil, sides: [try side(openAI)])) != nil)
    }

    @Test func aTranscriptionServerOfYourOwnIsNeverAskedToSpeak() throws {
        let own = try side(whisper.replacingOccurrences(of: "https://api.openai.com/v1", with: "https://whisper.example.com/v1"))
        #expect(route("marin", .gptLive, chosen: "marin", sides: [own]) == .sample)
        #expect(route("marin", .gptLive, chosen: "marin", sides: [try side(deepInfra)]) == .sample)
    }

    @Test(arguments: ["http://127.0.0.1:8000/v1", "http://localhost:8000/v1", "https://speech.example.com/v1"])
    func aServerOfYourOwnIsNeverTakenForOpenAI(_ address: String) throws {
        for json in [openAI, whisper] {
            let own = try side(json.replacingOccurrences(of: "https://api.openai.com/v1", with: address))
            #expect(own.baseURL?.absoluteString == address)
            #expect(route("marin", .gptLive, chosen: "marin", sides: [own]) == .sample)
            #expect(route("marin", .gptLive, chosen: "cedar", sides: [own]) == .chooseFirst)
        }
    }

    @Test func onlyTheMockOnThisMachineSpeaksForOpenAI() throws {
        for json in [openAI, whisper] {
            let mock = try side(json.replacingOccurrences(of: "https://api.openai.com/v1", with: "http://127.0.0.1:19119/openai/v1"))
            #expect(request(route("marin", .gptLive, sides: [mock], allowLocalHosts: true)) != nil)
            let other = try side(json.replacingOccurrences(of: "https://api.openai.com/v1", with: "https://speech.example.com/v1"))
            #expect(route("marin", .gptLive, chosen: "marin", sides: [other], allowLocalHosts: true) == .sample)
        }
    }

    @Test func gptLiveSpeaksOnlyTheChosenVoice() throws {
        #expect(route("quartz", .gptLive, chosen: "quartz", sides: [try side(openAI)]) == .sample)
        #expect(route("quartz", .gptLive, chosen: "cedar", sides: [try side(openAI)]) == .chooseFirst)
        #expect(route("sol", .gptLive, .signIn, chosen: "sol") == .sample)
        #expect(route("breeze", .gptLive, .signIn, chosen: "sol") == .chooseFirst)
        #expect(route("breeze", .gptLive, .nous, chosen: nil) == .chooseFirst)
    }

    @Test func everyGrokAndGeminiVoicePlaysWithoutBeingChosen() {
        for engine in [VoiceLiveEngine.grokLive, .geminiLive] {
            #expect(!engine.voices.isEmpty)
            for voice in engine.voices { #expect(route(voice, engine, chosen: engine.defaultVoice) == .sample) }
        }
    }

    @Test func elevenLabsVoicesPlayFromTheSpeechEndpointWhenTheGatewayHasAKey() throws {
        let direct = try #require(request(route(elevenVoice, .elevenLabsLive, sides: [try side(elevenLabs)])))
        #expect(direct.url.absoluteString == "https://api.elevenlabs.io/v1/text-to-speech/\(elevenVoice)")
        #expect(route(elevenVoice, .elevenLabsLive, sides: [try side(openAI)]) == .sample)
        // "brian" is a name only the live engine knows.
        #expect(route("brian", .elevenLabsLive, sides: [try side(elevenLabs)]) == .sample)
    }

    @Test func aRequestFindsTheKeyOfItsOwnProvider() throws {
        let sides = [try side(elevenLabs), try side(whisper)]
        let marin = try #require(request(route("marin", .gptLive, sides: sides)))
        #expect(marin.side(in: sides)?.provider == "openai")
        let eleven = try #require(request(route(elevenVoice, .elevenLabsLive, sides: sides)))
        #expect(eleven.side(in: sides)?.provider == "elevenlabs")
        // The gateway's settings changed to another provider: its key isn't this request's.
        #expect(marin.side(in: [try side(deepInfra), try side(elevenLabs)]) == nil)
        #expect(eleven.side(in: [try side(openAI)]) == nil)
    }

    @Test(arguments: VoiceLiveEngine.allCases) func anEngineWithoutAKeyAsksForSetup(_ engine: VoiceLiveEngine) throws {
        #expect(route(engine.defaultVoice, engine, nil, chosen: engine.defaultVoice, sides: [try side(relay)]) == .setUpFirst)
    }
}

@Suite("Voice preview clips")
struct VoicePreviewClipTests {
    private func clip(_ bytes: Int) -> VoicePreview.Clip { .init(data: Data(count: bytes), fileExtension: "wav") }
    private func key(_ voice: String, _ credential: VoicePreview.Credential = .apiKey) -> VoicePreview.ClipKey {
        .init(engine: .gptLive, voice: voice, credential: credential)
    }

    @Test func aClipIsFoundByEngineVoiceAndCredential() {
        var cache = VoicePreview.ClipCache()
        cache.store(clip(10), for: key("cedar"))
        #expect(cache.clip(for: key("cedar")) == clip(10))
        #expect(cache.clip(for: key("cedar", .signIn)) == nil)
        #expect(cache.clip(for: key("marin")) == nil)
        #expect(cache.clip(for: .init(engine: .grokLive, voice: "cedar", credential: .apiKey)) == nil)
    }

    @Test func aRepliesClipBelongsToItsSpeed() {
        var cache = VoicePreview.ClipCache()
        cache.store(clip(10), for: .init(provider: "openai", voice: "nova", credential: .speechKey, speed: 1))
        #expect(cache.clip(for: .init(provider: "openai", voice: "nova", credential: .speechKey, speed: 1)) != nil)
        #expect(cache.clip(for: .init(provider: "openai", voice: "nova", credential: .speechKey, speed: 1.5)) == nil)
    }

    @Test func theClipHeardLongestAgoGoesFirst() {
        var cache = VoicePreview.ClipCache(byteLimit: 100)
        cache.store(clip(40), for: key("a"))
        cache.store(clip(40), for: key("b"))
        _ = cache.clip(for: key("a"))
        cache.store(clip(40), for: key("c"))
        #expect(cache.clip(for: key("b")) == nil)
        #expect(cache.clip(for: key("a")) != nil)
        #expect(cache.clip(for: key("c")) != nil)
        #expect(cache.byteCount == 80)
        cache.store(clip(200), for: key("huge"))
        #expect(cache.clip(for: key("huge")) == nil)
        #expect(cache.byteCount == 80)
    }
}

/// 16-bit PCM of a steady tone, loud enough to be a voice.
private func tone(_ seconds: Double, rate: Int) -> Data {
    var data = Data()
    for index in 0..<Int(seconds * Double(rate)) {
        withUnsafeBytes(of: Int16(sin(Double(index) * 0.05) * 8000).littleEndian) { data.append(contentsOf: $0) }
    }
    return data
}

private func silence(_ seconds: Double, rate: Int) -> Data { Data(count: Int(seconds * Double(rate)) * 2) }

@Suite("Hearing a sentence out")
struct SentenceMeterTests {
    @Test func theSentenceEndsAfterItsSilenceAndLeavesOutTheWait() throws {
        var recording = VoicePreview.SentenceRecording(sampleRate: 16_000)
        #expect(recording.append(silence(2, rate: 16_000)) == .waiting)
        #expect(recording.append(tone(1, rate: 16_000)) == .speaking)
        // A comma isn't the end.
        #expect(recording.append(silence(0.4, rate: 16_000)) == .speaking)
        #expect(recording.append(tone(0.5, rate: 16_000)) == .speaking)
        #expect(recording.append(silence(3, rate: 16_000)) == .finished)
        let clip = try recording.clip()
        #expect(clip.fileExtension == "wav")
        let seconds = Double(clip.data.count) / 32_000
        #expect(seconds > 2.7 && seconds < 3)
    }

    @Test func aVoiceThatNeverStartsGivesUp() {
        var recording = VoicePreview.SentenceRecording(sampleRate: 16_000)
        #expect(recording.append(silence(11, rate: 16_000)) == .silent)
        #expect(throws: VoicePreview.Failure.noAudio) { try recording.clip() }
    }

    @Test func aVoiceThatNeverStopsIsCutOff() {
        var recording = VoicePreview.SentenceRecording(sampleRate: 16_000)
        #expect(recording.append(tone(20, rate: 16_000)) == .finished)
    }
}

@Suite("Changes while a clip is made")
struct VoiceChangesTests {
    @Test func aClipIsKeptWhenNothingChanged() {
        var changes = VoicePreview.VoiceChanges()
        #expect(changes.holds(since: changes.stamp))
        changes.begin()
        changes.end()
        #expect(changes.holds(since: changes.stamp))
    }

    @Test func aClipMadeWhileAChangeWasSavedIsNotKept() {
        var changes = VoicePreview.VoiceChanges()
        changes.begin()
        #expect(changes.isSaving)
        let during = changes.stamp
        #expect(during == nil)
        changes.end()
        #expect(!changes.isSaving)
        #expect(!changes.holds(since: during))
    }

    @Test func aChangeDuringTheClipDropsItEvenOnceSaved() {
        var changes = VoicePreview.VoiceChanges()
        let before = changes.stamp
        changes.begin()
        #expect(!changes.holds(since: before))
        changes.end()
        #expect(!changes.holds(since: before))
    }

    @Test func twoChangesAreSavedWhenBothAre() {
        var changes = VoicePreview.VoiceChanges()
        changes.begin()
        changes.begin()
        changes.end()
        #expect(changes.isSaving)
        changes.end()
        #expect(!changes.isSaving)
        changes.end()
        #expect(!changes.isSaving && changes.stamp != nil)
    }
}

/// A vendor that answers what it's sent, and remembers it.
private actor ScriptedSocket: VoiceSampleSocket {
    private(set) var sent: [JSONValue] = []
    private(set) var hangUps = 0
    private let answers: @Sendable (JSONValue) -> [VendorWebSocket.Event]
    private let stream: AsyncStream<VendorWebSocket.Event>
    private let feed: AsyncStream<VendorWebSocket.Event>.Continuation

    init(_ answers: @escaping @Sendable (JSONValue) -> [VendorWebSocket.Event]) {
        self.answers = answers
        (stream, feed) = AsyncStream.makeStream()
    }

    func connect() async throws {}
    func send(_ frame: JSONValue) async throws {
        sent.append(frame)
        for event in answers(frame) { feed.yield(event) }
    }
    nonisolated func events() -> AsyncStream<VendorWebSocket.Event> { stream }
    func hangUp() async {
        hangUps += 1
        feed.finish()
    }
}

private actor Ledger {
    private(set) var requests: [VoiceLiveRequest] = []
    private(set) var releases: [String] = []
    /// What ended a session, in order.
    private(set) var ending: [String] = []
    func close() { ending.append("close") }
    func note(_ request: VoiceLiveRequest) { requests.append(request) }
    func release(_ id: String) {
        releases.append(id)
        ending.append("release")
    }
}

@Suite("Live samples")
struct LiveVoicePreviewEngineTests {
    private func json(_ text: String) -> JSONValue { (try? JSONValue.decode(Data(text.utf8))) ?? .null }

    private func answer(_ engine: VoiceLiveEngine) -> VoiceLiveAnswer {
        .socket(VoiceLiveSocketAnswer(
            engine: engine, token: VoiceLiveToken("secret"), url: URL(string: "wss://api.x.ai/v1/realtime")!, model: "a-model",
            voice: "saved", expiresAt: nil,
            sessionUpdate: engine == .geminiLive ? nil
                : json(#"{"type":"session.update","session":{"voice":"saved","instructions":"Be kind","audio":{"output":{"voice":"saved","format":{"type":"audio/pcm","rate":24000}}}}}"#),
            resumed: false, authFallback: nil, greeting: ""))
    }

    private func engine(
        _ socket: ScriptedSocket, _ answer: VoiceLiveAnswer, ledger: Ledger = Ledger(), timeout: Duration = .seconds(5)
    ) -> LiveVoicePreviewEngine {
        LiveVoicePreviewEngine(
            timeout: timeout,
            openSession: { await ledger.note($0); return answer },
            release: { await ledger.release($0) },
            openSocket: { _ in socket })
    }

    /// Grok Voice and ElevenLabs share their events.
    private static func realtimeAnswers(_ frame: JSONValue) -> [VendorWebSocket.Event] {
        func message(_ fields: [String: JSONValue]) -> VendorWebSocket.Event { .message(.object(fields)) }
        switch frame["type"]?.stringValue {
        case "session.update": return [message(["type": "session.updated"])]
        case "conversation.item.create", "response.create":
            return [
                message(["type": "response.output_audio.delta", "item_id": "i", "delta": .string(tone(0.5, rate: 24_000).base64EncodedString())]),
                message(["type": "response.output_audio.done", "item_id": "i"]),
            ]
        default: return []
        }
    }

    @Test(arguments: [VoiceLiveEngine.grokLive, .elevenLabsLive])
    func aSocketEngineSaysOneSentenceInThePreviewedVoiceAndHangsUp(_ engine: VoiceLiveEngine) async throws {
        let socket = ScriptedSocket(Self.realtimeAnswers)
        let clip = try await self.engine(socket, answer(engine)).sample(engine: engine, voice: "eve", text: "Hello there")
        #expect(clip.fileExtension == "wav")
        #expect(clip.data.count > 24_000)
        let sent = await socket.sent
        let first = try #require(sent.first)
        let voice = engine == .grokLive ? first["session"]?["voice"] : first["session"]?["audio"]?["output"]?["voice"]
        #expect(voice?.stringValue == "eve")
        #expect(first["session"]?["instructions"]?.stringValue == "Be kind")
        #expect(sent.dropFirst().map(String.init(describing:)).joined().contains("Hello there"))
        #expect(await socket.hangUps == 1)
    }

    @Test func geminiIsAskedForThePreviewedVoice() async throws {
        let audio = tone(0.5, rate: 24_000).base64EncodedString()
        let socket = ScriptedSocket { frame in
            if frame["setup"] != nil { return [.message(.object(["setupComplete": .object([:])]))] }
            guard frame["clientContent"] != nil else { return [] }
            let part = JSONValue.object(["inlineData": .object(["mimeType": "audio/pcm;rate=24000", "data": .string(audio)])])
            return [
                .message(.object(["serverContent": .object(["modelTurn": .object(["parts": .array([part])])])])),
                .message(.object(["serverContent": .object(["turnComplete": .bool(true)])])),
            ]
        }
        let ledger = Ledger()
        let clip = try await engine(socket, answer(.geminiLive), ledger: ledger).sample(engine: .geminiLive, voice: "Puck", text: "Hello there")
        #expect(clip.data.count > 24_000)
        #expect(await ledger.requests.map(\.voice) == ["Puck"])
        let sent = await socket.sent
        #expect(String(describing: sent[0]).contains("Puck"))
        #expect(String(describing: sent[1]).contains("Hello there"))
        #expect(await socket.hangUps == 1)
    }

    @Test(arguments: [VoiceLiveEngine.grokLive, .elevenLabsLive])
    func aRefusalKeepsTheProvidersOwnWords(_ engine: VoiceLiveEngine) async {
        let refused = ScriptedSocket { _ in
            [.message(.object(["type": "error", "error": .object(["code": "bad_voice", "message": "Voice not found\nMore"])]))]
        }
        await #expect(throws: VoicePreview.Failure.refused(message: "Voice not found")) {
            try await self.engine(refused, answer(engine)).sample(engine: engine, voice: "eve", text: "Hi")
        }
        #expect(await refused.hangUps == 1)
    }

    @Test func aRefusalASilentVendorAndAClosedSocketAllHangUp() async {
        let refused = ScriptedSocket { _ in [.message(.object(["type": "error", "error": .object(["code": "bad_voice"])]))] }
        await #expect(throws: VoicePreview.Failure.noAudio) {
            try await engine(refused, answer(.grokLive)).sample(engine: .grokLive, voice: "eve", text: "Hi")
        }
        #expect(await refused.hangUps == 1)

        let silent = ScriptedSocket { _ in [] }
        await #expect(throws: VoicePreview.Failure.noAudio) {
            try await engine(silent, answer(.grokLive), timeout: .milliseconds(50)).sample(engine: .grokLive, voice: "eve", text: "Hi")
        }
        #expect(await silent.hangUps == 1)

        let closed = ScriptedSocket { _ in [.closed(code: 1008, reason: nil)] }
        await #expect(throws: VoiceLiveError.self) {
            try await engine(closed, answer(.grokLive)).sample(engine: .grokLive, voice: "eve", text: "Hi")
        }
        #expect(await closed.hangUps == 1)
    }

    @Test func stoppingAPreviewHangsUp() async {
        let socket = ScriptedSocket { _ in [] }
        let preview = Task { try await engine(socket, answer(.grokLive)).sample(engine: .grokLive, voice: "eve", text: "Hi") }
        while await socket.sent.isEmpty { await Task.yield() }
        preview.cancel()
        await #expect(throws: (any Error).self) { try await preview.value }
        #expect(await socket.hangUps == 1)
    }

    // MARK: GPT-Live

    private func webRTC(releaseID: String?) -> VoiceLiveAnswer {
        .webRTC(VoiceLiveWebRTCAnswer(
            sessionID: "s", sdp: "answer", wire: .live, releaseID: releaseID, authFallback: nil, greeting: ""))
    }

    /// Shut until the test opens it.
    private actor Gate {
        private var isOpen = false
        func open() { isOpen = true }
        /// Whether it opened, or false when the wait was cancelled first.
        func pass() async -> Bool {
            while !isOpen {
                do { try await Task.sleep(for: .milliseconds(5)) } catch { return false }
            }
            return true
        }
    }

    /// A gateway that holds every release until the test opens the gate.
    private func slowRelease(
        _ releaseID: String, ledger: Ledger, releaseLimit: Duration = .seconds(25), sessionWait: Duration = .seconds(5)
    ) -> (engine: LiveVoicePreviewEngine, gate: Gate) {
        let gate = Gate()
        let answer = webRTC(releaseID: releaseID)
        let engine = LiveVoicePreviewEngine(
            releaseLimit: releaseLimit, sessionWait: sessionWait,
            openSession: { await ledger.note($0); return answer },
            release: { id in
                if await gate.pass() { await ledger.release(id) }
            },
            openSocket: { _ in throw VoiceLiveError.noAnswer(.gptLive) })
        return (engine, gate)
    }

    @Test func aGPTLiveSessionClosesAndIsGivenBackWhenTheSentenceIsOver() async throws {
        let ledger = Ledger()
        let engine = engine(ScriptedSocket { _ in [] }, webRTC(releaseID: "r-1"), ledger: ledger)
        let sdp = try await engine.withGPTLiveSession(sdp: "offer", hangUp: { await ledger.close() }) { answer in
            #expect(await ledger.ending.isEmpty)
            return answer.sdp
        }
        #expect(sdp == "answer")
        try await engine.sessions.settle(within: .seconds(5))
        #expect(await ledger.releases == ["r-1"])
        #expect(await ledger.ending == ["close", "release"])
    }

    @Test func aGPTLiveSessionIsGivenBackWhenThePreviewFails() async throws {
        let ledger = Ledger()
        let engine = engine(ScriptedSocket { _ in [] }, webRTC(releaseID: "r-2"), ledger: ledger)
        await #expect(throws: VoicePreview.Failure.noAudio) {
            try await engine.withGPTLiveSession(sdp: "offer", hangUp: { await ledger.close() }) { _ in
                throw VoicePreview.Failure.noAudio
            }
        }
        try await engine.sessions.settle(within: .seconds(5))
        #expect(await ledger.ending == ["close", "release"])
    }

    @Test func aPreviewStoppedWhileTheGatewayAnswersStillGivesTheSessionBack() async throws {
        let ledger = Ledger()
        let (opened, open) = AsyncStream<Void>.makeStream()
        let answer = webRTC(releaseID: "r-3")
        let engine = LiveVoicePreviewEngine(
            openSession: { request in
                await ledger.note(request)
                for await _ in opened { break }
                return answer
            },
            release: { await ledger.release($0) },
            openSocket: { _ in throw VoiceLiveError.noAnswer(.gptLive) })
        let preview = Task {
            try await engine.withGPTLiveSession(sdp: "offer", hangUp: { await ledger.close() }) { _ in
                Issue.record("The preview was stopped")
            }
        }
        while await ledger.requests.isEmpty { await Task.yield() }
        preview.cancel()
        open.yield()
        await #expect(throws: CancellationError.self) { try await preview.value }
        try await engine.sessions.settle(within: .seconds(5))
        #expect(await ledger.releases == ["r-3"])
        #expect(await ledger.ending == ["close", "release"])
    }

    @Test func aSlowReleaseHoldsUpNeitherTheClipNorTheHangUp() async throws {
        let ledger = Ledger()
        let (engine, gate) = slowRelease("r-4", ledger: ledger)
        let clip = try await engine.withGPTLiveSession(sdp: "offer", hangUp: { await ledger.close() }) { _ in "clip" }
        // The gateway hasn't answered yet, and the clip can already play.
        #expect(clip == "clip")
        #expect(await ledger.ending == ["close"])
        await gate.open()
        try await engine.sessions.settle(within: .seconds(5))
        #expect(await ledger.ending == ["close", "release"])
    }

    @Test func aStoppedPreviewIsSilentBeforeASlowRelease() async throws {
        let ledger = Ledger()
        let (engine, gate) = slowRelease("r-5", ledger: ledger)
        let (speaking, speaks) = AsyncStream<Void>.makeStream()
        let preview = Task {
            try await engine.withGPTLiveSession(sdp: "offer", hangUp: { await ledger.close() }) { _ in
                speaks.yield()
                try await Task.sleep(for: .seconds(60))
            }
        }
        for await _ in speaking { break }
        preview.cancel()
        await #expect(throws: CancellationError.self) { try await preview.value }
        #expect(await ledger.ending == ["close"])
        await gate.open()
        try await engine.sessions.settle(within: .seconds(5))
        #expect(await ledger.ending == ["close", "release"])
    }

    @Test func theNextSampleWaitsForTheLastSessionToBeOver() async throws {
        let ledger = Ledger()
        let (engine, gate) = slowRelease("r-6", ledger: ledger, sessionWait: .seconds(30))
        try await engine.withGPTLiveSession(sdp: "first", hangUp: {}) { _ in }
        let next = Task { try await engine.withGPTLiveSession(sdp: "second", hangUp: {}) { _ in await ledger.ending } }
        try await Task.sleep(for: .milliseconds(100))
        #expect(await ledger.requests.count == 1)
        await gate.open()
        // The first session was given back before the second one opened.
        #expect(try await next.value == ["release"])
        #expect(await ledger.requests.count == 2)
    }

    @Test func theNextSampleWaitsOnlySoLong() async throws {
        let ledger = Ledger()
        let (engine, _) = slowRelease("r-7", ledger: ledger, sessionWait: .milliseconds(50))
        try await engine.withGPTLiveSession(sdp: "first", hangUp: {}) { _ in }
        try await engine.withGPTLiveSession(sdp: "second", hangUp: {}) { _ in }
        #expect(await ledger.requests.count == 2)
        #expect(await ledger.releases.isEmpty)
    }

    @Test func aSampleStoppedWhileItWaitsOpensNothing() async throws {
        let ledger = Ledger()
        let (engine, _) = slowRelease("r-8", ledger: ledger, sessionWait: .seconds(30))
        try await engine.withGPTLiveSession(sdp: "first", hangUp: {}) { _ in }
        let next = Task { try await engine.withGPTLiveSession(sdp: "second", hangUp: {}) { _ in } }
        next.cancel()
        await #expect(throws: CancellationError.self) { try await next.value }
        #expect(await ledger.requests.count == 1)
    }

    @Test func aReleaseTheGatewayNeverAnswersIsGivenUp() async throws {
        let ledger = Ledger()
        let (engine, _) = slowRelease("r-9", ledger: ledger, releaseLimit: .milliseconds(50), sessionWait: .seconds(30))
        try await engine.withGPTLiveSession(sdp: "first", hangUp: {}) { _ in }
        try await engine.withGPTLiveSession(sdp: "second", hangUp: {}) { _ in }
        #expect(await ledger.requests.count == 2)
        #expect(await ledger.releases.isEmpty)
    }

    @Test func aSessionThatNeverOpenedHoldsNothingUp() async throws {
        let ledger = Ledger()
        let engine = LiveVoicePreviewEngine(
            sessionWait: .seconds(30), openSession: { _ in throw VoiceLiveError.noAnswer(.gptLive) },
            release: { await ledger.release($0) }, openSocket: { _ in throw VoiceLiveError.noAnswer(.gptLive) })
        await #expect(throws: (any Error).self) {
            try await engine.withGPTLiveSession(sdp: "offer", hangUp: { await ledger.close() }) { _ in }
        }
        #expect(await ledger.ending == ["close"])
        let start = ContinuousClock.now
        try await engine.sessions.settle(within: .seconds(30))
        #expect(ContinuousClock.now - start < .seconds(5))
    }

    @Test func aSessionWithNothingToGiveBackSendsNoRelease() async throws {
        let ledger = Ledger()
        let engine = engine(ScriptedSocket { _ in [] }, webRTC(releaseID: nil), ledger: ledger)
        try await engine.withGPTLiveSession(sdp: "offer", hangUp: {}) { _ in }
        try await engine.sessions.settle(within: .seconds(5))
        #expect(await ledger.releases.isEmpty)
    }

    @Test func gptLiveIsToldTheSentenceInItsOwnProtocol() {
        let api = LiveVoicePreviewEngine.gptLiveSentenceEvents(text: "Hello there", protocol: .live)
        #expect(api.map { $0["type"]?.stringValue } == ["session.instructions.append"])
        #expect(String(describing: api).contains("Hello there"))
        let signIn = LiveVoicePreviewEngine.gptLiveSentenceEvents(text: "Hello there", protocol: .framelessBidi)
        #expect(!signIn.isEmpty)
        #expect(String(describing: signIn).contains("speakable"))
    }
}
