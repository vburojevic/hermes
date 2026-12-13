import Foundation
import HermesPush

/// Where tapping a notice (a push on the iPhone and iPad, the Mac's own notification) takes you,
/// `docs/notifications.md` §3. The chat a notice names decides, never its profile: a profile says
/// which Hermes profile ran the turn, which for a gateway that itself runs under a profile is every
/// chat it has, so only a chat known to be a Bot's own opens the Bot.
public enum NoticeDestination: Equatable, Sendable {
    case card(String, board: String?, projectID: String?)
    /// A tidy's report, for the Bot that tidied (nil for the primary Bot).
    case tidying(bot: String?)
    case room(String)
    case tasks
    /// The Bot's own chat, by profile.
    case bot(String)
    /// A chat by its list key (`HermesSession.stableID`), or by the notice's id when the list
    /// doesn't hold it yet.
    case chat(String)
}

public struct NoticeRouting: Sendable {
    /// Each Bot's own chats: session id → profile (`BotRoster.botChats`, or the copy shared with
    /// the extension).
    public var botChats: [String: String]
    /// Every listed chat's id and stable id → its stable id.
    public var chatKeys: [String: String]

    public init(botChats: [String: String] = [:], chatKeys: [String: String] = [:]) {
        self.botChats = botChats
        self.chatKeys = chatKeys
    }

    /// The chat a notice opens by, when where it goes depends on the Bots and the chat list (a
    /// cold launch waits for both before deciding). Cards, tidying, rooms and tasks don't.
    public static func chat(of notice: PushNotice) -> String? {
        if notice.kind.isCard && notice.cardID != nil { return nil }
        if notice.kind == .tidied || notice.roomID != nil || notice.kind == .task || notice.kind == .taskFailed {
            return nil
        }
        return notice.chatID
    }

    public func destination(for notice: PushNotice) -> NoticeDestination? {
        if notice.kind.isCard, let card = notice.cardID {
            return .card(card, board: notice.board, projectID: notice.projectID)
        }
        if notice.kind == .tidied { return .tidying(bot: notice.profile) }
        if let room = notice.roomID { return .room(room) }
        if notice.kind == .task || notice.kind == .taskFailed { return .tasks }
        guard let chat = notice.chatID else {
            // A Bot's reply with no chat named is from its own chat.
            return notice.profile.map(NoticeDestination.bot)
        }
        if let bot = botChats[chat] { return .bot(bot) }
        if let key = chatKeys[chat] { return .chat(key) }
        // A chat the list doesn't hold yet (started on another device since it loaded, or older than
        // its first page) opens by its id. Its profile doesn't make it a Bot's: on a gateway that runs
        // under a profile every chat carries one, and the gateway can't say which profile it is.
        return .chat(chat)
    }

    /// The chat a link names (`ChatLink`, a Live Activity's tap), only when the app knows it: a
    /// Bot's own chat opens the Bot, a listed chat opens itself, and anything else is nil. Unlike a
    /// notice, a link can come from any app, so it never opens a chat by an id the list doesn't hold.
    public func knownChat(_ id: String) -> NoticeDestination? {
        if let bot = botChats[id] { return .bot(bot) }
        if let key = chatKeys[id] { return .chat(key) }
        return nil
    }
}

/// What a tap on a notice does with what the app knows right now (`docs/notifications.md` §3).
public enum NoticeStep: Equatable, Sendable {
    /// Open this, now.
    case go(NoticeDestination?)
    /// Wait for the gateway's lists before deciding.
    case wait
    /// Ask the gateway whether it holds the chat: a chat with a Bot's profile that no list holds
    /// is either the gateway's own, made since the list loaded, or one of the Bot's other chats (a
    /// scheduled run's, a helper's), which live in the Bot's profile and never reach the chat
    /// list. The gateway answers "not found" for the Bot's, which then opens the Bot.
    case lookUp(chat: String, bot: String)
}

/// How far the gateway's lists are in, for a tap that came before them.
public struct NoticeReadiness: Equatable, Sendable {
    /// The gateway's chat list has loaded at least once since it connected.
    public var chatsListed: Bool
    /// Bot Mode's live list of Bots is in, or this gateway has no Bot Mode.
    public var botsListed: Bool
    /// The group chats are listed, or this gateway has none to list.
    public var roomsListed: Bool
    /// The gateway or Bot Mode is still connecting (a cold launch, or the reconnect after the app
    /// comes back), so the lists are on their way.
    public var connecting: Bool

    public init(chatsListed: Bool, botsListed: Bool, roomsListed: Bool, connecting: Bool) {
        self.chatsListed = chatsListed
        self.botsListed = botsListed
        self.roomsListed = roomsListed
        self.connecting = connecting
    }

