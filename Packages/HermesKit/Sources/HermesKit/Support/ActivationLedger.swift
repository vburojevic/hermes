import Foundation

/// The app coming and going (front, back, the Mac's sleep and wake), for `AppModel`. A return
/// after an absence flushes the pooled connections before the shown gateways fetch and catch up;
/// that return stays owed until the flush ends, so a plain activation meanwhile (a second window,
/// a brief interruption) joins it instead of cancelling it. Only leaving again, or a newer
/// return, makes the waiting one give up.
public struct ActivationLedger: Sendable, Equatable {
    /// What an activation does now.
    public enum Plan: Sendable, Equatable {
        /// Nothing is owed: the shown gateways fetch at once.
        case resume
        /// Flush the connections first, then call `flushed(_:)` with this return.
        case recycle(Int)
        /// A return is still flushing: it fetches and catches up for this activation too.
        case join
    }

    private var generation = 0
    /// The return whose flush is still on its way.
    private var owed: Int?

    public init() {}

    /// The app comes to the front, or the Mac wakes. `returning` is true after a real absence.
    public mutating func activate(returning: Bool) -> Plan {
        if returning {
            generation &+= 1
            owed = generation
            return .recycle(generation)
        }
        return owed == nil ? .resume : .join
    }

    /// The app went to the background, or the Mac is going to sleep: a return still flushing
    /// gives up.
    public mutating func leave() {
        generation &+= 1
        owed = nil
    }

    /// A return's flush ended. True when it is still the one owed: the caller fetches and
    /// catches up; false when the app left or a newer return took over.
    public mutating func flushed(_ ticket: Int) -> Bool {
        guard owed == ticket else { return false }
        owed = nil
        return true
    }
}
