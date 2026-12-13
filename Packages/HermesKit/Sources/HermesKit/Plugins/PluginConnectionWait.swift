import Foundation

/// How long a plugin step has waited on Bot Mode's connection, and what the page says about it
/// (`docs/errors.md` §11 plugin.socketWait, plugin.status). A step's own timeout is 180 s; the
/// page says it's waiting long before that.
public struct PluginConnectionWait: Equatable, Sendable {
    /// After this long without Bot Mode, the step says it's waiting.
    public static let waitingAfter: Duration = .seconds(10)
    /// After this long, the waiting line adds Bot Mode's cause, when it has one.
    public static let causeAfter: Duration = .seconds(30)
    /// How long the first plugin check may take before the page stops saying "Checking…".
    public static let checkPatience: Duration = .seconds(20)

    public private(set) var offlineFor: Duration = .zero

    public init(offlineFor: Duration = .zero) {
        self.offlineFor = offlineFor
    }

    /// One more `step` of time passed. A connection that's back starts the count again.
    public mutating func tick(_ step: Duration = .seconds(1), online: Bool) {
        offlineFor = online ? .zero : offlineFor + step
    }

    /// "Waiting for Bot Mode on <gateway>…" from 10 s, with `cause` from 30 s; nil before.
    public func line(gateway: String, cause: String?) -> String? {
        guard offlineFor >= Self.waitingAfter else { return nil }
        let waiting = String(localized: "Waiting for Bot Mode on \(gateway)…")
        guard offlineFor >= Self.causeAfter, let cause, !cause.isEmpty else { return waiting }
        return "\(waiting) \(cause)"
    }

    /// The first check didn't answer within `checkPatience`: what didn't happen, and Bot Mode's
    /// cause when it has one, otherwise how long the app waited.
    public static func slowCheckLine(gateway: String, cause: String?) -> String {
        let cause = cause ?? String(localized: "\(gateway) didn't answer in 20 seconds.")
        return String(localized: "Couldn't check the app's plugins. \(cause)")
    }
}
