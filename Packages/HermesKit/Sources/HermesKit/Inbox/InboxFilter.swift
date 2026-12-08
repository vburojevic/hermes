import Foundation

/// The same status choices for chats, Bots and group chats (`docs/inbox.md` §5).
public enum InboxFilter: String, CaseIterable, Sendable {
    case all, unread, needsYou, running

    public func matches(unread: Bool, needsYou: Bool, running: Bool) -> Bool {
        switch self {
        case .all: true
        case .unread: unread
        case .needsYou: needsYou
        case .running: running && !needsYou
        }
    }

    public func matches(unread: Bool, activity: ActivityLine?, runningElsewhere: Bool = false) -> Bool {
        let waiting: Bool
        if case .waiting? = activity { waiting = true } else { waiting = false }
        return matches(unread: unread, needsYou: waiting, running: runningElsewhere || activity?.isLive == true)
    }
}
