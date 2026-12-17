import Foundation

/// One of a Bot's other chats: a session of its profile that isn't its Bot Chat
/// (`docs/bots-groups-skills.md` §1.2b). Read from `GET /api/profiles/sessions?profile=<bot>`.
public struct BotOtherChat: Hashable, Sendable, Identifiable {
    public let id: String
    public var title: String?
    public var preview: String?
    public var source: String?
    public var startedAt: Date?
    public var lastActive: Date?
    public var messageCount: Int

    public init(id: String, title: String? = nil, preview: String? = nil, source: String? = nil,
                startedAt: Date? = nil, lastActive: Date? = nil, messageCount: Int = 0) {
        self.id = id
        self.title = title
        self.preview = preview
        self.source = source
        self.startedAt = startedAt
        self.lastActive = lastActive
        self.messageCount = messageCount
    }

    init?(json: JSONValue) {
        guard let id = json["id"]?.stringValue, !id.isEmpty else { return nil }
        let title = json["title"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        let preview = json["preview"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.init(
            id: id,
            title: title?.isEmpty == false ? title : nil,
            preview: preview?.isEmpty == false ? preview : nil,
            source: json["source"]?.stringValue,
            startedAt: HermesDate.fromEpoch(json["started_at"]?.doubleValue),
            lastActive: HermesDate.fromEpoch(json["last_active"]?.doubleValue),
            messageCount: json["message_count"]?.truncatedIntValue ?? 0
        )
    }

    /// The row's time: the last message, else when the chat began.
    public var time: Date? { lastActive ?? startedAt }

    /// The row's title: "New chat" until Hermes titles it (`docs/bots-groups-skills.md` §1.2b).
    public var displayTitle: String {
        let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? String(localized: "New chat") : trimmed
    }

    /// Whether search over the Bots list finds this chat (its title).
    public func matches(_ query: String) -> Bool {
        query.isEmpty || (title?.localizedCaseInsensitiveContains(query) ?? false)
    }
}

/// A Bot's other chats as the Bots list shows them (`docs/bots-groups-skills.md` §1.2b).
public enum BotChats {
    /// Sessions that aren't chats with the Bot: editor and scheduled runs, Board workers,
    /// helpers, one-shot tools, and the messaging platforms (those stay in their own apps).
    public static let excludedSources: Set<String> = [
        "acp", "cron", "kanban", "oneshot", "subagent", "tool",
        "telegram", "discord", "whatsapp", "whatsapp_cloud", "slack", "signal", "mattermost",
        "matrix", "email", "sms", "dingtalk", "webhook", "msgraph_webhook", "feishu", "wecom",
        "wecom_callback", "weixin", "bluebubbles", "qqbot", "relay", "homeassistant",
    ]

    /// The key one of a Bot's other chats goes by on this device (its read mark, queue and kept
    /// transcript): `botchat:<bot>:<id>`, or `botchat:<bot>:new` until Hermes makes a new chat.
    public static func key(_ bot: String, chatID: String?) -> String {
        "botchat:\(bot):\(chatID ?? "new")"
    }

    /// The Bot and stored chat a key names; `nil` for a new chat's key or any other key.
    public static func parse(key: String) -> (bot: String, chatID: String)? {
        guard key.hasPrefix("botchat:") else { return nil }
        let rest = key.dropFirst("botchat:".count)
        guard let colon = rest.firstIndex(of: ":") else { return nil }
        let bot = String(rest[..<colon])
        let id = String(rest[rest.index(after: colon)...])
        guard !bot.isEmpty, !id.isEmpty, id != "new" else { return nil }
        return (bot, id)
    }

    /// One Bot's share of a value kept by chat key (its chats' read marks), for that Bot's own box:
    /// its row follows its chats and no other Bot's (`docs/inbox.md` §2).
    public static func share<Value>(of bot: String, in values: [String: Value]) -> [String: Value] {
        values.filter { parse(key: $0.key)?.bot == bot }
    }

    /// The Bots with a chat whose value differs between `old` and `new`: only their boxes are told.
    public static func bots<Value: Equatable>(movedBetween old: [String: Value], and new: [String: Value]) -> Set<String> {
        var bots: Set<String> = []
        for key in Set(old.keys).union(new.keys) where old[key] != new[key] {
            if let bot = parse(key: key)?.bot { bots.insert(bot) }
        }
        return bots
    }

    /// `key`, the chat on screen, when it is one of `bot`'s stored chats; otherwise nil.
    public static func openKey(_ key: String?, of bot: String) -> String? {
        guard let key, parse(key: key)?.bot == bot else { return nil }
        return key
    }

    /// How many chat rows an open Bot shows before Show N More.
    public static let openLimit = 5
    /// How many other chats the title menu lists before All Chats.
    public static let menuLimit = 4

    /// The rows of `/api/profiles/sessions` that are this Bot's other chats, newest first. The
    /// Bot Chat (`excluding`, its stored and resolved ids) and every excluded source drop out.
    public static func chats(from page: JSONValue, profile: String, excluding: Set<String>) -> [BotOtherChat] {
        guard case .array(let rows)? = page["sessions"] else { return [] }
        let chats = rows.compactMap { row -> BotOtherChat? in
            if let owner = row["profile"]?.stringValue, owner != profile { return nil }
            if row["hidden"]?.boolValue == true || row["archived"]?.boolValue == true { return nil }
            guard let chat = BotOtherChat(json: row), !excluding.contains(chat.id) else { return nil }
            if let source = chat.source?.lowercased(), excludedSources.contains(source) { return nil }
            return chat
        }
        return ordered(chats)
    }

    /// Newest first; a chat with no time sinks; ties keep a stable order by id.
    public static func ordered(_ chats: [BotOtherChat]) -> [BotOtherChat] {
        chats.sorted { lhs, rhs in
            switch (lhs.time, rhs.time) {
            case let (l?, r?) where l != r: l > r
            case (.some, nil): true
            case (nil, .some): false
            default: lhs.id < rhs.id
            }
        }
    }

    /// "4 more chats", the folded line under a Bot's row; nil without other chats.
    public static func foldedLine(count: Int) -> String? {
        switch count {
        case ..<1: nil
        case 1: String(localized: "1 more chat")
        default: String(localized: "\(count) more chats")
        }
    }

    /// An open Bot's chat rows: up to `openLimit` unless Show N More was tapped, and how many
    /// stay behind that button.
    public static func openRows(_ chats: [BotOtherChat], showAll: Bool) -> (rows: [BotOtherChat], more: Int) {
        guard !showAll, chats.count > openLimit else { return (chats, 0) }
        return (Array(chats.prefix(openLimit)), chats.count - openLimit)
    }

    /// The title menu's other chats: the newest `menuLimit`, and whether All Chats follows them.
    public static func menuRows(_ chats: [BotOtherChat]) -> (rows: [BotOtherChat], showsAll: Bool) {
        (Array(chats.prefix(menuLimit)), chats.count > menuLimit)
    }
}

/// Whether the gateway lists a Bot's other chats: unknown until the first answer, unsupported
/// when its Hermes has no `/api/profiles/sessions` (an older Hermes).
public enum BotChatsSupport: Hashable, Sendable {
    case unknown, supported, unsupported
}

/// What one chat adds to its Bot's row: from its conversation or the gateway's list of running
/// chats, and its read watermark.
public struct BotChatState: Hashable, Sendable {
    public var needsYou: Bool
    public var running: Bool
    public var unread: UnreadBadge
    public var muted: Bool

    public init(needsYou: Bool = false, running: Bool = false, unread: UnreadBadge = .none, muted: Bool = false) {
        self.needsYou = needsYou
        self.running = running
        self.unread = unread
        self.muted = muted
    }
}

/// The Bot row with its chats rolled in (`docs/bots-groups-skills.md` §1.2b): the hand when any
/// chat needs the person, the face working while any runs, unread summed over the chats that
/// aren't muted, the newest chat's time, and the chat its line names: one that needs you first,
/// then one that runs, else none (the Bot Chat's own line).
public struct BotChatsRollup: Hashable, Sendable {
    public let needsYou: Bool
    public let running: Bool
    public let unread: UnreadBadge
    public let time: Date?
    /// The other chat the Bot row's line names, if any.
    public let lead: BotOtherChat?

    public init(botChat: BotChatState, botChatTime: Date?, chats: [(chat: BotOtherChat, state: BotChatState)]) {
        let waiting = chats.first { $0.state.needsYou }
        let working = chats.first { $0.state.running && !$0.state.needsYou }
        needsYou = botChat.needsYou || waiting != nil
        running = botChat.running || chats.contains { $0.state.running }
        lead = botChat.needsYou ? nil : (waiting ?? (botChat.running ? nil : working))?.chat
        unread = Self.sum([botChat] + chats.map(\.state))
        time = ([botChatTime] + chats.map(\.chat.time)).compactMap { $0 }.max()
    }

    /// Counts add up and a chat marked unread by hand adds one to them; marks alone stay a dot.
    /// Muted chats add nothing.
    static func sum(_ states: [BotChatState]) -> UnreadBadge {
        var total = 0
        var dots = 0
        for state in states where !state.muted {
            switch state.unread {
            case .none: break
            case .dot: dots += 1
            case .count(let count): total += max(count, 0)
            }
        }
        if total == 0 { return dots > 0 ? .dot : .none }
        return .count(total + dots)
    }
}

/// The Bots whose chats are open in the Bots list, on this device for one gateway. Folded is the
/// default; while a search or filter narrows the list a Bot with matching chats shows them open.
public struct BotChatFolds: Hashable, Sendable {
    public private(set) var open: Set<String>

    public init(open: Set<String> = []) {
        self.open = open
    }

    public func isOpen(_ bot: String, narrowed: Bool) -> Bool {
        narrowed || open.contains(bot)
    }

    public mutating func toggle(_ bot: String) {
        setOpen(bot, !open.contains(bot))
    }

    public mutating func setOpen(_ bot: String, _ isOpen: Bool) {
        if isOpen { open.insert(bot) } else { open.remove(bot) }
    }
}
