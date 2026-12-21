import Foundation
import Synchronization

/// One inbound frame on the `/api/ws` JSON-RPC gateway (`hermes serve`).
public enum GatewayFrame: Sendable, Equatable {
    /// `{"method":"event","params":{"type","session_id","seq","payload"}}`
    case event(GatewayEvent)
    /// A server→client request (approval, clarify, sudo, secret…), answered by id.
    case request(GatewayServerRequest)
    /// A response to one of our requests.
    case response(id: String, result: JSONValue?, error: GatewayRPCError?)

    /// Classifies one text frame. Returns `nil` for anything that isn't a JSON-RPC object.
    public static func parse(_ text: String) -> GatewayFrame? {
        guard let json = JSONValue.parse(text), case .object(let object) = json else { return nil }
        let method = object["method"]?.stringValue
        let id = object["id"].flatMap(Self.idString)
        if method == "event", let params = object["params"] {
            return .event(GatewayEvent(params: params))
        }
        if let method, let id {
            return .request(GatewayServerRequest(id: id, method: method, params: object["params"] ?? .object([:])))
        }
        if let id {
            let error = object["error"].map(GatewayRPCError.init(json:))
            return .response(id: id, result: object["result"], error: error)
        }
        return nil
    }

    static func idString(_ value: JSONValue) -> String? {
        switch value {
        case .string(let text): text
        case .number(let number): String(Int64(number))
        default: nil
        }
    }
}

public struct GatewayEvent: Sendable, Equatable {
    public var type: String
    /// Runtime session id (8 hex). Empty for session-less broadcasts.
    public var sessionID: String
    public var seq: Int?
    public var payload: JSONValue
    /// The replay epoch `seq` counts in (Hermes Agent 0.23 stamps each session event with it);
    /// nil from older gateways (`ReplayCursor`).
    public var replayEpoch: String?
    /// The execution the session authority claimed for the turn this event belongs to; nil from
    /// the legacy dispatcher (`ExecutionFence`).
    public var executionGeneration: Int?

    public init(type: String, sessionID: String, seq: Int?, payload: JSONValue, replayEpoch: String? = nil, executionGeneration: Int? = nil) {
        self.type = type
        self.sessionID = sessionID
        self.seq = seq
        self.payload = payload
        self.replayEpoch = replayEpoch
        self.executionGeneration = executionGeneration
    }

    init(params: JSONValue) {
        type = params["type"]?.stringValue ?? ""
        sessionID = params["session_id"]?.stringValue ?? ""
        seq = params["seq"]?.truncatedIntValue
        payload = params["payload"] ?? .object([:])
        replayEpoch = params["replay_epoch"]?.stringValue
        executionGeneration = params["execution_generation"]?.truncatedIntValue
    }
}

public struct GatewayServerRequest: Sendable, Equatable {
    public var id: String
    public var method: String
    public var params: JSONValue

    public var sessionID: String { params["session_id"]?.stringValue ?? "" }

    public init(id: String, method: String, params: JSONValue) {
        self.id = id
        self.method = method
        self.params = params
    }
}

public struct GatewayRPCError: Error, Sendable, Equatable, LocalizedError {
    public var code: Int
    public var message: String
    public var data: JSONValue?

    init(json: JSONValue) {
        code = json["code"]?.truncatedIntValue ?? -1
        message = json["message"]?.stringValue ?? "Request failed"
        data = json["data"]
    }

    public init(code: Int, message: String, data: JSONValue? = nil) {
        self.code = code
        self.message = message
        self.data = data
    }

    public var errorDescription: String? {
        switch code {
        case 4009: "This Bot is still busy with its last message. Try again when it's done."
        case 4062: "A Bot with that name already exists."
        case 4064: "That bot doesn't exist on this Hermes backend."
        case 4090:
            // Hermes says why in `data.reason`: each reason has its own line, and one the app
            // doesn't know shows Hermes's own message (`SendRefusal`).
            SendRefusal(self)?.line ?? message
        case 5035: "Hermes is restarting. Reconnecting…"
        case -32601: HermesVersionGap.message
        default: message
        }
    }

