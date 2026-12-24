import Foundation

/// Where a Bot's voice lives in its gateway profile (`docs/voice.md` §6, §10), as Hermes reads it
/// (`tools/tts_tool*.py`, `tools/voice_live.py`): the key under `tts.<provider>` that names the
/// voice, the speed each provider listens to, and the partial configs that change them
/// (`PUT /api/config`, deep-merged by the gateway).
public enum VoiceProfile {
    /// Realtime's voice when the profile names none (`DEFAULT_LIVE_VOICE`).
    public static let defaultRealtimeVoice = "marin"
    /// Hermes's speech provider when the profile names none.
    public static let defaultProvider = "edge"

    /// The key under `tts.<provider>` that names the voice; nil for a provider with none to pick
    /// (NeuTTS speaks from a reference recording).
    public static func voiceKey(for provider: String) -> String? {
        switch provider {
        case "elevenlabs", "xai", "minimax", "mistral": "voice_id"
        case "neutts": nil
        default: "voice"
        }
    }

    /// How a provider reads its speed: its own `tts.<provider>.speed` first, then `tts.speed`
    /// (OpenAI, DeepInfra, Edge, xAI); its own only, at 1 without it (MiniMax, KittenTTS); or
    /// not at all.
    public enum SpeedSource: Sendable, Equatable {
        case ownThenShared, ownOnly, none
    }

    public static func speedSource(for provider: String) -> SpeedSource {
        switch provider {
        case "openai", "deepinfra", "edge", "xai": .ownThenShared
        case "minimax", "kittentts": .ownOnly
        default: .none
        }
    }

    /// The speed the provider speaks at, from the profile's `tts` section.
    public static func speed(in tts: JSONValue?, provider: String) -> Double {
        let own = tts?[provider]?["speed"]?.doubleValue
        let shared = tts?["speed"]?.doubleValue
        switch speedSource(for: provider) {
        case .ownThenShared: return own ?? shared ?? 1
        case .ownOnly: return own ?? 1
        case .none: return shared ?? 1
        }
    }

    /// The provider's voice, from the profile's `tts` section; nil when the provider's default.
    public static func voice(in tts: JSONValue?, provider: String) -> String? {
        guard let key = voiceKey(for: provider), let voice = tts?[provider]?[key]?.stringValue,
              !voice.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return voice
    }

    /// The provider the profile speaks with.
    public static func provider(in tts: JSONValue?) -> String {
        let id = tts?["provider"]?.stringValue?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
        return id.isEmpty ? defaultProvider : id
    }

    /// Realtime's voice, from the whole config.
    public static func realtimeVoice(in config: JSONValue?) -> String {
        let voice = config?["voice"]?["gpt_live"]?["voice"]?.stringValue?.trimmingCharacters(in: .whitespaces) ?? ""
        return voice.isEmpty ? defaultRealtimeVoice : voice
    }

    public static func realtimeVoicePartial(_ voice: String) -> JSONValue {
        .object(["voice": .object(["gpt_live": .object(["voice": .string(voice)])])])
    }

    public static func providerPartial(_ provider: String) -> JSONValue {
        .object(["tts": .object(["provider": .string(provider)])])
    }

    /// The voice a provider speaks with when its section names none (`DEFAULT_CONFIG` in
    /// `hermes_cli/config_defaults.py`); nil for a provider without one.
    public static func defaultVoice(for provider: String) -> String? {
        switch provider {
        case "edge": "en-US-AriaNeural"
        case "elevenlabs": "pNInz6obpgDQGcFmaJgB"
        case "openai": "alloy"
        case "gemini": "Kore"
        case "xai": "eve"
        case "mistral": "c69964a6-ab8b-4f8a-9465-ec0925096ec8"
        case "minimax": "English_expressive_narrator"
        case "kittentts": "Jasper"
        case "piper": "en_US-lessac-medium"
        case "deepinfra": "default"
        default: nil
        }
    }

    /// The voice `typed` saves: the name as typed, or the provider's default for an empty one.
    /// Hermes reads most providers' voice with `.get(key, DEFAULT)`, so a saved "" would reach
    /// the provider as a voice and every reply would fail to speak. Nil when there's nothing to
    /// save (a provider without a voice to pick, or none to fall back to).
    public static func savedVoice(_ typed: String, provider: String) -> String? {
        guard voiceKey(for: provider) != nil else { return nil }
        let voice = typed.trimmingCharacters(in: .whitespaces)
        return voice.isEmpty ? defaultVoice(for: provider) : voice
    }

