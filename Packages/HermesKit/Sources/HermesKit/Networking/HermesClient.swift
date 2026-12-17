import Foundation

/// Talks to one Hermes Agent API server (`hermes gateway` with `API_SERVER_ENABLED=true`).
public struct HermesClient: Sendable {
    public let baseURL: URL
    private let apiKey: String
    private let session: URLSession

    public init(baseURL: URL, apiKey: String, session: URLSession = HermesClient.defaultSession) {
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.session = session
    }

    public static let defaultSession: URLSession = {
        let configuration = configured(.default)
        configuration.httpMaximumConnectionsPerHost = 6
        // The key only ever goes to the gateway: redirects elsewhere aren't followed.
        return URLSession(configuration: configuration, delegate: SameOriginRedirects.shared, delegateQueue: nil)
    }()

    /// A pooled session dedicated to `/health` probes: keeps TLS connections warm across 30 s
    /// liveness checks without queuing behind slow chat requests on `defaultSession`, while still
    /// enforcing `SameOriginRedirects`.
    public static let healthSession: URLSession = {
        let configuration = configured(.default)
        configuration.httpMaximumConnectionsPerHost = 2
        return URLSession(configuration: configuration, delegate: SameOriginRedirects.shared, delegateQueue: nil)
    }()

    /// A session for one check, nothing pooled or cached, which the caller invalidates once it's
    /// over: settings tried before they're saved, or a fresh liveness retry after a reused pooled
    /// link died. On the live session's pooled connection the handshake is long done, so a proxy
    /// would never ask for the certificate being tried (`docs/connecting-and-voice.md` §11.9).
    public static func checkingSession() -> URLSession {
        URLSession(configuration: configured(.ephemeral), delegate: SameOriginRedirects.shared, delegateQueue: nil)
    }

    private static func configured(_ configuration: URLSessionConfiguration) -> URLSessionConfiguration {
        // A gateway on a busy Mac can take minutes over a chat list while its health check
        // answers at once: requests wait it out, and `health()` alone decides "offline".
        configuration.timeoutIntervalForRequest = 120
        configuration.timeoutIntervalForResource = 60 * 60 * 6
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.waitsForConnectivity = false
        return configuration
    }

    /// Back from the background (or a sleeping Mac): the pool's idle connections may be gone,
    /// closed by the system while the app was suspended. The next requests open new ones instead
    /// of failing on a dead socket ("The network connection was lost").
    public static func recycleConnections() async {
        await defaultSession.flush()
        await healthSession.flush()
    }

    /// Loads a request. A read that lost its connection before the answer came (a pooled socket the
    /// system closed while the app was suspended, a tunnel still waking up) goes once more, on a
    /// fresh connection. Only reads: a write may have reached the gateway, and sending it again
    /// could do it twice.
    static func load(_ request: URLRequest, in session: URLSession) async throws -> (Data, URLResponse) {
        do {
            return try await session.data(for: request)
        } catch let error as URLError {
            guard let pause = retryPause(after: error, for: request) else { throw error }
            try await Task.sleep(for: pause)
            return try await session.data(for: request)
        }
    }

    /// How long to wait before reading again after `error`, or nil to give up.
    static func retryPause(after error: URLError, for request: URLRequest) -> Duration? {
        guard ["GET", "HEAD"].contains(request.httpMethod?.uppercased() ?? "GET") else { return nil }
        switch error.code {
        case .networkConnectionLost: return .milliseconds(250)
        // Right after the app comes back, a VPN (Tailscale) can take a moment to carry traffic.
        case .notConnectedToInternet: return .seconds(1)
        default: return nil
        }
    }

    private var host: String { baseURL.host() ?? baseURL.absoluteString }

    // MARK: - Server

    /// Unauthenticated liveness probe. Quick to answer even on a busy machine, so it gives up
    /// sooner than other requests: a Mac that's away is "offline" within seconds.
    public func health() async throws -> HealthStatus {
        try await get(["health"], authenticated: false, timeout: Self.healthTimeout)
    }

    public static let healthTimeout: TimeInterval = 15

    /// The health check, told apart by how it failed (`GatewayLiveness`): a gateway that took the
    /// connection and didn't answer in time is busy, not offline. Reuses `healthSession` so steady
    /// periodic probes skip cold TCP + TLS handshakes; if a reused idle connection fails, retries
    /// once on a fresh `checkingSession()` so a dead pooled socket never misclassifies the gateway.
    /// Throws only when cancelled.
    public func liveness(timeout: TimeInterval = HermesClient.healthTimeout) async throws(CancellationError) -> GatewayLiveness {
        try await liveness(
            timeout: timeout,
            primarySession: Self.healthSession,
            makeRetrySession: Self.checkingSession
        )
    }

