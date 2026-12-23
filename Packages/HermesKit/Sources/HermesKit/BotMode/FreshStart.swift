import Foundation

/// What Archive and Start Fresh does with the messages on this device (`docs/bots-groups-skills.md`
/// §1.5): nothing goes to the chat being archived, and what waits in Up Next goes to the new one.
public enum FreshStart {
    /// Whether a chat holds everything the person sends. The Bot Chat does from the moment its
    /// archive starts until the new chat opens or Hermes refuses, and for good once the new chat
    /// took over: a screen or a call that still has the old one must not write to it.
    /// - Parameters:
    ///   - isArchiving: this Bot's chat is being archived.
    ///   - isOtherChat: one of the Bot's other chats, which the archive leaves alone.
    ///   - hasLetGo: the new chat took this one's place.
    public static func holdsSends(isArchiving: Bool, isOtherChat: Bool, hasLetGo: Bool) -> Bool {
        hasLetGo || (isArchiving && !isOtherChat)
    }

    /// Up Next as the new chat takes it over: the old chat's messages in their order, then any the
    /// new chat was given meanwhile. A queue Stop paused stays paused, so nothing the person held
    /// back goes out by itself because the chat is a new one.
    /// - Parameters:
    ///   - old: the archived chat's queue.
    ///   - new: the new chat's own, read from the copy kept for the Bot.
    ///   - removed: messages removed from the old chat's queue, which that copy may still have.
    public static func upNext<Item: Identifiable>(from old: [Item], into new: [Item], removed: Set<Item.ID> = [],
                                                  isPaused: Bool) -> (queue: [Item], isPaused: Bool) {
        let known = removed.union(old.map(\.id))
        return (old + new.filter { !known.contains($0.id) }, isPaused && !old.isEmpty)
    }
}