    /// Nil when there's nothing to save (`savedVoice`).
    public static func voicePartial(_ voice: String, provider: String) -> JSONValue? {
        guard let key = voiceKey(for: provider), let voice = savedVoice(voice, provider: provider) else { return nil }
        return .object(["tts": .object([provider: .object([key: .string(voice)])])])
    }

    /// `tts.speed`, and the provider's own speed when it reads one, so a speed `hermes setup`
    /// left under `tts.<provider>` doesn't win over the one just picked.
    public static func speedPartial(_ speed: Double, provider: String) -> JSONValue {
        var tts: [String: JSONValue] = ["speed": .number(speed)]
        if speedSource(for: provider) != .none { tts[provider] = .object(["speed": .number(speed)]) }
        return .object(["tts": .object(tts)])
    }
}

/// How a voice preview is made (`docs/voice.md` §6). A voice for replies and voice messages comes
/// straight from the provider with the gateway's client-direct settings
/// (`GET /api/audio/voice-config`), or through the gateway for the voice the profile has saved
/// (`POST /api/audio/speak`, which takes no voice of its own). A Live Voice comes from the
/// provider's speech endpoint where it has the same voice, and otherwise from a one-sentence live
/// session that closes itself (`LiveVoicePreviewEngine`).
public enum VoicePreview {
    public enum Route: Sendable, Equatable {
        case direct(Request)
        case gateway
        /// The gateway speaks only the saved voice, so another voice is picked first. Its row says
        /// so when it's tapped, and offers to pick the voice and play it.
        case pickFirst
    }

    /// What Play does on a Live Voice row.
    public enum LiveRoute: Sendable, Equatable {
        case direct(Request)
        /// One sentence from a live session in this voice.
        case sample
        /// GPT-Live speaks only the voice the profile has chosen: Hermes takes no voice with a
        /// GPT-Live session, and OpenAI fixes the voice when the session starts.
        case chooseFirst
        /// The engine has no key and no sign-in, and no speech key stands in for it.
        case setUpFirst
    }

    /// What pays for a preview. Part of a clip's key, because GPT-Live's voices sound different on
    /// a ChatGPT sign-in, and a clip made with a key says nothing about the sign-in working.
    public enum Credential: Sendable, Hashable {
        case speechKey, apiKey, signIn, nous, gateway
    }

    /// GPT-Live's voices OpenAI's speech model has too (`gpt-4o-mini-tts`).
    public static let gptLiveVoicesWithSpeechTwin: Set<String> = ["marin", "cedar"]
    /// The speech model a GPT-Live voice previews with.
    public static let speechTwinModel = "gpt-4o-mini-tts"

    /// What the preview of a reply `voice` is made with. `savedProvider` and `savedVoice` are the
    /// profile's (`savedVoice` nil for the provider's default); `direct` is voice-config's speech
    /// side, used only when it is for the saved provider, so a preview never sends one provider's
    /// voice to another.
    public static func route(
        voice: String, savedProvider: String, savedVoice: String?, direct: VoiceConfig.Side?, text: String
    ) -> Route {
        let side = direct.flatMap { $0.isDirect && $0.provider == savedProvider ? $0 : nil }
        // An empty name is the provider's default, which voice-config resolves for the saved voice.
        let named = voice.trimmingCharacters(in: .whitespaces).isEmpty ? (side?.voice ?? "") : voice
        if let side, !named.isEmpty, let request = Request.make(side, voice: named, text: text) { return .direct(request) }
        return isSaved(voice, savedVoice) ? .gateway : .pickFirst
    }

    /// What the preview of a Live Voice is made with. `credential` is what the engine runs on, nil
    /// while it isn't set up. `sides` are voice-config's speech and transcription sides: either can
    /// hold the OpenAI or ElevenLabs key, whichever provider speaks the replies. `allowLocalHosts`
    /// is for the mock in Debug builds.
    public static func liveRoute(
        voice: String, engine: VoiceLiveEngine, credential: Credential?, chosenVoice: String?,
        sides: [VoiceConfig.Side], allowLocalHosts: Bool = false, text: String
    ) -> LiveRoute {
        if let request = speechTwin(voice: voice, engine: engine, sides: sides, allowLocalHosts: allowLocalHosts, text: text) {
            return .direct(request)
        }
        guard credential != nil else { return .setUpFirst }
        if engine == .gptLive, voice != chosenVoice { return .chooseFirst }
        return .sample
    }

