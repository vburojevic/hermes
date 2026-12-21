import Foundation

// The gateway's audio routes (`docs/voice.md` §10), all on the backend (`hermes serve`,
// `hermes_cli/web_routers/audio.py`): the API server has none. Scoped to a Bot with `?profile=`.

/// `GET /api/audio/voice-live/status`: which live voice engine a call mounts and whether each
/// can run (`speech/voice/live_engines.py` `resolve_voice_live_status`). Hermes before 1.0.3 sends
/// only the top-level fields, for GPT-Live; the GPT-Live row is made from them then.
public struct VoiceLiveStatus: Sendable, Equatable {
    /// One engine's readiness under the profile's keys. Never carries a credential.
    public struct Engine: Sendable, Equatable {
        public var available: Bool
        /// Why it can't run ("no Gemini API key (set GEMINI_API_KEY, …)").
        public var reason: String?
        public var model: String?
        public var voice: String?
        /// What the call would run on ("ChatGPT sign-in", "OpenAI API key").
        public var source: String?
        /// The configured credential choice: `auto`, `subscription`, `api_key` or `nous`.
        public var auth: String?
        public var hasSubscription: Bool
        public var hasAPIKey: Bool
        /// Nous credits, for engines that take them (GPT-Live); nil where they don't apply.
        public var hasNous: Bool?
        /// GPT-Live's Nous sign-in: `ready`, `refresh` (expired; the next call refreshes it) or nil.
        public var nousLogin: String?

        public init(available: Bool, reason: String? = nil, model: String? = nil, voice: String? = nil,
                    source: String? = nil, auth: String? = nil, hasSubscription: Bool = false,
                    hasAPIKey: Bool = false, hasNous: Bool? = nil, nousLogin: String? = nil) {
            self.available = available
            self.reason = reason
            self.model = model
            self.voice = voice
            self.source = source
            self.auth = auth
            self.hasSubscription = hasSubscription
            self.hasAPIKey = hasAPIKey
            self.hasNous = hasNous
            self.nousLogin = nousLogin
        }

