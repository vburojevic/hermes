import Foundation

/// The one name a Bot on one gateway carries in the share sheet's suggestions
/// (`docs/composer.md` §8.6): its `INPerson.customIdentifier`, the intent's
/// `conversationIdentifier` and the interaction's `groupIdentifier`.
public enum ShareSuggestionID {
    /// "<GATEWAY-UUID>/<handle, lowercased>". The gateway is the app's id for it
    /// (`BotConfiguration.id`), which exists with push on or off.
    public static func conversation(gateway: UUID, handle: String) -> String {
        "\(gateway.uuidString)/\(handle.lowercased())"
    }

    /// The handle of a gateway without Bot Mode, offered as one Bot: the Hermes profile its
    /// `/p/<name>` URL serves, or "default" for the main profile.
    public static func gatewayHandle(profileName: String?) -> String {
        guard let profileName, !profileName.isEmpty else { return "default" }
        return profileName
    }

    /// A Bot team's handle under its gateway: "room/<roomID, lowercased>".
    public static func roomKey(_ roomID: String) -> String {
        "room/" + roomID.lowercased()
    }

    /// "<GATEWAY-UUID>/room/<roomID, lowercased>": a Bot team, named like a Bot on its gateway.
    public static func room(gateway: UUID, roomID: String) -> String {
        conversation(gateway: gateway, handle: roomKey(roomID))
    }

    /// Splits a suggestion id back into its gateway and handle, or nil when it isn't one.
    public static func parse(_ id: String) -> (gateway: UUID, handle: String)? {
        guard let slash = id.firstIndex(of: "/"), let gateway = UUID(uuidString: String(id[..<slash])) else { return nil }
        let handle = String(id[id.index(after: slash)...])
        return handle.isEmpty ? nil : (gateway, handle)
    }
}

/// The Bots this device has donated share suggestions for, by gateway, so they can be deleted
/// when the gateway goes or the Bot leaves its roster (`docs/composer.md` §8.6). A group stays
/// here until its deletion succeeds, so a failed deletion is retried at the next sync.
public struct ShareSuggestionLedger: Codable, Equatable, Sendable {
    /// Lowercased handles by `gateway.uuidString`.
    public private(set) var handles: [String: Set<String>]

    public init(handles: [String: Set<String>] = [:]) {
        self.handles = handles
    }

    public mutating func record(gateway: UUID, handle: String) {
        handles[gateway.uuidString, default: []].insert(handle.lowercased())
    }

    /// The handles (Bots) and room keys (teams) donated on `gateway`.
    public func keys(gateway: UUID) -> Set<String> {
        handles[gateway.uuidString] ?? []
    }

    /// Every group donated on `gateway`, sorted.
    public func groups(gateway: UUID) -> [String] {
        (handles[gateway.uuidString] ?? []).sorted().map { ShareSuggestionID.conversation(gateway: gateway, handle: $0) }
    }

    /// Groups on `gateway` whose handle isn't in `present` (compared lowercased), sorted.
    public func missing(gateway: UUID, present: Set<String>) -> [String] {
        let kept = Set(present.map { $0.lowercased() })
        return (handles[gateway.uuidString] ?? []).subtracting(kept).sorted()
            .map { ShareSuggestionID.conversation(gateway: gateway, handle: $0) }
    }

    /// Gateways with donations that aren't in `known`, sorted by id.
    public func gateways(notIn known: Set<UUID>) -> [UUID] {
        handles.keys.compactMap(UUID.init(uuidString:)).filter { !known.contains($0) }
            .sorted { $0.uuidString < $1.uuidString }
    }

    /// Forgets groups whose deletion succeeded; a gateway left with none goes too.
    public mutating func remove(groups: [String]) {
        for group in groups {
            guard let (gateway, handle) = ShareSuggestionID.parse(group) else { continue }
            let key = gateway.uuidString
            handles[key]?.remove(handle.lowercased())
            if handles[key]?.isEmpty == true { handles[key] = nil }
        }
    }
}