    /// Why Hermes refused a turn (4090): `SESSION_NOT_OWNED`, `SESSION_OWNER_BUSY`,
    /// `SESSION_OWNER_UNCONFIRMED`, `MAX_CONCURRENT_SESSIONS`, `SESSION_COORDINATION_UNAVAILABLE`,
    /// or none (`SendRefusal`).
    public var refusalReason: String? { data?["reason"]?.stringValue }

    /// The chat is held by another Hermes process (a Bot's one-shot `hermes chat` answering
    /// another Bot, a routine): Hermes takes one writer per chat, so this send waits its turn.
    public var isHeldElsewhere: Bool { code == 4090 && refusalReason == "SESSION_NOT_OWNED" }

    /// The runtime session id is stale; re-resume by the stored id. Only Hermes's own refusals for a
    /// session it doesn't have count: the legacy dispatcher's 4001 "session not found", which carries
    /// no reason, and the session authority's 4001 `not_found`. Any other 4001 (`invalid_params`,
    /// `permission_denied`, `runtime_draining`…) is a refusal to show, never a reason to resume,
    /// except a submit's `permission_denied`, which only `PromptSubmitContract.isStaleSession` reads.
    public var isSessionNotFound: Bool {
        guard code == 4001 else { return false }
        if let reason = refusalReason { return reason == "not_found" }
        return message == "session not found"
    }
}

