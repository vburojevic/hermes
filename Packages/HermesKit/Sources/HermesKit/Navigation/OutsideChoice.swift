import Foundation

/// Whether a tap on a notice or a chat link holds a gateway's window, so a window restoring where
/// it was (the Mac hands its saved state over after the window appears) leaves it alone
/// (`docs/notifications.md` §3). A route holds the window while it decides, and for a while after
/// it opens something; one that opens nothing (a link to a chat the app doesn't know, with the
/// window staying where it is) lets the window come back where it was at once.
public struct OutsideChoice: Equatable, Sendable {
    /// How long a tap holds the window from the moment it came in. A route decides within 30 s
    /// (`NoticeReadiness.reconnect`), and the Mac's restore comes soon after the window appears.
    public static let holds: Duration = .seconds(45)

    /// What holds the window now.
    public enum Hold: Equatable, Sendable {
        /// Nothing: a window restores where it was.
        case free
        /// A route is still deciding. A restore waits for it: it comes back if the route opens
        /// nothing.
        case deciding
        /// A route opened something. A restore is dropped.
        case chosen
    }

    /// How the route deciding ended.
    public enum Settled: Equatable, Sendable {
        /// It opened something (a chat, a Bot, a card, the chat list).
        case opened
        /// It opened nothing and nothing else holds the window: a restore it held back comes back.
        case released
        /// It opened nothing, but an earlier route's choice still holds the window.
        case held
    }

    /// When the route still deciding came in.
    private var deciding: ContinuousClock.Instant?
    /// When the last route that opened something came in.
    private var chosen: ContinuousClock.Instant?

    public init() {}

    /// A tap or link came in and is deciding what to show. It replaces any route still deciding.
    public mutating func began(at now: ContinuousClock.Instant) {
        deciding = now
    }

    /// The route deciding ended: it opened something, or it opened nothing, or a newer tap
    /// elsewhere dropped it. Nil when no route was deciding.
    @discardableResult
    public mutating func ended(opened: Bool, at now: ContinuousClock.Instant) -> Settled? {
        guard let deciding else { return nil }
        self.deciding = nil
        if opened {
            chosen = deciding
            return .opened
        }
        return hold(at: now) == .free ? .released : .held
    }

    /// What a window restoring its last selection now does: an active choice wins over a route
    /// still deciding.
    public func hold(at now: ContinuousClock.Instant) -> Hold {
        func recent(_ instant: ContinuousClock.Instant?) -> Bool {
            instant.map { now - $0 < Self.holds } ?? false
        }
        if recent(chosen) { return .chosen }
        return recent(deciding) ? .deciding : .free
    }
}
