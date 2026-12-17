import Foundation

/// Exponential idle backoff for `LiveActivity` polling (`5 s -> 15 s -> 30 s -> 60 s`).
///
/// While any session holds a turn, lines change, or an attached chat is working, polling stays
/// responsive at 5 s. Consecutive idle polls (including retained `status == "idle"` session rows
/// after a turn finishes) back off exponentially up to 60 s, cutting idle wakeups while keeping
/// foreground turn starts snappy via `reset()` and `rearmDelayForEvent(...)`.
public struct IdlePollBackoff: Sendable, Equatable {
    public static let steps: [Double] = [5, 15, 30, 60]
    public static let backgroundFloor: Double = 30
    public static let eventSoonDelay: Double = 0.5

    public private(set) var idleStreak = 0

    public init() {}

    /// Decides whether a `session.active_list` poll counts as active work.
    ///
    /// Stored sessions often remain listed with `status == "idle"` after a turn completes; those
    /// idle rows must not pin polling at 5 s. Only rows holding a turn (`holdsTurn`), live activity
    /// lines, changed lines, or locally working attached conversations keep polling active.
    public static func isPollActive(
        sessions: [ActiveSession],
        hasLiveLines: Bool,
        linesChanged: Bool,
        hasWorkingAttached: Bool
    ) -> Bool {
        sessions.contains(where: \.holdsTurn) || hasLiveLines || linesChanged || hasWorkingAttached
    }

    /// Records the outcome of one poll: active work resets the streak; idle advances it up to cap.
    public mutating func record(active: Bool) {
        if active {
            idleStreak = 0
        } else {
            idleStreak = min(idleStreak + 1, Self.steps.count - 1)
        }
    }

    /// Resets back to the shortest active interval (e.g. `sessions.changed`, app became active,
    /// or a local turn started).
    public mutating func reset() {
        idleStreak = 0
    }

    /// Resets backoff for an incoming activity event (`sessions.changed`) and returns the delay
    /// before the next poll should wake (cancelling any longer idle sleep), or `nil` when the app
    /// is behind other apps and should keep its background cadence.
    public mutating func rearmDelayForEvent(inBack: Bool, soonDelay: Double = eventSoonDelay) -> Double? {
        reset()
        guard !inBack else { return nil }
        return soonDelay
    }

    /// Seconds to wait before the next poll.
    public func interval(inBack: Bool) -> Double {
        let base = Self.steps[min(idleStreak, Self.steps.count - 1)]
        return inBack ? max(Self.backgroundFloor, base) : base
    }

    /// Absolute deadline for the next poll after `now`.
    public func nextDeadline(after now: Date, inBack: Bool) -> Date {
        now.addingTimeInterval(interval(inBack: inBack))
    }
}

/// Separates functional content visibility (`isContentHidden`) from decorative motion pausing
/// (`pausesDecorativeMotion`).
///
/// A visible non-key Mac window (or inactive iPad Split View/Stage Manager scene) and Low Power
/// Mode pause decorative loops, while functional loading indicators (`Spinner`) stay visible until
/// the window is actually occluded, locked, backgrounded, or explicitly hidden.
public struct MotionVisibility: Sendable, Equatable {
    public let isContentHidden: Bool
    public let pausesDecorativeMotion: Bool

    public init(
        isMacOS: Bool,
        isScreenLocked: Bool = false,
        isOccluded: Bool = false,
        isBackground: Bool,
        isInactive: Bool,
        appearsActive: Bool = true,
        pausesWhenInactive: Bool = true,
        isLowPower: Bool = false
    ) {
        let hidden = isMacOS
            ? (isScreenLocked || isOccluded || isBackground)
            : isBackground
        let inactivePause = isInactive || (isMacOS && pausesWhenInactive && !appearsActive)
        self.isContentHidden = hidden
        self.pausesDecorativeMotion = hidden || inactivePause || isLowPower
    }
}
