import Foundation

/// What a window restored to a Bot's chat does once the gateway's Bot list arrives
/// (`docs/connecting-and-voice.md` §8): the chat stays while the Bot is there, and the window falls
/// back to the list when the gateway says the Bot is gone, or when the gateway has no Bot Mode at
/// all. The device's copy of the list can be out of date, so until the gateway answers nothing is
/// decided.
public enum RestoredSelection {
    public enum Verdict: Equatable, Sendable {
        /// The restored screen stays; nothing more to check.
        case keep
        /// The gateway hasn't answered yet: leave the restored screen as it is and ask again.
        case wait
        /// The Bot is no longer on the gateway, or the gateway has no Bot Mode: nothing stays
        /// selected, and the list shows.
        case fallBack
    }

    /// The Bot a restored item belongs to, or nil for one that isn't a Bot's.
    public static func botName(of item: SidebarItem) -> String? {
        switch item {
        case .bot(let name), .botChat(let name, _): name
        default: nil
        }
    }

    /// - Parameters:
    ///   - botMode: the gateway has Bot Mode linked, so it has a roster. Without one no Bot's
    ///     chat can open, and no answer is coming that would bring it back.
    ///   - listed: the roster shown now names the item's Bot.
    ///   - isLive: that roster is the gateway's answer, not the device's copy from an earlier
    ///     launch, which still names a Bot deleted since.
    public static func verdict(for item: SidebarItem, botMode: Bool, listed: Bool, isLive: Bool) -> Verdict {
        guard botName(of: item) != nil else { return .keep }
        guard botMode else { return .fallBack }
        guard isLive else { return .wait }
        return listed ? .keep : .fallBack
    }
}