        init(json: JSONValue) {
            available = json["available"]?.boolValue ?? false
            reason = json["reason"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
            model = json["model"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
            voice = json["voice"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
            source = json["source"]?.stringValue
            auth = json["auth"]?.stringValue
            hasSubscription = json["credentials"]?["subscription"]?.boolValue ?? false
            hasAPIKey = json["credentials"]?["api_key"]?.boolValue ?? false
            hasNous = json["credentials"]?["nous"]?.boolValue
            nousLogin = json["nous_login"]?.stringValue
        }

        /// The call runs on Nous credits (billed per second), not the person's own key or plan.
        public var runsOnNous: Bool { auth == "nous" || (hasNous == true && !hasSubscription && !hasAPIKey) }
    }

    /// The configured choice (`auto`, `chained` or an engine), or nil from Hermes before 1.0.3.
    public var selected: String?
    /// The mode the next call mounts, with `auto` resolved: `chained` (Hermes Voice) or an engine.
    public var mode: String
    public var available: Bool
    /// Why it isn't available ("no OpenAI API key (…)").
    public var reason: String?
    public var model: String?
    public var voice: String?
    /// The voice says `voice.greeting` once the call connects.
    public var greeting: Bool
    /// Every engine's row. From Hermes before 1.0.3, only GPT-Live's, made from the top level.
    public var engines: [VoiceLiveEngine: Engine]
    /// Hermes sent `engines`: it runs Grok, Gemini and ElevenLabs (v1.0.3+).
    public var listsEngines: Bool
    /// Hermes ends a GPT-Live session on hang-up (`POST /api/audio/voice-live/release`, added in
    /// Hermes 1.0.4). Gated on `release_id` presence rather than `engines`, which v1.0.3 also sends.
    public var supportsRelease: Bool

    public init(mode: String, available: Bool, reason: String? = nil, model: String? = nil, voice: String? = nil,
                selected: String? = nil, greeting: Bool = false, engines: [VoiceLiveEngine: Engine]? = nil,
                supportsRelease: Bool = false) {
        self.mode = mode
        self.available = available
        self.reason = reason
        self.model = model
        self.voice = voice
        self.selected = selected
        self.greeting = greeting
        self.listsEngines = engines != nil
        if let engines {
            self.engines = engines
        } else {
            // Legacy Hermes before 1.0.3 sends only top-level fields. When `mode == "chained"`,
            // top-level `available: true` means Hermes Voice is available, never that GPT-Live has
            // an OpenAI API key.
            let isGPTLive = mode == VoiceLiveEngine.gptLive.rawValue
            let gptAvailable = isGPTLive ? available : false
            let gptReason = isGPTLive ? reason : nil
            self.engines = [.gptLive: Engine(available: gptAvailable, reason: gptReason, model: model, voice: voice,
                                             hasAPIKey: gptAvailable)]
        }
        self.supportsRelease = supportsRelease
    }

    init(json: JSONValue) {
        mode = json["mode"]?.stringValue ?? "chained"
        available = json["available"]?.boolValue ?? false
        reason = json["reason"]?.stringValue
        model = json["model"]?.stringValue
        voice = json["voice"]?.stringValue
        selected = json["selected"]?.stringValue
        greeting = json["greeting"]?.boolValue ?? false
        supportsRelease = json["release_id"]?.stringValue.map { !$0.isEmpty } ?? (json["release_id"]?.boolValue ?? false)
        if case .object(let rows)? = json["engines"] {
            listsEngines = true
            engines = Dictionary(uniqueKeysWithValues: rows.compactMap { name, row in
                VoiceLiveEngine(rawValue: name).map { ($0, Engine(json: row)) }
            })
        } else {
            // Hermes 0.21.6 to 1.0.2: one engine, described by the top level. When `mode == "chained"`,
            // top-level `available: true` means Hermes Voice is available, never that GPT-Live has
            // an OpenAI API key.
            listsEngines = false
            if mode == VoiceLiveEngine.gptLive.rawValue {
                var row = Engine(json: json)
                row.hasAPIKey = row.hasAPIKey || available
                engines = [.gptLive: row]
            } else {
                engines = [.gptLive: Engine(available: false, reason: nil, model: model, voice: voice, hasAPIKey: false)]
            }
        }
    }

    /// The engine the next call mounts, or nil for Hermes Voice (`chained`).
    public var engine: VoiceLiveEngine? { VoiceLiveEngine(rawValue: mode) }

    /// The next call runs on a live engine that can start.
    public var isLive: Bool { engine != nil && available }

    /// The gateway is set up for Realtime (GPT-Live) and can run it.
    public var isRealtime: Bool { mode == VoiceLiveEngine.gptLive.rawValue && available }
}

/// `GET /api/audio/voice-config`: whether the device may talk to the speech providers directly.
/// The keys it carries live in memory for one call: they're never stored, shown or logged, and
/// `description` leaves them out (`docs/voice.md` §6, §8).
public struct VoiceConfig: Sendable, CustomStringConvertible {
    public struct Side: Sendable {
        /// `direct` or `relay`.
        public var mode: String
        /// Why it relays ("no credentials", "local provider").
        public var reason: String?
        /// How to call the provider: `openai-speech`, `elevenlabs-tts`, `openai-multipart`…
        public var wire: String?
        public var provider: String?
        public var baseURL: URL?
        public var model: String?
        public var voice: String?
        public var speed: Double?
        public var streaming: Bool
        fileprivate var key: RedactedKey?

        init(json: JSONValue?) {
            mode = json?["mode"]?.stringValue ?? "relay"
            reason = json?["reason"]?.stringValue
            wire = json?["wire"]?.stringValue
            provider = json?["provider"]?.stringValue
            baseURL = json?["base_url"]?.stringValue.flatMap(URL.init(string:))
            model = json?["model"]?.stringValue
            voice = json?["voice"]?.stringValue
            speed = json?["speed"]?.doubleValue
            streaming = json?["streaming"]?.boolValue ?? false
            key = json?["api_key"]?.stringValue.map(RedactedKey.init)
        }

        public var isDirect: Bool { mode == "direct" && key != nil && baseURL != nil }

        /// What the gateway does for this side, without the key (`VoiceFacts`).
        public var verdict: VoiceVerdict { VoiceVerdict(mode: mode, provider: provider, reason: reason) }

        /// The provider key, for the one request that needs it.
        public func withKey<T>(_ body: (String) throws -> T) rethrows -> T? {
            guard let key else { return nil }
            return try body(key.value)
        }
    }

    public var stt: Side
    public var tts: Side

    init(json: JSONValue) {
        stt = Side(json: json["stt"])
        tts = Side(json: json["tts"])
    }

    public var description: String {
        "VoiceConfig(stt: \(stt.mode) \(stt.provider ?? "-"), tts: \(tts.mode) \(tts.provider ?? "-"))"
    }
}

/// A provider key that prints, dumps and reflects as "<redacted>".
struct RedactedKey: Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    let value: String

    var description: String { "<redacted>" }
    var debugDescription: String { "<redacted>" }
    var customMirror: Mirror { Mirror(self, children: []) }
}

/// One ElevenLabs voice (`GET /api/audio/elevenlabs/voices`).
public struct ElevenLabsVoice: Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    /// "Name (category)".
    public var label: String
}

extension BackendClient {
    static func audioProfileItems(_ profile: String?) -> [URLQueryItem] {
        guard let profile, !profile.isEmpty else { return [] }
        return [URLQueryItem(name: "profile", value: profile)]
    }

