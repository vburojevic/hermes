import HermesPush

/// The Bots the widget picker and "Message <Bot>" offer (`docs/bots-groups-skills.md` §1.1a).
public enum BotWidgetSelection {
    public static func shownBots(_ bots: [BotProfile]) -> [(profile: String, title: String)] {
        bots.filter { !$0.meta.isHidden }.map { (profile: $0.name, title: $0.title) }
    }
    /// Sources must contain shown Bots only, in last-used gateway and roster order.
    public static func items(from sources: [BotMessageShortcut.Source]) -> [BotMessageShortcut] {
        BotMessageShortcut.items(from: sources, limit: .max)
    }

    public static func shortcutTarget(_ target: BotWidget.Target) -> BotMessageShortcut.Target {
        BotMessageShortcut.Target(gatewayID: target.gatewayID, profile: target.profile)
    }
}