    /// The request for the same voice at the provider's speech endpoint, or nil when the provider
    /// has no such voice there or the gateway hands out no key for it.
    static func speechTwin(
        voice: String, engine: VoiceLiveEngine, sides: [VoiceConfig.Side], allowLocalHosts: Bool, text: String
    ) -> Request? {
        let provider: String
        switch engine {
        case .gptLive where gptLiveVoicesWithSpeechTwin.contains(voice): provider = "openai"
        case .elevenLabsLive where isElevenLabsVoiceID(voice): provider = "elevenlabs"
        default: return nil
        }
        for var side in sides where side.isDirect && side.provider == provider {
            // Replies' speed and model aren't the live voice's.
            side.speed = nil
            side.model = nil
            if provider == "elevenlabs" {
                if let request = Request.elevenLabs(side, voice: voice, text: text) { return request }
            } else if isOpenAI(side.baseURL, allowLocalHosts: allowLocalHosts),
                      let request = Request.openAISpeech(side, voice: voice, text: text, model: speechTwinModel) {
                return request
            }
        }
        return nil
    }

    /// Whether an "openai" side's address is OpenAI's own. Either side can be pointed at a server
    /// of the person's own, on this machine too, which may not speak or may have other voices
    /// under these names. Hermes speaks through the Nous gateway itself, so that address never
    /// comes with a key.
    private static func isOpenAI(_ base: URL?, allowLocalHosts: Bool) -> Bool {
        guard let host = base?.host()?.lowercased() else { return false }
        return host == "api.openai.com" || (allowLocalHosts && VoiceLiveHosts.localHosts.contains(host))
    }

