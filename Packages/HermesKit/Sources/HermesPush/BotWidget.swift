import Foundation

/// The data a Bot widget shares with the app and notification service
/// (`docs/bots-groups-skills.md` §1.1a). Names, looks and moods only: reply lines live in
/// `BotWidgetReplyStore`, which follows Show Message Text.
public struct BotWidget: Codable, Hashable, Sendable {
    public struct Target: Codable, Hashable, Sendable {
        public var gatewayID: UUID
        public var profile: String

        public init?(gatewayID: UUID, profile: String) {
            guard !profile.isEmpty else { return nil }
            self.gatewayID = gatewayID
            self.profile = profile
        }

        public func chatURL(scheme: String) -> URL {
            var parts = URLComponents()
            parts.scheme = scheme
            parts.host = "widget-bot"
            parts.queryItems = [URLQueryItem(name: "gateway", value: gatewayID.uuidString),
                                URLQueryItem(name: "profile", value: profile)]
            return parts.url!
        }

        public init?(chatURL: URL, acceptedSchemes: Set<String>) {
            guard let parts = URLComponents(url: chatURL, resolvingAgainstBaseURL: false),
                  let scheme = parts.scheme?.lowercased(), acceptedSchemes.contains(scheme),
                  parts.host?.lowercased() == "widget-bot", parts.path.isEmpty,
                  parts.user == nil, parts.password == nil, parts.port == nil, parts.fragment == nil,
                  let items = parts.queryItems, items.count == 2,
                  let gateway = items.first(where: { $0.name == "gateway" })?.value.flatMap(UUID.init(uuidString:)),
                  let profile = items.first(where: { $0.name == "profile" })?.value
            else { return nil }
            self.init(gatewayID: gateway, profile: profile)
        }
    }

    public enum Mood: String, Codable, Sendable {
        case idle, working, sleeping
    }

    public struct Reply: Codable, Hashable, Sendable {
        public var text: String
        public var at: Date

        public init(text: String, at: Date) {
            self.text = String(text.prefix(120))
            self.at = at
        }

        /// Each process owns its own key; readers compare their timestamps.
        public static func newest(
            app: Reply?, notification: Reply?, showDetails: PushPreferences.ShowDetails,
            clearedAt: Date? = nil
        ) -> Reply? {
            guard showDetails != .never else { return nil }
            let app = app.flatMap { reply in clearedAt.map { reply.at > $0 } == false ? nil : reply }
            let notification = notification.flatMap { reply in clearedAt.map { reply.at > $0 } == false ? nil : reply }
            switch (app, notification) {
            case let (a?, b?): return a.at >= b.at ? a : b
            case let (a?, nil): return a
            case let (nil, b?): return b
            case (nil, nil): return nil
            }
        }
    }

    public var target: Target
    public var name: String
    public var look: FaceLook
    public var mood: Mood
    public var moodAt: Date
    public var isPhoto: Bool?

    public init(target: Target, name: String, look: FaceLook, mood: Mood, moodAt: Date) {
        self.target = target
        self.name = name
        self.look = look
        self.mood = mood
        self.moodAt = moodAt
    }

    /// WidgetKit may display this entry late.
    public var idleFallback: (date: Date, mood: Mood)? {
        mood == .working ? (moodAt.addingTimeInterval(300), .idle) : nil
    }

}

/// The same lightweight Markdown stripping used by Bot previews.
public enum BotWidgetText {
    public static func firstLine(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return stripMarkdown(line)
    }

    public static func stripMarkdown(_ text: String) -> String {
        var output = text
        for (regex, template) in markdownRules {
            output = regex.stringByReplacingMatches(in: output, range: NSRange(output.startIndex..., in: output), withTemplate: template)
        }
        return output.trimmingCharacters(in: .whitespaces)
    }

    private static let markdownRules: [(NSRegularExpression, String)] = [
        ("(?m)^\\s*(?:[-*+•]|\\d{1,3}[.)])\\s+", ""),
        ("(?m)^\\s*>\\s?", ""),
        ("(?m)^\\s*#{1,6}\\s+", ""),
        ("([:.!?])\\s+[-*+•]\\s+", "$1 "),
        ("`{1,3}", ""), ("\\*\\*|__", ""), ("(^|\\s)[*_]([^*_]+)[*_]", "$1$2"),
        ("\\[([^\\]]+)\\]\\([^)]*\\)", "$1"), ("\\s+", " "),
    ].map { pattern, template in
        (try! NSRegularExpression(pattern: pattern), template)
    }
}

/// A value the app can merge before writing it to the App Group.
public struct BotWidgetDirectory: Codable, Sendable {
    public struct RetiredBot: Codable, Sendable {
        public var target: BotWidget.Target
        public var name: String
        public var look: FaceLook
        public var isPhoto: Bool?