    public func voiceLiveStatus(profile: String?) async throws -> VoiceLiveStatus {
        VoiceLiveStatus(json: try await rest("api/audio/voice-live/status", query: Self.audioProfileItems(profile)))
    }

    public func voiceConfig(profile: String?) async throws -> VoiceConfig {
        VoiceConfig(json: try await rest("api/audio/voice-config", query: Self.audioProfileItems(profile)))
    }

    /// Starts a Realtime session: the gateway calls OpenAI with its own key and hands back the
    /// SDP answer. `history` is the recent chat as GPT-Live items.
    public func voiceLiveSession(offer: String, history: [JSONValue], profile: String?) async throws -> String {
        let body: JSONValue = .object(["sdp": .string(offer), "history": .array(history)])
        let json = try await rest("api/audio/voice-live/session", method: "POST", query: Self.audioProfileItems(profile), body: body)
        guard let answer = json["transport"]?["sdp"]?.stringValue ?? json["sdp"]?.stringValue else {
            throw Failure.http(502, "Realtime didn't answer the call.")
        }
        return answer
    }

    /// The whole sentence as one audio file (`POST /api/audio/speak`), for providers or moments
    /// where streaming fell back.
    public func speak(_ text: String, profile: String?) async throws -> (data: Data, mimeType: String) {
        let json = try await rest("api/audio/speak", method: "POST", query: Self.audioProfileItems(profile), body: .object(["text": .string(text)]))
        guard let url = json["data_url"]?.stringValue, let comma = url.firstIndex(of: ","),
              let data = Data(base64Encoded: String(url[url.index(after: comma)...])) else {
            throw Failure.http(500, "Invalid TTS response")
        }
        return (data, json["mime_type"]?.stringValue ?? "audio/mpeg")
    }

    /// The gateway's speech to text for a whole recording (`POST /api/audio/transcribe`): a
    /// voice message the device couldn't make out (`docs/voice.md` §2). "" when no speech was heard.
    /// A long recording on a local model can take minutes: `timeout` gives it them.
    public func transcribe(_ audio: Data, mimeType: String, profile: String?, timeout: TimeInterval? = nil) async throws -> String {
        let json = try await rest("api/audio/transcribe", method: "POST", query: Self.audioProfileItems(profile), body: .object([
            "data_url": .string("data:\(mimeType);base64,\(audio.base64EncodedString())"),
            "mime_type": .string(mimeType),
        ]), timeout: timeout)
        return json["transcript"]?.stringValue ?? ""
    }

    /// Keeps the gateway's speech engine warm while a call or a reply is open
    /// (`POST /api/audio/tts-lease`). Failures don't matter: speech still works, just slower.
    public func ttsLease(_ lease: String, active: Bool, profile: String?) async {
        _ = try? await rest("api/audio/tts-lease", method: "POST", query: Self.audioProfileItems(profile),
                            body: .object(["lease": .string(lease), "active": .bool(active)]))
    }

