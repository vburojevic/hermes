import Foundation

/// The chat list's and the Bots list's filters as this device keeps them for one gateway, so a
/// launch starts where the person left them (`docs/inbox.md` §5). A new gateway, or a value this
/// version doesn't know, starts with this app's chats and nothing narrowed.
public struct InboxFilterPreferences: Equatable, Sendable {
    public var show: InboxShow
    public var filter: InboxFilter
    public var botFilter: InboxFilter

    public init(show: InboxShow = .thisApp, filter: InboxFilter = .all, botFilter: InboxFilter = .all) {
        self.show = show
        self.filter = filter
        self.botFilter = botFilter
    }

    /// What a gateway's lists start with. An override (a debug launch flag) wins over the saved
    /// value and leaves it as it was.
    public static func load(gatewayID: UUID, from defaults: UserDefaults = .standard,
                            showOverride: InboxShow? = nil,
                            botFilterOverride: InboxFilter? = nil) -> InboxFilterPreferences {
        InboxFilterPreferences(
            show: showOverride ?? value(.show, gatewayID, defaults) ?? .thisApp,
            filter: value(.filter, gatewayID, defaults) ?? .all,
            botFilter: botFilterOverride ?? value(.botFilter, gatewayID, defaults) ?? .all
        )
    }

    // Each filter saves alone, so changing one never writes another's override.

    public static func save(show: InboxShow, gatewayID: UUID, to defaults: UserDefaults = .standard) {
        defaults.set(show.rawValue, forKey: Key.show.name(gatewayID))
    }

    public static func save(filter: InboxFilter, gatewayID: UUID, to defaults: UserDefaults = .standard) {
        defaults.set(filter.rawValue, forKey: Key.filter.name(gatewayID))
    }

    public static func save(botFilter: InboxFilter, gatewayID: UUID, to defaults: UserDefaults = .standard) {
        defaults.set(botFilter.rawValue, forKey: Key.botFilter.name(gatewayID))
    }

    /// Forgets a removed gateway's filters.
    public static func remove(gatewayID: UUID, from defaults: UserDefaults = .standard) {
        for key in Key.allCases { defaults.removeObject(forKey: key.name(gatewayID)) }
    }

    private enum Key: String, CaseIterable {
        case show = "inboxShow"
        case filter = "inboxFilter"
        case botFilter = "botInboxFilter"

        func name(_ gatewayID: UUID) -> String { "\(rawValue).\(gatewayID.uuidString)" }
    }

    private static func value<Value: RawRepresentable<String>>(_ key: Key, _ gatewayID: UUID,
                                                               _ defaults: UserDefaults) -> Value? {
        defaults.string(forKey: key.name(gatewayID)).flatMap(Value.init(rawValue:))
    }
}
