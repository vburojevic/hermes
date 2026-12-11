import Foundation

/// A "Message <Bot>" Home Screen quick action, and where tapping one lands
/// (`docs/bots-groups-skills.md` §1.1).
///
/// The app publishes one per Bot from the gateways' rosters; the system keeps them after the app
/// quits, so a tap can name a Bot that has since been removed or a gateway that is gone. Routing
/// only ever opens the exact Bot on the exact gateway a shortcut names, never a stand-in.
public struct BotMessageShortcut: Hashable, Sendable {
    /// The shortcut item's type.
    public static let type = "co.caffeinatedcode.hermes.message-bot"
    /// iOS shows at most four of an app's quick actions on the Home Screen.
    public static let limit = 4

    public var gatewayID: UUID
    public var profile: String
    /// The Bot's title, as its row shows it.
    public var title: String
    /// The gateway's name, set only when the list spans gateways, so two "Message Hermes" items
    /// can be told apart.
    public var subtitle: String?

    public init(gatewayID: UUID, profile: String, title: String, subtitle: String? = nil) {
        self.gatewayID = gatewayID
        self.profile = profile
        self.title = title
        self.subtitle = subtitle
    }

    /// What a shortcut item carries in its user info.
    public var userInfo: [String: String] {
        ["gateway": gatewayID.uuidString, "profile": profile]
    }

    /// One gateway's Bots, in roster order.
    public struct Source: Sendable {
        public var gatewayID: UUID
        public var gatewayName: String
        /// Profile names and titles, pinned and recent first.
        public var bots: [(profile: String, title: String)]

        public init(gatewayID: UUID, gatewayName: String, bots: [(profile: String, title: String)]) {
            self.gatewayID = gatewayID
            self.gatewayName = gatewayName
            self.bots = bots
        }
    }

    /// The quick actions to publish: gateways in the order given (the one used last first), each
    /// gateway's Bots in roster order, up to the Home Screen's limit.
    public static func items(from sources: [Source], limit: Int = limit) -> [BotMessageShortcut] {
        var items: [BotMessageShortcut] = []
        var names: [UUID: String] = [:]
        for source in sources {
            names[source.gatewayID] = source.gatewayName
            for bot in source.bots where items.count < limit && !bot.profile.isEmpty {
                items.append(BotMessageShortcut(gatewayID: source.gatewayID, profile: bot.profile, title: bot.title))
            }
        }
        guard Set(items.map(\.gatewayID)).count > 1 else { return items }
        return items.map { item in
            var item = item
            item.subtitle = names[item.gatewayID]
            return item
        }
    }

    /// The Bot a tapped quick action names.
    public struct Target: Hashable, Sendable {
        public var gatewayID: UUID
        public var profile: String

        public init(gatewayID: UUID, profile: String) {
            self.gatewayID = gatewayID
            self.profile = profile
        }

        /// Reads a tapped item back. Anything that isn't one of ours, or is missing its gateway or
        /// Bot, is no target at all.
        public init?(type: String, userInfo: [String: String]) {
            guard type == BotMessageShortcut.type,
                  let gateway = userInfo["gateway"].flatMap(UUID.init(uuidString:)),
                  let profile = userInfo["profile"], !profile.isEmpty
            else { return nil }
            self.init(gatewayID: gateway, profile: profile)
        }
    }

    /// What a window does with a tapped quick action.
    public enum Route: Equatable, Sendable {
        /// The Bot is there: show its gateway in this window first, then ask again.
        case switchGateway(UUID)
        /// The gateway's Bot list isn't known yet.
        case wait
        /// Open this Bot's chat with the composer focused.
        case open(String)
        /// The gateway or the Bot is gone: open nothing.
        case unavailable
    }

    /// Where a quick action lands. The Bot is checked before the window moves: switching a window
    /// to another gateway shows whatever that gateway had open, which can be another Bot's chat.
    /// - Parameters:
    ///   - gatewayExists: the shortcut's gateway is still configured.
    ///   - windowGatewayID: the gateway the window shows.
    ///   - bots: the shortcut gateway's Bot names, nil while it has no Bot list (Bot Mode not
    ///     linked or not loaded yet).
    ///   - isLive: the list came from the gateway, not the device's copy.
    ///   - gaveUpWaiting: the wait for the gateway's answer has run out: decide on the device's
    ///     copy, which is what the Bots list shows while a gateway is out of reach.
    public static func route(
        _ target: Target, gatewayExists: Bool, windowGatewayID: UUID?, bots: [String]?, isLive: Bool,
        gaveUpWaiting: Bool
    ) -> Route {
        guard gatewayExists else { return .unavailable }
        // Only the gateway's own answer can say a Bot is gone; the device's copy can be out of date.
        guard let bots, isLive || gaveUpWaiting else { return gaveUpWaiting ? .unavailable : .wait }
        guard bots.contains(target.profile) else { return .unavailable }
        return windowGatewayID == target.gatewayID ? .open(target.profile) : .switchGateway(target.gatewayID)
    }
}
