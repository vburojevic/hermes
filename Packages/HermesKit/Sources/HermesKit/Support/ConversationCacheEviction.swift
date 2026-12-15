import Foundation

/// Which opened chats a gateway's window lets go of (`docs/chat.md` §3c): it keeps the most
/// recently opened ones, and never one that is open, pinned, or still has something going on.
/// Bounds the memory a Mac window grows by as the person goes through many chats.
public enum ConversationCacheEviction {
    /// How many opened chats a gateway's window keeps besides the ones it can't let go of.
    public static let defaultCapacity = 12

    /// `order` with `key` moved to its most recent end (added when it wasn't there).
    public static func touching(_ key: String, in order: [String]) -> [String] {
        var order = order
        order.removeAll { $0 == key }
        order.append(key)
        return order
    }

    /// The chats to let go of, oldest first: as few as bring `order` (oldest first, one entry
    /// per opened chat) down to `capacity`, skipping the `pinned` ones and the ones that
    /// `canEvict` keeps. Fewer, or none, when too many are kept.
    public static func victims(
        order: [String], capacity: Int, pinned: Set<String>, canEvict: (String) -> Bool
    ) -> [String] {
        var excess = order.count - max(capacity, 0)
        guard excess > 0 else { return [] }
        var victims: [String] = []
        for key in order where excess > 0 && !pinned.contains(key) && canEvict(key) {
            victims.append(key)
            excess -= 1
        }
        return victims
    }
}

/// Widths a layout reads only through its breakpoints: a value that moves with every frame of a
/// resize or a panel's slide changes only when it crosses one, so the views reading it aren't
/// invalidated on every frame (`docs/chat.md` §3c).
public enum LayoutBucket {
    /// The largest of `breakpoints` that `width` reaches, or 0 below all of them.
    public static func breakpoint(_ width: CGFloat, among breakpoints: [CGFloat]) -> CGFloat {
        breakpoints.filter { width >= $0 }.max() ?? 0
    }

    /// `value` rounded to the nearest multiple of `step` (unchanged for a step of 0 or less).
    public static func rounded(_ value: CGFloat, step: CGFloat) -> CGFloat {
        guard step > 0, value.isFinite else { return value }
        return (value / step).rounded() * step
    }

    /// Whether a view that reads a width in `step`-sized moves and against `marks` should take
    /// `new` over the `shown` one: it moved at least `step`, crossed a mark (`width >= mark` on
    /// one side, not the other), or appeared or went away. Every comparison with a mark reads the
    /// same on the shown width as on the exact one, so a narrow or compact switch is never late.
    public static func moves(_ shown: CGFloat, to new: CGFloat, step: CGFloat, marks: [CGFloat] = []) -> Bool {
        guard shown != new else { return false }
        if (shown > 0) != (new > 0) || abs(new - shown) >= step { return true }
        return marks.contains { (shown >= $0) != (new >= $0) }
    }

    /// `moves(_:to:step:marks:)` for a size, which also moves when its height does or when it
    /// turns (wider than tall on one side, not the other). The turn is read against
    /// `comparedWidth` when the view compares the height with another width, the window's.
    public static func moves(
        _ shown: CGSize, to new: CGSize, step: CGFloat, widthMarks: [CGFloat] = [], comparedWidth: CGFloat? = nil
    ) -> Bool {
        guard shown != new else { return false }
        if moves(shown.width, to: new.width, step: step, marks: widthMarks)
            || moves(shown.height, to: new.height, step: step) { return true }
        return ((comparedWidth ?? shown.width) > shown.height) != ((comparedWidth ?? new.width) > new.height)
    }
}

/// What a reply's text view does when its width changes (`docs/chat.md` §3c). Laying out a long
/// reply again costs a frame of its own, so while the width moves with every frame (a live
/// resize, a panel sliding) it lays out at most every `interval` and once more when the width
/// holds still: the words keep following the edge without laying out each reply every frame.
public enum ReplyRelayout: Equatable, Sendable {
    /// Too small a change to show: keep the layout.
    case keep
    /// Laid out a moment ago: keep the layout and lay out once the width settles.
    case settleLater
    /// Lay out for the new width now.
    case now

    /// The least time between two layouts while the width moves, and how long it holds still
    /// before the last one.
    public static let interval: TimeInterval = 0.1
    /// A jump this large outside a live resize is a new place (a window snapped, a panel shown
    /// at once), laid out now.
    public static let jump: CGFloat = 160
    /// Widths this close lay out the same lines.
    public static let tolerance: CGFloat = 0.25

    /// What to do when the width goes from `laidOut` (nil before the first layout) to `width`,
    /// `sinceLayout` after the last layout, inside a live resize or not.
    public static func decide(
        laidOut: CGFloat?, width: CGFloat, inLiveResize: Bool, sinceLayout: TimeInterval
    ) -> ReplyRelayout {
        guard let laidOut, width > 0 else { return .now }
        let change = abs(width - laidOut)
        if change <= tolerance { return .keep }
        if sinceLayout >= interval { return .now }
        return inLiveResize || change < jump ? .settleLater : .now
    }
}

extension LiveTurn {
    /// Words and reasoning streaming into a turn that's already writing change only its text, so
    /// the chat takes them in without redrawing the turn and its derived state for each one, and
    /// catches up a frame or so later (`docs/chat.md` §3). An event that changes anything else
    /// redraws at once: one that ends a wait on an approval, clears a status line or the
    /// compacting note, or starts a new reasoning step.
    public func redrawsLater(for event: TurnEvent) -> Bool {
        guard turn.state == .streaming, !isCompacting else { return false }
        switch event {
        case .textDelta: return status == nil
        case .reasoning(let text, _):
            guard !text.isEmpty, case .reasoning? = turn.steps.last else { return false }
            return true
        default: return false
        }
    }
}
