import Foundation
import Synchronization

/// Serializes credential persistence with link changes and teardown so a delayed refresh from a
/// superseded `BackendClient` cannot overwrite the Keychain entry of a newly saved destination.
public final class BackendCredentialGate: Sendable {
    private struct State: Sendable {
        var generation: UInt64 = 1
        var activeURL: URL?
        var isInvalidated = false
    }

    private let state: Mutex<State>

    public init(url: URL?) {
        self.state = Mutex(State(generation: 1, activeURL: url, isInvalidated: false))
    }

    public var currentGeneration: UInt64 {
        state.withLock { $0.generation }
    }

    /// Moves the gate to `url` under the lock, returning the generation token for the new client.
    @discardableResult
    public func activate(url: URL?) -> UInt64 {
        activate(url: url, write: {})
    }

    /// Moves the gate to `url` under the lock, running `write` atomically before any later
    /// `persistIfCurrent` check can proceed. Returns the generation token for the new client.
    @discardableResult
    public func activate(url: URL?, write: () throws -> Void) rethrows -> UInt64 {
        try state.withLock { state in
            state.generation &+= 1
            state.activeURL = url
            state.isInvalidated = false
            try write()
            return state.generation
        }
    }

    /// Permanently rejects all further writes for this gate (roster teardown or removal).
    public func invalidate() {
        invalidate(write: {})
    }

    /// Permanently rejects all further writes for this gate (roster teardown or removal), running
    /// `write` atomically under the lock.
    public func invalidate(write: () throws -> Void) rethrows {
        try state.withLock { state in
            state.generation &+= 1
            state.activeURL = nil
            state.isInvalidated = true
            try write()
        }
    }

    /// Runs `write` only if `generation` is still active and pinned to `expectedURL`.
    @discardableResult
    public func persistIfCurrent(generation: UInt64, expectedURL: URL, write: () throws -> Void) rethrows -> Bool {
        try state.withLock { state in
            guard !state.isInvalidated, state.generation == generation, state.activeURL == expectedURL else {
                return false
            }
            try write()
            return true
        }
    }
}

/// How the app authenticates to a `hermes serve` backend.
public enum BackendCredential: Sendable, Equatable, Codable {
    /// Ungated (loopback) backend: the per-start session token.
    case sessionToken(String)
    /// Gated backend: the sign-in cookies the backend reads back (`BackendSessionCookie`:
    /// `hermes_session_at` / `_rt` and the rest, prefixed and suffixed as Hermes names them),
    /// refreshed by the server on use.
    case cookies([String: String])
}

/// Public facts a backend reports before sign-in (`GET /api/status`).
public struct BackendStatus: Sendable, Equatable {
    public var version: String?
    public var authRequired: Bool
    public var authProviders: [String]
    public var installID: String?
    public var gatewayRunning: Bool?
    /// Hermes is rebuilding its search index (`fts_rebuild`, present only while it does).
    public var searchIndexRebuilding = false
    /// Hermes Agent 1.0's backend is still starting the gateway its chats run on
    /// (`session_relay.state` is `starting`; older backends don't send it).
    public var gatewayStarting = false
    /// Where Hermes Agent 1.0's backend runs chats (`session_relay`); nil on older backends.
    public var sessionRelay: SessionRelay?
    /// Replies running on the gateway now (`active_agents`); a restart stops them after its
    /// drain time (`docs/plugins.md` §3).
    public var activeAgents = 0

    public var supportsPassword: Bool { authProviders.contains("basic") }

    /// Whether Bot Mode, waiting out a 4513, dials again (`docs/errors.md` §7.5): the relay isn't
    /// down, or it's down from a stall and Hermes says its gateway runs. Hermes keeps a failed
    /// dial's verdict on `session_relay` until a socket gets through, so after a stall that passed
    /// only a dial clears it.
    public var relayTakesSockets: Bool {
        if case .down(let reason)? = sessionRelay { return gatewayRunning == true && GatewayUnavailable.isStall(reason) }
        return true
    }

    init(json: JSONValue) {
        version = json["version"]?.stringValue
        authRequired = json["auth_required"]?.boolValue ?? false
        if case .array(let providers)? = json["auth_providers"] {
            authProviders = providers.compactMap { $0.stringValue ?? $0["name"]?.stringValue }
        } else {
            authProviders = []
        }
        installID = json["install_id"]?.stringValue
        gatewayRunning = json["gateway_running"]?.boolValue
        if case .object? = json["fts_rebuild"] { searchIndexRebuilding = true }
        gatewayStarting = json["session_relay"]?["state"]?.stringValue == "starting"
        sessionRelay = SessionRelay(json: json["session_relay"])
        activeAgents = max(0, json["active_agents"]?.intValue ?? 0)
    }
}

/// The backend's vendor refused the API key a call ran on (`detail.kind == "api_key_rejected"`):
/// live voice's GPT-Live, Grok or ElevenLabs key. Its own error, not `BackendClient.Failure`, so it
/// is never taken for a busy backend (`isSlowAnswer`) and names the key to replace.
public struct APIKeyRejected: Error, LocalizedError, Equatable, Sendable {
    static let kind = "api_key_rejected"

    public var status: Int
    /// Hermes's sentence: "GPT-Live: OpenAI rejected the API key (401: …). Replace …".
    public var message: String
    /// The key's name: an environment variable (`OPENAI_API_KEY`) or a config path (`voice.…`).
    public var key: String?

    public init(status: Int, message: String, key: String?) {
        self.status = status
        self.message = message
        self.key = key
    }

    public var errorDescription: String? { message }
}

