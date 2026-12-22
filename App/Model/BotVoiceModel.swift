import AVFoundation
import Foundation
import HermesKit
import Observation
import os

/// A Bot's voice (`docs/voice.md` §6, `botVoicePicker`): it lives in the Bot's gateway profile,
/// read with `GET /api/config?profile=` and written with `PUT /api/config?profile=` (Hermes
/// deep-merges what's sent). Realtime's voice is `voice.gpt_live.voice`; replies and voice
/// messages use `tts.provider` with that provider's voice key, at `tts.speed` or the provider's
/// own `tts.<provider>.speed` (`VoiceProfile`).
@MainActor
@Observable
final class BotVoiceModel {
    /// A text-to-speech provider Hermes has built in, and where its voice is kept.
    struct Provider: Identifiable, Hashable {
        let id: String
        let title: String
        /// The key under `tts.<id>` that names the voice; `nil` when it has none to pick.
        let voiceKey: String?
        /// Voices to pick from, bundled; empty means typed (or fetched, for ElevenLabs).
        let voices: [String]
    }

    struct Voice: Identifiable, Hashable {
        let id: String
        let name: String
        var detail: String?
    }

    /// Hermes's built-in providers (`tools/tts_tool.py`), `edge` its default.
    static let providers: [Provider] = [
        Provider(id: "edge", title: "Edge", voiceKey: "voice", voices: []),
        Provider(id: "openai", title: "OpenAI", voiceKey: "voice",
                 voices: ["alloy", "ash", "ballad", "cedar", "coral", "echo", "fable", "marin", "nova", "onyx", "sage", "shimmer", "verse"]),
        Provider(id: "elevenlabs", title: "ElevenLabs", voiceKey: "voice_id", voices: []),
        Provider(id: "gemini", title: "Gemini", voiceKey: "voice", voices: []),
        Provider(id: "xai", title: "xAI", voiceKey: "voice_id", voices: []),
        Provider(id: "minimax", title: "MiniMax", voiceKey: "voice_id", voices: []),
        Provider(id: "mistral", title: "Mistral", voiceKey: "voice_id", voices: []),
        Provider(id: "deepinfra", title: "DeepInfra", voiceKey: "voice", voices: []),
        Provider(id: "neutts", title: "NeuTTS", voiceKey: nil, voices: []),
        // KittenTTS and Piper name theirs under `voice` too (Jasper, en_US-lessac-medium by default).
        Provider(id: "kittentts", title: "KittenTTS", voiceKey: "voice", voices: []),
        Provider(id: "piper", title: "Piper", voiceKey: "voice", voices: []),
    ]

    /// GPT-Live's voices on an API key or Nous credits, Cedar first (official default).
    static let realtimeVoices: [Voice] = [
        Voice(id: "cedar", name: "Cedar", detail: String(localized: "Low and steady")),
        Voice(id: "marin", name: "Marin", detail: String(localized: "Warm and unhurried")),
        Voice(id: "quartz", name: "Quartz", detail: String(localized: "Clear and bright")),
    ] + ["ripple", "vesper", "willow", "stone", "gleam", "meridian", "bossa", "tempo", "beacon", "delta", "cinder"]
        .map { Voice(id: $0, name: $0.capitalized) }

    /// GPT-Live's voices on a ChatGPT sign-in (`gpt-live-1.1-codex`).
    static let chatGPTVoices: [Voice] = VoiceLiveEngine.chatGPTVoices.map {
        Voice(id: $0, name: $0.capitalized)
    }

    func liveVoices(for engine: VoiceLiveEngine, usesChatGPT: Bool) -> [Voice] {
        switch engine {
        case .gptLive:
            return usesChatGPT ? Self.chatGPTVoices : Self.realtimeVoices
        case .grokLive:
            return VoiceLiveEngine.grokLive.voices.map { Voice(id: $0, name: $0.capitalized) }
        case .geminiLive:
            return VoiceLiveEngine.geminiLive.voices.map { Voice(id: $0, name: $0) }
        case .elevenLabsLive:
            return elevenLabsVoices.isEmpty
                ? VoiceLiveEngine.elevenLabsLive.voices.map { Voice(id: $0, name: $0.capitalized) }
                : elevenLabsVoices
        }
    }