    /// Runs the liveness probe on `primarySession` and retries once on a fresh session from
    /// `makeRetrySession` when a reused pooled connection fails with a transport error.
    func liveness(
        timeout: TimeInterval = HermesClient.healthTimeout,
        primarySession: URLSession,
        makeRetrySession: @Sendable () -> URLSession,
        assumePrimaryConnectionReused: Bool = false
    ) async throws(CancellationError) -> GatewayLiveness {
        var request = makeRequest("GET", ["health"], authenticated: false)
        request.timeoutInterval = timeout
        if let result = try await probeLiveness(
            request,
            in: primarySession,
            retryOnStaleReuse: true,
            assumeReusedConnection: assumePrimaryConnectionReused
        ) {
            return result
        }
        let fresh = makeRetrySession()
        defer { fresh.finishTasksAndInvalidate() }
        return try await probeLiveness(request, in: fresh, retryOnStaleReuse: false) ?? .unreachable(.unreachable(host: host, reason: .timedOut))
    }

    /// Runs one `/health` probe on `session`. Returns `nil` only when `retryOnStaleReuse` is true
    /// and a reused pooled connection failed with a transport error, signalling a fresh retry.
    private func probeLiveness(
        _ request: URLRequest,
        in session: URLSession,
        retryOnStaleReuse: Bool,
        assumeReusedConnection: Bool = false
    ) async throws(CancellationError) -> GatewayLiveness? {
        let witness = ConnectionWitness()
        do {
            let (data, response) = try await session.data(for: request, delegate: witness)
            guard let http = response as? HTTPURLResponse else { return .unreachable(.invalidResponse("not HTTP")) }
            guard (200..<300).contains(http.statusCode) else {
                return .unreachable(.from(http, body: data, url: request.url))
            }
            return .answering
        } catch let error as URLError {
            if error.code == .cancelled || Task.isCancelled { throw CancellationError() }
            if retryOnStaleReuse, assumeReusedConnection || witness.reusedConnection { return nil }
            return GatewayLiveness.after(error, connection: witness.reached, host: host)
        } catch {
            if Task.isCancelled { throw CancellationError() }
            return .unreachable(.invalidResponse(error.localizedDescription))
        }
    }

    /// `GET /health/detailed`, with the key: the gateway's process id, which a restart changes
    /// (the app's plugins wait for one, `docs/plugins.md` §2.1).
    public func healthDetail() async throws -> GatewayHealthDetail {
        try await get(["health", "detailed"], timeout: Self.healthTimeout)
    }

    public func capabilities() async throws -> ServerCapabilities {
        try await get(["v1", "capabilities"])
    }

    public func modelOptions(refresh: Bool = false) async throws -> ModelOptions {
        try ModelOptions.read(try await modelOptionsJSON(refresh: refresh))
    }

    /// `GET /api/model/options` as the gateway sent it, to keep on the device (`ModelOptions.read`).
    public func modelOptionsJSON(refresh: Bool = false) async throws -> Data {
        var query = [URLQueryItem(name: "include_unconfigured", value: "false")]
        if refresh { query.append(URLQueryItem(name: "refresh", value: "1")) }
        return try await data(for: makeRequest("GET", ["api", "model", "options"], query: query)).0
    }

    public func skills() async throws -> [Skill] {
        let envelope: ListEnvelope<Skill> = try await get(["v1", "skills"])
        return envelope.data
    }

    public func toolsets() async throws -> [Toolset] {
        let envelope: ListEnvelope<Toolset> = try await get(["v1", "toolsets"])
        return envelope.data
    }

    // MARK: - Sessions

    public func sessions(limit: Int = 50, offset: Int = 0) async throws -> SessionPage {
        try await get(["api", "sessions"], query: [
            URLQueryItem(name: "limit", value: String(limit)),
            URLQueryItem(name: "offset", value: String(offset)),
        ])
    }

    public func session(id: String) async throws -> HermesSession {
        let envelope: SessionEnvelope = try await get(["api", "sessions", id])
        return envelope.session
    }