    public func elevenLabsVoices(profile: String?) async throws -> (available: Bool, voices: [ElevenLabsVoice]) {
        let json = try await rest("api/audio/elevenlabs/voices", query: Self.audioProfileItems(profile))
        guard case .array(let rows)? = json["voices"] else { return (json["available"]?.boolValue ?? false, []) }
        let voices = rows.compactMap { row -> ElevenLabsVoice? in
            guard let id = row["voice_id"]?.stringValue else { return nil }
            let name = row["name"]?.stringValue ?? id
            return ElevenLabsVoice(id: id, name: name, label: row["label"]?.stringValue ?? name)
        }
        return (json["available"]?.boolValue ?? !voices.isEmpty, voices)
    }

    /// Writes part of a Bot's config (`PUT /api/config?profile=`), deep-merged by the gateway:
    /// its voice (`tts.provider`, `tts.<provider>.voice`, `voice.gpt_live.voice`).
    public func updateConfig(_ partial: JSONValue, profile: String?) async throws {
        var body: [String: JSONValue] = ["config": partial]
        if let profile, !profile.isEmpty { body["profile"] = .string(profile) }
        _ = try await rest("api/config", method: "PUT", query: Self.audioProfileItems(profile), body: .object(body))
    }

    /// A Bot's config (`GET /api/config?profile=`), for its current voice. Keys in it are never
    /// read by the app.
    public func config(profile: String?) async throws -> JSONValue {
        try await rest("api/config", query: Self.audioProfileItems(profile))
    }

    /// One sentence in the Bot's voice, as it's synthesised (`WS /api/audio/speak-stream`).
    public func speakStream(_ text: String, profile: String?) async throws -> SpeakStream {
        let task = try await webSocket(path: "api/audio/speak-stream", query: Self.audioProfileItems(profile))
        return SpeakStream(task: task, text: text)
    }

    /// One spoken turn transcribed by the gateway as it's said (`WS /api/audio/transcribe-stream`).
    public func transcribeStream(profile: String?) async throws -> TranscribeStream {
        let task = try await webSocket(path: "api/audio/transcribe-stream", query: Self.audioProfileItems(profile))
        return TranscribeStream(task: task)
    }

    /// The URL and headers to play a gateway file (`GET /api/files/stream?path=`; Range works,
    /// header auth only). `profile` scopes it to a Bot.
    public func fileStreamRequest(path: String, profile: String? = nil) -> URLRequest {
        var url = baseURL.appending(path: "api/files/stream")
        url.append(queryItems: [URLQueryItem(name: "path", value: path)] + Self.audioProfileItems(profile))
        var request = URLRequest(url: url)
        for (name, value) in authorizationHeaders() { request.setValue(value, forHTTPHeaderField: name) }
        GatewayAccessRegistry.shared.prepare(&request)
        return request
    }

    /// One stretch of a gateway video (`GET /api/files/stream?path=&profile=` with `Range`), held
    /// in memory for the player (docs/widgets.md §9.3). A server that ignores Range and answers
    /// 200 with the whole file is sliced here, so the caller always gets the stretch it asked for.
    public func fileStreamRange(path: String, profile: String?, range: ByteRange) async throws -> GatewayFileRange {
        let query = [URLQueryItem(name: "path", value: path)] + Self.audioProfileItems(profile)
        let (data, response) = try await restResponse("api/files/stream", query: query, headers: ["Range": range.header])
        return GatewayFileRange(asked: range, data: data, response: response)
    }

    /// Downloads a gateway file for playing (voice messages and agent audio are small enough to
    /// keep: 10 minutes at 32 kbps is about 2.4 MB).
    public func downloadFile(path: String) async throws -> Data {
        let (data, _) = try await restData("api/files/stream", query: [URLQueryItem(name: "path", value: path)])
        return data
    }
}

/// What a Range read of a media file answered: the bytes from `start`, the file's type and its
/// whole size when the server said.
public struct GatewayFileRange: Sendable {
    public let data: Data
    public let contentType: String?
    public let start: Int64
    public let total: Int64?

    public init(data: Data, contentType: String?, start: Int64, total: Int64?) {
        self.data = data
        self.contentType = contentType
        self.start = start
        self.total = total
    }

