import Foundation

// Opening, answering and ending a live voice call (`hermes_cli/web_routers/audio.py`,
// `speech/voice/live_engines.py`; `docs/voice.md` §10). Vendor keys stay on the gateway: the app
// gets a WebRTC answer (GPT-Live) or a short-lived token for one vendor socket.

/// `POST /api/audio/voice-live/session`'s body.
public struct VoiceLiveRequest: Sendable, Equatable {
    public var engine: VoiceLiveEngine
    /// GPT-Live's WebRTC offer, byte for byte: the vendor's parser refuses an offer without its
    /// trailing CRLF.
    public var sdp: String?
    /// The recent chat as live items.
    public var history: [JSONValue]
    public var model: String?
    public var voice: String?
    /// Gemini's handle to resume a dropped session.
    public var resumeHandle: String?
    /// Leave the engine's own web search out of the session.
    public var noSearch: Bool

    public init(engine: VoiceLiveEngine, sdp: String? = nil, history: [JSONValue] = [], model: String? = nil,
                voice: String? = nil, resumeHandle: String? = nil, noSearch: Bool = false) {
        self.engine = engine
        self.sdp = sdp
        self.history = history
        self.model = model
        self.voice = voice
        self.resumeHandle = resumeHandle
        self.noSearch = noSearch
    }

    /// The JSON body. A plain GPT-Live call sends only `sdp` and `history`, the body Hermes 0.21.6
    /// to 1.0.2 reads; the rest goes only when set.
    public var body: JSONValue {
        var body: [String: JSONValue] = ["history": .array(history)]
        if engine != .gptLive { body["engine"] = .string(engine.rawValue) }
        if let sdp { body["sdp"] = .string(sdp) }
        if let model, !model.isEmpty { body["model"] = .string(model) }
        if let voice, !voice.isEmpty { body["voice"] = .string(voice) }
        if let resumeHandle, !resumeHandle.isEmpty { body["resume_handle"] = .string(resumeHandle) }
        if noSearch { body["no_search"] = .bool(true) }
        return .object(body)
    }
}

/// The wire a GPT-Live data channel speaks: `live` (the API's events) or `frameless_bidi`
/// (ChatGPT's, translated by `VoiceLiveWire`).
public enum VoiceLiveProtocol: String, Sendable, Equatable {
    case live
    case framelessBidi = "frameless_bidi"

    /// Desktop's `parseWireProtocol`: anything but `frameless_bidi` is `live`.
    public init(wire: String?) {
        self = wire == Self.framelessBidi.rawValue ? .framelessBidi : .live
    }
}

/// `auth_fallback` on a session answer: the first credential couldn't take the call, so it runs on
/// the next one (`speech/voice/live_auth.py`).
public struct VoiceLiveAuthFallback: Sendable, Equatable {
    /// The kinds of credential: `subscription`, `api_key` or `nous`.
    public enum Kind: String, Sendable, Equatable {
        case subscription
        case apiKey = "api_key"
        case nous
    }

    /// `quota` (the allowance is used up) or `refused`.
    public var reason: String
    public var status: Int?
    public var detail: String?
    /// What the call would have run on, and what it runs on now. Hermes Desktop reads a missing or
    /// unknown kind as a move from the plan to the API key, and so does this.
    public var from: Kind
    public var to: Kind

    public init(reason: String, status: Int? = nil, detail: String? = nil, from: Kind = .subscription, to: Kind = .apiKey) {
        self.reason = reason
        self.status = status
        self.detail = detail
        self.from = from
        self.to = to
    }

    init?(json: JSONValue?) {
        guard let json, case .object = json else { return nil }
        reason = json["reason"]?.stringValue == "quota" ? "quota" : "refused"
        status = json["status"]?.truncatedIntValue
        detail = json["detail"]?.stringValue
        from = json["from"]?.stringValue.flatMap(Kind.init(rawValue:)) ?? .subscription
        to = json["to"]?.stringValue.flatMap(Kind.init(rawValue:)) ?? .apiKey
    }

    public var isQuota: Bool { reason == "quota" }
}

/// A token for one vendor socket. It prints, dumps and reflects as "<redacted>", and lives only in
/// memory for the call.
public struct VoiceLiveToken: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    private let key: RedactedKey

    init(_ value: String) { key = RedactedKey(value: value) }

    /// The token, for the one connect that needs it. Never log it or what's built from it.
    public func withValue<T>(_ body: (String) throws -> T) rethrows -> T { try body(key.value) }

    public static func == (lhs: Self, rhs: Self) -> Bool { lhs.key.value == rhs.key.value }
    public var description: String { "<redacted>" }
    public var debugDescription: String { "<redacted>" }
    public var customMirror: Mirror { Mirror(self, children: []) }
}

