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
    /// The row whose preview plays or is on its way, and what a row has to say instead of playing.
    private(set) var preview: Preview?
    private(set) var previewNote: PreviewNote?
    /// The speech side of voice-config, read again whenever the provider changes: previews go
    /// straight to the provider with it when the gateway hands it out (client-direct).
    private(set) var direct: VoiceConfig.Side?
    /// Every side of voice-config that hands out a key. A provider's key previews its live voices
    /// too, whichever provider speaks the replies.
    private var speechSides: [VoiceConfig.Side] = []
    /// What was already spoken, so hearing it again is instant and costs nothing. In memory only.
    @ObservationIgnored private var clips = VoicePreview.ClipCache()
    /// Voice, provider and speed changes on their way to the gateway, which speaks what is saved.
    @ObservationIgnored private var changes = VoicePreview.VoiceChanges()
    @ObservationIgnored private var previewTask: Task<Void, Never>?
    /// Moves on with every Play and when the page closes, so a voice still being saved to play next
    /// stays quiet once the person asked for something else.
    @ObservationIgnored private var playGeneration = 0
    /// Stops a preview the moment a call starts.
    @ObservationIgnored private var callWatch: Task<Void, Never>?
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

    /// The read outlives the view that asked for it: Edit Bot's row starts it and is replaced by
    /// its link at once, which would cancel it and show "Stopped" with the default voices.
    func load() async {
        await Task { await readFromGateway() }.value
    }

    private func readFromGateway() async {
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
            speechSides = [config.tts, config.stt].filter(\.isDirect)
        } catch {
            direct = nil
            speechSides = []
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
        stopPreview()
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
        // Until the new provider's own voice and speed are read back, too.
        changes.begin()
        defer { changes.end() }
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
        stopPreview()
        if await save(VoiceProfile.speedPartial(value, provider: providerID), undo: { self.speed = old }) {
            await loadDirect()
            await setup?.voiceChanged(profile: profile)
        }
    }

    /// Saves the voice a live engine's calls use, through the setup that holds it.
    @discardableResult
    func setLiveVoice(_ id: String, for engine: VoiceLiveEngine, in setup: VoiceSetup) async -> Bool {
        stopPreview()
        changes.begin()
        defer { changes.end() }
        return await setup.setEngineVoice(engine, voice: id, profile: profile)
    }

    @discardableResult
    private func save(_ partial: JSONValue, undo: () -> Void) async -> Bool {
        changes.begin()
        defer { changes.end() }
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

    /// A voice in a list: a live engine's, or the replies' when `engine` is nil.
    struct PreviewRow: Hashable {
        let engine: VoiceLiveEngine?
        let voice: String
    }

    struct Preview: Equatable {
        let row: PreviewRow
        var isPlaying = false
    }

    /// Why a row's Play said nothing, shown under that row.
    struct PreviewNote: Equatable {
        enum Kind: Equatable {
            /// Only the chosen voice can be heard: GPT-Live's calls and the gateway's speech both
            /// use the saved one.
            case chooseFirst
            case setUpFirst
            case problem(String)
        }

        let row: PreviewRow
        let kind: Kind
    }

    enum PreviewState {
        case idle, loading, playing
    }

    static let previewSentence = String(localized: "Hi, this is how I sound when I read your replies.")
    static let liveSentence = String(localized: "Hi, this is how I sound when we talk.")

    /// The preview session: provider speech only, a short wait, and no redirects to other servers.
    nonisolated private static let previewSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        return URLSession(configuration: configuration, delegate: SameOriginRedirects.shared, delegateQueue: nil)
    }()

    func previewState(_ voiceID: String, engine: VoiceLiveEngine?) -> PreviewState {
        guard let preview, preview.row == PreviewRow(engine: engine, voice: voiceID) else { return .idle }
        return preview.isPlaying ? .playing : .loading
    }

    func previewNote(_ voiceID: String, engine: VoiceLiveEngine?) -> PreviewNote.Kind? {
        previewNote?.row == PreviewRow(engine: engine, voice: voiceID) ? previewNote?.kind : nil
    }

    /// Plays one sentence in the voice, or stops it when it's already on (`docs/voice.md` §6).
    func preview(_ voiceID: String, engine: VoiceLiveEngine?) {
        playGeneration += 1
        let row = PreviewRow(engine: engine, voice: voiceID)
        let wasOn = preview?.row == row
        stopPreview()
        guard !wasOn else { return }
        guard !Self.isInCall else {
            previewNote = PreviewNote(row: row, kind: .problem(String(localized: "Previews wait until your call ends.")))
            return
        }
        let source: Source
        switch plan(for: row) {
        case .play(let planned): source = planned
        case .say(let kind):
            previewNote = PreviewNote(row: row, kind: kind)
            return
        }
        preview = Preview(row: row)
        let clipID = "preview:\(voiceID):\(UUID().uuidString)"
        previewClip = clipID
        callWatch = Task { [weak self] in
            for await calling in Observations({ Self.isInCall }) where calling {
                self?.stopPreview()
                return
            }
        }
        previewTask = Task { await play(source, row: row, clipID: clipID) }
    }

    /// Saves the voice the person chose under a row, then plays it, unless they left or tapped another
    /// Play meanwhile. Only the playing is dropped then: cancelling the task would cancel the save too,
    /// and undo the choice.
    func previewAfterSaving(_ voiceID: String, engine: VoiceLiveEngine?, save: @escaping () async -> Bool) {
        playGeneration += 1
        let generation = playGeneration
        Task { [weak self] in
            guard await save(), let self, playGeneration == generation else { return }
            preview(voiceID, engine: engine)
        }
    }

    /// The page with the voices closed: nothing plays on, and nothing starts later.
    func leavePreviews() {
        playGeneration += 1
        stopPreview()
    }

    func stopPreview() {
        previewTask?.cancel()
        previewTask = nil
        callWatch?.cancel()
        callWatch = nil
        if let previewClip { ClipPlayer.shared.stop(ifPlaying: previewClip) }
        previewClip = nil
        preview = nil
        previewNote = nil
    }

    private static var isInCall: Bool {
        TalkCenter.shared.session != nil || TalkCenter.shared.pendingCall != nil
    }

    /// Where a preview's sound comes from, and what it's kept under.
    private struct Source {
        enum Origin {
            case direct(VoicePreview.Request)
            case gateway
            case sample(VoiceLiveEngine)
        }

        let origin: Origin
        let key: VoicePreview.ClipKey
        /// Who a failure is about.
        let provider: String
    }

    private enum Plan {
        case play(Source)
        case say(PreviewNote.Kind)
    }

    private func plan(for row: PreviewRow) -> Plan {
        guard let engine = row.engine else { return repliesPlan(for: row.voice) }
        let credential = credential(for: engine)
        // A sentence GPT-Live already said plays again even after another voice was chosen.
        if let credential {
            let key = VoicePreview.ClipKey(engine: engine, voice: row.voice, credential: credential)
            if clips.clip(for: key) != nil {
                return .play(Source(origin: .sample(engine), key: key, provider: engine.vendor))
            }
        }
        let route = VoicePreview.liveRoute(
            voice: row.voice, engine: engine, credential: credential, chosenVoice: chosenVoice(for: engine),
            sides: speechSides, allowLocalHosts: LiveVoicePreviewPlayer.allowsLocalHosts(backend), text: Self.liveSentence)
        switch route {
        case .direct(let request):
            return .play(Source(
                origin: .direct(request), key: VoicePreview.ClipKey(engine: engine, voice: row.voice, credential: .speechKey),
                provider: engine.vendor))
        case .sample:
            return .play(Source(
                origin: .sample(engine),
                key: VoicePreview.ClipKey(engine: engine, voice: row.voice, credential: credential ?? .apiKey),
                provider: engine.vendor))
        case .chooseFirst: return .say(.chooseFirst)
        case .setUpFirst: return .say(.setUpFirst)
        }
    }

    private func repliesPlan(for voiceID: String) -> Plan {
        func key(_ credential: VoicePreview.Credential) -> VoicePreview.ClipKey {
            VoicePreview.ClipKey(provider: providerID, voice: voiceID, credential: credential, speed: speed)
        }
        let route = VoicePreview.route(
            voice: voiceID, savedProvider: providerID, savedVoice: voice, direct: direct, text: Self.previewSentence)
        switch route {
        case .direct(let request): return .play(Source(origin: .direct(request), key: key(.speechKey), provider: provider.title))
        case .gateway: return .play(Source(origin: .gateway, key: key(.gateway), provider: provider.title))
        case .pickFirst: return .say(.chooseFirst)
        }
    }

    /// What pays for a sample. Without a setup to ask, the gateway decides: it says so when it has
    /// nothing to call with.
    private func credential(for engine: VoiceLiveEngine) -> VoicePreview.Credential? {
        guard let setup else { return .apiKey }
        guard let info = setup.liveEngineInfos(for: profile).first(where: { $0.engine == engine }) else { return nil }
        if info.runsOnNous { return .nous }
        if info.usesChatGPTVoices || (info.hasSubscription && info.auth != "api_key") { return .signIn }
        if info.hasAPIKey || info.state == .ready || info.state == .limited { return .apiKey }
        return nil
    }

    /// The voice the engine's calls use now, in the spelling of its row.
    private func chosenVoice(for engine: VoiceLiveEngine) -> String? {
        guard let setup else { return engine == .gptLive ? realtimeVoice : nil }
        let stored = setup.liveConfig(for: profile).voice(for: engine)
        guard engine == .gptLive else { return stored }
        let usesChatGPT = credential(for: engine) == .signIn
        let known = liveVoices(for: engine, usesChatGPT: usesChatGPT)
            .first { $0.id.caseInsensitiveCompare(stored) == .orderedSame }?.id
        // Hermes sends no voice with a ChatGPT sign-in until one of ChatGPT's is saved, and OpenAI
        // picks one: nothing says which row that would be.
        return known ?? (usesChatGPT ? nil : engine.defaultVoice)
    }

    /// The plan again once a change being saved has landed: the gateway and GPT-Live speak what is
    /// saved. The other engines' samples name their own voice and wait for nothing.
    private func settled(_ source: Source, row: PreviewRow) async throws -> Plan {
        guard changes.isSaving, row.engine == nil || row.engine == .gptLive else { return .play(source) }
        while changes.isSaving { try await Task.sleep(for: .milliseconds(50)) }
        return plan(for: row)
    }

    private func play(_ planned: Source, row: PreviewRow, clipID: String) async {
        var source = planned
        var file: URL?
        defer {
            // Stopped while the player was still starting: nothing of it plays on.
            if Task.isCancelled { ClipPlayer.shared.stop(ifPlaying: clipID) }
            if let file { try? FileManager.default.removeItem(at: file) }
            // Only this run's own state: a newer preview of the same voice keeps its own.
            if previewClip == clipID {
                callWatch?.cancel()
                preview = nil
                previewClip = nil
            }
        }
        do {
            try Task.checkCancellation()
            switch try await settled(planned, row: row) {
            case .play(let current): source = current
            case .say(let kind):
                guard !Task.isCancelled, previewClip == clipID else { return }
                previewNote = PreviewNote(row: row, kind: kind)
                return
            }
            guard let clip = try await clip(from: source, row: row, clipID: clipID) else { return }
            guard !Task.isCancelled, previewClip == clipID else { return }
            // Its own file each time, so a preview never plays another's audio.
            let url = URL.temporaryDirectory.appending(path: "voice-preview-\(UUID().uuidString).\(clip.fileExtension)")
            file = url
            try clip.data.write(to: url)
            await ClipPlayer.shared.play(clipID, url: url, from: 0)
            // Stopped, or another preview started, while the player waited for the audio session.
            guard !Task.isCancelled, previewClip == clipID else {
                ClipPlayer.shared.stop(ifPlaying: clipID)
                return
            }
            if let played = ClipPlayer.shared.failure, played.id == clipID {
                previewNote = PreviewNote(row: row, kind: .problem(
                    String(localized: "Couldn't play the preview.") + " " + Problem.shortCause(of: played.problem)))
                return
            }
            preview?.isPlaying = true
            while ClipPlayer.shared.isPlaying(clipID), !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
            }
            ClipPlayer.shared.stop(ifPlaying: clipID)
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled, previewClip == clipID else { return }
            Self.logger.error("voice preview: \((error as NSError).domain, privacy: .public) \((error as NSError).code)")
            if let engine = row.engine, case .apiKeyRejected(let message, let key)? = VoiceLiveError.classify(error) {
                setup?.noteLiveKeyRejected(APIKeyRejected(status: 502, message: message, key: key), engine: engine, profile: profile)
            }
            previewNote = PreviewNote(row: row, kind: .problem(
                VoicePreview.failureText(error, provider: source.provider) { self.cause(of: $0) }))
        }
    }

    /// The sentence, from memory when it was spoken before. Nil when it was heard while it was made.
    private func clip(from source: Source, row: PreviewRow, clipID: String) async throws -> VoicePreview.Clip? {
        if let kept = clips.clip(for: source.key) { return kept }
        let stamp = changes.stamp
        // Whether the voice heard is whatever was saved, not one the request names.
        var speaksSavedVoice = false
        let clip: VoicePreview.Clip
        switch source.origin {
        case .direct(let request):
            guard let urlRequest = try request.side(in: speechSides)?.withKey({ try request.urlRequest(key: $0) }) else {
                throw VoicePreview.Failure.noKey
            }
            clip = try await Self.fetch(urlRequest)
        case .gateway:
            speaksSavedVoice = true
            let spoken = try await backend.speak(Self.previewSentence, profile: profile)
            guard !spoken.data.isEmpty else { throw VoicePreview.Failure.noAudio }
            clip = VoicePreview.Clip(
                data: spoken.data, fileExtension: VoicePreview.fileExtension(contentType: spoken.mimeType, data: spoken.data))
        case .sample(let engine):
            speaksSavedVoice = engine == .gptLive
            let player = LiveVoicePreviewPlayer(backend: backend, profile: profile) { [weak setup, profile] supported in
                setup?.noteLiveReleaseSupport(supported, profile: profile)
            }
            let sample = try await player.sample(engine: engine, voice: row.voice, text: Self.liveSentence) { [weak self] in
                // Where the sample is played as it's made, this is when it starts to sound.
                #if os(macOS)
                if self?.previewClip == clipID { self?.preview?.isPlaying = true }
                #endif
            }
            guard let sample else { return nil }
            clip = sample
        }
        // A voice, provider or speed changed meanwhile, and this may be either one's sound.
        if !speaksSavedVoice || changes.holds(since: stamp) { clips.store(clip, for: source.key) }
        return clip
    }

    /// One sentence from the provider. A key never follows a redirect to another server (AGENTS.md).
    @concurrent private static func fetch(_ request: URLRequest) async throws -> VoicePreview.Clip {
        let (data, response) = try await previewSession.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        let audio = try VoicePreview.audio(
            from: data, status: http.statusCode, contentType: http.value(forHTTPHeaderField: "Content-Type"))
        return VoicePreview.Clip(data: audio.data, fileExtension: audio.fileExtension)
    }
}