    /// Creates an empty server-side session. Leave `title` nil so Hermes auto-titles it.
    ///
    /// With an `id` chosen here (`WaitingChat.newSessionID`), asking again is safe: Hermes refuses
    /// an id it has (409 `session_exists`), and the chat under it is the one asked for. One the
    /// person deleted stays refused (409 `session_deleted`).
    public func createSession(id: String? = nil, model: ModelSelection? = nil) async throws -> HermesSession {
        var body: [String: JSONValue] = ["source": .string("api_server")]
        if let id { body["id"] = .string(id) }
        if let model {
            body["model"] = .string(model.model)
            body["provider"] = .string(model.provider)
        }
        do {
            let envelope: SessionEnvelope = try await send("POST", ["api", "sessions"], body: body)
            return envelope.session
        } catch HermesError.server(status: 409, code: "session_exists"?, _) {
            guard let id else { throw HermesError.server(status: 409, code: "session_exists", message: nil) }
            return try await session(id: id)
        }
    }

    public func renameSession(id: String, title: String?) async throws -> HermesSession {
        let body: [String: JSONValue] = ["title": title.map(JSONValue.string) ?? .null]
        let envelope: SessionEnvelope = try await send("PATCH", ["api", "sessions", id], body: body)
        return envelope.session
    }

    /// - Parameter unread: Hermes' read mark (`docs/inbox.md` §1): `false` stamps it now, `true`
    ///   sets it to 0 (marked unread). The API server takes no other fields: anything else is
    ///   `400 unsupported_session_field`, as `unread` is on a gateway older than the read mark.
    public func setSessionFlags(id: String, pinned: Bool? = nil, archived: Bool? = nil, unread: Bool? = nil) async throws -> HermesSession {
        var body: [String: JSONValue] = [:]
        if let pinned { body["pinned"] = .bool(pinned) }
        if let archived { body["archived"] = .bool(archived) }
        if let unread { body["unread"] = .bool(unread) }
        let envelope: SessionEnvelope = try await send("PATCH", ["api", "sessions", id], body: body)
        return envelope.session
    }

    public func deleteSession(id: String) async throws {
        let _: JSONValue = try await send("DELETE", ["api", "sessions", id], body: Optional<JSONValue>.none)
    }

    /// Branches a conversation into a new session (the source session is ended).
    public func forkSession(id: String, title: String? = nil) async throws -> HermesSession {
        var body: [String: JSONValue] = [:]
        if let title { body["title"] = .string(title) }
        let envelope: SessionEnvelope = try await send("POST", ["api", "sessions", id, "fork"], body: body)
        return envelope.session
    }

    /// The live transcript (up to the latest 500 messages), resolved to the current compression tip.
    /// The newest `limit` messages, skipping the newest `offset` (`order=latest` pages count back
    /// from the end; rows still come oldest first).
    /// - Parameter includeCompacted: also the rows compression set aside (`include_compacted`), where
    ///   older widget payloads stay (`docs/widgets.md` §2).
    public func transcript(sessionID: String, limit: Int = SessionTranscript.firstPage, offset: Int = 0, includeCompacted: Bool = false) async throws -> SessionTranscript {
        var query = [
            URLQueryItem(name: "limit", value: String(limit)),
            URLQueryItem(name: "offset", value: String(offset)),
            URLQueryItem(name: "order", value: "latest"),
        ]
        if includeCompacted { query.append(URLQueryItem(name: "include_compacted", value: "true")) }
        let envelope: MessagesEnvelope = try await get(["api", "sessions", sessionID, "messages"], query: query)
        return SessionTranscript(sessionID: envelope.sessionID ?? sessionID, messages: envelope.data, hasEarlier: envelope.data.count >= limit)
    }

    // MARK: - Runs (detached turns)

    /// Starts a turn that keeps running on the server even if this app disconnects.
    ///
    /// - Parameter idempotencyKey: makes retries of the same submission safe.
    public func startRun(
        sessionID: String,
        input: String,
        model: ModelSelection?,
        reasoningEffort: ReasoningEffort?,
        instructions: String? = nil,
        idempotencyKey: String
    ) async throws -> String {
        var body: [String: JSONValue] = [
            "input": .string(input),
            "session_id": .string(sessionID),
        ]
        if let model {
            body["model"] = .string(model.model)
            body["provider"] = .string(model.provider)
        }
        if let reasoningEffort {
            body["model_options"] = .object(["reasoning_effort": .string(reasoningEffort.rawValue)])
        }
        if let instructions, !instructions.isEmpty {
            body["instructions"] = .string(instructions)
        }
        let created: RunCreated = try await send(
            "POST", ["v1", "runs"], body: body, headers: ["Idempotency-Key": idempotencyKey]
        )
        return created.runID
    }

    public func runStatus(runID: String) async throws -> RunStatus {
        try await get(["v1", "runs", runID])
    }

