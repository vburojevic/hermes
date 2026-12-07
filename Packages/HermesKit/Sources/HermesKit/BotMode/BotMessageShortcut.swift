import Foundation

/// A Home Screen action addresses a profile on a particular gateway, not a display name or a session.
public struct BotMessageShortcut: Equatable, Sendable {
    public let target: Target
    public let title: String

    public static func items(gatewayID: UUID, profiles: [BotProfile]) -> [Self] {
        profiles.compactMap { profile in
            guard let target = Target(gatewayID: gatewayID.uuidString, profile: profile.name) else { return nil }
            return Self(target: target, title: profile.title)
        }
    }

    public struct Target: Equatable, Sendable {
        public let gatewayID: UUID
        public let profile: String

        public init?(gatewayID: String?, profile: String?) {
            guard let gatewayID, let id = UUID(uuidString: gatewayID), let profile, !profile.isEmpty else { return nil }
            self.gatewayID = id
            self.profile = profile
        }

        public func route(windowGatewayID: UUID?, profiles: [BotProfile]?) -> Route? {
            if windowGatewayID != gatewayID { return .switchGateway(gatewayID) }
            guard let profiles else { return nil }
            return profiles.contains { $0.name == profile } ? .open(profile) : .unavailable
        }
    }

    public enum Route: Equatable, Sendable {
        case switchGateway(UUID)
        case open(String)
        case unavailable
    }
}
