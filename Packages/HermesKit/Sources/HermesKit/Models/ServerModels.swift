import Foundation

// MARK: - Health & capabilities

public struct HealthStatus: Decodable, Sendable, Hashable {
    public var status: String
    public var platform: String?
    public var version: String?
}

/// `GET /health/detailed`. Only what the app reads.
public struct GatewayHealthDetail: Decodable, Sendable, Hashable {
    public var pid: Int?
    public var version: String?
}

/// `GET /v1/capabilities`. Only the flags the app acts on are modelled; unknown keys are ignored.
public struct ServerCapabilities: Decodable, Sendable, Hashable {
    public struct Features: Decodable, Sendable, Hashable {
        public var runSubmission: Bool?
        public var runEventsSSE: Bool?
        public var runStop: Bool?
        public var runSteer: Bool?
        public var runApprovalResponse: Bool?
        public var sessionResources: Bool?
        public var sessionChat: Bool?
        public var sessionChatStreaming: Bool?
        public var sessionFork: Bool?
        public var sessionModelLock: Bool?
        public var modelOptions: Bool?
        public var skillsAPI: Bool?

        enum CodingKeys: String, CodingKey {
            case runSubmission = "run_submission"
            case runEventsSSE = "run_events_sse"
            case runStop = "run_stop"
            case runSteer = "run_steer"
            case runApprovalResponse = "run_approval_response"
            case sessionResources = "session_resources"
            case sessionChat = "session_chat"
            case sessionChatStreaming = "session_chat_streaming"
            case sessionFork = "session_fork"
            case sessionModelLock = "session_model_lock"
            case modelOptions = "model_options"
            case skillsAPI = "skills_api"
        }
    }

    public var platform: String?
    /// The advertised agent model name: the profile name, or `hermes-agent`.
    public var model: String?
    public var features: Features

    /// The minimum this app needs: server-side sessions and detached runs.
    public var supportsNativeClient: Bool {
        features.sessionResources == true && features.runSubmission == true && features.runEventsSSE == true
    }
}

// MARK: - Model picker

/// `GET /api/model/options`.
public struct ModelOptions: Decodable, Sendable, Hashable {
    public var providers: [ModelProvider]
    /// Current global default model and provider.
    public var model: String?
    public var provider: String?

    enum CodingKeys: String, CodingKey { case providers, model, provider }

    public init(providers: [ModelProvider], model: String?, provider: String?) {
        self.providers = providers
        self.model = model
        self.provider = provider
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        providers = (try? container.decode([LossyElement<ModelProvider>].self, forKey: .providers))?.compactMap(\.value) ?? []
        model = try? container.decodeIfPresent(String.self, forKey: .model)
        provider = try? container.decodeIfPresent(String.self, forKey: .provider)
    }

    /// The reasoning levels `model` declares, the gateway's default model when `nil`; `nil` when it
    /// declares none or the list doesn't name it.
    public func declaredEfforts(for model: ModelSelection?) -> [String]? {
        let wanted = model ?? self.model.map { ModelSelection(provider: provider ?? "", model: $0) }
        guard let wanted else { return nil }
        let rows = providers.filter { $0.matches(provider: wanted.provider) }
        for row in rows.isEmpty ? providers : rows {
            if let levels = row.capabilities?[wanted.model]?.reasoningEfforts, !levels.isEmpty { return levels }
        }
        return nil
    }

    /// Providers that can actually serve a request right now.
    public var usableProviders: [ModelProvider] {
        providers.filter { $0.isUsable && !$0.models.isEmpty }
    }

    /// The list from `GET /api/model/options`'s body, fresh or as kept on the device.
    public static func read(_ data: Data) throws -> ModelOptions {
        do {
            return try JSONDecoder().decode(ModelOptions.self, from: data)
        } catch let DecodingError.keyNotFound(key, _) {
            throw HermesError.invalidResponse("/api/model/options: missing \(key.stringValue)")
        } catch {
            throw HermesError.invalidResponse("/api/model/options: \(error.localizedDescription)")
        }
    }
}

public struct ModelProvider: Decodable, Sendable, Hashable, Identifiable {
    public struct ModelCapability: Decodable, Sendable, Hashable {
        public var fast: Bool?
        public var reasoning: Bool?
        public var canDisableReasoning: Bool?
        /// The levels the model declares (Hermes 1.0, `reasoning_efforts`), present only when it
        /// declares some: Think offers Off plus these (docs/sessions-and-models.md §4).
        public var reasoningEfforts: [String]?

        enum CodingKeys: String, CodingKey {
            case fast, reasoning
            case canDisableReasoning = "can_disable_reasoning"
            case reasoningEfforts = "reasoning_efforts"
        }
    }

    public struct Pricing: Decodable, Sendable, Hashable {
        public var input: String?
        public var output: String?
        public var free: Bool?
    }

    public var slug: String
    public var name: String
    public var isCurrent: Bool
    public var models: [String]
    public var authenticated: Bool?
    public var warning: String?
    public var aliases: [String]?
    public var capabilities: [String: ModelCapability]?
    public var featuredModels: [String]?
    public var unavailableModels: [String]?
    public var pricing: [String: Pricing]?

    public var id: String { slug }

    /// Skeleton rows for providers without credentials report `authenticated: false`.
    public var isUsable: Bool { authenticated != false }

    public func matches(provider: String?) -> Bool {
        guard let provider, !provider.isEmpty else { return false }
        return slug == provider || name == provider || (aliases ?? []).contains(provider)
    }