/// GPT-Live's answer: the SDP answer for the app's WebRTC peer.
public struct VoiceLiveWebRTCAnswer: Sendable, Equatable {
    public var sessionID: String?
    public var sdp: String
    public var wire: VoiceLiveProtocol
    /// Hand to `releaseVoiceLiveSession` on hang-up (Nous credits).
    public var releaseID: String?
    public var authFallback: VoiceLiveAuthFallback?
    /// The line the voice says once the call connects; empty when off.
    public var greeting: String
}

/// Grok, Gemini or ElevenLabs's answer: where the socket goes and the token that opens it.
public struct VoiceLiveSocketAnswer: Sendable, Equatable, CustomStringConvertible {
    public var engine: VoiceLiveEngine
    public var token: VoiceLiveToken
    /// The socket's address, checked against `VoiceLiveHosts`. Gemini's carries no token here.
    public var url: URL
    public var model: String?
    public var voice: String?
    public var expiresAt: Date?
    /// The session the app sends first, as given (Grok and ElevenLabs).
    public var sessionUpdate: JSONValue?
    /// Gemini resumed the session `resume_handle` named.
    public var resumed: Bool
    public var authFallback: VoiceLiveAuthFallback?
    public var greeting: String

    /// What the socket is opened with: the address (Gemini's with `access_token`) and the
    /// subprotocols that carry the token (Grok and ElevenLabs). Holds the token: never log it.
    public func connection<T>(_ body: (_ url: URL, _ protocols: [String]) throws -> T) rethrows -> T {
        try token.withValue { token in
            switch engine {
            case .geminiLive:
                guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return try body(url, []) }
                let items = components.queryItems ?? []
                components.queryItems = items + [URLQueryItem(name: "access_token", value: token)]
                return try body(components.url ?? url, [])
            case .grokLive:
                return try body(url, ["xai-client-secret.\(token)"])
            case .elevenLabsLive:
                return try body(url, ["realtime", "openai-insecure-api-key.\(token)"])
            case .gptLive:
                return try body(url, [])
            }
        }
    }

    public var description: String {
        "VoiceLiveSocketAnswer(\(engine.rawValue), \(url.host ?? "-"), model: \(model ?? "-"))"
    }
}

/// `POST /api/audio/voice-live/session`'s answer, by engine.
public enum VoiceLiveAnswer: Sendable, Equatable {
    case webRTC(VoiceLiveWebRTCAnswer)
    case socket(VoiceLiveSocketAnswer)

    /// Reads the answer for the engine asked for. `allowLocalHosts` lets a Debug build reach the
    /// mock gateway's sockets on this Mac.
    init(json: JSONValue, requested: VoiceLiveEngine, allowLocalHosts: Bool) throws(VoiceLiveError) {
        let engine = json["engine"]?.stringValue.flatMap(VoiceLiveEngine.init(normalizing:)) ?? requested
        let greeting = json["greeting"]?.stringValue ?? ""
        let fallback = VoiceLiveAuthFallback(json: json["auth_fallback"])
        if engine == .gptLive {
            guard let sdp = json["transport"]?["sdp"]?.stringValue ?? json["sdp"]?.stringValue, !sdp.isEmpty else {
                throw .noAnswer(engine)
            }
            self = .webRTC(VoiceLiveWebRTCAnswer(
                sessionID: json["session"]?["id"]?.stringValue, sdp: sdp,
                wire: VoiceLiveProtocol(wire: json["protocol"]?.stringValue),
                releaseID: json["release_id"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 },
                authFallback: fallback, greeting: greeting))
            return
        }
        let address = engine == .geminiLive ? json["ws_url"]?.stringValue : json["url"]?.stringValue
        guard let token = json["token"]?.stringValue, !token.isEmpty,
              let address, let url = URL(string: address) else { throw .noAnswer(engine) }
        guard VoiceLiveHosts.allows(url, engine: engine, allowLocal: allowLocalHosts) else { throw .hostNotAllowed(engine) }
        let expires = json["expires_at"]
        self = .socket(VoiceLiveSocketAnswer(
            engine: engine, token: VoiceLiveToken(token), url: url,
            model: json["model"]?.stringValue, voice: json["voice"]?.stringValue,
            expiresAt: expires?.stringValue.flatMap(HermesDate.fromISO) ?? HermesDate.fromEpoch(expires?.doubleValue),
            sessionUpdate: json["session_update"].flatMap { if case .object = $0 { $0 } else { nil } },
            resumed: json["resumed"]?.boolValue ?? false, authFallback: fallback, greeting: greeting))
    }