        public init(target: BotWidget.Target, name: String, look: FaceLook, isPhoto: Bool? = nil) {
            self.target = target
            self.name = name
            self.look = look
            self.isPhoto = isPhoto
        }
    }
    public var bots: [BotWidget]
    public var gatewayNames: [UUID: String] = [:]
    public var lastGateway: UUID?
    public var retiredBots: [RetiredBot]?

    public init(bots: [BotWidget] = []) { self.bots = bots }

    public func bot(_ target: BotWidget.Target) -> BotWidget? {
        bots.first { $0.target == target }
    }

    public func cachedBot(_ target: BotWidget.Target) -> BotWidget? {
        if let current = bot(target) { return current }
        guard let old = retiredBots?.first(where: { $0.target == target }) else { return nil }
        var bot = BotWidget(target: old.target, name: old.name, look: old.look, mood: .idle, moodAt: .distantPast)
        bot.isPhoto = old.isPhoto
        return bot
    }

    /// The Bot a widget shows when nobody picked one, or when its Bot's gateway was removed: the
    /// last-used gateway's own Bot, else its first shown Bot, else the first Bot of any gateway.
    /// Nil only when the app knows no Bot at all, which the widget shows as "No gateway yet".
    public func defaultBot(lastGateway: UUID?) -> BotWidget? {
        let onGateway = bots.filter { $0.target.gatewayID == lastGateway }
        return onGateway.first { $0.target.profile == "default" } ?? onGateway.first ?? bots.first
    }

    public mutating func forget(gateway: UUID) {
        bots.removeAll { $0.target.gatewayID == gateway }
        retiredBots?.removeAll { $0.target.gatewayID == gateway }
        gatewayNames[gateway] = nil
        if lastGateway == gateway { lastGateway = nil }
    }
}

public struct BotWidgetDirectoryStore {
    private let defaults: UserDefaults
    private let key = "botWidget.directory"

    public init(defaults: UserDefaults) { self.defaults = defaults }

    public func read() -> BotWidgetDirectory {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(BotWidgetDirectory.self, from: $0) }
            ?? BotWidgetDirectory()
    }

    public func write(_ directory: BotWidgetDirectory) {
        if let data = try? JSONEncoder().encode(directory) { defaults.set(data, forKey: key) }
    }
}

/// Separate writer keys avoid read-modify-write races between the app and its extension.
public struct BotWidgetReplyStore {
    public enum Writer: String, Sendable { case app, notification }
    private static let writeLock = NSLock()
    private let defaults: UserDefaults
    private let prefix = "botWidget.reply."

    public init(defaults: UserDefaults) { self.defaults = defaults }

    private func base(_ target: BotWidget.Target) -> String {
        let profile = Data(target.profile.utf8).base64EncodedString()
        return prefix + target.gatewayID.uuidString + "." + profile + "."
    }

    public func write(_ text: String, at: Date, target: BotWidget.Target, writer: Writer,
                      showDetails: PushPreferences.ShowDetails) {
        guard showDetails != .never else { return }
        let at = min(at, .now)
        let key = base(target) + writer.rawValue
        Self.writeLock.withLock {
            if let data = defaults.data(forKey: key),
               let old = try? JSONDecoder().decode(BotWidget.Reply.self, from: data), old.at >= at { return }
            let reply = BotWidget.Reply(text: BotWidgetText.firstLine(text), at: at)
            defaults.set(try? JSONEncoder().encode(reply), forKey: key)
        }
    }

    public func read(target: BotWidget.Target, showDetails: PushPreferences.ShowDetails) -> BotWidget.Reply? {
        let key = base(target)
        func reply(_ writer: Writer) -> BotWidget.Reply? {
            defaults.data(forKey: key + writer.rawValue).flatMap { try? JSONDecoder().decode(BotWidget.Reply.self, from: $0) }
        }
        return BotWidget.Reply.newest(app: reply(.app), notification: reply(.notification),
                                      showDetails: showDetails, clearedAt: defaults.object(forKey: key + "clearedAt") as? Date)
    }

    /// Called by the app when text is hidden or the Bot is removed.
    public func clear(target: BotWidget.Target, at: Date) {
        let key = base(target)
        defaults.set(at, forKey: key + "clearedAt")
        defaults.removeObject(forKey: key + Writer.app.rawValue)
        defaults.removeObject(forKey: key + Writer.notification.rawValue)
    }

    /// Clears every stored line when the person hides message text.
    public func clearAll(at: Date) {
        let keys = defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix(prefix) }
        for key in keys where key.hasSuffix(".app") || key.hasSuffix(".notification") {
            let base = String(key.prefix(through: key.lastIndex(of: ".")!))
            defaults.set(at, forKey: base + "clearedAt")
            defaults.removeObject(forKey: key)
        }
    }

    public func forget(gateway: UUID) {
        let gatewayPrefix = prefix + gateway.uuidString + "."
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(gatewayPrefix) {
            defaults.removeObject(forKey: key)
        }
    }
}