/// A JSON-RPC 2.0 client for the Hermes backend gateway socket (`/api/ws`), the
/// transport Hermes Desktop uses for chat, profiles (Bots) and routines.
///
/// One socket serves every profile: per-request `profile` params pick the Bot.
public actor GatewaySocket {
    public enum Message: Sendable {
        case frame(GatewayFrame)
        case closed((any Error)?)
    }

    public enum Failure: Error, LocalizedError, Equatable {
        case notConnected
        case handshakeTimedOut
        case missingExecutionGeneration
        /// The socket closed, in words naming the backend's host, and why when this socket wrote
        /// the reason itself.
        case closed(String, kind: CloseKind? = nil)
        case timedOut(method: String)

        public var errorDescription: String? {
            switch self {
            case .notConnected: "Not connected to Bot Mode's backend."
            case .handshakeTimedOut: "Bot Mode's backend didn't answer. Check the address and that `hermes serve` is running."
            case .missingExecutionGeneration: "Hermes hasn't identified the running turn yet."
            case .closed(let reason, _): reason
            case .timedOut(let method): "Hermes didn't answer \(method) in time."
            }
        }

        /// Why a socket closed, for `Problem` (`docs/errors.md` §7.2): the backend refused the
        /// sign-in (4401) or this device's host or origin (4403), its gateway isn't running
        /// (4513, with Hermes's reason), or the link dropped. Nil for a reason this socket didn't
        /// write.
        public enum CloseKind: Sendable, Equatable {
            case signInRefused, originRefused, lost
            case gatewayUnavailable(reason: String?)

            /// 4513 while the gateway is still on its way up: Bot Mode tries again by itself.
            public var gatewayStarting: Bool {
                if case .gatewayUnavailable(let reason) = self { SessionRelay.isStarting(reason) } else { false }
            }

            /// 4513 for a gateway only the person can start: Bot Mode stops retrying.
            public var gatewayDown: Bool {
                if case .gatewayUnavailable = self { !gatewayStarting } else { false }
            }
        }

        public var closeKind: CloseKind? {
            guard case .closed(_, let kind) = self else { return nil }
            return kind
        }

        /// The reasons this socket closes with, each naming the backend's real host and carrying
        /// its kind, so nothing reads the kind back from the words.
        static func signInRefused(_ host: String) -> Failure {
            .closed("\(host) refused Bot Mode's sign-in. Sign in again in Edit Gateway.", kind: .signInRefused)
        }
        static func originRefused(_ host: String) -> Failure {
            .closed("\(host) didn't allow this device's connection (its host or origin).", kind: .originRefused)
        }
        static func lost(_ host: String) -> Failure { .closed("Lost the connection to \(host).", kind: .lost) }
        static func gatewayUnavailable(_ host: String, reason: String?) -> Failure {
            .closed("\(host)'s gateway isn't running.", kind: .gatewayUnavailable(reason: reason))
        }
        static func disconnected(_ host: String) -> Failure { .closed("Disconnected from \(host).", kind: .lost) }
    }

    /// The backend's host as the reasons name it.
    nonisolated var hostWord: String { url.host().flatMap { $0.isEmpty ? nil : $0 } ?? "Bot Mode's backend" }

    /// What a log may say about a failure: its domain and code, never its text, which can carry a
    /// URL or Hermes's own words. A refusal's code is Hermes's, not the bridged error's.
    public nonisolated static func failureLogFields(_ error: any Error) -> (domain: String, code: Int) {
        let failure = error as NSError
        return (failure.domain, (error as? GatewayRPCError)?.code ?? failure.code)
    }

    /// Heartbeat timing: 10 s while active, lengthened to 60 s while macOS is in the background so
    /// idle sockets don't wake the CPU and radio every 10 s.
    public struct HeartbeatCadence: Sendable, Equatable {
        public let interval: Double
        public let staleAfter: Double

        public init(interval: Double, staleAfter: Double) {
            self.interval = interval
            self.staleAfter = staleAfter
        }

        public static let foreground = HeartbeatCadence(interval: 10, staleAfter: 75)
        public static let background = HeartbeatCadence(interval: 60, staleAfter: 180)

        public static func current(inBackground: Bool) -> HeartbeatCadence {
            inBackground ? .background : .foreground
        }
    }

    private static let appInBackground = Mutex<Bool>(false)

    /// Tells open sockets whether the Mac app is currently behind other apps so their heartbeat
    /// cadence backs off without importing AppKit into `HermesKit`.
    public nonisolated static func setAppInBackground(_ inBackground: Bool) {
        appInBackground.withLock { $0 = inBackground }
    }

    public nonisolated static var isAppInBackground: Bool {
        appInBackground.withLock { $0 }
    }

    private let url: URL
    private let session: URLSession
    /// A session made for this socket alone, closed with it.
    private let ownsSession: Bool
    private let isBackgrounded: @Sendable () -> Bool
    /// Closed for good: a socket is opened once (its own session is gone with it).
    private var isFinished = false
    /// First terminal error passed to `shutdown(error:)`, kept so `waitForReady()` throws it
    /// immediately if `receiveLoop()` fails before the connect task group installs `readyContinuation`.
    private var finishError: (any Error)?
    private var task: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var heartbeatTask: Task<Void, Never>?
    private var pending: [String: CheckedContinuation<JSONValue, any Error>] = [:]
    private var subscribers: [UUID: AsyncStream<Message>.Continuation] = [:]
    private var readyContinuation: CheckedContinuation<Void, any Error>?
    private var isReady = false
    private var nextID = 0
    /// One encoder for every frame this socket writes, rather than one made per call.
    private let encoder = JSONEncoder()
    private var lastInbound = Date()
    /// The backend answers `gateway.ping` (it said `heartbeat` in `gateway.ready`).
    private var serverHeartbeat = false
    public private(set) var isOpen = false
    /// Identifies the backend process; a change means event watermarks are void. A session's own
    /// replay epoch, which `session.events.since` takes, rides on its events (`ReplayCursor`).
    public private(set) var replayEpoch: String?
    /// The socket is served by the gateway's session authority (`gateway.ready` said
    /// `session_authority`, Hermes Agent 0.23.3 and newer), whose parameter rules differ from the
    /// legacy dispatcher's (`PromptSubmitContract`). Read once per socket: a reconnect is a new one.
    public private(set) var sessionAuthority = false
    /// The Bot Chat each profile's commands run in on a session authority, by profile name ("" for
    /// the gateway's own). Kept per socket, which is per backend process.
    private var commandSessions: [String: Task<String, any Error>] = [:]
    /// Asked when the socket has heard nothing past `staleAfter`: true keeps it open, because the
    /// backend's machine still answers (Hermes's gateway, the process Telegram rides on), so the
    /// dashboard's event loop is frozen, not the link dead. Up to `longestStall`.
    private var stillThere: (@Sendable () async -> Bool)?
    /// Quiet past `staleAfter`, kept open by `stillThere`: the backend is stalled.
    public private(set) var isStalled = false

    /// Keeps a quiet socket open while `check` says the backend's machine answers.
    public func keepOpenWhile(_ check: @escaping @Sendable () async -> Bool) {
        stillThere = check
    }

    /// - Parameter session: by default the socket has a session of its own, so its upgrade never
    ///   rides a pooled connection the system closed while the app was suspended.
    public init(url: URL, session: URLSession? = nil, isBackgrounded: @escaping @Sendable () -> Bool = { GatewaySocket.isAppInBackground }) {
        self.url = url
        ownsSession = session == nil
        self.isBackgrounded = isBackgrounded
        // Redirects only on the same server: the socket's URL carries its token.
        self.session = session ?? URLSession(configuration: Self.sessionConfiguration, delegate: SameOriginRedirects.shared, delegateQueue: nil)
    }

    private static var sessionConfiguration: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.default
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return configuration
    }

    /// Opens the socket, waits for `gateway.ready`, and opts into server requests
    /// (without `client.capabilities` approvals are never delivered).
    public func connect() async throws {
        guard task == nil else { return }
        guard !isFinished else { throw finishError ?? Failure.disconnected(hostWord) }
        var upgrade = URLRequest(url: url)
        upgrade.timeoutInterval = 15
        GatewayAccessRegistry.shared.prepare(&upgrade)
        let task = session.webSocketTask(with: upgrade)
        task.maximumMessageSize = 64 * 1024 * 1024
        self.task = task
        task.resume()
        receiveTask = Task { [weak self] in await self?.receiveLoop() }

        do {
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask { try await self.waitForReady() }
                group.addTask {
                    // A backend that accepted the socket is there, just busy: a loaded machine took
                    // over 12 s to say ready, and each retry asked it for the same work again.
                    try await Task.sleep(for: .seconds(Self.readyTimeout))
                    throw Failure.handshakeTimedOut
                }
                defer { group.cancelAll() }
                try await group.next()
            }
            if isFinished { throw finishError ?? Failure.disconnected(hostWord) }
            isOpen = true
            _ = try await request("client.capabilities", ["server_requests": .bool(true)])
        } catch {
            // A socket that never got going must not keep its receive loop or heartbeat.
            shutdown(error: error)
            throw error
        }
    }

    func waitForReady() async throws {
        // `gateway.ready`, an upgrade refusal, or a close may already have landed before this
        // task entered the actor.
        if isFinished { throw finishError ?? Failure.disconnected(hostWord) }
        if isReady { return }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                if isFinished {
                    continuation.resume(throwing: finishError ?? Failure.disconnected(hostWord))
                } else if isReady {
                    continuation.resume()
                } else if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    readyContinuation = continuation
                }
            }
        } onCancel: {
            Task { await self.cancelReadyWait() }
        }
    }

    private func cancelReadyWait() {
        readyContinuation?.resume(throwing: CancellationError())
        readyContinuation = nil
    }

    /// Every frame and the final close, for as long as the caller iterates.
    public func messages() -> AsyncStream<Message> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<Message>.makeStream(bufferingPolicy: .unbounded)
        guard task != nil else {
            // Already closed: say so at once rather than leaving the caller waiting forever.
            continuation.yield(.closed(Failure.disconnected(hostWord)))
            continuation.finish()
            return stream
        }
        subscribers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeSubscriber(id) }
        }
        return stream
    }

    private func removeSubscriber(_ id: UUID) {
        subscribers[id] = nil
    }

    /// Sends a request and waits for its response. On a session authority a `command.dispatch`
    /// that names no session carries its profile's Bot Chat (`CommandDispatchSession`), so every
    /// caller, the app's one-off sockets included, asks the same way it always has.
    public func request(_ method: String, _ params: [String: JSONValue] = [:], timeout: Duration = .seconds(120)) async throws -> JSONValue {
        guard CommandDispatchSession.needsSession(method: method, params: params, sessionAuthority: sessionAuthority) else {
            return try await send(method, params, timeout: timeout)
        }
        let profile = CommandDispatchSession.profile(of: params)
        return try await CommandDispatchSession.sending(params) { stale in
            try await self.commandSession(profile: profile, replacing: stale)
        } send: { params in
            try await self.send(method, params, timeout: timeout)
        }
    }

    /// Stops the chat's running turn (`session.interrupt`, `docs/follow-ups.md` §4). Returns
    /// whether the session authority took it, which keeps its queue; the legacy dispatcher empties it.
    public func interrupt(sessionID: String, profile: String?, generation: Int?) async throws -> Bool {
        let authority = sessionAuthority
        _ = try await request("session.interrupt", try Self.interruptParams(
            sessionID: sessionID, profile: profile, generation: generation, authority: authority))
        return authority
    }

    /// The legacy dispatcher takes the session alone and purges its queue with the turn
    /// (`tui_gateway/methods_session_interrupt.py`). The session authority's contract
    /// (`tui_gateway/contracts/canonical_sessions.py` `CanonicalControlParams`: `session_id`,
    /// `execution_generation`, `profile`) stops only the generation named and refuses any other,
    /// a missing one included, as `stale_generation` (`gateway/session_authority.py` `interrupt`),
    /// so a Stop that can't name one never goes.
    public static func interruptParams(sessionID: String, profile: String?, generation: Int?,
                                       authority: Bool) throws -> [String: JSONValue] {
        var params: [String: JSONValue] = ["session_id": .string(sessionID)]
        guard authority else { return params }
        guard let generation else { throw Failure.missingExecutionGeneration }
        params["execution_generation"] = .number(Double(generation))
        if let profile { params["profile"] = .string(profile) }
        return params
    }

    /// The Bot Chat a command runs in, per profile, looked up once per socket: concurrent
    /// commands share one lookup, so they never make two chats. `stale`, the session Hermes said
    /// is gone, is looked up again, once for all the commands that found it gone.
    private func commandSession(profile: String?, replacing stale: String?) async throws -> String {
        let key = profile ?? ""
        if let stale, let lookup = commandSessions[key], (try? await lookup.value) == stale {
            if commandSessions[key] == lookup { commandSessions[key] = nil }
        }
        if let lookup = commandSessions[key] { return try await lookup.value }
        let lookup = Task { try await CommandDispatchSession.openBotChat(profile: profile) { method, params in
            try await self.send(method, params, timeout: .seconds(30))
        } }
        commandSessions[key] = lookup
        do {
            return try await lookup.value
        } catch {
            // A failed lookup is asked again by the next command, never kept.
            if commandSessions[key] == lookup { commandSessions[key] = nil }
            throw error
        }
    }

    private func send(_ method: String, _ params: [String: JSONValue], timeout: Duration) async throws -> JSONValue {
        try Task.checkCancellation()
        guard let task else { throw Failure.notConnected }
        nextID += 1
        let id = "r\(nextID)"
        let frame: JSONValue = .object([
            "jsonrpc": .string("2.0"), "id": .string(id), "method": .string(method), "params": .object(params),
        ])
        let text = String(decoding: try encoder.encode(frame), as: UTF8.self)
        try Task.checkCancellation()

        let timeoutTask = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled else { return }
            await self?.fail(id: id, with: Failure.timedOut(method: method))
        }
        defer { timeoutTask.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<JSONValue, any Error>) in
                guard !Task.isCancelled else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                pending[id] = continuation
                task.send(.string(text)) { error in
                    guard let error else { return }
                    Task { await self.failSend(id: id, with: error) }
                }
            }
        } onCancel: {
            Task { await self.fail(id: id, with: CancellationError()) }
        }
    }

    /// Answers a server→client request (approval, clarify, …). Returns whether the answer was
    /// written to an open socket (Hermes acknowledges nothing: `AnswerLedger`).
    @discardableResult
    public func respond(to requestID: String, result: JSONValue) async -> Bool {
        await sendRaw(.object(["jsonrpc": .string("2.0"), "id": .string(requestID), "result": result]))
    }

    /// Declines a server request we can't handle (desktop-only bridges and the like).
    public func decline(_ requestID: String, code: Int = -32601, message: String = "Not supported by this client") async {
        await sendRaw(.object([
            "jsonrpc": .string("2.0"), "id": .string(requestID),
            "error": .object(["code": .number(Double(code)), "message": .string(message)]),
        ]))
    }

    public func close() {
        shutdown(error: nil)
    }

    // MARK: - Internals

    @discardableResult
    private func sendRaw(_ frame: JSONValue) async -> Bool {
        guard let task, let data = try? encoder.encode(frame) else { return false }
        do {
            try await task.send(.string(String(decoding: data, as: UTF8.self)))
            return true
        } catch {
            return false
        }
    }

    private func fail(id: String, with error: any Error) {
        pending.removeValue(forKey: id)?.resume(throwing: error)
    }

    /// A request the socket couldn't write: the system's socket error is read like a close, so a
    /// call cut off mid-request names the drop or why the backend can't be reached, never an
    /// error `Problem` has no explanation for (`docs/errors.md` §7.2).
    private func failSend(id: String, with error: any Error) {
        fail(id: id, with: closeReason(for: error))
    }

    private func receiveLoop() async {
        while let task = self.task {
            do {
                let message = try await task.receive()
                heard()
                let text: String? = switch message {
                case .string(let text): text
                case .data(let data): String(data: data, encoding: .utf8)
                @unknown default: nil
                }
                // A frame may carry several newline-delimited objects; most carry one, parsed as
                // is rather than split and copied.
                guard let text else { continue }
                if !text.utf8.contains(UInt8(ascii: "\n")) {
                    if let frame = GatewayFrame.parse(text) { handle(frame) }
                    continue
                }
                for line in text.split(whereSeparator: \.isNewline) {
                    if let frame = GatewayFrame.parse(String(line)) {
                        handle(frame)
                    }
                }
            } catch {
                shutdown(error: closeReason(for: error))
                return
            }
        }
    }

    private func closeReason(for error: any Error) -> any Error {
        // No task means `shutdown` already ran and gave every waiter its reason; a late caller
        // has no one left to tell, so its error is passed on as it is.
        guard let task else { return error }
        if let refused = AccessRefusal.refused(task, error: error) { return refused }
        switch task.closeCode.rawValue {
        case 4401: return Failure.signInRefused(hostWord)
        // Hermes Agent 1.0's relay also closes with 4403 when a socket's ticket names another Bot's
        // profile than the one it asks for (`web_server_session_relay.py` `TicketProfileMismatch`).
        case 4403: return Failure.originRefused(hostWord)
        // Hermes answered, but the gateway its chats run on didn't: the reason says why
        // (`gateway_unavailable: gateway_absent:runtime_exited`, `docs/errors.md` §7.5).
        case 4513:
            let reason = task.closeReason.flatMap { String(data: $0, encoding: .utf8) }
            return Failure.gatewayUnavailable(hostWord, reason: reason.flatMap(GatewayUnavailable.reason(fromClose:)))
        // The relay's gateway socket ended without a close: nothing is wrong with this device, so
        // the roster reconnects as for any other drop.
        case 4514: return Failure.lost(hostWord)
        default: return Self.dropped(error, host: hostWord)
        }
    }

    /// Why the receive loop stopped, or a request couldn't be written, when the backend didn't
    /// say: a network error keeps its own words; a system socket error that says the backend
    /// can't be reached (no route, refused, timed out) becomes that §5 reason, so its checks
    /// (Wi-Fi, Tailscale, `hermes serve`) apply; anything else (a reset, a plain close) is the
    /// socket's own "lost the connection", so an answer or call it cut short names the drop
    /// rather than an error `Problem` can't explain (`docs/errors.md` §7.2).
    nonisolated static func dropped(_ error: any Error, host: String) -> any Error {
        if error is URLError || error is Failure || error is HermesError { return error }
        let failure = error as NSError
        if posixDomains.contains(failure.domain), let reason = unreachableReason(posix: Int32(failure.code)) {
            return HermesError.unreachable(host: host, reason: reason)
        }
        return Failure.lost(host)
    }

    /// Where a socket error's POSIX code arrives: Foundation's domain, or Network.framework's, which
    /// a WebSocket task can pass up unchanged.
    nonisolated static let posixDomains: Set<String> = [NSPOSIXErrorDomain, "kNWErrorDomainPOSIX"]

    /// The §5 reason a system socket error stands for, as `HermesError.reason(of:)` reads the
    /// same codes under a `URLError`. Nil for a link that was up and dropped.
    nonisolated static func unreachableReason(posix code: Int32) -> HermesError.Reason? {
        switch code {
        case ENETDOWN, ENETUNREACH, EHOSTDOWN, EHOSTUNREACH: .noRoute
        case ECONNREFUSED: .cannotConnect
        case ETIMEDOUT: .timedOut
        default: nil
        }
    }

    private func handle(_ frame: GatewayFrame) {
        switch frame {
        case .event(let event):
            if event.type == "gateway.ready" {
                replayEpoch = event.payload["replay_epoch"]?.stringValue
                serverHeartbeat = event.payload["heartbeat"]?.boolValue == true
                sessionAuthority = event.payload["session_authority"]?.boolValue == true
                startHeartbeat()
                isReady = true
                readyContinuation?.resume()
                readyContinuation = nil
                return
            }
        case .response(let id, let result, let error):
            if let continuation = pending.removeValue(forKey: id) {
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: result ?? .null)
                }
            }
            return
        case .request:
            break
        }
        for subscriber in subscribers.values {
            subscriber.yield(.frame(frame))
        }
    }

    /// Keeps the link proven: a quiet socket is pinged every 10 s in front (60 s while macOS is
    /// backgrounded), and one that has heard nothing past `cadence.staleAfter` is closed so the
    /// roster reconnects, instead of waiting on a connection a network change or a sleep already
    /// killed (those are probed straight away). Not sooner: a backend on a busy Mac goes quiet for
    /// a minute or more and then carries on, and closing it then only queued a reconnect behind the
    /// same stall. Uses `gateway.ping` when the backend offers it (it also keeps the backend's side
    /// of the session alive), else a WebSocket ping.
    private func startHeartbeat() {
        heartbeatTask?.cancel()
        heartbeatTask = Task { [weak self] in
            var beat = 0
            while !Task.isCancelled {
                guard let self else { return }
                let cadence = await self.currentCadence()
                let asleep = ContinuousClock.now
                try? await Task.sleep(for: .seconds(cadence.interval), tolerance: .seconds(cadence.interval * 0.1))
                guard !Task.isCancelled else { return }
                beat += 1
                // Woke far later than asked: the app was suspended or the Mac slept. The silence is
                // ours, not the backend's, so ask the link once (a failed probe closes it) rather
                // than calling it stale for the time nobody was listening.
                if ContinuousClock.now - asleep > .seconds(cadence.interval * 3) {
                    _ = await self.probe(timeout: .seconds(5))
                    continue
                }
                let activeCadence = await self.currentCadence()
                if await self.isStale(after: max(cadence.staleAfter, activeCadence.staleAfter)) {
                    if await self.waitsOutStall() { continue }
                    await self.shutdown(error: Failure.lost(self.hostWord))
                    return
                }
                // Recent traffic (a roster poll, a streaming turn) already proves the link.
                guard await self.isQuiet(interval: activeCadence.interval) else { continue }
                await self.ping(beat: beat)
            }
        }
    }

    static let heartbeatInterval: Double = HeartbeatCadence.foreground.interval
    /// How long an opened socket may take to say `gateway.ready` (a busy Mac's backend can take most
    /// of a minute, and Hermes Agent 1.0's relay waits up to 60 s for a gateway that's starting,
    /// `_SETTLE_S`, before it says anything). One that can't connect at all fails sooner: the
    /// upgrade request times out after 15 s and closes the wait.
    static let readyTimeout: Double = 90
    static let staleAfter: Double = HeartbeatCadence.foreground.staleAfter
    /// The longest a quiet socket is kept for a backend that's stalled (Hermes's dashboard was seen
    /// frozen for 349 s). A new socket couldn't get in any sooner: it waits on the same loop.
    static let longestStall: Double = 600

    private func currentCadence() -> HeartbeatCadence {
        HeartbeatCadence.current(inBackground: isBackgrounded())
    }

    /// Stale, but its machine still answers: keep the socket and keep pinging (the backend reads
    /// them all when it wakes and answers), up to `longestStall`.
    private func waitsOutStall() async -> Bool {
        guard let stillThere, Date().timeIntervalSince(lastInbound) < Self.longestStall else { return false }
        let there = await stillThere()
        guard isOpen else { return false }
        isStalled = there
        if there { await ping(beat: 0) }
        return there
    }

    private func ping(beat: Int) async {
        if serverHeartbeat {
            await sendRaw(.object([
                "jsonrpc": .string("2.0"), "id": .string("heartbeat-\(beat)"),
                "method": .string("gateway.ping"), "params": .object([:]),
            ]))
        } else if let task {
            task.sendPing { [weak self] error in
                guard error == nil else { return }
                Task { await self?.heard() }
            }
        }
    }

    private func heard() {
        lastInbound = .now
        isStalled = false
    }

    /// Whether the link answers right now: a WebSocket ping that must come back within `timeout`.
    /// After a wake or a network change a socket can look open long after its connection died;
    /// a failed probe closes it, so whoever reads `messages()` sees the close and reconnects.
    /// - Parameter closesOnFailure: false leaves an unanswered socket open, for a caller that
    ///   replaces it itself (and doesn't want its close read as a drop).
    public func probe(timeout: Duration = .seconds(4), closesOnFailure: Bool = true) async -> Bool {
        guard let task, isOpen else { return false }
        let answered = await task.pingAnswered(within: timeout)
        guard self.task === task else { return false }
        if answered {
            heard()
        } else if closesOnFailure {
            shutdown(error: Failure.lost(hostWord))
        }
        return answered
    }

    /// Open, and heard from within the last `seconds` (any frame or heartbeat answer).
    public func heard(within seconds: Double) -> Bool {
        isOpen && Date().timeIntervalSince(lastInbound) < seconds
    }

    private func isQuiet(interval: Double = GatewaySocket.heartbeatInterval) -> Bool {
        Date().timeIntervalSince(lastInbound) >= interval - 1
    }

    private func isStale(after limit: Double = GatewaySocket.staleAfter) -> Bool {
        Date().timeIntervalSince(lastInbound) > limit
    }

    func shutdown(error: (any Error)?) {
        let failure = error ?? Failure.disconnected(hostWord)
        if !isFinished {
            isFinished = true
            finishError = failure
            if ownsSession { session.finishTasksAndInvalidate() }
        } else if finishError == nil {
            finishError = failure
        }
        guard task != nil || readyContinuation != nil else { return }
        isOpen = false
        heartbeatTask?.cancel()
        heartbeatTask = nil
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        receiveTask?.cancel()
        receiveTask = nil
        readyContinuation?.resume(throwing: failure)
        readyContinuation = nil
        for continuation in pending.values {
            continuation.resume(throwing: failure)
        }
        pending.removeAll()
        for subscriber in subscribers.values {
            subscriber.yield(.closed(error))
            subscriber.finish()
        }
        subscribers.removeAll()
    }
}