    let profile: String?
    let title: String
    private let backend: BackendClient

    private(set) var isLoading = true
    private(set) var failure: String?
    private(set) var realtimeVoice = VoiceProfile.defaultRealtimeVoice
    private(set) var providerID = VoiceProfile.defaultProvider
    /// The provider's voice: a name, or ElevenLabs' id.
    private(set) var voice: String?
    private(set) var speed: Double = 1
    private(set) var elevenLabsVoices: [Voice] = []
    private(set) var previewing: String?
    /// The speech side of voice-config, read again whenever the provider changes: previews go
    /// straight to the provider with it when the gateway hands it out (client-direct).
    private(set) var direct: VoiceConfig.Side?
    @ObservationIgnored private var previewTask: Task<Void, Never>?
    /// The clip the current preview plays, its own each time, so stopping an old preview never
    /// stops a newer one of the same voice.
    @ObservationIgnored private var previewClip: String?
    /// The gateway's voice setup, told when the voice changes so its statuses follow.
    @ObservationIgnored private(set) weak var setup: VoiceSetup?
    /// The setup's saved-keys count when voice-config was last read.
    @ObservationIgnored private var keysSeen = 0

    static let logger = Logger(subsystem: "co.caffeinatedcode.hermes", category: "audio")

    init(backend: BackendClient, profile: String?, title: String, setup: VoiceSetup?) {
        self.backend = backend
        self.profile = profile
        self.title = title
        self.setup = setup
        keysSeen = setup?.keysSaved ?? 0
    }

    var provider: Provider {
        Self.providers.first { $0.id == providerID } ?? Provider(id: providerID, title: providerID, voiceKey: VoiceProfile.voiceKey(for: providerID), voices: [])
    }

    /// What's offered for the provider: its bundled list, ElevenLabs' own, else typed.
    var voices: [Voice] {
        if providerID == "elevenlabs" { return elevenLabsVoices }
        return provider.voices.map { Voice(id: $0, name: $0.capitalized) }
    }

    /// The voice's name, for the row.
    var voiceTitle: String {
        guard let voice, !voice.isEmpty else { return String(localized: "Default") }
        return voices.first { $0.id == voice }?.name ?? voice
    }

    var realtimeTitle: String {
        Self.realtimeVoices.first { $0.id == realtimeVoice }?.name ?? realtimeVoice.capitalized
    }

    // MARK: Loading