    /// ElevenLabs' speech endpoint takes a voice's id (20 letters and digits), not a name such as
    /// the live engine's default, "brian".
    static func isElevenLabsVoiceID(_ voice: String) -> Bool {
        voice.count == 20 && voice.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    /// Whether `voice` is the one the profile has saved; "" stands for the provider's default.
    public static func isSaved(_ voice: String, _ savedVoice: String?) -> Bool {
        voice.trimmingCharacters(in: .whitespaces) == (savedVoice ?? "").trimmingCharacters(in: .whitespaces)
    }

    /// One request to a provider's speech endpoint. The key isn't in it: `urlRequest(key:)`
    /// adds it for the one call.
    public struct Request: Sendable, Equatable {
        public var url: URL
        public var body: JSONValue
        /// The header the key goes in, and how it's written there.
        public var keyHeader: String
        public var keyPrefix: String

        static func make(_ side: VoiceConfig.Side, voice: String, text: String) -> Request? {
            switch side.wire {
            case "openai-speech": openAISpeech(side, voice: voice, text: text, model: side.model ?? speechTwinModel)
            case "elevenlabs-tts": elevenLabs(side, voice: voice, text: text)
            default: nil
            }
        }

        static func openAISpeech(_ side: VoiceConfig.Side, voice: String, text: String, model: String) -> Request? {
            guard let base = side.baseURL else { return nil }
            var body: [String: JSONValue] = [
                "model": .string(model), "voice": .string(voice), "input": .string(text), "response_format": .string("wav"),
            ]
            // The speed replies are spoken at, as voice-config resolves it (`tts.openai.speed`, then `tts.speed`).
            if let speed = side.speed, speed != 1 { body["speed"] = .number(min(4, max(0.25, speed))) }
            return Request(url: base.appending(path: "audio/speech"), body: .object(body), keyHeader: "Authorization", keyPrefix: "Bearer ")
        }

        static func elevenLabs(_ side: VoiceConfig.Side, voice: String, text: String) -> Request? {
            guard let base = side.baseURL, !voice.isEmpty else { return nil }
            return Request(
                url: base.appending(path: "text-to-speech").appending(path: voice),
                body: .object(["text": .string(text), "model_id": .string(side.model ?? "eleven_multilingual_v2")]),
                keyHeader: "xi-api-key", keyPrefix: "")
        }

        public func urlRequest(key: String, timeout: TimeInterval = 20) throws -> URLRequest {
            var request = URLRequest(url: url, timeoutInterval: timeout)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue(keyPrefix + key, forHTTPHeaderField: keyHeader)
            request.httpBody = try JSONEncoder.sortedCompact.encode(body)
            return request
        }

        /// The side this request was made for, whose key it needs. The address has to be that
        /// side's own, so a key never goes to another provider's server.
        public func side(in sides: [VoiceConfig.Side]) -> VoiceConfig.Side? {
            sides.first { side in
                guard side.isDirect, let base = side.baseURL else { return false }
                if keyHeader == "xi-api-key" {
                    return url.deletingLastPathComponent().path() == base.appending(path: "text-to-speech/").path()
                        && url.host() == base.host() && url.scheme == base.scheme && url.port == base.port
                }
                return url == base.appending(path: "audio/speech")
            }
        }
    }

    /// Why a preview didn't play.
    public enum Failure: Error, Sendable, Equatable {
        /// The provider answered with an error status, and its message when it sent one.
        case provider(status: Int, message: String?)
        /// The provider refused over a live socket, in its own words. A socket has no status.
        case refused(message: String)
        /// The provider answered with no audio.
        case noAudio
        /// The gateway's settings changed and hand out no key now.
        case noKey
    }

    /// The provider's own message in an error body.
    public static func providerMessage(in data: Data) -> String? {
        (try? JSONValue.decode(data)).flatMap { providerMessage(in: $0) }
    }

    /// The first line with words in a provider's error, from an answer's body or a live socket's
    /// frame: OpenAI's and Grok's `{"error": {"message"}}`, ElevenLabs' `{"detail": {"message"}}`
    /// or `{"detail": "…"}`, or a bare `{"message"}`.
    public static func providerMessage(in json: JSONValue) -> String? {
        let message = json["error"]?["message"]?.stringValue ?? json["detail"]?["message"]?.stringValue
            ?? json["detail"]?.stringValue ?? json["message"]?.stringValue
        return message?.split(whereSeparator: \.isNewline).lazy
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
    }

    /// Checks a provider's answer and says what kind of audio it is.
    public static func audio(from data: Data, status: Int, contentType: String?) throws(Failure) -> (data: Data, fileExtension: String) {
        guard (200..<300).contains(status) else { throw .provider(status: status, message: providerMessage(in: data)) }
        guard !data.isEmpty else { throw .noAudio }
        return (data, fileExtension(contentType: contentType, data: data))
    }

    /// The file extension for audio, from its type or its first bytes (WAV's `RIFF`, Ogg's
    /// `OggS`), MP3 otherwise.
    public static func fileExtension(contentType: String?, data: Data) -> String {
        let type = (contentType ?? "").lowercased()
        if type.contains("wav") || data.starts(with: Array("RIFF".utf8)) { return "wav" }
        if type.contains("ogg") || data.starts(with: Array("OggS".utf8)) { return "ogg" }
        if type.contains("aac") || type.contains("mp4") || type.contains("m4a") { return "m4a" }
        return "mp3"
    }

    /// The line a failed preview shows: "Couldn't play the preview." and the cause
    /// (`docs/errors.md` §9.4 `voice.botVoice`). `cause` is the short cause of any other error.
    public static func failureText(_ error: any Error, provider: String, cause: (any Error) -> String) -> String {
        let headline = String(localized: "Couldn't play the preview.")
        let reason: String
        switch error as? Failure {
        case .provider(let status, let message)?:
            if let message {
                reason = String(localized: "\(provider) said: \(message)")
            } else if status == 401 || status == 403 {
                reason = String(localized: "\(provider) didn't accept the gateway's key.")
            } else {
                reason = String(localized: "\(provider) answered \(HTTPURLResponse.localizedString(forStatusCode: status)) (\(String(status))).")
            }
        case .refused(let message)?:
            reason = String(localized: "\(provider) said: \(message)")
        case .noAudio?:
            reason = String(localized: "\(provider) sent no audio.")
        case .noKey?:
            reason = String(localized: "The gateway no longer hands out \(provider)'s key. Check Again.")
        case nil:
            reason = cause(error)
        }
        return headline + " " + reason
    }
}

// MARK: - Clips

extension VoicePreview {
    /// A spoken preview, ready to play.
    public struct Clip: Sendable, Equatable {
        public var data: Data
        public var fileExtension: String

        public init(data: Data, fileExtension: String) {
            self.data = data
            self.fileExtension = fileExtension
        }

        /// 16-bit mono PCM as a WAV file. Throws when the provider sent no sound.
        init(pcm16: Data, sampleRate: Int) throws(Failure) {
            guard !pcm16.isEmpty else { throw .noAudio }
            self.init(data: WAVFile.make(pcm: pcm16, sampleRate: sampleRate), fileExtension: "wav")
        }
    }

    /// What makes two previews the same clip.
    public struct ClipKey: Sendable, Hashable {
        /// The Live Voice engine or the replies provider.
        public var source: String
        public var voice: String
        public var credential: Credential
        /// The speed replies are read at; nil for a live voice.
        public var speed: Double?

        public init(engine: VoiceLiveEngine, voice: String, credential: Credential) {
            self.init(source: "live:\(engine.rawValue)", voice: voice, credential: credential, speed: nil)
        }

        public init(provider: String, voice: String, credential: Credential, speed: Double) {
            self.init(source: "replies:\(provider)", voice: voice, credential: credential, speed: speed)
        }