    /// Subscribes to a run's events. Pass the last seen `seq` to resume after a disconnect.
    public func runEvents(runID: String, after lastSeq: Int? = nil) -> AsyncThrowingStream<SequencedTurnEvent, any Error> {
        var query: [URLQueryItem] = []
        if let lastSeq { query.append(URLQueryItem(name: "last_seq", value: String(lastSeq))) }
        var request = makeRequest("GET", ["v1", "runs", runID, "events"], query: query)
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        if let lastSeq { request.setValue(String(lastSeq), forHTTPHeaderField: "Last-Event-ID") }
        request.timeoutInterval = 120
        return stream(request, decode: RunEventDecoder.decode)
    }

    public func stopRun(runID: String) async throws {
        let _: JSONValue = try await send("POST", ["v1", "runs", runID, "stop"], body: [String: JSONValue]())
    }

    /// Redirects a running turn with more input (`POST /v1/runs/{id}/steer`).
    public func steerRun(runID: String, text: String) async throws {
        let body: [String: JSONValue] = ["input": .string(text)]
        let _: JSONValue = try await send("POST", ["v1", "runs", runID, "steer"], body: body)
    }

    /// Answers an approval or a question the run waits on (`RunPromptAnswer`), in the generation
    /// it was asked in: read from the run's status when its event didn't say, and read again, to
    /// send once more, if Hermes says it moved while the prompt still waits.
    @discardableResult
    public func answer(_ answer: RunPromptAnswer, runID: String) async throws -> RunPromptOutcome {
        var generation = answer.generation
        if generation == nil, answer.requestID != nil {
            // A read that fails goes to the caller, which asks again: the short body it would send
            // instead is refused for good by a gateway that wants the generation. A gateway that
            // doesn't know the run (an older one's session stream) takes the short body.
            do {
                generation = try await runStatus(runID: runID).executionGeneration
            } catch HermesError.notFound {
                generation = nil
            }
        }
        var retried = false
        while true {
            do {
                let reply: JSONValue = try await send(
                    "POST", ["v1", "runs", runID, answer.kind.rawValue], body: answer.body(generation: generation)
                )
                // Settled elsewhere between Hermes's check and the answer.
                return reply["status"]?.stringValue == "already_resolved" ? .notPending : .answered
            } catch let error as HermesError {
                var status: RunStatus?
                if case .server(409, "stale_generation", _) = error {
                    status = try? await runStatus(runID: runID)
                }
                switch answer.next(after: error, status: status, retried: retried) {
                case .retry(let fresh):
                    generation = fresh
                    retried = true
                case .settled(let outcome):
                    return outcome
                case .fail:
                    throw RunPromptAnswer.describing(error)
                }
            }
        }
    }

    // MARK: - Session chat stream (multimodal turns)

    /// Streams one turn with image attachments. Disconnecting interrupts the turn.
    public func streamChat(
        sessionID: String,
        text: String,
        imageDataURLs: [String],
        model: ModelSelection?,
        reasoningEffort: ReasoningEffort?
    ) -> AsyncThrowingStream<SequencedTurnEvent, any Error> {
        var parts: [JSONValue] = []
        if !text.isEmpty {
            parts.append(.object(["type": .string("text"), "text": .string(text)]))
        }
        for url in imageDataURLs {
            parts.append(.object(["type": .string("image_url"), "image_url": .object(["url": .string(url)])]))
        }
        var body: [String: JSONValue] = ["message": .array(parts)]
        if let model {
            body["model"] = .string(model.model)
            body["provider"] = .string(model.provider)
            body["require_model_lock"] = .bool(true)
        }
        if let reasoningEffort {
            body["model_options"] = .object(["reasoning_effort": .string(reasoningEffort.rawValue)])
        }
        var request = makeRequest("POST", ["api", "sessions", sessionID, "chat", "stream"])
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONEncoder().encode(body)
        request.timeoutInterval = 120
        return stream(request, decode: SessionStreamDecoder.decode)
    }

    // MARK: - Jobs

    public func jobs() async throws -> [CronJob] {
        let envelope: JobsEnvelope = try await get(["api", "jobs"], query: [URLQueryItem(name: "include_disabled", value: "true")])
        return envelope.jobs
    }

    public func createJob(_ job: NewCronJob) async throws -> CronJob {
        let envelope: JobEnvelope = try await send("POST", ["api", "jobs"], body: job)
        return envelope.job
    }

    public func pauseJob(id: String) async throws -> CronJob {
        let envelope: JobEnvelope = try await send("POST", ["api", "jobs", id, "pause"], body: [String: JSONValue]())
        return envelope.job
    }

