import Foundation

/// One call on the gateway socket: its method and params.
public struct SessionCall: Sendable, Hashable {
    public var method: String
    public var params: [String: JSONValue]

    public init(method: String, params: [String: JSONValue]) {
        self.method = method
        self.params = params
    }
}

/// The calls that open a chat's live session and read a turn another device started, in the shape
/// the socket's gateway takes (`docs/chat.md` §2).
///
/// A gateway with the session authority takes only its own shapes. Hermes Agent 1.0's socket relay
/// rewrites an older one (`session.activate`, a `session.create` with `idempotency_key`,
/// `reasoning_effort` or the `desktop` source) and from then on treats the whole socket as an old
/// client: its approvals and questions come as `relay-prompt-…` server requests, and the relay's
/// answers to them never name a Bot's profile, so a Bot never gets them
/// (`hermes_cli/web_server_session_relay.py` `fix_up_old_shape`). Under the authority the app sends
/// only shapes the relay passes unchanged; older gateways keep the ones they always took.
public enum SessionWire {
    /// A new chat's `session.create`.
    public struct NewChat: Sendable, Hashable {
        /// The same on every try, so a create whose answer was lost gets the same chat back.
        public var requestKey: String
        public var profile: String?
        public var model: String?
        public var provider: String?
        public var reasoningEffort: String?
        public var cwd: String?
        /// The name `/new <name>` gave it. Both dispatchers' creates store `title`.
        public var title: String?

        public init(requestKey: String, profile: String? = nil, model: String? = nil, provider: String? = nil,
                    reasoningEffort: String? = nil, cwd: String? = nil, title: String? = nil) {
            self.requestKey = requestKey
            self.profile = profile
            self.model = model
            self.provider = provider
            self.reasoningEffort = reasoningEffort
            self.cwd = cwd
            self.title = title
        }
    }

    /// The source a chat opened here names, so Hermes gets its Inspector tools (`docs/inspector.md`
    /// §2). The session authority's create takes `gui` for that surface and refuses `desktop`
    /// (`CanonicalCreateParams`); Hermes Agent 1.0 reads `desktop` as `gui` itself.
    public static func chatSource(sessionAuthority: Bool) -> String {
        sessionAuthority ? "gui" : PreviewBridge.sessionSource
    }