        private init(source: String, voice: String, credential: Credential, speed: Double?) {
            self.source = source
            self.voice = voice
            self.credential = credential
            self.speed = speed
        }
    }

    /// Previews already heard, so playing one again is instant and costs nothing. Kept in memory
    /// only; the clips heard longest ago go first when it's full.
    public struct ClipCache: Sendable {
        public let byteLimit: Int
        private var clips: [ClipKey: Clip] = [:]
        /// Least recently used first.
        private var order: [ClipKey] = []

        /// All 30 of Gemini's voices fit several times over: a sentence is about 150 KB.
        public init(byteLimit: Int = 16_000_000) {
            self.byteLimit = byteLimit
        }

        public var byteCount: Int { clips.values.reduce(0) { $0 + $1.data.count } }

        public mutating func clip(for key: ClipKey) -> Clip? {
            guard let clip = clips[key] else { return nil }
            order.removeAll { $0 == key }
            order.append(key)
            return clip
        }

        public mutating func store(_ clip: Clip, for key: ClipKey) {
            guard clip.data.count <= byteLimit else { return }
            clips[key] = clip
            order.removeAll { $0 == key }
            order.append(key)
            while byteCount > byteLimit, let oldest = order.first {
                order.removeFirst()
                clips[oldest] = nil
            }
        }
    }

    /// Follows the changes to a profile's saved voice, provider and speed. The gateway and GPT-Live
    /// speak whatever is saved at the moment they're asked, so a preview waits for a change that is
    /// on its way, and a clip is kept only when nothing changed while it was made.
    public struct VoiceChanges: Sendable {
        /// The settings a clip was made under.
        public struct Stamp: Sendable, Equatable {
            fileprivate let count: Int
        }

        private var pending = 0
        private var count = 0

        public init() {}

        public var isSaving: Bool { pending > 0 }

        /// Nil while a change is being saved: what the gateway would speak then is unknown.
        public var stamp: Stamp? { isSaving ? nil : Stamp(count: count) }

        /// A change was made here and is on its way to the gateway.
        public mutating func begin() {
            pending += 1
            count += 1
        }

        /// The gateway answered, whether it took the change or not.
        public mutating func end() {
            pending = max(0, pending - 1)
        }

        /// Whether a clip started at `stamp` was spoken with the settings its key names.
        public func holds(since stamp: Stamp?) -> Bool {
            stamp != nil && stamp == self.stamp
        }
    }

    /// Follows a live voice through its one sentence. GPT-Live sends no event when it stops
    /// talking, so the end is the first long enough silence after it was heard.
    public struct SentenceMeter: Sendable {
        public enum Phase: Sendable, Equatable {
            case waiting, speaking, finished
            /// Nothing was said in time.
            case silent
        }

        /// Longer than the pause after a comma, short enough that the call ends right away.
        static let endingSilence: TimeInterval = 0.9
        /// How long the voice may take to start.
        static let patience: TimeInterval = 10
        /// A voice that rambles on is cut off: a sentence takes about three seconds.
        static let longest: TimeInterval = 8

        public private(set) var phase = Phase.waiting
        private var waited: TimeInterval = 0
        private var spoken: TimeInterval = 0
        private var quiet: TimeInterval = 0

        public init() {}

        @discardableResult
        public mutating func hear(sound: Bool, for seconds: TimeInterval) -> Phase {
            switch phase {
            case .waiting:
                if sound {
                    phase = .speaking
                    spoken = seconds
                } else {
                    waited += seconds
                    if waited >= Self.patience { phase = .silent }
                }
            case .speaking:
                spoken += seconds
                quiet = sound ? 0 : quiet + seconds
                if quiet >= Self.endingSilence || spoken >= Self.longest { phase = .finished }
            case .finished, .silent:
                break
            }
            return phase
        }

