import Foundation

/// A turn that failed on its model provider's credentials, or with no provider set up
/// (`docs/setup.md` §4.3): what the chat shows instead of the bare error, with the way to fix it.
///
/// Told by the gateway protocol's `error_surface` (`layer: "auth"`, with `auth_kind` and
/// `api_key_env`) and the `error` event's `code: provider_not_configured`; the API server only
/// says "Provider authentication failed" in its `run.failed` text, which Hermes keeps in English
/// for exactly this (`gateway/platforms/api_server.py`).
public struct ProviderProblem: Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        /// An OAuth or subscription sign-in that expired or was revoked.
        case signIn
        /// An API key that was refused; the variable it lives in, when Hermes says.
        case key(envVar: String?)
        /// No provider is set up at all.
        case notConfigured
    }

    public var kind: Kind
    /// Hermes's slug: "anthropic", "openai-codex".
    public var provider: String?
    /// "Anthropic", "OpenAI Codex".
    public var providerLabel: String?

    public init(kind: Kind, provider: String? = nil, providerLabel: String? = nil) {
        self.kind = kind
        self.provider = provider
        self.providerLabel = providerLabel
    }

    /// From `message.complete`'s `error_surface`.
    public static func from(surface: JSONValue?) -> ProviderProblem? {
        guard let surface, surface["layer"]?.stringValue == "auth" else { return nil }
        let provider = surface["provider"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        let label = surface["provider_label"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        let kind: Kind = surface["auth_kind"]?.stringValue == "oauth"
            ? .signIn
            : .key(envVar: surface["api_key_env"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 })
        return ProviderProblem(kind: kind, provider: provider, providerLabel: label)
    }

    /// From a failure's text, when the transport gives nothing else (the API server's
    /// `run.failed`).
    public static func from(message: String?) -> ProviderProblem? {
        guard let message, message.contains("Provider authentication failed") else { return nil }
        return ProviderProblem(kind: .key(envVar: nil))
    }

    /// Providers Hermes signs in to by device code from the app (`_DEVICE_CODE_STARTERS` in
    /// `hermes_cli/web_routers/oauth.py`); the rest sign in through their own CLI.
    public static let deviceCodeProviders: Set<String> = ["nous", "openai-codex", "minimax-oauth", "xai-oauth"]

    /// Sign In… can run from the app.
    public var signsInFromApp: Bool {
        guard case .signIn = kind, let provider else { return false }
        return Self.deviceCodeProviders.contains(provider)
    }

    private var name: String { providerLabel ?? provider ?? String(localized: "The model's provider") }

    /// What the chat shows: what happened, the fix the app can make, and the steps elsewhere.
    public func status(gatewayName: String) -> SetupStatus {
        let id = GatewaySetup.ID.models
        let title = String(localized: "Models")
        switch kind {
        case .notConfigured:
            return SetupStatus(
                id: id, state: .notSetUp, title: title,
                detail: String(localized: "Hermes on \(gatewayName) has no model provider, so it can't answer."),
                fix: SetupFix(title: String(localized: "Choose a Provider…")),
                steps: [SetupStep(String(localized: "Or on \(gatewayName), choose one:"), command: "hermes model")],
                docs: GatewaySetup.Docs.providers
            )
        case .signIn:
            return SetupStatus(
                id: id, state: .notSetUp, title: title,
                detail: String(localized: "\(name) needs you to sign in again: its sign-in expired or was revoked."),
                fix: signsInFromApp ? SetupFix(title: String(localized: "Sign In…")) : nil,
                steps: [SetupStep(String(localized: "On \(gatewayName), sign in again:"), command: provider.map { "hermes auth add \($0) --type oauth" } ?? "hermes model")],
                docs: GatewaySetup.Docs.providers
            )
        case .key(let envVar):
            var steps = [SetupStep(String(localized: "Or on \(gatewayName), add a new key:"), command: provider.map { "hermes auth add \($0) --type api-key" } ?? "hermes model")]
            if let envVar {
                steps.append(SetupStep(String(localized: "It lives in ~/.hermes/.env as \(envVar).")))
            }
            return SetupStatus(
                id: id, state: .notSetUp, title: title,
                detail: String(localized: "\(name) refused Hermes's key."),
                fix: provider == nil ? nil : SetupFix(title: String(localized: "Add Key…")),
                steps: steps,
                docs: GatewaySetup.Docs.providers
            )
        }
    }
}

/// Why a turn failed at its model provider, or in Hermes around it, from any `error_surface`
/// (`docs/errors.md` §8.2): the reason the failure row gives when Hermes sent no words of its own,
/// and whether sending the message again can help.
///
/// Hermes builds the surface in `agent/error_surface.py` and words a failed turn from it in
/// `tui_gateway/user_messages.py` (`turn_error_title`); the titles here are that file's. A surface
/// with no classified reason says `code: "unknown"`, which is never shown.
public struct ProviderFailure: Hashable, Sendable {
    /// provider, endpoint, streaming, auth, billing, gateway, disk, runtime.
    public var layer: String?
    /// Hermes's failure reason: "content_policy_blocked", "rate_limit", "unknown".
    public var code: String?
    /// False when Hermes says another try fails the same way (a policy refusal, a refused key, no
    /// credit left); nil when it doesn't say.
    public var retryable: Bool?
    /// Hermes's slug: "anthropic".
    public var provider: String?
    /// "Anthropic".
    public var providerLabel: String?
    /// The surface's own words, when it carries them (a usage window, a free tier).
    public var message: String?

    public init(layer: String? = nil, code: String? = nil, retryable: Bool? = nil, provider: String? = nil,
                providerLabel: String? = nil, message: String? = nil) {
        self.layer = layer
        self.code = code
        self.retryable = retryable
        self.provider = provider
        self.providerLabel = providerLabel
        self.message = message
    }

    /// From `message.complete`'s `error_surface`, of any layer.
    public static func from(surface: JSONValue?) -> ProviderFailure? {
        guard let surface, case .object = surface else { return nil }
        func text(_ key: String) -> String? {
            surface[key]?.stringValue.flatMap(ProviderFailure.meaningful)
        }
        return ProviderFailure(
            layer: text("layer"), code: text("code"), retryable: surface["retryable"]?.boolValue,
            provider: text("provider"), providerLabel: text("provider_label"), message: text("message"))
    }

    /// Sending the message again can help: Hermes didn't say it can't.
    public var retryHelps: Bool { retryable != false }

    /// What the failure row says: the surface's own words, else Hermes's title for the reason (or
    /// for the layer), with the provider it came from.
    public var sentence: String {
        if let message { return message }
        let title = Self.title(code: code) ?? Self.title(layer: layer) ?? String(localized: "The request failed")
        guard let name = providerLabel ?? provider else { return title }
        return String(localized: "\(title) (\(name))")
    }

    /// The title for a bare failure reason (`failure_reason`), or nil for one Hermes has no words
    /// for, "unknown" included: a code is never shown as it is.
    public static func sentence(reason: String?) -> String? {
        title(code: reason)
    }

    /// Text that says something: not empty, and not Hermes's placeholder for no reason.
    static func meaningful(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || trimmed.lowercased() == "unknown" ? nil : trimmed
    }

    /// `_TURN_ERROR_CODE_COPY`.
    private static func title(code: String?) -> String? {
        switch code {
        case "auth", "auth_permanent": String(localized: "The model provider rejected the API key")
        case "billing", "billing_unverified": String(localized: "The model provider reports no credit left")
        case "rate_limit", "upstream_rate_limit": String(localized: "The model provider is rate-limiting requests")
        case "upstream_blocked": String(localized: "A firewall or CDN in front of the model provider blocked the request")
        case "overloaded": String(localized: "The model provider is overloaded")
        case "server_error": String(localized: "The model provider had an internal error")
        case "timeout": String(localized: "The model provider did not answer in time")
        case "context_overflow": String(localized: "The conversation is too long for this model")
        case "payload_too_large": String(localized: "The request was too large for this model")
        case "model_not_found": String(localized: "The model provider does not know this model")
        case "content_policy_blocked": String(localized: "The model provider refused this request (content policy)")
        case "provider_policy_blocked": String(localized: "The model provider refused this request (account policy)")
        case "format_error": String(localized: "The model provider rejected the request format")
        case "local_runtime_unavailable": String(localized: "The local model server is not running")
        case "ssl_cert_verification": String(localized: "The connection to the model provider could not be verified (TLS)")
        default: nil
        }
    }

    /// `_TURN_ERROR_LAYER_COPY`.
    private static func title(layer: String?) -> String? {
        switch layer {
        case "auth": String(localized: "The model provider rejected the credentials")
        case "billing": String(localized: "The model provider reports no credit left")
        case "endpoint": String(localized: "Your custom model endpoint did not answer")
        case "streaming": String(localized: "The connection to the model provider dropped mid-reply")
        case "disk": String(localized: "The disk is full, so Hermes could not save the turn")
        case "gateway": String(localized: "Hermes hit an internal error while running this turn")
        case "provider": String(localized: "The model provider returned an error")
        default: nil
        }
    }
}
