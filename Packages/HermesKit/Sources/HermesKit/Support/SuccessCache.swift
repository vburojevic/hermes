import Foundation

/// Makes a value once and keeps it, but only when making it worked.
///
/// Callers that ask while an attempt runs share it. An attempt that comes back with nothing is
/// forgotten, so the next caller tries again: a failure that passes (WebKit failing to compile a
/// content rule list once) doesn't leave every later caller without the value for the whole run.
@MainActor
public final class SuccessCache<Value: Sendable> {
    private var attempt: Task<Value?, Never>?
    private var made: Value?

    public init() {}

    /// The kept value, the running attempt's result, or the result of a new attempt by `make`.
    public func value(_ make: @escaping @MainActor @Sendable () async -> Value?) async -> Value? {
        if let made { return made }
        if let attempt { return await attempt.value }
        // The attempt settles itself before it ends, so no caller that wakes from it, or asks
        // right after, finds a finished attempt still standing. It can't run before it's stored
        // below: both run on the main actor, and nothing suspends in between.
        let task = Task { @MainActor [weak self] in
            let value = await make()
            self?.settle(value)
            return value
        }
        attempt = task
        return await task.value
    }

    private func settle(_ value: Value?) {
        attempt = nil
        if let value { made = value }
    }
}