        /// Whether 16-bit PCM holds a voice and not line noise (about -44 dB).
        public static func isSound(_ pcm16: Data) -> Bool {
            let count = pcm16.count / 2
            guard count > 0 else { return false }
            let energy = pcm16.withUnsafeBytes { raw in
                (0..<count).reduce(0.0) { sum, index in
                    let sample = Double(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: index * 2, as: Int16.self)))
                    return sum + sample * sample
                }
            }
            return (energy / Double(count)).squareRoot() > 200
        }
    }

    /// The sentence out of a live call's sound: starts when the voice does and leaves out the
    /// silence before it.
    public struct SentenceRecording: Sendable {
        public let sampleRate: Int
        public private(set) var meter = SentenceMeter()
        private var pcm = Data()

        public init(sampleRate: Int) {
            self.sampleRate = sampleRate
        }

        /// Adds the next stretch of 16-bit mono PCM, in slices of 20 ms.
        @discardableResult
        public mutating func append(_ pcm16: Data) -> SentenceMeter.Phase {
            let slice = max(2, sampleRate / 50 * 2)
            var rest = pcm16[...]
            while !rest.isEmpty, meter.phase == .waiting || meter.phase == .speaking {
                let part = Data(rest.prefix(slice))
                rest = rest.dropFirst(slice)
                meter.hear(sound: SentenceMeter.isSound(part), for: Double(part.count / 2) / Double(sampleRate))
                if meter.phase == .speaking || meter.phase == .finished { pcm.append(part) }
            }
            return meter.phase
        }

        public func clip() throws(Failure) -> Clip { try Clip(pcm16: pcm, sampleRate: sampleRate) }
    }
}

// MARK: - Live samples

/// The vendor socket a live sample is spoken over. `VendorWebSocket` in the app, a script in tests.
public protocol VoiceSampleSocket: Sendable {
    func connect() async throws
    func send(_ frame: JSONValue) async throws
    func events() -> AsyncStream<VendorWebSocket.Event>
    func hangUp() async
}

extension VendorWebSocket: VoiceSampleSocket {
    public func hangUp() { close() }
}

/// Says one sentence in a voice that only exists in a live session, and ends the session
/// (`docs/voice.md` §6). Grok Voice, Gemini Live and ElevenLabs are recorded here from their
/// socket. GPT-Live's sound comes over WebRTC, so the app records it inside `withGPTLiveSession`,
/// which opens the session and gives it back.
///
/// A live session costs money or allowance for as long as it's open, so every way out ends it:
/// the sentence is over, the preview was stopped, it failed, or it took longer than `timeout`.
/// The next one waits in `LivePreviewSessions` until the last is over.
public struct LiveVoicePreviewEngine: Sendable {
    public typealias OpenSession = @Sendable (VoiceLiveRequest) async throws -> VoiceLiveAnswer
    public typealias Release = @Sendable (_ releaseID: String) async -> Void
    public typealias OpenSocket = @Sendable (VoiceLiveSocketAnswer) throws -> any VoiceSampleSocket

    /// How long Grok Voice and ElevenLabs may take to confirm the voice before the sentence is
    /// sent anyway, as in a call (`RealtimeSocketTalk`).
    static let settingsGrace: Duration = .seconds(3)
    /// The longest sentence kept, in seconds.
    static let longest = 8

    let openSession: OpenSession
    let release: Release
    let openSocket: OpenSocket
    let timeout: Duration
    /// How long the gateway may take to end a session, as after a call (`RealtimeTalk`).
    let releaseLimit: Duration
    /// How long a preview waits for the one before it to be over.
    let sessionWait: Duration
    let sessions: LivePreviewSessions

    public init(timeout: Duration = .seconds(20), releaseLimit: Duration = .seconds(25), sessionWait: Duration = .seconds(5),
                sessions: LivePreviewSessions = LivePreviewSessions(), openSession: @escaping OpenSession,
                release: @escaping Release, openSocket: @escaping OpenSocket) {
        self.timeout = timeout
        self.releaseLimit = releaseLimit
        self.sessionWait = sessionWait
        self.sessions = sessions
        self.openSession = openSession
        self.release = release
        self.openSocket = openSocket
    }

    /// Previews over a profile's own gateway. `allowLocalHosts` is for the mock in Debug builds.
    public init(backend: BackendClient, profile: String?, allowLocalHosts: Bool, sessions: LivePreviewSessions,
                release: @escaping Release) {
        self.init(
            sessions: sessions,
            openSession: { try await backend.voiceLiveSession($0, profile: profile, allowLocalHosts: allowLocalHosts) },
            release: release,
            openSocket: { answer in
                guard VoiceLiveHosts.allows(answer.url, engine: answer.engine, allowLocal: allowLocalHosts) else {
                    throw VoiceLiveError.hostNotAllowed(answer.engine)
                }
                return try VendorWebSocket(answer: answer, allowLocalHosts: allowLocalHosts)
            })
    }

    // MARK: Over a socket

    /// The sentence in `voice`, recorded from a session of its own.
    public func sample(engine: VoiceLiveEngine, voice: String, text: String) async throws -> VoicePreview.Clip {
        try await sessions.start(after: sessionWait)
        do {
            let clip = try await record(engine: engine, voice: voice, text: text)
            await sessions.end()
            return clip
        } catch {
            await sessions.end()
            throw error
        }
    }