    public func supportsReasoning(_ model: String) -> Bool {
        capabilities?[model]?.reasoning ?? true
    }

    public func isUnavailable(_ model: String) -> Bool {
        (unavailableModels ?? []).contains(model)
    }

    enum CodingKeys: String, CodingKey {
        case slug, name, models, authenticated, warning, aliases, capabilities, pricing
        case isCurrent = "is_current"
        case featuredModels = "featured_models"
        case unavailableModels = "unavailable_models"
    }

    public init(slug: String, name: String, isCurrent: Bool, models: [String], authenticated: Bool? = true) {
        self.slug = slug
        self.name = name
        self.isCurrent = isCurrent
        self.models = models
        self.authenticated = authenticated
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        slug = try container.decode(String.self, forKey: .slug)
        name = (try? container.decodeIfPresent(String.self, forKey: .name)) ?? slug
        isCurrent = (try? container.decodeIfPresent(Bool.self, forKey: .isCurrent)) ?? false
        models = (try? container.decodeIfPresent([String].self, forKey: .models)) ?? []
        authenticated = try? container.decodeIfPresent(Bool.self, forKey: .authenticated)
        warning = try? container.decodeIfPresent(String.self, forKey: .warning)
        aliases = try? container.decodeIfPresent([String].self, forKey: .aliases)
        capabilities = try? container.decodeIfPresent([String: ModelCapability].self, forKey: .capabilities)
        featuredModels = try? container.decodeIfPresent([String].self, forKey: .featuredModels)
        unavailableModels = try? container.decodeIfPresent([String].self, forKey: .unavailableModels)
        pricing = try? container.decodeIfPresent([String: Pricing].self, forKey: .pricing)
    }
}

/// A model the user chose for a conversation.
public struct ModelSelection: Codable, Sendable, Hashable {
    public var provider: String
    public var model: String

    public init(provider: String, model: String) {
        self.provider = provider
        self.model = model
    }

    /// The last path segment, e.g. `anthropic/claude-sonnet-4.6` → `claude-sonnet-4.6`.
    public var shortName: String {
        model.split(separator: "/").last.map(String.init) ?? model
    }
}

/// Reasoning effort ladder accepted by `model_options.reasoning_effort`.
public enum ReasoningEffort: String, CaseIterable, Codable, Sendable, Identifiable {
    /// Disables reasoning (`"none"` on the wire).
    case off = "none"
    case minimal, low, medium, high, xhigh, max

    public var id: String { rawValue }

    /// What Think offers for a model: Off plus the levels it declares, in ladder order, or the
    /// whole ladder when it declares none, as Hermes' `offered_effort_levels` does
    /// (docs/sessions-and-models.md §4). Levels the app has no name for are left out.
    public static func offered(declared: [String]?) -> [ReasoningEffort] {
        let named = Set((declared ?? []).map { $0.lowercased() })
        let levels = allCases.filter { $0 != .off && named.contains($0.rawValue) }
        return [.off] + (levels.isEmpty ? allCases.filter { $0 != .off } : levels)
    }

    /// The level Hermes runs when this one is asked of a model that declares `declared`, as its
    /// `clamp_effort` does: unchanged when offered, else the nearest weaker declared level (a
    /// clamp never costs more), else the weakest. Off never stands in for a level that thinks.
    public func clamped(to declared: [String]?) -> ReasoningEffort {
        let offered = Self.offered(declared: declared)
        guard !offered.contains(self) else { return self }
        let thinking = offered.filter { $0 != .off }
        let ladder = Self.allCases
        let rank = { (level: ReasoningEffort) in ladder.firstIndex(of: level) ?? 0 }
        return thinking.last(where: { rank($0) < rank(self) }) ?? thinking.first ?? self
    }
}

// MARK: - Discovery

/// A skill as the gateway's `/v1/skills` or Bot Mode's `/api/skills` lists it
/// (`docs/bots-groups-skills.md` §3). Only Bot Mode's list carries skills that are off, so
/// `enabled`, `locked` and `provenance` are nil on the gateway's.
public struct Skill: Decodable, Sendable, Hashable, Identifiable {
    public var name: String
    public var description: String?
    public var category: String?
    /// Off skills stay installed but aren't offered to new chats. Nil (the gateway's list) is on.
    public var enabled: Bool?
    /// Locked against the agent's own edits (`hermes curator lock`).
    public var locked: Bool?
    /// Where the skill came from: `bundled`, `hub`, `external` or `agent`.
    public var provenance: String?

    public var id: String { name }
    public var isEnabled: Bool { enabled ?? true }

    public init(
        name: String, description: String? = nil, category: String? = nil,
        enabled: Bool? = nil, locked: Bool? = nil, provenance: String? = nil
    ) {
        self.name = name
        self.description = description
        self.category = category
        self.enabled = enabled
        self.locked = locked
        self.provenance = provenance
    }
}

public struct Toolset: Decodable, Sendable, Hashable, Identifiable {
    public var name: String
    public var label: String?
    public var description: String?
    public var enabled: Bool?
    public var configured: Bool?
    public var tools: [String]?

    public var id: String { name }
}

struct ListEnvelope<Element: Decodable>: Decodable {
    var data: [Element]

    enum CodingKeys: String, CodingKey { case data }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        data = try container.decode([LossyElement<Element>].self, forKey: .data).compactMap(\.value)
    }
}

/// Decodes an array element without failing the whole array when one element is malformed.
struct LossyElement<Value: Decodable>: Decodable {
    var value: Value?

    init(from decoder: any Decoder) throws {
        value = try? Value(from: decoder)
    }
}