    func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            let config = try await backend.config(profile: profile)
            read(config)
            failure = nil
        } catch {
            failure = String(localized: "Couldn't read the voice from the gateway.") + " " + cause(of: error)
            Self.logger.error("voice config: \((error as NSError).domain, privacy: .public) \((error as NSError).code)")
        }
        await loadDirect()
        if providerID == "elevenlabs" { await loadElevenLabs() }
    }

    private func read(_ config: JSONValue) {
        realtimeVoice = VoiceProfile.realtimeVoice(in: config)
        let tts = config["tts"]
        providerID = VoiceProfile.provider(in: tts)
        voice = VoiceProfile.voice(in: tts, provider: providerID)
        speed = VoiceProfile.speed(in: tts, provider: providerID)
    }

    /// Voice-config for the provider saved now. Without it previews go through the gateway, so a
    /// failed read costs only the other voices' previews.
    private func loadDirect() async {
        do {
            let config = try await backend.voiceConfig(profile: profile)
            direct = config.tts.isDirect ? config.tts : nil
        } catch {
            direct = nil
            Self.logger.error("voice-config: \((error as NSError).domain, privacy: .public) \((error as NSError).code)")
        }
    }

    /// A provider key was saved since voice-config was read: what the gateway hands out may have
    /// changed, so previews and ElevenLabs' voices are read again.
    func refreshAccessIfKeysSaved() async {
        guard let setup, setup.keysSaved != keysSeen else { return }
        keysSeen = setup.keysSaved
        await loadDirect()
        if providerID == "elevenlabs" { await loadElevenLabs() }
    }

    func loadElevenLabsIfNeeded() async {
        guard elevenLabsVoices.isEmpty else { return }
        await loadElevenLabs()
    }

    private func loadElevenLabs() async {
        do {
            let result = try await backend.elevenLabsVoices(profile: profile)
            elevenLabsVoices = result.voices.map { Voice(id: $0.id, name: $0.name, detail: $0.label) }
        } catch {
            Self.logger.error("elevenlabs voices: \((error as NSError).domain, privacy: .public) \((error as NSError).code)")
        }
    }

    // MARK: Saving

    func setRealtimeVoice(_ id: String) async {
        let old = realtimeVoice
        realtimeVoice = id
        if await save(VoiceProfile.realtimeVoicePartial(id), undo: { self.realtimeVoice = old }) {
            await setup?.voiceChanged(profile: profile)
        }
    }

    /// Saves the provider, then reads back the voice and speed the profile has for it and the
    /// voice-config that now applies, so previews and the rows follow the new provider.
    func setProvider(_ id: String) async {
        stopPreview()
        let old = (providerID, voice, speed)
        providerID = id
        voice = nil
        guard await save(VoiceProfile.providerPartial(id), undo: { (self.providerID, self.voice, self.speed) = old }) else { return }
        if let config = try? await backend.config(profile: profile), VoiceProfile.provider(in: config["tts"]) == id {
            read(config)
        }
        await loadDirect()
        if id == "elevenlabs", elevenLabsVoices.isEmpty { await loadElevenLabs() }
        await setup?.voiceChanged(profile: profile)
    }

    /// Saves `typed` as `provider`'s voice, and only while `provider` is still the one picked, so a
    /// voice typed for one provider never lands on the next. An empty one saves the provider's
    /// default (`VoiceProfile.savedVoice`), which the row then shows.
    /// True when a new voice was saved; false when nothing changed or the save failed, which
    /// `failure` then says.
    @discardableResult
    func setVoice(_ typed: String, for provider: String) async -> Bool {
        guard provider == providerID, let id = VoiceProfile.savedVoice(typed, provider: provider),
              let partial = VoiceProfile.voicePartial(id, provider: provider), id != (voice ?? "") else { return false }
        let old = voice
        voice = id
        stopPreview()
        guard await save(partial, undo: { if self.providerID == provider { self.voice = old } }) else { return false }
        if providerID == provider { await loadDirect() }
        await setup?.voiceChanged(profile: profile)
        return true
    }

    func setSpeed(_ value: Double) async {
        let old = speed
        speed = value
        if await save(VoiceProfile.speedPartial(value, provider: providerID), undo: { self.speed = old }) {
            await loadDirect()
            await setup?.voiceChanged(profile: profile)
        }
    }

    @discardableResult
    private func save(_ partial: JSONValue, undo: () -> Void) async -> Bool {
        do {
            try await backend.updateConfig(partial, profile: profile)
            failure = nil
            return true
        } catch {
            undo()
            failure = String(localized: "Couldn't save the voice. Check the gateway and try again.") + " " + cause(of: error)
            Self.logger.error("voice save: \((error as NSError).domain, privacy: .public) \((error as NSError).code)")
            return false
        }
    }

    private func cause(of error: any Error) -> String {
        Problem.shortCause(of: Problem.of(error, in: Problem.Context(place: .backend, device: VoiceSetup.deviceKind)))
    }

    // MARK: Previews

    static let previewSentence = String(localized: "Hi, this is how I sound when I read your replies.")

    nonisolated private static let previewSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        return URLSession(configuration: configuration, delegate: SameOriginRedirects.shared, delegateQueue: nil)
    }()

    /// How `voiceID` would preview now (`docs/voice.md` §6).
    func previewRoute(_ voiceID: String, realtime: Bool) -> VoicePreview.Route {
        VoicePreview.route(voice: voiceID, kind: realtime ? .realtime : .replies, savedProvider: providerID,
                           savedVoice: voice, direct: direct, text: Self.previewSentence)
    }

    func canPreview(_ voiceID: String, realtime: Bool) -> Bool {
        if case .unavailable = previewRoute(voiceID, realtime: realtime) { false } else { true }
    }

    /// Says the preview sentence in `voiceID`: straight from the provider with the gateway's
    /// client-direct settings (the key is used for this one request and kept nowhere), or through
    /// the gateway for the saved voice. A preview that can't play says why.
    func preview(_ voiceID: String, realtime: Bool) {
        if previewing == voiceID {
            stopPreview()
            return
        }
        stopPreview()
        let route = previewRoute(voiceID, realtime: realtime)
        // The row has no preview button then; the section's footer says why.
        if case .unavailable = route { return }
        let providerTitle = realtime ? "OpenAI" : provider.title
        // The key the route was made with, so a voice-config read meanwhile can't swap it.
        let side = direct
        failure = nil
        previewing = voiceID
        let clipID = "preview:\(voiceID):\(UUID().uuidString)"
        previewClip = clipID
        previewTask = Task {
            var file: URL?
            defer {
                // Stopped while the player was still starting: nothing of it plays on.
                if Task.isCancelled { ClipPlayer.shared.stop(ifPlaying: clipID) }
                if let file { try? FileManager.default.removeItem(at: file) }
                // Only this run's own state: a newer preview of the same voice keeps its own.
                if previewClip == clipID {
                    previewing = nil
                    previewClip = nil
                }
            }
            do {
                let audio = try await audio(for: route, side: side)
                guard !Task.isCancelled, previewClip == clipID else { return }
                // Its own file each time, so a preview never plays another's audio.
                let url = URL.temporaryDirectory.appending(path: "voice-preview-\(UUID().uuidString).\(audio.fileExtension)")
                file = url
                try audio.data.write(to: url)
                await ClipPlayer.shared.play(clipID, url: url, from: 0)
                // Stopped, or another preview started, while the player waited for the audio session.
                guard !Task.isCancelled, previewClip == clipID else {
                    ClipPlayer.shared.stop(ifPlaying: clipID)
                    return
                }
                if let played = ClipPlayer.shared.failure, played.id == clipID {
                    failure = String(localized: "Couldn't play the preview.") + " " + Problem.shortCause(of: played.problem)
                    return
                }
                while ClipPlayer.shared.isPlaying(clipID), !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(200))
                }
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled else { return }
                Self.logger.error("voice preview: \((error as NSError).domain, privacy: .public) \((error as NSError).code)")
                failure = VoicePreview.failureText(error, provider: providerTitle) { self.cause(of: $0) }
            }
        }
    }

    func stopPreview() {
        previewTask?.cancel()
        if let previewClip { ClipPlayer.shared.stop(ifPlaying: previewClip) }
        previewClip = nil
        previewing = nil
    }

    private func audio(for route: VoicePreview.Route, side: VoiceConfig.Side?) async throws -> (data: Data, fileExtension: String) {
        switch route {
        case .direct(let request):
            guard let urlRequest = try side?.withKey({ try request.urlRequest(key: $0) }) else { throw VoicePreview.Failure.noKey }
            return try await Self.fetch(urlRequest)
        case .gateway:
            let spoken = try await backend.speak(Self.previewSentence, profile: profile)
            guard !spoken.data.isEmpty else { throw VoicePreview.Failure.noAudio }
            return (spoken.data, VoicePreview.fileExtension(contentType: spoken.mimeType, data: spoken.data))
        case .unavailable:
            // `preview` says why and never asks for these.
            throw CancellationError()
        }
    }

    /// One sentence from the provider. A key never follows a redirect to another server (AGENTS.md).
    @concurrent private static func fetch(_ request: URLRequest) async throws -> (data: Data, fileExtension: String) {
        let (data, response) = try await previewSession.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return try VoicePreview.audio(from: data, status: http.statusCode, contentType: http.value(forHTTPHeaderField: "Content-Type"))
    }
}