    /// `session.create` for a new chat: under the authority `request_id`, `reasoning` and `gui`;
    /// otherwise `idempotency_key`, `reasoning_effort` and `desktop`.
    public static func create(_ chat: NewChat, sessionAuthority: Bool) -> [String: JSONValue] {
        var params: [String: JSONValue] = [
            "source": .string(chatSource(sessionAuthority: sessionAuthority)),
            sessionAuthority ? "request_id" : "idempotency_key": .string(chat.requestKey),
        ]
        if let profile = chat.profile { params["profile"] = .string(profile) }
        if let model = chat.model { params["model"] = .string(model) }
        if let provider = chat.provider { params["provider"] = .string(provider) }
        if let effort = chat.reasoningEffort { params[sessionAuthority ? "reasoning" : "reasoning_effort"] = .string(effort) }
        if let cwd = chat.cwd { params["cwd"] = .string(cwd) }
        if let title = chat.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            params["title"] = .string(title)
        }
        return params
    }

    /// Reads the turn a live session runs, without its transcript: `session.resume` with
    /// `omit_messages` under the authority (the relay would turn `session.activate` into a resume
    /// that drops `omit_messages` and sends the whole chat), `session.activate` otherwise.
    public static func readLiveTurn(sessionID: String, profile: String?, sessionAuthority: Bool) -> SessionCall {
        var params: [String: JSONValue] = ["session_id": .string(sessionID), "omit_messages": .bool(true)]
        guard sessionAuthority else { return SessionCall(method: "session.activate", params: params) }
        if let profile { params["profile"] = .string(profile) }
        return SessionCall(method: "session.resume", params: params)
    }

    /// `session.steer` or `session.redirect` for a running turn (`docs/chat.md` §4c). The legacy
    /// dispatcher takes the session and the text. The session authority's contract
    /// (`gateway/session_busy_controls.py` `correct`) takes only `session_id`, `profile`, `text` and
    /// `execution_generation`, and refuses a call without the generation as `invalid_params`, so
    /// a correction that can't name the turn's generation never goes.
    public static func correction(sessionID: String, text: String, profile: String?, generation: Int?,
                                  sessionAuthority: Bool) throws -> [String: JSONValue] {
        var params: [String: JSONValue] = ["session_id": .string(sessionID), "text": .string(text)]
        guard sessionAuthority else { return params }
        guard let generation else { throw GatewaySocket.Failure.missingExecutionGeneration }
        params["execution_generation"] = .number(Double(generation))
        if let profile { params["profile"] = .string(profile) }
        return params
    }

    /// `session.mutate` `operation: "model"` payload for switching a chat's model under the
    /// session authority (`gateway/session_mutation_model.py`). `confirmToken` is the exact
    /// token Hermes returned with `status: "confirmation_required"`.
    public static func modelMutationPayload(model: String, provider: String, confirmToken: String? = nil) -> [String: JSONValue] {
        var payload: [String: JSONValue] = ["model": .string(model)]
        if !provider.isEmpty { payload["provider"] = .string(provider) }
        if let confirmToken, !confirmToken.isEmpty { payload["confirm"] = .string(confirmToken) }
        return payload
    }

    /// `session.mutate` `operation: "model"` payload for resetting a chat to its profile default.
    public static let modelResetPayload: [String: JSONValue] = ["model": .string("reset")]

    /// Legacy `config.set` `key: "model"` call for gateways without the session authority
    /// (Hermes 1.0 refuses `config.set` `key: "model"` with 4001 `use_session_mutation_model`).
    public static func legacyModelConfig(sessionID: String, model: String, provider: String,
                                         profile: String?, confirmExpensive: Bool = false) -> SessionCall {
        var params: [String: JSONValue] = [
            "session_id": .string(sessionID),
            "key": .string("model"),
            "value": .string(provider.isEmpty ? model : "\(model) --provider \(provider)"),
        ]
        if let profile { params["profile"] = .string(profile) }
        if confirmExpensive { params["confirm_expensive_model"] = .bool(true) }
        return SessionCall(method: "config.set", params: params)
    }

    /// Legacy `config.set` `key: "model"` reset call for gateways without the session authority.
    public static func legacyModelResetConfig(sessionID: String, profile: String?) -> SessionCall {
        var params: [String: JSONValue] = [
            "session_id": .string(sessionID),
            "key": .string("model"),
            "value": .string("reset"),
        ]
        if let profile { params["profile"] = .string(profile) }
        return SessionCall(method: "config.set", params: params)
    }

    /// `config.set` `key: "reasoning"` (`value` is a concrete level or `"reset"` on Hermes 1.0),
    /// always carrying `profile` so secondary Bot chats route to the Bot's own authority.
    public static func reasoningConfig(sessionID: String, value: String, profile: String?) -> SessionCall {
        var params: [String: JSONValue] = [
            "session_id": .string(sessionID),
            "key": .string("reasoning"),
            "value": .string(value),
        ]
        if let profile { params["profile"] = .string(profile) }
        return SessionCall(method: "config.set", params: params)
    }

    /// `config.set` `key: "yolo"` for one session. Under the session authority, `scope` is
    /// omitted because passing `scope: "session"` routes to `_set_command_setting` which refuses
    /// any scope other than `"global"` with 4001 `invalid_params` (`gateway/session_tui_config.py`).
    public static func yoloConfig(sessionID: String, on: Bool, profile: String?,
                                  sessionAuthority: Bool) -> SessionCall {
        var params: [String: JSONValue] = [
            "session_id": .string(sessionID),
            "key": .string("yolo"),
            "value": .string(on ? "on" : "off"),
        ]
        if let profile { params["profile"] = .string(profile) }
        if !sessionAuthority { params["scope"] = .string("session") }
        return SessionCall(method: "config.set", params: params)
    }
}