    /// Reads a 206 by its `Content-Range`, and slices a 200 (the whole file) to the stretch asked.
    public init(asked range: ByteRange, data: Data, response: HTTPURLResponse) {
        let type = response.value(forHTTPHeaderField: "Content-Type")
        if response.statusCode == 206, let header = response.value(forHTTPHeaderField: "Content-Range"),
           let answered = ContentRange(header: header) {
            self.init(data: data, contentType: type, start: answered.start, total: answered.total)
            return
        }
        let total = Int64(data.count)
        let start = min(range.start, total), end = min(range.end + 1, total)
        self.init(data: data.subdata(in: Int(start)..<Int(end)), contentType: type, start: start, total: total)
    }
}

/// `WS /api/audio/speak-stream` for one sentence: send `{text, done}`, then `start
/// {sample_rate}`, int16 little-endian mono PCM frames and `end` come back. `fallback` means the
/// provider couldn't stream: use `speak`. Barge-in sends `{stop}`.
public actor SpeakStream {
    public enum Event: Sendable, Equatable {
        case start(sampleRate: Double)
        /// Whole samples, little-endian int16 mono.
        case pcm(Data)
        case end
        case fallback
    }

    private let task: URLSessionWebSocketTask
    private let text: String
    private var stopped = false

    init(task: URLSessionWebSocketTask, text: String) {
        self.task = task
        self.text = text
    }

    /// Sends the sentence and yields what comes back until `end`, `fallback` or a close.
    public nonisolated func events() -> AsyncThrowingStream<Event, any Error> {
        AsyncThrowingStream { continuation in
            let work = Task {
                do {
                    try await self.run(continuation)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { reason in
                work.cancel()
                if case .cancelled = reason { Task { await self.stop() } }
            }
        }
    }

    /// Barge-in: the server stops synthesising, and the socket closes.
    public func stop() async {
        guard !stopped else { return }
        stopped = true
        try? await task.send(.string(#"{"stop":true}"#))
        task.cancel(with: .normalClosure, reason: nil)
    }

    private func run(_ continuation: AsyncThrowingStream<Event, any Error>.Continuation) async throws {
        task.resume()
        let request = JSONValue.object(["text": .string(text), "done": .bool(true)])
        try await task.send(.string(String(decoding: try JSONEncoder().encode(request), as: UTF8.self)))
        var assembler = PCMAssembler()
        while !Task.isCancelled {
            let message = try await task.receive()
            switch message {
            case .data(let data):
                let samples = assembler.append(data)
                if !samples.isEmpty { continuation.yield(.pcm(samples)) }
            case .string(let string):
                guard let event = try Self.event(string) else { continue }
                continuation.yield(event)
                if event == .end || event == .fallback {
                    task.cancel(with: .normalClosure, reason: nil)
                    return
                }
            @unknown default:
                continue
            }
        }
    }

    /// A text frame from the server: `nil` for one the app doesn't know. An `error` frame throws
    /// with its words, so the player falls back instead of hearing a clean end with no audio.
    /// Hermes doesn't send one today (its speak-stream sends `fallback` or closes), but a sentence
    /// must never end silently if it starts to.
    public static func event(_ text: String) throws -> Event? {
        guard let json = JSONValue.parse(Data(text.utf8)) else { return nil }
        switch json["type"]?.stringValue {
        case "start": return .start(sampleRate: json["sample_rate"]?.doubleValue ?? 24_000)
        case "end": return .end
        case "fallback": return .fallback
        case "error":
            let message = json["message"]?.stringValue ?? json["detail"]?.stringValue
            throw BackendClient.Failure.http(500, message)
        default: return nil
        }
    }
}

/// `WS /api/audio/transcribe-stream` for one utterance (Hermes's `transcription_streaming`):
/// `{sample_rate}` first, then little-endian int16 mono PCM, then `{eos}`. `partial {text}` (all
/// heard so far) comes back as it's heard, `final {transcript}` after `eos`, or `error {message}`.
/// Closing early cancels it. The device decides when a turn ends: one socket per turn.
public actor TranscribeStream {
    public enum Event: Sendable, Equatable {
        case partial(String)
        case final(String)
        case failed(String)
    }

    private let task: URLSessionWebSocketTask
    private var closed = false

    init(task: URLSessionWebSocketTask) {
        self.task = task
    }

    /// Opens the socket and tells the gateway the audio's rate (8–48 kHz).
    public func start(sampleRate: Int) async throws {
        task.resume()
        try await task.send(.string(#"{"sample_rate":\#(sampleRate)}"#))
    }

    public func send(_ pcm: Data) async throws {
        guard !closed, !pcm.isEmpty else { return }
        try await task.send(.data(pcm))
    }

    /// The turn is over: the gateway answers with `final`.
    public func finish() async throws {
        guard !closed else { return }
        try await task.send(.string(#"{"eos":true}"#))
    }

    /// Drops the turn: Hermes cancels when the socket closes.
    public func cancel() {
        guard !closed else { return }
        closed = true
        task.cancel(with: .normalClosure, reason: nil)
    }

    /// What comes back, until `final`, an error or a close.
    public nonisolated func events() -> AsyncThrowingStream<Event, any Error> {
        AsyncThrowingStream { continuation in
            let work = Task {
                do {
                    while !Task.isCancelled {
                        guard case .string(let string) = try await self.task.receive(),
                              let event = Self.event(string) else { continue }
                        continuation.yield(event)
                        if case .partial = event { continue }
                        break
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in work.cancel() }
        }
    }

    /// One message from the gateway, or `nil` for one the app doesn't use.
    public static func event(_ text: String) -> Event? {
        guard let json = JSONValue.parse(Data(text.utf8)) else { return nil }
        switch json["type"]?.stringValue {
        case "partial": return .partial(json["text"]?.stringValue ?? "")
        case "final": return .final(json["transcript"]?.stringValue ?? "")
        case "error": return .failed(json["message"]?.stringValue ?? "transcription failed")
        default: return nil
        }
    }
}

/// A WAV file of 16-bit mono PCM, for `POST /api/audio/transcribe` when the gateway couldn't
/// transcribe a turn live.
public enum WAVFile {
    public static func make(pcm: Data, sampleRate: Int) -> Data {
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: Array("RIFF".utf8))
        append(UInt32(36 + pcm.count))
        data.append(contentsOf: Array("WAVEfmt ".utf8))
        append(UInt32(16))
        append(UInt16(1))
        append(UInt16(1))
        append(UInt32(sampleRate))
        append(UInt32(sampleRate * 2))
        append(UInt16(2))
        append(UInt16(16))
        data.append(contentsOf: Array("data".utf8))
        append(UInt32(pcm.count))
        data.append(pcm)
        return data
    }
}

/// A speak-stream's audio in the order it's played: PCM that arrives before `start` is held and
/// played at the rate `start` names, or at 24 kHz when `end` comes first. It used to be dropped,
/// and a sentence could end with no audio and no error.
public struct SpeakStreamAudio: Sendable {
    public static let defaultSampleRate: Double = 24_000
    /// The rate the PCM plays at, once known.
    public private(set) var sampleRate: Double?
    private var held: [Data] = []

    public init() {}

    /// The PCM ready to play at `sampleRate` after this event.
    public mutating func take(_ event: SpeakStream.Event) -> [Data] {
        switch event {
        case .start(let rate):
            if sampleRate == nil { sampleRate = rate }
            defer { held = [] }
            return held
        case .pcm(let data):
            guard sampleRate != nil else {
                held.append(data)
                return []
            }
            return [data]
        case .end:
            if sampleRate == nil { sampleRate = Self.defaultSampleRate }
            defer { held = [] }
            return held
        case .fallback:
            return []
        }
    }
}

/// int16 PCM arrives in frames that aren't sample-aligned: an odd trailing byte is carried to
/// the next frame (as Hermes Desktop does).
public struct PCMAssembler: Sendable {
    private var carry: UInt8?

    public init() {}

    /// The whole samples now available.
    public mutating func append(_ data: Data) -> Data {
        var bytes = Data()
        bytes.reserveCapacity(data.count + 1)
        if let carry { bytes.append(carry) }
        bytes.append(data)
        if bytes.count % 2 == 1 {
            carry = bytes.removeLast()
        } else {
            carry = nil
        }
        return bytes
    }
}