    public func resumeJob(id: String) async throws -> CronJob {
        let envelope: JobEnvelope = try await send("POST", ["api", "jobs", id, "resume"], body: [String: JSONValue]())
        return envelope.job
    }

    public func runJobNow(id: String) async throws {
        let _: JSONValue = try await send("POST", ["api", "jobs", id, "run"], body: [String: JSONValue]())
    }

    public func deleteJob(id: String) async throws {
        let _: JSONValue = try await send("DELETE", ["api", "jobs", id], body: Optional<JSONValue>.none)
    }

    // MARK: - Plumbing

    func makeRequest(_ method: String, _ path: [String], query: [URLQueryItem] = [], authenticated: Bool = true) -> URLRequest {
        var url = baseURL
        for component in path {
            url.append(component: component)
        }
        if !query.isEmpty {
            url.append(queryItems: query)
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if authenticated {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        // An access gateway in front of Hermes sees every request first, the health check included.
        GatewayAccessRegistry.shared.prepare(&request)
        return request
    }

    private func get<Response: Decodable>(
        _ path: [String], query: [URLQueryItem] = [], authenticated: Bool = true, timeout: TimeInterval? = nil
    ) async throws -> Response {
        var request = makeRequest("GET", path, query: query, authenticated: authenticated)
        if let timeout { request.timeoutInterval = timeout }
        return try await perform(request)
    }

    private func send<Response: Decodable>(
        _ method: String, _ path: [String], body: (some Encodable)?, headers: [String: String] = [:]
    ) async throws -> Response {
        var request = makeRequest(method, path)
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(body)
        }
        for (field, value) in headers {
            request.setValue(value, forHTTPHeaderField: field)
        }
        return try await perform(request)
    }

    private func perform<Response: Decodable>(_ request: URLRequest) async throws -> Response {
        let (data, _) = try await data(for: request)
        if data.isEmpty, let empty = JSONValue.null as? Response {
            return empty
        }
        do {
            return try JSONDecoder().decode(Response.self, from: data)
        } catch {
            throw HermesError.invalidResponse("\(request.url?.path() ?? ""): \(Self.describe(error))")
        }
    }

    private func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await Self.load(request, in: session)
        } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            throw HermesError.from(urlError: error, host: host)
        }
        guard let http = response as? HTTPURLResponse else {
            throw HermesError.invalidResponse("not HTTP")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw HermesError.from(http, body: data, url: request.url)
        }
        return (data, http)
    }

    private func stream(
        _ request: URLRequest,
        decode: @escaping @Sendable (ServerSentEvent) -> [SequencedTurnEvent]
    ) -> AsyncThrowingStream<SequencedTurnEvent, any Error> {
        let session = session
        let host = host
        return AsyncThrowingStream { continuation in
            let task = Task {
                var answered = false
                do {
                    let download = try await Self.download(request, in: session)
                    defer { download.cancel() }
                    answered = true
                    guard let http = download.response as? HTTPURLResponse else {
                        throw HermesError.invalidResponse("not HTTP")
                    }
                    guard (200..<300).contains(http.statusCode) else {
                        var body = Data()
                        for try await chunk in download.body {
                            body.append(chunk)
                            if body.count > 64_000 { break }
                        }
                        throw HermesError.from(http, body: body.prefix(64_001), url: request.url)
                    }
                    var parser = ServerSentEventParser()
                    for try await chunk in download.body {
                        for frame in parser.consume(chunk) {
                            for event in decode(frame) {
                                continuation.yield(event)
                            }
                        }
                    }
                    continuation.finish()
                } catch let error as URLError where error.code == .cancelled {
                    continuation.finish(throwing: CancellationError())
                } catch let error as URLError {
                    continuation.finish(throwing: HermesError.from(urlError: error, host: host, afterAnswer: answered))
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Opens a stream, once more on a fresh connection if a read lost its pooled one (`load`).
    private static func download(_ request: URLRequest, in session: URLSession) async throws -> ChunkedDownload {
        do {
            return try await ChunkedDownload.open(request, in: session)
        } catch let error as URLError {
            guard let pause = retryPause(after: error, for: request) else { throw error }
            try await Task.sleep(for: pause)
            return try await ChunkedDownload.open(request, in: session)
        }
    }

    private static func describe(_ error: any Error) -> String {
        switch error {
        case DecodingError.keyNotFound(let key, _): "missing \(key.stringValue)"
        case DecodingError.typeMismatch(_, let context), DecodingError.valueNotFound(_, let context), DecodingError.dataCorrupted(let context):
            context.codingPath.map(\.stringValue).joined(separator: ".")
        default: error.localizedDescription
        }
    }
}