    public var greeting: String {
        switch self {
        case .webRTC(let answer): answer.greeting
        case .socket(let answer): answer.greeting
        }
    }

    public var authFallback: VoiceLiveAuthFallback? {
        switch self {
        case .webRTC(let answer): answer.authFallback
        case .socket(let answer): answer.authFallback
        }
    }
}

/// `POST /api/audio/voice-live/release`'s answer.
public struct VoiceLiveRelease: Sendable, Equatable {
    public enum Outcome: String, Sendable, Equatable {
        /// The service confirmed the session ended.
        case confirmed
        /// The session had moved on (another credential holds it).
        case handedOff = "handed_off"
        /// The close was sent; the service didn't say.
        case unconfirmed
        /// Nothing to release, or an engine without release.
        case unknown
    }

    public var outcome: Outcome
    /// The session's usage, as the service reported it.
    public var usage: JSONValue?

    init(json: JSONValue) {
        outcome = json["outcome"]?.stringValue.flatMap(Outcome.init(rawValue:)) ?? .unknown
        usage = json["usage"].flatMap { if case .object = $0 { $0 } else { nil } }
    }
}

/// `GET /api/audio/voice-live/gemini/models`: the conversational Gemini Live models the key reaches.
public struct GeminiLiveModels: Sendable, Equatable {
    public struct Model: Sendable, Equatable, Identifiable {
        public var id: String
        public var label: String
        public var description: String?
        public var conversational: Bool
    }

    /// A Gemini key is set.
    public var available: Bool
    public var models: [Model]
    public var defaultModel: String

    init(json: JSONValue) {
        available = json["available"]?.boolValue ?? false
        defaultModel = json["default"]?.stringValue ?? VoiceLiveEngine.geminiLive.defaultModel
        if case .array(let rows)? = json["models"] {
            models = rows.compactMap { row in
                guard let id = row["id"]?.stringValue, !id.isEmpty else { return nil }
                return Model(id: id, label: row["label"]?.stringValue ?? id, description: row["description"]?.stringValue,
                             conversational: row["conversational"]?.boolValue ?? true)
            }
        } else {
            models = []
        }
    }

    /// A key is set but reaches no live model: the call can't start on Gemini.
    public var isEmpty: Bool { available && models.isEmpty }
}

/// Why a live voice call didn't start, in Hermes's words (`docs/errors.md` §9.1).
public enum VoiceLiveError: Error, LocalizedError, Equatable, Sendable {
    /// 503: no credential for the engine (`MissingLiveCredential`).
    case missingCredential(String)
    /// 400: the request was wrong ("unknown live voice engine: 'x'").
    case badRequest(String)
    /// 502 with Hermes's sentence: the vendor refused.
    case refused(String)
    /// 502 `api_key_rejected`: the vendor refused the key; `key` names it.
    case apiKeyRejected(message: String, key: String?)
    /// The answer carried no SDP or token.
    case noAnswer(VoiceLiveEngine)
    /// The socket's address isn't the engine's vendor.
    case hostNotAllowed(VoiceLiveEngine)

    public var errorDescription: String? {
        switch self {
        case .missingCredential(let message), .badRequest(let message), .refused(let message): message
        case .apiKeyRejected(let message, _): message
        case .noAnswer(let engine): String(localized: "\(engine.title) didn't answer the call.")
        case .hostNotAllowed(let engine): String(localized: "\(engine.title) answered with an address that isn't its service.")
        }
    }

    /// Hermes's answer as a live voice error, or nil to keep the error as it is: a 502 or 503 with
    /// no sentence is a proxy's, and means a busy backend.
    public static func classify(_ error: any Error) -> VoiceLiveError? {
        switch error {
        case let error as VoiceLiveError:
            return error
        case let error as APIKeyRejected:
            return .apiKeyRejected(message: error.message, key: error.key)
        case BackendClient.Failure.http(503, let message?):
            return .missingCredential(message)
        case BackendClient.Failure.http(400, let message?):
            return .badRequest(message)
        case BackendClient.Failure.http(502, let message?):
            return .refused(message)
        default:
            return nil
        }
    }
}