/// REST calls to a `hermes serve` backend (the dashboard API Hermes Desktop uses).
public actor BackendClient {
    public enum Failure: Error, LocalizedError, Equatable {
        case notHermes
        case tokenNotFound
        case signInRequired
        case invalidCredentials
        case rateLimited
        case http(Int, String?)

        public var errorDescription: String? {
            switch self {
            case .notHermes: "That address isn't Hermes's backend (`hermes serve`)."
            case .tokenNotFound: "Bot Mode needs the session token."
            case .signInRequired: "The backend refused Bot Mode's sign-in. Check the username and password, or the session token."
            case .invalidCredentials: "The username or password is wrong."
            case .rateLimited: "Too many sign-in attempts. Wait a minute and try again."
            case .http(404, let message?) where HermesVersionGap.isMissingRoute(message):
                HermesVersionGap.message
            case .http(let status, let message):
                if let message { message }
                // A proxy in front of the dashboard (Tailscale's, or a Mac's own) answers these when
                // the dashboard doesn't answer in time: it's busy, not broken.
                else if Self.busyStatuses.contains(status) { "Hermes didn't answer in time: it's busy right now. Try again in a moment." }
                else { "Bot Mode's backend answered \(HTTPURLResponse.localizedString(forStatusCode: status)) (\(status))." }
            }
        }

        static let busyStatuses: Set<Int> = [502, 503, 504]

        /// A password sign-in that answered but set no session (`docs/errors.md` §7.2 `bot.noSession`).
        static let noSessionMessage = "Signed in, but the backend didn't start a session."
    }

    /// The backend is there but too slow to answer in time: a proxy's 502, 503 or 504, a request
    /// or socket handshake that timed out. Not a refusal, a wrong address or a network that's gone.
    /// Hermes's dashboard freezes for seconds to minutes on a loaded Mac ("event loop stalled …"),
    /// then carries on: the app waits it out rather than calling the Bots offline.
    public static func isSlowAnswer(_ error: any Error) -> Bool {
        switch error {
        case Failure.http(let status, _):
            return Failure.busyStatuses.contains(status)
        case GatewaySocket.Failure.handshakeTimedOut, GatewaySocket.Failure.timedOut:
            return true
        case let error as HermesError:
            return error.isTimeout || { if case .server(let status, _, _) = error { Failure.busyStatuses.contains(status) } else { false } }()
        case let error as URLError:
            return error.code == .timedOut
        default:
            return false
        }
    }

    public nonisolated let baseURL: URL
    public private(set) var credential: BackendCredential?
    /// The backend refused this credential. Until the credential changes or `allowRequests()`,
    /// signed-in requests and `/api/ws` fail here without reaching the backend: a refused sign-in
    /// never turns into a request or a socket every few seconds (`docs/setup.md` §4.1).
    public private(set) var isRefused = false
    private let session: URLSession
    private let localTokenProvider: (@Sendable (URL) -> String?)?
    private let onCredentialChange: (@Sendable (BackendCredential) -> Void)?
    /// An Automatic link: the session token comes from the backend's start page (or, on macOS
    /// loopback, its live rendezvous token file), and Hermes mints a new one each time
    /// `hermes serve` starts. A signed-in 401 reads it again and asks once more before it counts
    /// as a refusal (`docs/setup.md` §4.1).
    private let rereadsSessionToken: Bool
    /// How many token re-reads have finished, so a 401 to a request sent before the last one
    /// doesn't stop requests the new token is already making.
    private var tokenRereads = 0
    /// The re-read in flight: every refusal that arrives meanwhile waits for this one.
    private var tokenReread: Task<RereadOutcome, Never>?
    /// No signed-in call has succeeded since the last re-read, so a 401 now refuses the token it
    /// found and is no reason to read again. False at launch, so the first 401 still re-reads
    /// after a restart that rotated the token.
    private var rereadAwaitsSuccess = false
    /// The last Automatic re-read saw the backend withhold its token (no HTML token and no local
    /// rendezvous token), so latched refusals keep reporting `Failure.tokenNotFound` rather than
    /// generic `Failure.signInRequired`.
    private var tokenWithheld = false
    /// `refuse()` was explicitly called (not merely a provisional latch during an Automatic re-read).
    private var explicitRefusal = false
    /// This client was superseded or torn down: stop any in-flight refresh from persisting credentials.
    private var isInvalidated = false
    /// Incremented whenever explicit control state changes (`refuse`, `allowRequests`, sign-in, or
    /// `invalidate`) so a superseded discovery or re-read never applies its token or clears a stop.
    private var controlEpoch: UInt64 = 0

    private enum RereadOutcome: Sendable {
        case refreshed
        case tokenNotFound
        case failed
        case transient(any Error)
    }

    public static var defaultLocalTokenProvider: (@Sendable (URL) -> String?)? {
        #if os(macOS)
        { LocalRendezvousToken.read(for: $0) }
        #else
        nil
        #endif
    }

    /// How a signed-in request was turned away, for `send` to decide whether a re-read of the
    /// session token gets it one more try. Never leaves this type.
    private enum Refusal: Error {
        /// Held back by the stop without reaching the backend.
        case latched
        /// The backend answered 401 to a request sent after `sentAt` re-reads.
        case answered(sentAt: Int)
    }

    public init(
        baseURL: URL,
        credential: BackendCredential?,
        rereadsSessionToken: Bool = false,
        onCredentialChange: (@Sendable (BackendCredential) -> Void)? = nil,
        localTokenProvider: (@Sendable (URL) -> String?)? = BackendClient.defaultLocalTokenProvider
    ) {
        self.baseURL = baseURL
        self.credential = credential
        self.rereadsSessionToken = rereadsSessionToken
        self.localTokenProvider = localTokenProvider
        self.onCredentialChange = onCredentialChange
        let configuration = URLSessionConfiguration.ephemeral
        // Bot Mode on a busy Mac answers late, not never.
        configuration.timeoutIntervalForRequest = 60
        // Cookies are handled explicitly so they can live in the Keychain.
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        // The session token and cookie only ever go to Bot Mode: redirects elsewhere aren't followed.
        session = URLSession(configuration: configuration, delegate: SameOriginRedirects.shared, delegateQueue: nil)
    }

    deinit {
        // A session with a delegate lives until it's invalidated: one per notification reply and
        // pairing probe stayed behind, connections and all.
        session.finishTasksAndInvalidate()
    }

    /// Back from the background: new connections for the next requests (`HermesClient.recycleConnections`).
    public func recycleConnections() async {
        await session.flush()
    }

    /// Lets signed-in requests through again after a refusal: Check Again, a reconnect the
    /// person asked for.
    public func allowRequests() {
        isRefused = false
        explicitRefusal = false
        rereadAwaitsSuccess = false
        tokenWithheld = false
        controlEpoch &+= 1
        tokenReread?.cancel()
        tokenReread = nil
    }

    /// Holds signed-in requests back as a refusal would: the address turned out not to be a
    /// backend, so nothing sent there can work until the person changes it.
    public func refuse() {
        isRefused = true
        explicitRefusal = true
        controlEpoch &+= 1
        tokenReread?.cancel()
        tokenReread = nil
    }

    /// Stops any in-flight token refresh and suppresses further credential callbacks when this
    /// client is replaced or torn down.
    public func invalidate() {
        isInvalidated = true
        controlEpoch &+= 1
        tokenReread?.cancel()
        tokenReread = nil
    }

    /// Whether the backend takes the sign-in now, for Check Again (`chk.botSignIn`): one signed-in
    /// read that reaches the backend even while Bot Mode is stopped, since the person may have fixed
    /// it there. A stop it doesn't clear holds as before, so nothing else goes out.
    public func checkSignIn() async throws {
        guard isRefused else { return try await askSignIn() }
        let withheld = tokenWithheld
        allowRequests()
        let epoch = controlEpoch
        do {
            try await askSignIn()
        } catch {
            if epoch == controlEpoch, !isInvalidated {
                refuse()
                tokenWithheld = switch error as? Failure {
                case .tokenNotFound?: true
                case .signInRequired?: false
                default: withheld
                }
            }
            throw error
        }
    }

    private func askSignIn() async throws {
        // An Automatic link with nothing saved signs in by reading the token, as connecting does.
        if credential == nil, rereadsSessionToken { _ = try await discoverSessionToken() }
        _ = try await recentSessions(limit: 1, profile: nil)
    }

    // MARK: - Discovery

    /// What this address is to Bot Mode (`docs/setup.md` §4.1): a backend and the sign-ins it
    /// takes, or, when `/api/status` isn't there, whether Hermes's API server (the gateway)
    /// answered instead (`GET /health`, `"platform": "hermes-agent"`). Throws only when cancelled.
    public func check() async throws -> BackendCheck {
        do {
            return BackendCheck.classify(try await status())
        } catch is CancellationError {
            throw CancellationError()
        } catch Failure.notHermes {
            return try await answersAsAPIServer() ? .apiServer : .notHermes
        } catch Failure.http(let status, _) where !Failure.busyStatuses.contains(status) {
            return try await answersAsAPIServer() ? .apiServer : .notHermes
        } catch {
            // The real host and reason, in the catalog's words: never the system's own text.
            return .unreachable(Problem.of(error, in: Problem.Context(baseURL, place: .backend)).message)
        }
    }

    private func answersAsAPIServer() async throws -> Bool {
        do {
            let (data, _) = try await send(path: "health", authenticated: false)
            return JSONValue.parse(data)?["platform"]?.stringValue == "hermes-agent"
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return false
        }
    }

    public func status() async throws -> BackendStatus {
        let (data, _) = try await send(path: "api/status", authenticated: false)
        guard let json = JSONValue.parse(data), json["auth_required"] != nil || json["version"] != nil else {
            throw Failure.notHermes
        }
        return BackendStatus(json: json)
    }

    /// Reads the token an ungated backend injects into its start page — or, on macOS loopback,
    /// from its same-user rendezvous token file (`host-serve.token`) when Hermes 1.0+ withholds
    /// `window.__HERMES_SESSION_TOKEN__` from HTML (`html_token=False`) or answers 404/503.
    ///
    /// A gateway's Webapp (Hermes 0.23 and later) and non-local Hermes 1.0+ backends never put it
    /// in the page: a page without a token, 404 while the page isn't built (or `serves_spa=False`),
    /// and 503 with Hermes's own reason all fall back to the local rendezvous token on loopback and
    /// otherwise throw `tokenNotFound`, once `/api/status` says Hermes is what answered. A proxy's
    /// 503 carries no reason.
    public func discoverSessionToken() async throws -> String {
        let startedEpoch = controlEpoch
        guard !isInvalidated else { throw CancellationError() }
        guard !explicitRefusal else { throw Failure.signInRequired }
        let token = try await fetchDiscoveredSessionToken(startedEpoch: startedEpoch)
        try Task.checkCancellation()
        guard !isInvalidated else { throw CancellationError() }
        guard !explicitRefusal, controlEpoch == startedEpoch else { throw Failure.signInRequired }
        updateCredential(.sessionToken(token))
        return token
    }

    private func fetchDiscoveredSessionToken(startedEpoch: UInt64) async throws -> String {
        do {
            let (data, _) = try await send(path: "", authenticated: false, accept: "text/html")
            try Task.checkCancellation()
            guard !isInvalidated else { throw CancellationError() }
            guard !explicitRefusal, controlEpoch == startedEpoch else { throw Failure.signInRequired }
            let html = String(decoding: data, as: UTF8.self)
            if let token = Self.sessionToken(inHTML: html) {
                return token
            }
        } catch Failure.http(let status, let reason) where status == 404 || (status == 503 && reason != nil) {
            // Fall through to the local loopback rendezvous token below.
        }
        try Task.checkCancellation()
        guard !isInvalidated else { throw CancellationError() }
        guard !explicitRefusal, controlEpoch == startedEpoch else { throw Failure.signInRequired }
        if LocalRendezvousToken.isLoopback(baseURL),
           let token = localTokenProvider?(baseURL),
           !token.isEmpty {
            return token
        }
        // Only Hermes can withhold its token. A Wi-Fi sign-in page has none either, and Bot Mode
        // would stop for good over it: what `/api/status` fails with is thrown instead.
        _ = try await status()
        try Task.checkCancellation()
        guard !isInvalidated else { throw CancellationError() }
        guard !explicitRefusal, controlEpoch == startedEpoch else { throw Failure.signInRequired }
        throw Failure.tokenNotFound
    }

    static func sessionToken(inHTML html: String) -> String? {
        guard let range = html.range(of: #"window\.__HERMES_SESSION_TOKEN__\s*=\s*"((?:\\.|[^"\\])*)""#, options: .regularExpression) else {
            return nil
        }
        let assignment = String(html[range])
        guard let open = assignment.firstIndex(of: "\"") else { return nil }
        let literal = String(assignment[open...])
        return (try? JSONDecoder().decode(String.self, from: Data(literal.utf8))).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// The reason on the page Hermes serves a browser in place of its own when it can't
    /// (`_bundle_unavailable` in hermes_cli/web_server_dashboard.py@v0.23.6), so its 404 and 503
    /// read apart from a proxy's.
    static func unavailableReason(inPage html: String) -> String? {
        guard let range = html.range(of: #"<h1>Hermes is unavailable</h1><p>[^<]*</p>"#, options: .regularExpression) else {
            return nil
        }
        let paragraph = html[range].dropFirst("<h1>Hermes is unavailable</h1><p>".count).dropLast("</p>".count)
        let reason = [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#x27;", "'"), ("&amp;", "&")]
            .reduce(String(paragraph)) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
        return reason.isEmpty ? nil : reason
    }

    // MARK: - Sign-in

    /// A token the person saved. Saving the same one again still lifts the stop: they asked for
    /// another try (`docs/errors.md` §7.2 `bot.refused`).
    public func useSessionToken(_ token: String) {
        allowRequests()
        updateCredential(.sessionToken(token))
    }

    /// Username/password sign-in (the `basic` dashboard auth provider).
    public func signIn(username: String, password: String, provider: String = "basic") async throws {
        let body: JSONValue = .object([
            "provider": .string(provider), "username": .string(username), "password": .string(password), "next": .string(""),
        ])
        let (_, response) = try await send(path: "auth/password-login", method: "POST", body: body, authenticated: false, captureCookies: true)
        // This answer's own cookies decide it: a session saved earlier must not pass for one.
        guard BackendSessionCookie.startsSession(Self.cookies(in: response)) else {
            throw Failure.http(response.statusCode, Failure.noSessionMessage)
        }
    }

    /// Result of testing a Bot Mode backend before saving its link (`docs/setup.md` §4.1).
    public struct Probe: Sendable, Equatable {
        public var credential: BackendCredential?
        public var version: String?
        public var botCount: Int

        public init(credential: BackendCredential?, version: String?, botCount: Int) {
            self.credential = credential
            self.version = version
            self.botCount = botCount
        }
    }

    /// Signs in to a Bot Mode backend and reads its roster once, before the link is saved.
    ///
    /// Opens `/api/ws` through `connectGatewaySocket()` so pre-accept WebSocket auth rejections
    /// (HTTP 403 / 401 -> `URLError.badServerResponse`), close 4401, and Automatic token re-reads
    /// classify identically to live `BotRoster` connections.
    public static func probe(
        url: URL,
        signIn: BackendLink.SignIn,
        token: String,
        username: String,
        password: String,
        existing: BackendCredential?,
        localTokenProvider: (@Sendable (URL) -> String?)? = BackendClient.defaultLocalTokenProvider
    ) async throws -> Probe {
        let client = BackendClient(
            baseURL: url,
            credential: existing,
            rereadsSessionToken: signIn == .automatic,
            localTokenProvider: localTokenProvider
        )
        let status = try await client.status()
        switch signIn {
        case .automatic:
            if status.authRequired {
                throw HermesError.server(status: 401, code: nil, message: String(localized: "This backend needs a sign-in. Choose “Username & password”."))
            }
            // A gateway's Webapp keeps its token to itself: `tokenNotFound` goes up as it is, and
            // reads as `bot.tokenWithheld` with the token steps (`docs/setup.md` §4.1).
            _ = try await client.discoverSessionToken()
        case .token:
            if !token.isEmpty {
                await client.useSessionToken(token)
            } else if existing == nil {
                throw HermesError.server(status: 401, code: nil, message: String(localized: "Paste the backend's session token."))
            }
        case .password:
            if !password.isEmpty {
                try await client.signIn(username: username, password: password)
            } else if existing == nil {
                throw HermesError.server(status: 401, code: nil, message: String(localized: "Enter the backend's username and password."))
            }
        }
        let socket = try await client.connectGatewaySocket()
        defer { Task { await socket.close() } }
        let result = try await socket.request("profiles.list", ["include_sessions": .bool(false)], timeout: .seconds(30))
        var count = 0
        if case .array(let rows)? = result["profiles"] { count = rows.count }
        return Probe(credential: await client.credential, version: status.version, botCount: count)
    }

    // MARK: - Gateway socket

    /// The `/api/ws` URL with this credential attached (`?token=` or a one-time `?ticket=`).
    public func gatewaySocketURL() async throws -> URL {
        try await socketURL(path: "api/ws")
    }

    /// Opens `/api/ws` under the same stop as every signed-in request (`docs/setup.md` §4.1): a
    /// sign-in the socket refuses (close 4401, or Hermes 1.0+'s pre-accept close 4401 surfacing as
    /// `URLError.badServerResponse` and confirmed by a lightweight authenticated REST 401 probe)
    /// stops requests and sockets alike until the credential changes or `allowRequests()`. An
    /// Automatic link re-reads the session token once first, propagating `Failure.tokenNotFound`
    /// when the backend withholds it and no local rendezvous token is available. A non-auth
    /// upgrade failure (such as a proxy 502) keeps `URLError.badServerResponse` for normal backoff.
    public func connectGatewaySocket() async throws -> GatewaySocket {
        func attempt() async throws -> GatewaySocket {
            try Task.checkCancellation()
            if isRefused { throw Refusal.latched }
            let sentAt = tokenRereads
            let socket = GatewaySocket(url: try await gatewaySocketURL())
            do {
                try await socket.connect()
            } catch let failure as GatewaySocket.Failure where failure.closeKind == .signInRefused {
                try Task.checkCancellation()
                throw recordRefusal(sentAt: sentAt)
            }
            if sentAt == tokenRereads { rereadAwaitsSuccess = false }
            return socket
        }
        let firstSentAt = tokenRereads
        do {
            return try await attempt()
        } catch let refusal as Refusal {
            guard rereadsSessionToken else { throw refusalFailure() }
            switch await rereadSessionToken(after: refusal) {
            case .refreshed: break
            case .tokenNotFound: throw Failure.tokenNotFound
            case .failed: throw refusalFailure()
            case .transient(let rereadError): throw rereadError
            }
        } catch let error as URLError where error.code == .badServerResponse {
            try Task.checkCancellation()
            // Join an in-flight Automatic refresh before interpreting a provisional `isRefused`
            // latch set by a concurrent REST 401; preserve a settled stop when none is running.
            if tokenReread == nil, isRefused { throw refusalFailure() }
            guard rereadsSessionToken else {
                try await probeAuthAfterUpgradeRejection(originalError: error)
            }
            switch await rereadSessionToken(after: .answered(sentAt: firstSentAt)) {
            case .refreshed:
                break
            case .tokenNotFound:
                throw Failure.tokenNotFound
            case .failed:
                if isRefused { throw refusalFailure() }
                try await probeAuthAfterUpgradeRejection(originalError: error)
            case .transient(let rereadError):
                if isRefused { throw refusalFailure() }
                throw rereadError
            }
        }
        let retriedAt = tokenRereads
        do {
            return try await attempt()
        } catch is Refusal {
            throw refusalFailure()
        } catch let error as URLError where error.code == .badServerResponse && !Task.isCancelled {
            if isRefused { throw refusalFailure() }
            try await probeAuthAfterUpgradeRejection(originalError: error)
        } catch {
            retryCutOff(sentAt: retriedAt)
            try Task.checkCancellation()
            throw error
        }
    }

    private func refusalFailure() -> Failure {
        tokenWithheld ? .tokenNotFound : .signInRequired
    }

    /// Confirms whether a pre-accept WebSocket rejection (`URLError.badServerResponse`, emitted by
    /// `URLSessionWebSocketTask` when Hermes 1.0+ closes `/api/ws` with 4401 before `accept()`) is
    /// an auth refusal via one cheap authenticated REST read (`GET /api/sessions?limit=1`). Latches
    /// refusal and throws `Failure.signInRequired` on 401; otherwise preserves `originalError`.
    private func probeAuthAfterUpgradeRejection(originalError: URLError) async throws -> Never {
        let sentAt = tokenRereads
        do {
            _ = try await sendOnce(
                path: "api/sessions", method: "GET",
                query: [URLQueryItem(name: "limit", value: "1")],
                body: nil, authenticated: true, accept: "application/json",
                captureCookies: false, timeout: 15
            )
            throw originalError
        } catch is Refusal {
            throw refusalFailure()
        } catch is CancellationError {
            retryCutOff(sentAt: sentAt)
            throw CancellationError()
        } catch {
            retryCutOff(sentAt: sentAt)
            throw originalError
        }
    }

    /// The try a re-read earned ended without the backend judging the token it found: the network
    /// dropped it, a proxy answered, or its caller gave up. The next 401 may be one more restart's
    /// new token, so it reads the token again instead of counting as a refusal.
    private func retryCutOff(sentAt: Int) {
        if !isRefused, sentAt == tokenRereads { rereadAwaitsSuccess = false }
    }

    /// A WebSocket URL on this backend with the credential attached: the session token, or a
    /// one-time ticket (30 s, single use) minted with the login cookies.
    func socketURL(path: String, query: [URLQueryItem] = []) async throws -> URL {
        var components = URLComponents(url: endpoint(path), resolvingAgainstBaseURL: false)!
        components.scheme = baseURL.scheme == "https" ? "wss" : "ws"
        switch credential {
        case .sessionToken(let token):
            components.queryItems = query + [URLQueryItem(name: "token", value: token)]
        case .cookies:
            let (data, _) = try await send(path: "api/auth/ws-ticket", method: "POST", body: .object([:]))
            // An answer without one (a Wi-Fi sign-in page) refuses nothing: Bot Mode tries again.
            guard let ticket = (JSONValue.parse(data))?["ticket"]?.stringValue else {
                throw HermesError.invalidResponse("auth/ws-ticket")
            }
            components.queryItems = query + [URLQueryItem(name: "ticket", value: ticket)]
        case nil:
            throw Failure.signInRequired
        }
        return components.url!
    }

    /// A WebSocket on this backend (the audio routes, `docs/voice.md` §10), credential attached,
    /// on the backend's own URL session.
    func webSocket(path: String, query: [URLQueryItem] = []) async throws -> URLSessionWebSocketTask {
        var request = URLRequest(url: try await socketURL(path: path, query: query))
        request.timeoutInterval = 15
        GatewayAccessRegistry.shared.prepare(&request)
        let task = session.webSocketTask(with: request)
        task.maximumMessageSize = 16 * 1024 * 1024
        return task
    }

    /// A WebSocket to a URL on this backend, on the backend's own URL session: its upgrade never
    /// follows a redirect to another server, and the token or ticket in its URL stays here.
    func webSocketTask(with url: URL) -> URLSessionWebSocketTask {
        session.webSocketTask(with: GatewayAccessRegistry.shared.prepared(URLRequest(url: url)))
    }

    /// The headers a gateway file needs (`/api/files/stream` takes no token in the URL).
    func authorizationHeaders() -> [String: String] {
        switch credential {
        case .sessionToken(let token): ["X-Hermes-Session-Token": token]
        case .cookies(let cookies): ["Cookie": cookies.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: "; ")]
        case nil: [:]
        }
    }

    // MARK: - Sessions

    /// A profile's transcript, the authority Desktop renders from.
    public func transcript(storedSessionID: String, profile: String?, limit: Int = SessionTranscript.firstPage, offset: Int = 0, toolPreviewChars: Int? = nil) async throws -> SessionTranscript {
        var query = [
            URLQueryItem(name: "limit", value: String(limit)),
            URLQueryItem(name: "offset", value: String(offset)),
            URLQueryItem(name: "order", value: "latest"),
            URLQueryItem(name: "include_compacted", value: "true"),
        ]
        if let profile { query.append(URLQueryItem(name: "profile", value: profile)) }
        if let toolPreviewChars { query.append(URLQueryItem(name: "tool_preview_chars", value: String(toolPreviewChars))) }
        let (data, _) = try await send(path: "api/sessions/\(Self.escape(storedSessionID))/messages", query: query)
        let envelope = try JSONDecoder().decode(BackendMessagesEnvelope.self, from: data)
        return SessionTranscript(sessionID: envelope.sessionID ?? storedSessionID, messages: envelope.messages, hasEarlier: envelope.messages.count >= limit)
    }

    // MARK: - Read state

    /// A stored session's read mark (`last_read_at`, the one Hermes Desktop keeps): the session
    /// detail is the raw row, without the computed `unread`.
    public func readMark(storedSessionID: String, profile: String) async throws -> ReadMark {
        let (data, _) = try await send(path: "api/sessions/\(Self.escape(storedSessionID))",
                                       query: [URLQueryItem(name: "profile", value: profile)])
        return ReadMark(lastReadAt: try JSONValue.decode(data)["last_read_at"]?.doubleValue)
    }

    /// Marks a stored session read for every device, as Hermes Desktop does: the session's
    /// current revision, then an edit fenced on it. A turn landing in between moves the revision;
    /// that conflict is retried once with a fresh one. A Hermes without fenced edits (no
    /// `mutation-snapshot` route, like the one from 2026-10-16) takes the plain edit.
    public func markRead(storedSessionID: String, profile: String?) async throws {
        try await setUnread(false, storedSessionID: storedSessionID, profile: profile)
    }

    /// Marks a stored session unread for every device (`last_read_at` = 0; `docs/inbox.md` §1).
    public func markUnread(storedSessionID: String, profile: String?) async throws {
        try await setUnread(true, storedSessionID: storedSessionID, profile: profile)
    }

    private func setUnread(_ unread: Bool, storedSessionID: String, profile: String?) async throws {
        try await editSession(["unread": .bool(unread)], storedSessionID: storedSessionID, profile: profile)
    }

    /// Archives or unarchives a stored session, the edit Hermes Desktop's Archive makes. Archiving a
    /// Bot Chat retires its name on a Hermes with #139779, so the Bot's next chat is a fresh one
    /// (`docs/bots-groups-skills.md` §1.5). A missing session throws `Failure.http(404, …)`.
    public func setArchived(_ archived: Bool, storedSessionID: String, profile: String?) async throws {
        try await editSession(["archived": .bool(archived)], storedSessionID: storedSessionID, profile: profile,
                              requireSession: true)
    }

    /// Renames a stored session, the edit Hermes Desktop's Rename makes. The session authority has
    /// no `session.title`, so a chat is renamed here, without resuming it
    /// (`docs/bots-groups-skills.md` §1.2b). A missing session throws `Failure.http(404, …)`.
    public func setTitle(_ title: String, storedSessionID: String, profile: String?) async throws {
        try await editSession(["title": .string(title)], storedSessionID: storedSessionID, profile: profile,
                              requireSession: true)
    }

    /// A stored session's title as Hermes keeps it (the raw row), nil when it has none.
    public func sessionTitle(storedSessionID: String, profile: String) async throws -> String? {
        let (data, _) = try await send(path: "api/sessions/\(Self.escape(storedSessionID))",
                                       query: [URLQueryItem(name: "profile", value: profile)])
        return try JSONValue.decode(data)["title"]?.stringValue
    }

    /// The dashboard's session edit (`PATCH /api/sessions/{id}`), fenced on the session's current
    /// revision as Hermes Desktop sends it. `requireSession` makes a missing session an error
    /// instead of nothing to do.
    private func editSession(_ fields: [String: JSONValue], storedSessionID: String, profile: String?,
                             requireSession: Bool = false) async throws {
        let id = Self.escape(storedSessionID)
        let profileQuery = Self.profileQuery(profile)
        var plain = fields
        if let profile { plain["profile"] = .string(profile) }
        for attempt in 0..<2 {
            let data: Data
            do {
                (data, _) = try await send(path: "api/sessions/\(id)/mutation-snapshot", query: profileQuery)
            } catch Failure.http(404, let detail?) where Self.isUnroutedPath(detail) {
                _ = try await send(path: "api/sessions/\(id)", method: "PATCH", body: .object(plain))
                return
            }
            let snapshot = try JSONValue.decode(data)
            guard snapshot["exists"]?.boolValue == true, let revision = snapshot["runtime_revision"]?.doubleValue else {
                if requireSession { throw Failure.http(404, "not_found") }
                return
            }
            var body = plain
            body["request_id"] = .string(UUID().uuidString)
            body["expected_revision"] = .number(revision)
            if let generation = snapshot["runtime_generation"]?.doubleValue { body["expected_generation"] = .number(generation) }
            do {
                _ = try await send(path: "api/sessions/\(id)", method: "PATCH", body: .object(body))
                return
            } catch Failure.http(409, let detail?) where ["revision_conflict", "stale_generation"].contains(detail) && attempt == 0 {
                continue
            }
        }
    }

    /// A Bot's other chats (`GET /api/profiles/sessions?profile=<bot>`, newest first, archived and
    /// hidden ones left out; `docs/bots-groups-skills.md` §1.2b). Nil when this Hermes has no such
    /// route (older than the route), so the app can say New Chat needs a newer Hermes.
    public func botChats(profile: String, excluding: Set<String>, limit: Int = 50) async throws -> [BotOtherChat]? {
        let query = [
            URLQueryItem(name: "profile", value: profile),
            URLQueryItem(name: "archived", value: "exclude"),
            URLQueryItem(name: "order", value: "recent"),
            // Left out by Hermes, so a busy routine's runs don't fill the page the chats should.
            URLQueryItem(name: "exclude_sources", value: BotChats.excludedSources.sorted().joined(separator: ",")),
            URLQueryItem(name: "limit", value: String(min(500, max(1, limit)))),
        ]
        do {
            let (data, _) = try await send(path: "api/profiles/sessions", query: query)
            return BotChats.chats(from: try JSONValue.decode(data), profile: profile, excluding: excluding)
        } catch Failure.http(404, let detail?) where Self.isUnroutedPath(detail) {
            return nil
        }
    }

    /// The newest chats with Hermes' read marks (`GET /api/sessions?order=recent`, the
    /// dashboard's rows carry `last_read_at`; the API server's don't). At most 100 a page.
    public func recentSessions(limit: Int = 100, profile: String?) async throws -> [HermesSession] {
        let query = [
            URLQueryItem(name: "order", value: "recent"), URLQueryItem(name: "limit", value: String(min(100, limit))),
        ] + Self.profileQuery(profile)
        let (data, _) = try await send(path: "api/sessions", query: query)
        return try JSONDecoder().decode(DashboardSessionPage.self, from: data).sessions
    }

    /// A 404 that says the route itself is missing (Hermes' catch-all for unmatched `/api/*`, or a
    /// headless `hermes serve`), not that the session or profile is unknown: Desktop's test.
    static func isUnroutedPath(_ detail: String) -> Bool {
        let detail = detail.lowercased()
        return detail.contains("no such api endpoint") || detail.contains("endpoint is likely missing")
            || detail.contains("web ui disabled")
    }

    // MARK: - Routines

    /// Runs a routine now (REST only; there is no RPC for it).
    public func triggerRoutine(id: String, profile: String) async throws {
        _ = try await send(
            path: "api/cron/jobs/\(Self.escape(id))/trigger", method: "POST",
            query: [URLQueryItem(name: "profile", value: profile)], body: .object([:])
        )
    }

    // MARK: - Gateway

    /// Restarts the gateway (`POST /api/gateway/restart`: `hermes gateway restart` in the
    /// background; requests within 10 s join the one already running). Running replies get
    /// the gateway's drain time to finish, then stop. REST only; the gateway protocol has no call for it.
    public func restartGateway() async throws {
        _ = try await send(path: "api/gateway/restart", method: "POST", body: .object([:]))
    }

    // MARK: - Git

    /// A repo's checkouts: the main one and its linked worktrees (`GET /api/git/worktrees`, the
    /// REST mirror Hermes Desktop uses for remote gateways; the gateway protocol has no git calls).
    public func gitWorktrees(repo: String) async throws -> [GitWorktree] {
        let (data, _) = try await send(path: "api/git/worktrees", query: [URLQueryItem(name: "path", value: repo)])
        let json = try JSONValue.decode(data)
        guard case .array(let rows)? = json["worktrees"] else { return [] }
        return rows.compactMap(GitWorktree.init(json:))
    }

    /// Adds a worktree on a new branch under `<repo>/.worktrees/` (`POST /api/git/worktree/add`).
    public func addGitWorktree(repo: String, name: String? = nil) async throws -> GitWorktree {
        var body: [String: JSONValue] = ["path": .string(repo)]
        if let name, !name.isEmpty { body["name"] = .string(name) }
        let (data, _) = try await send(path: "api/git/worktree/add", method: "POST", body: .object(body))
        let json = try JSONValue.decode(data)
        guard let path = json["path"]?.stringValue else { throw Failure.http(200, "The gateway didn't say where it made the worktree.") }
        return GitWorktree(path: path, branch: json["branch"]?.stringValue, isMain: false)
    }

    // MARK: - Credentials

    /// Stores a secret in the profile's `.env` (`PUT /api/env`, the dashboard's credential route):
    /// where plugin settings of `type: secret` live. Write-only: nothing reads it back, and the
    /// value is never logged.
    public func setEnv(key: String, value: String, profile: String?) async throws {
        var body: [String: JSONValue] = ["key": .string(key), "value": .string(value)]
        if let profile, !profile.isEmpty { body["profile"] = .string(profile) }
        _ = try await send(path: "api/env", method: "PUT", body: .object(body))
    }

    /// The env keys a profile has set (`GET /api/env`): names only. Hermes sends a redacted
    /// preview beside each, which the app never reads.
    public func envKeysSet(profile: String?) async throws -> Set<String> {
        let query = profile.flatMap { $0.isEmpty ? nil : [URLQueryItem(name: "profile", value: $0)] } ?? []
        let (data, _) = try await restData("api/env", query: query)
        guard case .object(let rows) = try JSONValue.decode(data) else { return [] }
        return Set(rows.compactMap { key, row in row["is_set"]?.boolValue == true ? key : nil })
    }

    /// Chats that mention `query` (`GET /api/sessions/search`): one per chat, ID matches first,
    /// then message content (words prefix-matched, quoted phrases exact), then titles. `profile`
    /// searches a Bot's chats; `sources` / `excludeSources` filter by where a chat came from.
    public func searchSessions(
        _ query: String, limit: Int = SessionSearch.defaultLimit, profile: String? = nil,
        sources: [String] = [], excludeSources: [String] = []
    ) async throws -> [SessionSearchResult] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        var items = [URLQueryItem(name: "q", value: trimmed), URLQueryItem(name: "limit", value: String(min(max(limit, 1), 100)))]
        if let profile, !profile.isEmpty { items.append(URLQueryItem(name: "profile", value: profile)) }
        if !sources.isEmpty { items.append(URLQueryItem(name: "sources", value: sources.joined(separator: ","))) }
        if !excludeSources.isEmpty { items.append(URLQueryItem(name: "exclude_sources", value: excludeSources.joined(separator: ","))) }
        let (data, _) = try await send(path: "api/sessions/search", query: items)
        let json = try JSONValue.decode(data)
        let found = json["results"].items.compactMap(SessionSearchResult.init(json:))
        // A profile asked for by name answers for that profile.
        return profile.map { name in found.map { var result = $0; result.profile = result.profile ?? name; return result } } ?? found
    }

    /// A task's runs, newest first (`GET /api/cron/jobs/{id}/runs`): agent runs are chats, script
    /// runs only have output.
    public func cronRuns(jobID: String, profile: String? = nil, limit: Int = 20) async throws -> [CronRun] {
        var items = [URLQueryItem(name: "limit", value: String(min(max(limit, 1), 100)))]
        if let profile, !profile.isEmpty { items.append(URLQueryItem(name: "profile", value: profile)) }
        let (data, _) = try await send(path: "api/cron/jobs/\(Self.escape(jobID))/runs", query: items)
        let json = try JSONValue.decode(data)
        return json["runs"].items.map(CronRun.init(json:))
    }

    /// Turns checkpoints on or off in the profile's config (`PUT /api/config`, deep-merged).
    /// `config.set` doesn't take this key. A chat's agent reads it when it is built, so open chats
    /// keep the old value until they are reattached.
    public func setCheckpointsEnabled(_ enabled: Bool, profile: String?) async throws {
        var body: [String: JSONValue] = ["config": .object(["checkpoints": .object(["enabled": .bool(enabled)])])]
        if let profile, !profile.isEmpty { body["profile"] = .string(profile) }
        _ = try await send(path: "api/config", method: "PUT", body: .object(body))
    }

    // MARK: Memory (`docs/memory.md` §1)

    private static func profileQuery(_ profile: String?) -> [URLQueryItem] {
        guard let profile, !profile.isEmpty else { return [] }
        return [URLQueryItem(name: "profile", value: profile)]
    }

    /// Every entry of About You and Hermes's Notes, in file order (`GET /api/learning/graph`).
    public func memoryEntries(profile: String?) async throws -> MemoryList {
        let (data, _) = try await send(path: "api/learning/graph", query: Self.profileQuery(profile))
        return MemoryList(graph: try JSONValue.decode(data))
    }

    /// An entry's whole text, for editing (`GET /api/learning/node`). Fails when the entry
    /// changed since it was listed.
    public func memoryEntryText(id: String, profile: String?) async throws -> String {
        let (data, _) = try await send(path: "api/learning/node", query: [URLQueryItem(name: "id", value: id)] + Self.profileQuery(profile))
        return try JSONValue.decode(data)["content"]?.stringValue ?? ""
    }

    /// Rewrites an entry (`PUT /api/learning/node`). The gateway refuses a stale id and an edit
    /// over the store's size cap with a message to show.
    public func editMemoryEntry(id: String, content: String, profile: String?) async throws {
        var body: [String: JSONValue] = ["id": .string(id), "content": .string(content)]
        if let profile, !profile.isEmpty { body["profile"] = .string(profile) }
        _ = try await send(path: "api/learning/node", method: "PUT", query: Self.profileQuery(profile), body: .object(body))
    }

    /// Removes an entry (`DELETE /api/learning/node`). The gateway has no undo.
    public func forgetMemoryEntry(id: String, profile: String?) async throws {
        var body: [String: JSONValue] = ["id": .string(id)]
        if let profile, !profile.isEmpty { body["profile"] = .string(profile) }
        _ = try await send(path: "api/learning/node", method: "DELETE", query: Self.profileQuery(profile), body: .object(body))
    }

    /// The provider in use, the ones on the gateway, the files' sizes (`GET /api/memory`).
    public func memoryStatus(profile: String?) async throws -> MemoryStatus {
        let (data, _) = try await send(path: "api/memory", query: Self.profileQuery(profile))
        return MemoryStatus(json: try JSONValue.decode(data))
    }

    /// Switches the provider (`PUT /api/memory/provider`); "" is built-in. Only ready providers.
    public func setMemoryProvider(_ provider: String, profile: String?) async throws {
        _ = try await send(path: "api/memory/provider", method: "PUT", query: Self.profileQuery(profile), body: .object(["provider": .string(provider)]))
    }

    /// Deletes the files (`POST /api/memory/reset`): `all`, `memory` or `user`. The backend
    /// refuses an unnamed profile while it serves several, so the default one is named.
    public func resetMemory(target: String, profile: String?) async throws {
        let named = (profile?.isEmpty ?? true) ? "default" : profile
        _ = try await send(path: "api/memory/reset", method: "POST", query: Self.profileQuery(named), body: .object(["target": .string(target)]))
    }

    /// The `memory` section of the profile's config (`GET /api/config`).
    public func memorySettings(profile: String?) async throws -> MemorySettings {
        let (data, _) = try await send(path: "api/config", query: Self.profileQuery(profile))
        return MemorySettings(config: try JSONValue.decode(data))
    }

    /// Sets `memory.<key>` in the profile's config (`PUT /api/config`, deep-merged):
    /// `memory_enabled`, `user_profile_enabled`, `write_approval`. `config.set` has no memory
    /// keys, and `/memory approval` through `command.dispatch` ignores `profile` without a
    /// session, so a Bot's gate would land on the launch profile.
    public func setMemorySetting(_ key: String, to value: Bool, profile: String?) async throws {
        var body: [String: JSONValue] = ["config": .object(["memory": .object([key: .bool(value)])])]
        if let profile, !profile.isEmpty { body["profile"] = .string(profile) }
        _ = try await send(path: "api/config", method: "PUT", query: Self.profileQuery(profile), body: .object(body))
    }

    /// A provider sign-in by device code (`POST /api/providers/oauth/<provider>/start`): Nous for
    /// the Apps tab, Codex/xAI for Live Voice. The person approves at `url`; `pollProviderSignIn`
    /// says when they have.
    public func startProviderSignIn(provider: String, profile: String?) async throws -> (sessionID: String, url: URL, userCode: String, interval: Int, expiresIn: Int?) {
        var query: [URLQueryItem] = []
        if let profile, !profile.isEmpty { query.append(URLQueryItem(name: "profile", value: profile)) }
        let (data, _) = try await send(path: "api/providers/oauth/\(Self.escape(provider))/start", method: "POST", query: query, body: .object([:]))
        let json = try JSONValue.decode(data)
        guard let id = json["session_id"]?.stringValue, let url = json["verification_url"]?.stringValue.flatMap(URL.init(string:)) else {
            throw Failure.http(200, "The gateway started no sign-in.")
        }
        let expiresIn = json["expires_in"]?.truncatedIntValue.flatMap { $0 > 0 ? $0 : nil }
        return (id, url, json["user_code"]?.stringValue ?? "", json["poll_interval"]?.truncatedIntValue ?? 3, expiresIn)
    }

    /// `pending`, `approved`, `expired`, `error` or `cancelled`.
    public func pollProviderSignIn(provider: String, sessionID: String, profile: String?) async throws -> String {
        var query: [URLQueryItem] = []
        if let profile, !profile.isEmpty { query.append(URLQueryItem(name: "profile", value: profile)) }
        let (data, _) = try await send(path: "api/providers/oauth/\(Self.escape(provider))/poll/\(Self.escape(sessionID))", query: query)
        return try JSONValue.decode(data)["status"]?.stringValue ?? "pending"
    }

    /// How many cards the kanban dispatcher runs at once (`kanban.max_in_progress` in the
    /// gateway's config); nil when it's left to the gateway (a memory-derived default).
    public func boardRunLimit() async throws -> Int? {
        let (data, _) = try await send(path: "api/config")
        let kanban = try JSONValue.decode(data)["kanban"]
        return kanban?["max_in_progress"]?.truncatedIntValue
    }

    /// The newest chat a card's worker ran in, for Watch. Workers' chats are tagged `kanban`, run
    /// in the card's folder, and live in the assignee's profile (`GET /api/sessions`); the
    /// project tree leaves them out.
    public func boardWorkerChat(folder: String, profile: String?) async throws -> String? {
        let query = [
            URLQueryItem(name: "source", value: "kanban"), URLQueryItem(name: "cwd_prefix", value: folder),
            URLQueryItem(name: "order", value: "recent"), URLQueryItem(name: "limit", value: "1"),
        ] + Self.profileQuery(profile)
        let (data, _) = try await send(path: "api/sessions", query: query)
        guard case .array(let rows)? = try JSONValue.decode(data)["sessions"] else { return nil }
        return rows.first?["id"]?.stringValue
    }

    // MARK: - Plumbing

    /// A JSON call to the backend (the Inspector's `/api/fs/*`, `/api/git/*`; see
    /// `WorkspaceAPI.swift`).
    /// `timeout` is for the few calls Hermes answers only when it's done (an install).
    func rest(_ path: String, method: String = "GET", query: [URLQueryItem] = [], body: JSONValue? = nil,
              timeout: TimeInterval? = nil, retryStructuredServerErrors: Bool = true) async throws -> JSONValue {
        let (data, _) = try await send(path: path, method: method, query: query, body: body, timeout: timeout,
                                       retryStructuredServerErrors: retryStructuredServerErrors)
        return (JSONValue.parse(data)) ?? .null
    }

    /// Raw bytes from the backend (a gateway file for the Preview, with its content type).
    func restData(_ path: String, query: [URLQueryItem] = []) async throws -> (Data, String?) {
        let (data, response) = try await send(path: path, query: query, accept: "*/*")
        return (data, response.value(forHTTPHeaderField: "Content-Type"))
    }

    /// Raw bytes and the whole answer, for a read that needs its headers: a Range read, a HEAD.
    func restResponse(
        _ path: String, method: String = "GET", query: [URLQueryItem] = [], headers: [String: String] = [:]
    ) async throws -> (Data, HTTPURLResponse) {
        try await send(path: path, method: method, query: query, accept: "*/*", headers: headers)
    }

    /// A call to the kanban plugin (`/api/plugins/kanban/<path>`); the Board's calls are in
    /// `BoardAPI.swift`.
    func kanban(_ path: String, method: String = "GET", query: [URLQueryItem] = [], body: JSONValue? = nil) async throws -> JSONValue {
        let (data, _) = try await send(path: "api/plugins/kanban/" + path, method: method, query: query, body: body)
        return (JSONValue.parse(data)) ?? .null
    }

    private func endpoint(_ path: String) -> URL {
        path.isEmpty ? baseURL : baseURL.appending(path: path)
    }

    static func escape(_ component: String) -> String {
        component.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? component
    }

    /// A signed-in request the backend refused is asked once more after the session token is
    /// read again, on an Automatic link only; a second refusal stops (`docs/setup.md` §4.1).
    /// Hermes checks the token before the route runs, so a refused request did nothing.
    private func send(
        path: String, method: String = "GET", query: [URLQueryItem] = [], body: JSONValue? = nil,
        authenticated: Bool = true, accept: String = "application/json", captureCookies: Bool = false,
        timeout: TimeInterval? = nil, headers: [String: String] = [:],
        retryStructuredServerErrors: Bool = true
    ) async throws -> (Data, HTTPURLResponse) {
        func attempt() async throws -> (Data, HTTPURLResponse) {
            try await sendRetryingBusy(path: path, method: method, query: query, body: body, authenticated: authenticated,
                                       accept: accept, captureCookies: captureCookies, timeout: timeout, headers: headers,
                                       retryStructuredServerErrors: retryStructuredServerErrors)
        }
        do {
            return try await attempt()
        } catch let refusal as Refusal {
            guard rereadsSessionToken else { throw refusalFailure() }
            switch await rereadSessionToken(after: refusal) {
            case .refreshed: break
            case .tokenNotFound: throw Failure.tokenNotFound
            case .failed: throw refusalFailure()
            case .transient(let rereadError): throw rereadError
            }
        }
        let retriedAt = tokenRereads
        do {
            return try await attempt()
        } catch is Refusal {
            throw refusalFailure()
        } catch {
            retryCutOff(sentAt: retriedAt)
            throw error
        }
    }

    /// Whether a refused request is worth one more try: the session token was read again since
    /// it was sent, by this call or by another refusal's re-read. Concurrent refusals share one
    /// re-read, and a refusal after a re-read that nothing has succeeded with since starts no
    /// other. A read that finds the same token still lifts the stop, since a 401 can pass (a
    /// backend restarting with a fixed token); one that finds no token preserves `tokenNotFound`.
    private func rereadSessionToken(after refusal: Refusal) async -> RereadOutcome {
        if let tokenReread { return await tokenReread.value }
        switch refusal {
        case .latched:
            return tokenWithheld ? .tokenNotFound : .failed
        case .answered(let sentAt) where sentAt != tokenRereads:
            if isRefused { return tokenWithheld ? .tokenNotFound : .failed }
            return .refreshed
        case .answered where rereadAwaitsSuccess:
            return tokenWithheld ? .tokenNotFound : .failed
        case .answered:
            if explicitRefusal || isInvalidated { return .failed }
            let startedAt = tokenRereads
            let startedEpoch = controlEpoch
            let reread = Task { await self.readSessionTokenAgain(startedAt: startedAt, startedEpoch: startedEpoch) }
            tokenReread = reread
            return await reread.value
        }
    }

    /// The backend refused a request or socket sent after `sentAt` re-reads. It stops what follows
    /// only when no re-read finished since: a refusal of a token since read again says nothing
    /// about the new one.
    private func recordRefusal(sentAt: Int) -> Refusal {
        if sentAt == tokenRereads { isRefused = true }
        return .answered(sentAt: sentAt)
    }

    private func readSessionTokenAgain(startedAt: Int, startedEpoch: UInt64) async -> RereadOutcome {
        var settled = false
        defer {
            if startedEpoch == controlEpoch, !isInvalidated {
                if settled {
                    tokenRereads += 1
                    rereadAwaitsSuccess = true
                }
                tokenReread = nil
            }
        }
        do {
            let token = try await fetchDiscoveredSessionToken(startedEpoch: startedEpoch)
            guard !isInvalidated, !explicitRefusal, startedEpoch == controlEpoch else {
                return .failed
            }
            updateCredential(.sessionToken(token))
            // `updateCredential` lifts the stop only when the token changed.
            isRefused = false
            tokenWithheld = false
            settled = true
            return .refreshed
        } catch Failure.tokenNotFound {
            guard !isInvalidated, !explicitRefusal, startedEpoch == controlEpoch else {
                return .failed
            }
            isRefused = true
            tokenWithheld = true
            settled = true
            return .tokenNotFound
        } catch Failure.signInRequired {
            guard !isInvalidated, !explicitRefusal, startedEpoch == controlEpoch else {
                return .failed
            }
            isRefused = true
            settled = true
            return .failed
        } catch {
            guard !isInvalidated, !explicitRefusal, startedEpoch == controlEpoch else {
                return .failed
            }
            // Transient discovery failure (timeout, 502, dropped connection): release only the
            // provisional refusal for this generation so normal backoff retries and recovers
            // once the backend is healthy without requiring `allowRequests()`.
            if !rereadAwaitsSuccess, !tokenWithheld, startedAt == tokenRereads {
                isRefused = false
            }
            return .transient(error)
        }
    }

    /// A read that came back 502, 503 or 504 (the dashboard was too busy to answer its proxy in
    /// time) is asked again after 2 s and then 5 s before it fails.
    private func sendRetryingBusy(
        path: String, method: String, query: [URLQueryItem], body: JSONValue?,
        authenticated: Bool, accept: String, captureCookies: Bool,
        timeout: TimeInterval?, headers: [String: String],
        retryStructuredServerErrors: Bool = true
    ) async throws -> (Data, HTTPURLResponse) {
        let rereadable = method == "GET" || method == "HEAD"
        for wait in rereadable ? [2.0, 5.0] : [] {
            do {
                return try await sendOnce(path: path, method: method, query: query, body: body, authenticated: authenticated,
                                          accept: accept, captureCookies: captureCookies, timeout: timeout, headers: headers)
            } catch Failure.http(let status, let message)
                where Failure.busyStatuses.contains(status) && (retryStructuredServerErrors || message == nil || status == 504) {
                try await Task.sleep(for: .seconds(wait))
            }
        }
        return try await sendOnce(path: path, method: method, query: query, body: body, authenticated: authenticated,
                                  accept: accept, captureCookies: captureCookies, timeout: timeout, headers: headers)
    }

    private func sendOnce(
        path: String, method: String, query: [URLQueryItem], body: JSONValue?,
        authenticated: Bool, accept: String, captureCookies: Bool, timeout: TimeInterval? = nil,
        headers: [String: String] = [:]
    ) async throws -> (Data, HTTPURLResponse) {
        var url = endpoint(path)
        if !query.isEmpty { url.append(queryItems: query) }
        var request = URLRequest(url: url)
        request.httpMethod = method
        if let timeout { request.timeoutInterval = timeout }
        request.setValue(accept, forHTTPHeaderField: "Accept")
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(body)
        }
        let sentAt = tokenRereads
        if authenticated {
            if isRefused { throw Refusal.latched }
            switch credential {
            case .sessionToken(let token):
                request.setValue(token, forHTTPHeaderField: "X-Hermes-Session-Token")
            case .cookies(let cookies):
                request.setValue(cookies.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: "; "), forHTTPHeaderField: "Cookie")
            case nil:
                throw Failure.signInRequired
            }
        }
        // After the session's own cookie, so an access gateway's sign-in cookie joins it.
        GatewayAccessRegistry.shared.prepare(&request)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await HermesClient.load(request, in: session)
        } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            throw HermesError.from(urlError: error, host: baseURL.host() ?? baseURL.absoluteString)
        }
        guard let http = response as? HTTPURLResponse else { throw Failure.notHermes }
        // A refused session's 401 clears its cookies, which is for browsers. The app keeps them:
        // the backend may take them again, and without them Retry has nothing to sign in with.
        if captureCookies || http.statusCode != 401 { absorbCookies(from: http, force: captureCookies) }
        if !(200..<300).contains(http.statusCode), let refusal = AccessRefusal.classify(http, body: data, to: url) {
            throw HermesError.accessRefused(host: baseURL.host() ?? baseURL.absoluteString, refusal)
        }

        switch http.statusCode {
        case 200..<300:
            // Only a call sent with the token the last re-read found vouches for it.
            if authenticated, sentAt == tokenRereads { rereadAwaitsSuccess = false }
            return (data, http)
        case 401:
            if path == "auth/password-login" { throw Failure.invalidCredentials }
            guard authenticated else { throw Failure.signInRequired }
            throw recordRefusal(sentAt: sentAt)
        case 429:
            throw Failure.rateLimited
        default:
            let json = JSONValue.parse(data)
            // Live voice's refused key comes as an object (`hermes_cli/web_routers/audio.py`): its
            // own error, so it reads as a key to replace rather than a busy backend.
            if json?["detail"]?["kind"]?.stringValue == APIKeyRejected.kind,
               let message = json?["detail"]?["message"]?.stringValue {
                throw APIKeyRejected(status: http.statusCode, message: message, key: json?["detail"]?["key"]?.stringValue)
            }
            let message = json?["detail"]?.stringValue ?? json?["detail"]?["message"]?.stringValue
                ?? json?["error"]?.stringValue ?? json?["error"]?["message"]?.stringValue
                ?? (json == nil ? Self.unavailableReason(inPage: String(decoding: data, as: UTF8.self)) : nil)
            throw Failure.http(http.statusCode, message)
        }
    }

    /// Keeps the session cookies current: the gate refreshes them in place, and a sign-in
    /// (`force`) replaces the saved set with the one it started.
    private func absorbCookies(from response: HTTPURLResponse, force: Bool) {
        if !force, explicitRefusal || isInvalidated { return }
        var saved: [String: String] = [:]
        if case .cookies(let existing)? = credential { saved = existing } else if !force { return }
        guard let cookies = BackendSessionCookie.updated(saved, with: Self.cookies(in: response), signingIn: force) else { return }
        if force {
            controlEpoch &+= 1
            tokenReread?.cancel()
            tokenReread = nil
        }
        updateCredential(.cookies(cookies))
    }

    private static func cookies(in response: HTTPURLResponse) -> [HTTPCookie] {
        guard let url = response.url else { return [] }
        let headers = response.allHeaderFields.reduce(into: [String: String]()) { result, pair in
            if let key = pair.key as? String, let value = pair.value as? String { result[key] = value }
        }
        return HTTPCookie.cookies(withResponseHeaderFields: headers, for: url)
    }

    private func updateCredential(_ new: BackendCredential) {
        guard !isInvalidated, new != credential else { return }
        credential = new
        isRefused = false
        explicitRefusal = false
        tokenWithheld = false
        onCredentialChange?(new)
    }
}

private struct BackendMessagesEnvelope: Decodable {
    var sessionID: String?
    var messages: [SessionMessage]

    enum CodingKeys: String, CodingKey {
        case messages
        case sessionID = "session_id"
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sessionID = try? c.decodeIfPresent(String.self, forKey: .sessionID)
        messages = try c.decode([LossyElement<SessionMessage>].self, forKey: .messages).compactMap(\.value)
    }
}