    /// How long a tap waits for the lists: a few seconds always, and while the gateway or Bot Mode
    /// is still connecting, up to `reconnect`, so a slow reconnect opens the chat late rather than
    /// the chat list with an error.
    public static let settle: Duration = .seconds(5)
    public static let reconnect: Duration = .seconds(30)

    /// Whether a tap that has waited `elapsed` still waits.
    public func keepsWaiting(after elapsed: Duration) -> Bool {
        elapsed < Self.settle || (connecting && elapsed < Self.reconnect)
    }

    /// Whether the gateway or Bot Mode is still on its way. A failure the app retries by itself
    /// counts: right after a wake the first connect often fails before the network is back, and
    /// the quiet retries that follow leave the failure showing while they run.
    public static func isConnecting(gateway: NoticeConnection, botMode: NoticeConnection?) -> Bool {
        gateway.isOnTheWay || botMode?.isOnTheWay == true
    }

    /// Whether a lookup the gateway couldn't answer is asked again: for as long as a tap waits on a
    /// reconnect, whatever the connection shows, since one that still reads online after a wake
    /// can have a dead socket until its next check.
    public static func asksAgain(after elapsed: Duration) -> Bool {
        elapsed < reconnect
    }
}

/// Where one connection stands, as a tap waiting on it reads it (`docs/notifications.md` §3).
public enum NoticeConnection: Equatable, Sendable {
    case idle
    case connecting
    /// Connected; for Bot Mode, `listed` says its live list of Bots is in.
    case online(listed: Bool)
    /// Failed; `retrying` when the app tries again by itself (a gateway it can't reach yet), not
    /// when the person has to fix something first.
    case failed(retrying: Bool)

    var isOnTheWay: Bool {
        switch self {
        case .idle, .connecting, .online(listed: false), .failed(retrying: true): true
        case .online(listed: true), .failed(retrying: false): false
        }
    }
}

extension NoticeRouting {
    /// The next step for a tap (`docs/notifications.md` §3). A chat the app knows opens at once; a
    /// room waits for the room list, so it never opens as "not found"; a chat no list holds waits
    /// for the gateway's lists, then is looked up when its profile is a Bot's.
    /// - Parameters:
    ///   - bots: the profiles this gateway runs as Bots (the live roster, or the device's copy).
    ///   - waited: the tap has waited as long as it will, so it decides with what it has.
    public func step(for notice: PushNotice, readiness: NoticeReadiness, bots: Set<String>, waited: Bool = false) -> NoticeStep {
        let destination = destination(for: notice)
        if case .room? = destination {
            return readiness.roomsListed || waited ? .go(destination) : .wait
        }
        guard let chat = Self.chat(of: notice), botChats[chat] == nil, chatKeys[chat] == nil else {
            return .go(destination)
        }
        if !waited, !(readiness.chatsListed && readiness.botsListed) { return .wait }
        if let profile = notice.profile, bots.contains(profile) { return .lookUp(chat: chat, bot: profile) }
        return .go(destination)
    }

    /// Where a looked-up chat goes: one the gateway holds opens itself; one it doesn't is the
    /// Bot's. `found` is nil when the gateway couldn't be asked, and then the chat opens by its id,
    /// as before the lookup.
    public static func lookedUp(_ chat: String, bot: String, found: Bool?) -> NoticeDestination {
        found == false ? .bot(bot) : .chat(chat)
    }
}

/// Which of the app's gateways a notice opens in (`docs/notifications.md` §3). Never one it isn't
/// from: a chat opened on another gateway is a chat that doesn't exist there.
public enum NoticeGateway {
    /// - Parameters:
    ///   - id: the notice's gateway id: the relay's installation id, or on the Mac's own
    ///     notifications the app's own id for the gateway.
    ///   - installations: installation id → the app's gateway (`PushShared.gateways`).
    ///   - workspaces: the gateways the app has.
    ///   - selected: the gateway the last-used window shows.
    public static func resolve(_ id: String?, installations: [String: UUID], workspaces: Set<UUID>, selected: UUID?) -> UUID? {
        guard let id, !id.isEmpty else {
            // An older plugin, or a notice that names no gateway: only the one there is can be it.
            return workspaces.count == 1 ? workspaces.first : selected.flatMap { workspaces.contains($0) ? $0 : nil }
        }
        if let appID = installations[id], workspaces.contains(appID) { return appID }
        if let appID = UUID(uuidString: id), workspaces.contains(appID) { return appID }
        // A gateway whose Hermes home changed since it paired, with nothing else to confuse it with.
        return workspaces.count == 1 ? workspaces.first : nil
    }
}
