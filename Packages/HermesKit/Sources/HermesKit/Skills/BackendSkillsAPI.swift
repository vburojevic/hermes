import Foundation

// Bot Mode's skill list and its on/off switch (`docs/bots-groups-skills.md` §3), from
// `hermes_cli/web_routers/skills.py`. Unlike the gateway's `/v1/skills`, the list carries the
// skills that are off. Both name the Bot's profile: each Bot turns its own skills on and off.

extension BackendClient {
    /// Every installed skill, off ones included (`GET /api/skills`). Hermes answers a bare array.
    public func backendSkills(profile: String?) async throws -> [Skill] {
        Self.skills(from: try await rest("api/skills", query: Self.skillProfileItems(profile)))
    }

    /// Turns a skill on or off for new chats (`PUT /api/skills/toggle`). Hermes answers
    /// `{ok, name, enabled}`; the switch keeps what it says it saved.
    @discardableResult
    public func toggleSkill(name: String, enabled: Bool, profile: String?) async throws -> Bool {
        var body: [String: JSONValue] = ["name": .string(name), "enabled": .bool(enabled)]
        if let profile, !profile.isEmpty { body["profile"] = .string(profile) }
        let json = try await rest("api/skills/toggle", method: "PUT", query: Self.skillProfileItems(profile), body: .object(body))
        return json["enabled"]?.boolValue ?? enabled
    }

    /// The rows of `/api/skills`. A row without a name is left out; one without `enabled` is on.
    static func skills(from json: JSONValue) -> [Skill] {
        json.items.compactMap { row in
            guard let name = row["name"]?.stringValue, !name.isEmpty else { return nil }
            return Skill(
                name: name,
                description: row["description"]?.stringValue,
                category: row["category"]?.stringValue,
                enabled: row["enabled"]?.boolValue,
                locked: row["locked"]?.boolValue,
                provenance: row["provenance"]?.stringValue)
        }
    }

    private static func skillProfileItems(_ profile: String?) -> [URLQueryItem] {
        guard let profile, !profile.isEmpty else { return [] }
        return [URLQueryItem(name: "profile", value: profile)]
    }
}