    private func record(engine: VoiceLiveEngine, voice: String, text: String) async throws -> VoicePreview.Clip {
        let answer = try await openSession(VoiceLiveRequest(engine: engine, voice: voice, noSearch: true))
        try Task.checkCancellation()
        guard case .socket(let answer) = answer, answer.engine == engine else { throw VoiceLiveError.noAnswer(engine) }
        let socket = try openSocket(answer)
        do {
            let clip = try await Self.within(timeout) {
                try await Self.record(answer, on: socket, voice: voice, text: text)
            }
            await socket.hangUp()
            return clip
        } catch {
            await socket.hangUp()
            throw error
        }
    }

    private static func record(
        _ answer: VoiceLiveSocketAnswer, on socket: any VoiceSampleSocket, voice: String, text: String
    ) async throws -> VoicePreview.Clip {
        try await socket.connect()
        // Listening starts before the first frame goes out, so no answer is missed.
        let events = socket.events()
        try await socket.send(openingFrame(answer, voice: voice))
        let sentence = Sentence(frames: sentenceFrames(engine: answer.engine, text: text), socket: socket)
        let grace = Task {
            guard answer.engine != .geminiLive else { return }
            try await Task.sleep(for: settingsGrace)
            try await sentence.send()
        }
        defer { grace.cancel() }

        var pcm = Data()
        var sampleRate = RealtimeSocketWire.sampleRates(for: answer.engine, sessionUpdate: answer.sessionUpdate).output
        for await event in events {
            guard case .message(let json) = event else { break }
            for step in steps(json, engine: answer.engine) {
                switch step {
                case .ready:
                    try await sentence.send()
                case .sound(let data, let rate):
                    if let rate { sampleRate = rate }
                    pcm.append(data)
                case .finished:
                    // A turn can end before the sentence was said: wait for the one with sound.
                    if !pcm.isEmpty { return try VoicePreview.Clip(pcm16: pcm, sampleRate: sampleRate) }
                case .refused(let message):
                    throw message.map { VoicePreview.Failure.refused(message: $0) } ?? .noAudio
                }
            }
            if pcm.count >= sampleRate * 2 * longest { return try VoicePreview.Clip(pcm16: pcm, sampleRate: sampleRate) }
        }
        try Task.checkCancellation()
        throw VoiceLiveError.noAnswer(answer.engine)
    }

    private enum Step { case ready, sound(Data, rate: Int?), finished, refused(String?) }

    private static func steps(_ json: JSONValue, engine: VoiceLiveEngine) -> [Step] {
        if engine == .geminiLive {
            return GeminiLiveWire.decode(json).compactMap { event in
                switch event {
                case .setupComplete: .ready
                case .outputAudio(let pcm, let rate): .sound(pcm, rate: rate)
                case .generationComplete, .turnComplete: .finished
                default: nil
                }
            }
        }
        return switch RealtimeSocketWire.decode(json) {
        case .sessionUpdated: [.ready]
        case .outputAudioDelta(_, let pcm): [.sound(pcm, rate: nil)]
        case .outputAudioDone, .responseDone: [.finished]
        case .error(_, let message, _): [.refused(message)]
        default: []
        }
    }

    /// The sentence goes out once, when the voice is confirmed or the grace is up.
    private actor Sentence {
        private var frames: [JSONValue]
        private let socket: any VoiceSampleSocket

        init(frames: [JSONValue], socket: any VoiceSampleSocket) {
            self.frames = frames
            self.socket = socket
        }

        func send() async throws {
            let unsent = frames
            frames = []
            for frame in unsent { try await socket.send(frame) }
        }
    }

    // MARK: Frames

    /// The first frame, with the previewed voice in it. Hermes puts the asked voice in Gemini's
    /// session only; Grok Voice and ElevenLabs take theirs from the settings the app sends.
    static func openingFrame(_ answer: VoiceLiveSocketAnswer, voice: String) -> JSONValue {
        if answer.engine == .geminiLive {
            return GeminiLiveWire.setupFrame(
                model: answer.model ?? VoiceLiveEngine.geminiLive.defaultModel, voice: voice, noSearch: true)
        }
        let update = answer.sessionUpdate ?? .object(["type": .string("session.update"), "session": .object([:])])
        let path = answer.engine == .elevenLabsLive ? ["session", "audio", "output", "voice"] : ["session", "voice"]
        return setting(update, at: path[...], to: .string(voice))
    }

