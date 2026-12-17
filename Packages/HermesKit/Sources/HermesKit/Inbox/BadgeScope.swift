import Foundation

/// What the app icon and Dock badge, and the list's unread counts (the chat list, the Chats and Bots
/// segments), take from the rows (`docs/notifications.md` §2 Badge, `docs/inbox.md` §5). Keys are
/// `UnreadStore`'s: a session's stable key, `bot:<profile>`, `group:<id>`.
public enum BadgeScope {
    /// An unread row counts unless it's on screen, muted, or a hidden Bot: a Bot folded under
    /// "Hidden · N" counts like a muted one, so the badge never shows news the person put away.
    /// Its own row still shows its news.
    public static func counts(_ key: String, isUnread: Bool, open: String?, isMuted: Bool, hiddenBots: Set<String>) -> Bool {
        isUnread && key != open && !isMuted && !isHiddenBot(key, hiddenBots)
    }

    /// The chat being read (`docs/inbox.md` §4): the open one, only while someone can be reading
    /// it, the app in front (on the Mac with the screen unlocked and awake). A chat left open in the
    /// background, behind other apps or behind a locked screen is like any other: what comes in
    /// counts on its row and the badge until the person is back to read it.
    public static func reading(open: String?, inFront: Bool) -> String? {
        inFront ? open : nil
    }

    /// A chat's last count, while it's counted again (`docs/inbox.md` §1 Counting): it stands when
    /// it was counted since the same read mark, so the row doesn't flicker as replies land. One
    /// from an earlier mark counted messages read since: nil, the chat waits for its new count.
    public static func lastCount(_ value: Int, countedSince: TimeInterval, readSince: Date) -> Int? {
        countedSince == readSince.timeIntervalSince1970 ? value : nil
    }

    /// What a row shows (`docs/inbox.md` §2): its badge, unless its chat is open. A chat backed out
    /// of on iPhone stays selected under the list but isn't open, so its news shows on its row.
    public static func rowBadge(_ badge: UnreadBadge, key: String, open: String?) -> UnreadBadge {
        key == open ? .none : badge
    }

    /// Whether a transcript reads what comes in (`docs/inbox.md` §4): only while its chat is the
    /// open one. Backed out of on iPhone it stays alive under the list, but nothing in it is seen.
    public static func readsAsShown(_ key: String?, open: String?) -> Bool {
        key != nil && key == open
    }

    /// A row of the Bots list (a Bot or a group chat), which the Bots segment counts; every other
    /// row is the Chats segment's.
    public static func isBotsRow(_ key: String) -> Bool {
        key.hasPrefix("bot:") || key.hasPrefix("group:")
    }

    public static func isHiddenBot(_ key: String, _ hiddenBots: Set<String>) -> Bool {
        key.hasPrefix("bot:") && hiddenBots.contains(String(key.dropFirst(4)))
    }

    /// Bot Chats by session id, leaving out hidden Bots': what the service extension and the push
    /// plugin may count (`CountableChats`, `presence away` with `listed`).
    public static func countedBotChats(_ botChats: [String: String], hiddenBots: Set<String>) -> [String: String] {
        botChats.filter { !hiddenBots.contains($0.value) }
    }

    /// Groups each Bot's session ids by Bot name in one pass, with each Bot's aliases sorted
    /// lexicographically (matching `botChats.filter { $0.value == name }.keys.sorted()`).
    public static func botSessionIDsByBot(_ botChats: [String: String]) -> [String: [String]] {
        var visits = 0
        return botSessionIDsByBot(botChats, visitedEntries: &visits)
    }

    /// Entry-visit-instrumented form used by linear-scaling tests.
    static func botSessionIDsByBot(
        _ botChats: [String: String],
        visitedEntries: inout Int
    ) -> [String: [String]] {
        guard !botChats.isEmpty else { return [:] }
        var grouped: [String: [String]] = [:]
        for (sessionID, botName) in botChats {
            visitedEntries += 1
            grouped[botName, default: []].append(sessionID)
        }
        var index = grouped.startIndex
        while index != grouped.endIndex {
            if grouped.values[index].count > 1 {
                grouped.values[index].sort()
            }
            grouped.formIndex(after: &index)
        }
        return grouped
    }

    /// Groups Bot session ids for a snapshot of accepted keys, invoking `botChats` at most once
    /// and skipping it altogether when no accepted key names a Bot (`bot:`).
    public static func botSessionIDsByBot(
        forAcceptedKeys keys: some Sequence<String>,
        botChats: () -> [String: String]
    ) -> [String: [String]] {
        var visits = 0
        return botSessionIDsByBot(forAcceptedKeys: keys, botChats: botChats, visitedEntries: &visits)
    }

    /// Entry-visit-instrumented form used by linear-scaling tests.
    static func botSessionIDsByBot(
        forAcceptedKeys keys: some Sequence<String>,
        botChats: () -> [String: String],
        visitedEntries: inout Int
    ) -> [String: [String]] {
        guard keys.contains(where: { $0.hasPrefix("bot:") }) else { return [:] }
        return botSessionIDsByBot(botChats(), visitedEntries: &visitedEntries)
    }
}