/// Where a live voice socket may go: the engine's own vendor, over `wss://`. The gateway is
/// trusted, but a wrong address would hand the token to someone else.
public enum VoiceLiveHosts {
    static let vendorHosts: [VoiceLiveEngine: String] = [
        .grokLive: "api.x.ai",
        .elevenLabsLive: "api.elevenlabs.io",
        .geminiLive: "generativelanguage.googleapis.com",
    ]
    static let localHosts: Set<String> = ["127.0.0.1", "localhost"]

    /// `url` is the engine's vendor over `wss://`, with no user or password in it. `allowLocal`
    /// also lets `ws://` and `wss://` reach this machine, for the mock gateway in Debug builds.
    public static func allows(_ url: URL, engine: VoiceLiveEngine, allowLocal: Bool = false) -> Bool {
        guard let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased(),
              url.user == nil, url.password == nil else { return false }
        if allowLocal, localHosts.contains(host) { return scheme == "wss" || scheme == "ws" }
        guard scheme == "wss", let vendor = vendorHosts[engine] else { return false }
        return host == vendor && (url.port == nil || url.port == 443)
    }
}

/// Network-isolation policy for `-HERMES_REALTIME_LOOPBACK YES` (`docs/development.md`).
///
/// By default, debug loopback answers WebRTC purely in-app with ZERO backend network calls so a
/// loopback launch against a real gateway never sends chat history or starts a billable provider
/// session. Handshake testing against the local mock requires an explicit opt-in flag
/// (`HERMES_REALTIME_LOOPBACK_MOCK_HANDSHAKE`) AND a local loopback backend host, refusing
/// non-local hosts and propagating errors instead of swallowing them.
public enum VoiceLiveLoopbackPolicy: Sendable, Equatable {
    public enum Action: Sendable, Equatable {
        /// Answer locally in-app without calling `POST /api/audio/voice-live/session`.
        case isolatedLocalOnly
        /// Call `POST /api/audio/voice-live/session` on the verified local mock (propagating
        /// errors), then answer WebRTC SDP locally.
        case mockHandshakeThenLocal
        /// Mock handshake opt-in was set against a non-local backend host; refuse it.
        case refusedNonMockHost
    }

    public static func resolve(
        loopbackEnabled: Bool,
        mockHandshakeEnabled: Bool,
        backendURL: URL
    ) -> Action? {
        guard loopbackEnabled else { return nil }
        guard mockHandshakeEnabled else { return .isolatedLocalOnly }
        return isLoopbackHost(backendURL) ? .mockHandshakeThenLocal : .refusedNonMockHost
    }

    public static func isLoopbackHost(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return host == "127.0.0.1" || host == "localhost" || host == "::1" || host == "[::1]"
    }
}

extension BackendClient {
    /// Opens a live voice call (`POST /api/audio/voice-live/session`). Errors with Hermes's sentence
    /// come back as `VoiceLiveError`; a busy backend stays `Failure`.
    public func voiceLiveSession(_ request: VoiceLiveRequest, profile: String?, allowLocalHosts: Bool = false) async throws -> VoiceLiveAnswer {
        let json: JSONValue
        do {
            json = try await rest("api/audio/voice-live/session", method: "POST", query: Self.audioProfileItems(profile), body: request.body)
        } catch {
            throw VoiceLiveError.classify(error) ?? error
        }
        return try VoiceLiveAnswer(json: json, requested: request.engine, allowLocalHosts: allowLocalHosts)
    }

    /// Ends the session `releaseID` names on hang-up (`POST /api/audio/voice-live/release`), so a
    /// call on Nous credits stops billing. Best effort: Hermes before 1.0.4 has no such route.
    public func releaseVoiceLiveSession(engine: VoiceLiveEngine, releaseID: String, profile: String?) async throws -> VoiceLiveRelease {
        let body: JSONValue = .object(["engine": .string(engine.rawValue), "release_id": .string(releaseID)])
        do {
            return VoiceLiveRelease(json: try await rest("api/audio/voice-live/release", method: "POST",
                                                         query: Self.audioProfileItems(profile), body: body))
        } catch {
            throw VoiceLiveError.classify(error) ?? error
        }
    }

    /// The Gemini Live models the profile's key reaches (`GET /api/audio/voice-live/gemini/models`).
    public func geminiLiveModels(includeAll: Bool = false, profile: String?) async throws -> GeminiLiveModels {
        var query = Self.audioProfileItems(profile)
        if includeAll { query.append(URLQueryItem(name: "include_all", value: "true")) }
        do {
            return GeminiLiveModels(json: try await rest("api/audio/voice-live/gemini/models", query: query,
                                                         retryStructuredServerErrors: false))
        } catch {
            throw VoiceLiveError.classify(error) ?? error
        }
    }
}