    private static func setting(_ json: JSONValue, at path: ArraySlice<String>, to value: JSONValue) -> JSONValue {
        guard let key = path.first else { return value }
        var fields: [String: JSONValue] = if case .object(let fields) = json { fields } else { [:] }
        fields[key] = setting(fields[key] ?? .object([:]), at: path.dropFirst(), to: value)
        return .object(fields)
    }

    /// The frames that make a socket engine say `text` word for word.
    static func sentenceFrames(engine: VoiceLiveEngine, text: String) -> [JSONValue] {
        guard engine == .geminiLive else { return RealtimeSocketWire.speakVerbatimFrames(engine: engine, text: text) }
        // Gemini has no frame for given words, so it's asked.
        let ask = "Read this out loud exactly as written, then stop: \(text)"
        return [.object(["clientContent": .object([
            "turns": .array([.object(["role": .string("user"), "parts": .array([.object(["text": .string(ask)])])])]),
            "turnComplete": .bool(true),
        ])])]
    }

    /// The events that make GPT-Live say `text`. OpenAI's own API reads instructions out word for
    /// word; a ChatGPT sign-in speaks what arrives as commentary (`VoiceLiveWire`).
    public static func gptLiveSentenceEvents(text: String, protocol wire: VoiceLiveProtocol) -> [JSONValue] {
        let event: JSONValue = switch wire {
        case .live:
            .object([
                "type": .string("session.instructions.append"),
                "event_id": .string("preview"),
                "delegation_id": .null,
                "content": .string("Read the following exactly, without an introduction or explanation: <say>\(text)</say>"),
            ])
        case .framelessBidi:
            .object(["type": .string("session.commentary.append"), "event_id": .string("preview"), "content": .string(text)])
        }
        return VoiceLiveWire.encode(event, protocol: wire)
    }

    // MARK: Over WebRTC

    /// Opens a GPT-Live session for `sdp`, runs `body` with its answer, and ends the session however
    /// `body` ends: `hangUp` closes this side first, so nothing is heard after a stop, and then the
    /// session is given back. Nothing waits for that, so a clip plays at once. A preview stopped
    /// while the gateway is still opening its session waits for the answer, because only the answer
    /// names the session to give back.
    public func withGPTLiveSession<Output: Sendable>(
        sdp: String, hangUp: @Sendable () async -> Void, _ body: @Sendable (VoiceLiveWebRTCAnswer) async throws -> Output
    ) async throws -> Output {
        try await sessions.start(after: sessionWait)
        var releaseID: String?
        do {
            let openSession = openSession
            let opening = Task { try await openSession(VoiceLiveRequest(engine: .gptLive, sdp: sdp)) }
            guard case .webRTC(let answer) = try await opening.value else { throw VoiceLiveError.noAnswer(.gptLive) }
            releaseID = answer.releaseID
            try Task.checkCancellation()
            let output = try await body(answer)
            await hangUp()
            await giveBack(releaseID)
            return output
        } catch {
            await hangUp()
            await giveBack(releaseID)
            throw error
        }
    }

    /// Starts giving the session back, in a task of its own: a stopped preview's task can send
    /// nothing more. `sessions` hears when it's done, or when the gateway took too long.
    private func giveBack(_ releaseID: String?) async {
        guard let releaseID, !releaseID.isEmpty else { return await sessions.end() }
        let (release, limit, sessions) = (release, releaseLimit, sessions)
        Task {
            let sending = Task { await release(releaseID) }
            let cap = Task {
                try await Task.sleep(for: limit)
                sending.cancel()
            }
            await sending.value
            cap.cancel()
            await sessions.end()
        }
    }

    /// `body`'s result, or `noAudio` when it takes longer than `limit`.
    public static func within<Output: Sendable>(
        _ limit: Duration, _ body: @escaping @Sendable () async throws -> Output
    ) async throws -> Output {
        try await withThrowingTaskGroup(of: Output.self) { group in
            group.addTask(operation: body)
            group.addTask {
                try await Task.sleep(for: limit)
                throw VoicePreview.Failure.noAudio
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw VoicePreview.Failure.noAudio }
            return first
        }
    }
}

/// The live sessions previews have open or are still giving back. A preview waits here for the one
/// before it, so two never run side by side, and never waits longer than its bound.
public actor LivePreviewSessions {
    private var open = 0

    public init() {}

    /// Counts a new session in, once the ones before it are over or `limit` has passed.
    func start(after limit: Duration) async throws {
        try await settle(within: limit)
        open += 1
    }

    func end() {
        open = max(0, open - 1)
    }

    /// Returns when no session is open, or after `limit`.
    func settle(within limit: Duration) async throws {
        let deadline = ContinuousClock.now + limit
        while open > 0, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        try Task.checkCancellation()
    }
}
