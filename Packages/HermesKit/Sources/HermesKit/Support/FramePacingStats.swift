#if DEBUG
import Foundation

/// Pure display-link pacing and send-latency metrics for Debug runs (`FrameMonitor`, `ScrollRun`,
/// `docs/development.md`). Tracks wall intervals against each preceding tick's expected refresh
/// interval (60 Hz, 120 Hz, and ProMotion variable cadences), separates main-thread CPU work from
/// low-CPU wall hitches, excludes inactive spans (stationary waits and covered windows), and
/// summarizes anonymous send milestones without recording any user content.
public struct FramePacingStats: Equatable, Sendable {
    /// Anonymous send-to-response milestones. Static raw values ensure signposts and logs never
    /// carry user text, prompts, or chat titles.
    public enum SendPhase: String, CaseIterable, Hashable, Sendable {
        case input = "send.input"
        case accepted = "send.accepted"
        case layout = "send.layout"
        case firstWork = "send.firstWork"
        case firstProse = "send.firstProse"
        case userTakeover = "send.userTakeover"
        case settled = "send.settled"
    }

    /// Pure snapshot of a window for deterministic display-link target selection on macOS.
    public struct WindowCandidate<WindowID: Equatable & Sendable, ScreenID: Equatable & Sendable>: Equatable, Sendable {
        public let windowID: WindowID
        public let screenID: ScreenID?
        public let isKey: Bool
        public let isMain: Bool
        public let isVisible: Bool

        public init(
            windowID: WindowID,
            screenID: ScreenID?,
            isKey: Bool,
            isMain: Bool,
            isVisible: Bool
        ) {
            self.windowID = windowID
            self.screenID = screenID
            self.isKey = isKey
            self.isMain = isMain
            self.isVisible = isVisible
        }
    }

    /// Classification of a single display-link interval.
    public struct FrameClassification: Equatable, Sendable {
        public let wallInterval: TimeInterval
        public let expectedInterval: TimeInterval
        public let mainCPU: TimeInterval
        /// Wall duration exceeding `expectedInterval + hitchTolerance`, or zero when on time.
        public let hitchDuration: TimeInterval
        public let isWallHitch: Bool
        /// True when the interval strictly exceeded two display intervals (`wallInterval > 2 * expectedInterval`).
        public let isTwoIntervalStall: Bool
        public let isBusyCPU: Bool
        /// True when the display-link interval hitched while main-thread CPU stayed below the busy limit.
        public let isBlockedMainThreadStall: Bool
        /// Time elapsed between `link.timestamp` and when `tick(_:)` executed (`CACurrentMediaTime()`),
        /// clamped at `0` for negative clock skew, or `nil` when callback execution time was absent or
        /// non-finite.
        public let callbackArrivalDelay: TimeInterval?

        public var wallMs: Double { wallInterval * 1000 }
        public var expectedMs: Double { expectedInterval * 1000 }
        public var mainCPUMs: Double { mainCPU * 1000 }
        public var hitchMs: Double { hitchDuration * 1000 }
        public var callbackArrivalDelayMs: Double? { callbackArrivalDelay.map { $0 * 1000 } }
    }

    /// Deterministic percentile and outlier summary for one send milestone.
    public struct LatencySummary: Equatable, Sendable {
        public let count: Int
        public let p50: TimeInterval
        public let p95: TimeInterval
        public let worst: TimeInterval

        public var p50Ms: Double { p50 * 1000 }
        public var p95Ms: Double { p95 * 1000 }
        public var worstMs: Double { worst * 1000 }

        /// Computes nearest-rank p50, p95, and worst outlier from `samples`, or `nil` when empty.
        public static func from(_ samples: [TimeInterval]) -> LatencySummary? {
            let valid = samples.filter { $0.isFinite && $0 >= 0 }.sorted()
            guard let worst = valid.last else { return nil }
            return LatencySummary(
                count: valid.count,
                p50: nearestRank(0.50, inSorted: valid),
                p95: nearestRank(0.95, inSorted: valid),
                worst: worst
            )
        }

        private static func nearestRank(_ percentile: Double, inSorted sorted: [TimeInterval]) -> TimeInterval {
            let rank = Int(ceil(percentile * Double(sorted.count)))
            let index = min(max(rank - 1, 0), sorted.count - 1)
            return sorted[index]
        }
    }

    /// Concise per-leg pacing snapshot for `ScrollRun` and `FrameMonitor`.
    public struct LegSummary: Equatable, Sendable {
        public let frameCount: Int
        public let observedHz: Double
        public let expectedHz: Double
        public let hitchMsPerSecond: Double
        public let hitchFrameCount: Int
        public let twoIntervalStallCount: Int
        public let busyCPUFrameCount: Int
        public let blockedMainThreadStallCount: Int
        public let worstWallMs: Double
        public let worstMainCPUMs: Double
        public let totalMainCPUMs: Double
        public let activeWallSeconds: Double

        /// Single-line summary logged beside `SCROLLRUN` leg markers.
        public var formattedLine: String {
            guard frameCount > 0 else { return "0 frames (inactive)" }
            return String(
                format: "%.1f Hz (target %.1f), hitch %.1f ms/s, >2-int stalls %d (low-cpu %d), worst wall %.1fms / cpu %.1fms (%d frames)",
                observedHz,
                expectedHz,
                hitchMsPerSecond,
                twoIntervalStallCount,
                blockedMainThreadStallCount,
                worstWallMs,
                worstMainCPUMs,
                frameCount
            )
        }
    }

    /// Fallback expected frame interval (60 Hz) when a display link reports an invalid interval.
    public static let defaultExpectedInterval: TimeInterval = 1.0 / 60.0
    /// Default jitter allowance (2 ms) above the expected interval before counting hitch time.
    public static let defaultHitchTolerance: TimeInterval = 0.002
    /// Default main-thread CPU budget (8 ms) matching `FrameMonitor`'s existing busy-frame cut.
    public static let defaultBusyCPUThreshold: TimeInterval = 0.008
    /// Plausible bounds for `targetTimestamp - timestamp` (4 Hz through 1000 Hz).
    public static let minimumPlausibleExpectedInterval: TimeInterval = 0.001
    public static let maximumPlausibleExpectedInterval: TimeInterval = 0.250

    public let hitchTolerance: TimeInterval
    public let busyCPUThreshold: TimeInterval

    /// Active frames recorded since the last reset.
    public private(set) var frameCount = 0
    /// Idle frames recorded with `active: false` so idle windows never dilute active hitch rates.
    public private(set) var idleFrameCount = 0
    public private(set) var activeWallDuration: TimeInterval = 0
    public private(set) var idleWallDuration: TimeInterval = 0
    public private(set) var totalExpectedDuration: TimeInterval = 0
    public private(set) var totalMainCPU: TimeInterval = 0
    public private(set) var totalHitchDuration: TimeInterval = 0
    public private(set) var hitchFrameCount = 0
    public private(set) var twoIntervalStallCount = 0
    public private(set) var busyCPUFrameCount = 0
    public private(set) var blockedMainThreadStallCount = 0
    public private(set) var worstWallDuration: TimeInterval = 0
    public private(set) var worstMainCPU: TimeInterval = 0
    public private(set) var minExpectedInterval: TimeInterval?
    public private(set) var maxExpectedInterval: TimeInterval?

    private var lastTickTimestamp: TimeInterval?
    private var lastTickThreadCPU: TimeInterval?
    /// Refresh budget (`targetTimestamp - timestamp`) from the previous tick, used to evaluate
    /// the completed gap ending at the next tick so cadence transitions do not mischarge frames.
    private var pendingExpectedInterval: TimeInterval?
    private var lastTickWasVisible = false
    private var lastTickWasActive = false

    private var sendSamples: [SendPhase: [TimeInterval]] = [:]
    private var activeSendStart: TimeInterval?
    /// Generation identifier of the currently active send, when started with one.
    public private(set) var activeSendGeneration: UInt64?
    private var activeSendRecordedPhases: Set<SendPhase> = []

    /// True while a send is in progress (started via `beginSend` and not cancelled or reset).
    public var hasActiveSend: Bool { activeSendStart != nil }

    public init(
        hitchTolerance: TimeInterval = FramePacingStats.defaultHitchTolerance,
        busyCPUThreshold: TimeInterval = FramePacingStats.defaultBusyCPUThreshold
    ) {
        self.hitchTolerance = hitchTolerance.isFinite ? max(0, hitchTolerance) : Self.defaultHitchTolerance
        self.busyCPUThreshold = busyCPUThreshold.isFinite ? max(0, busyCPUThreshold) : Self.defaultBusyCPUThreshold
    }

    /// Guards `targetTimestamp - timestamp` against zero, negative, non-finite, or implausible values.
    public static func sanitizedExpectedInterval(
        _ raw: TimeInterval,
        fallback: TimeInterval = defaultExpectedInterval
    ) -> TimeInterval {
        if isPlausibleExpectedInterval(raw) { return raw }
        if isPlausibleExpectedInterval(fallback) { return fallback }
        return defaultExpectedInterval
    }

    private static func isPlausibleExpectedInterval(_ value: TimeInterval) -> Bool {
        value.isFinite
            && value >= minimumPlausibleExpectedInterval
            && value <= maximumPlausibleExpectedInterval
    }

    /// Guards a pre-computed callback-arrival delay (in seconds) against non-finite values or
    /// negative clock skew, clamping negative values to `0` and returning `nil` when absent or
    /// non-finite.
    public static func sanitizedCallbackArrivalDelay(_ raw: TimeInterval?) -> TimeInterval? {
        guard let raw, raw.isFinite, (raw * 1000).isFinite else { return nil }
        return raw > 0 ? raw : 0
    }

    /// Computes guarded callback-arrival delay (`callbackExecutionMediaTime - linkTimestamp`, in
    /// seconds) clamped at `0` for negative clock skew, or `nil` when either timestamp is absent
    /// or non-finite.
    public static func callbackArrivalDelay(
        linkTimestamp: TimeInterval,
        callbackExecutionMediaTime: TimeInterval?
    ) -> TimeInterval? {
        guard let executionTime = callbackExecutionMediaTime,
              linkTimestamp.isFinite,
              executionTime.isFinite else {
            return nil
        }
        return sanitizedCallbackArrivalDelay(executionTime - linkTimestamp)
    }

    /// Resolves the authoritative window for macOS display-link tracking:
    /// pinned scroll window > current key window > current main window > first visible window.
    public static func authoritativeWindow<WindowID: Equatable & Sendable, ScreenID: Equatable & Sendable>(
        pinnedWindowID: WindowID?,
        candidates: [WindowCandidate<WindowID, ScreenID>]
    ) -> WindowCandidate<WindowID, ScreenID>? {
        if let pinnedWindowID,
           let pinned = candidates.first(where: { $0.windowID == pinnedWindowID }) {
            return pinned
        }
        if let key = candidates.first(where: \.isKey) { return key }
        if let main = candidates.first(where: \.isMain) { return main }
        return candidates.first(where: \.isVisible)
    }

    /// Returns true only when `changedWindowID` is the currently authoritative target window.
    public static func shouldApplyWindowEvent<WindowID: Equatable & Sendable, ScreenID: Equatable & Sendable>(
        for changedWindowID: WindowID,
        pinnedWindowID: WindowID?,
        candidates: [WindowCandidate<WindowID, ScreenID>]
    ) -> Bool {
        authoritativeWindow(pinnedWindowID: pinnedWindowID, candidates: candidates)?.windowID == changedWindowID
    }

    /// Formats one `FRAMELOG` line for a frame classification, keeping the legacy prefix
    /// `FRAMELOG %8.1fms busy frame: main cpu %.1fms (wall %.1fms)` intact through its closing
    /// parenthesis before appending display-link cadence metrics and optional callback-arrival delay.
    public static func frameLogLine(
        sinceStartMs: Double,
        classification: FrameClassification
    ) -> String? {
        let stallTag = classification.isTwoIntervalStall ? ", >2-int stall" : ""
        let arrivalTag = classification.callbackArrivalDelayMs.map {
            String(format: ", arrival +%.1fms", $0)
        } ?? ""
        if classification.isBusyCPU {
            if classification.isWallHitch {
                return String(
                    format: "FRAMELOG %8.1fms busy frame: main cpu %.1fms (wall %.1fms) [expected %.1fms, hitch %.1fms%@%@]",
                    sinceStartMs,
                    classification.mainCPUMs,
                    classification.wallMs,
                    classification.expectedMs,
                    classification.hitchMs,
                    stallTag,
                    arrivalTag
                )
            }
            return String(
                format: "FRAMELOG %8.1fms busy frame: main cpu %.1fms (wall %.1fms) [expected %.1fms%@]",
                sinceStartMs,
                classification.mainCPUMs,
                classification.wallMs,
                classification.expectedMs,
                arrivalTag
            )
        }
        if classification.isWallHitch {
            return String(
                format: "FRAMELOG %8.1fms wall hitch: wall %.1fms (expected %.1fms, hitch %.1fms, main cpu %.1fms, low cpu%@%@)",
                sinceStartMs,
                classification.wallMs,
                classification.expectedMs,
                classification.hitchMs,
                classification.mainCPUMs,
                stallTag,
                arrivalTag
            )
        }
        return nil
    }

    /// Delivered display-link cadence across active movement, or `0` when no active frames were recorded.
    public var observedHz: Double {
        guard frameCount > 0, activeWallDuration > 0 else { return 0 }
        return Double(frameCount) / activeWallDuration
    }

    /// Mean expected display refresh rate across active frames, or `0` when none were recorded.
    public var expectedHz: Double {
        guard frameCount > 0, totalExpectedDuration > 0 else { return 0 }
        return Double(frameCount) / totalExpectedDuration
    }

    /// Excess hitch milliseconds per second of active movement (`ms/s`), or `0` when idle.
    public var hitchMsPerSecond: Double {
        guard activeWallDuration > 0 else { return 0 }
        return (totalHitchDuration * 1000) / activeWallDuration
    }

    public var totalHitchMs: Double { totalHitchDuration * 1000 }
    public var worstWallMs: Double { worstWallDuration * 1000 }
    public var worstMainCPUMs: Double { worstMainCPU * 1000 }
    public var totalMainCPUMs: Double { totalMainCPU * 1000 }

    /// Current per-leg snapshot.
    public var legSummary: LegSummary {
        LegSummary(
            frameCount: frameCount,
            observedHz: observedHz,
            expectedHz: expectedHz,
            hitchMsPerSecond: hitchMsPerSecond,
            hitchFrameCount: hitchFrameCount,
            twoIntervalStallCount: twoIntervalStallCount,
            busyCPUFrameCount: busyCPUFrameCount,
            blockedMainThreadStallCount: blockedMainThreadStallCount,
            worstWallMs: worstWallMs,
            worstMainCPUMs: worstMainCPUMs,
            totalMainCPUMs: totalMainCPUMs,
            activeWallSeconds: activeWallDuration
        )
    }

    /// Clears cached display-link timestamps and pending refresh budget so the next visible tick
    /// establishes a fresh baseline without clearing accumulated leg totals.
    public mutating func reprimeDisplayLink() {
        lastTickTimestamp = nil
        lastTickThreadCPU = nil
        pendingExpectedInterval = nil
        lastTickWasVisible = false
        lastTickWasActive = false
    }

    /// Consumes one `CADisplayLink` tick (`timestamp`, `targetTimestamp`, and cumulative main-thread
    /// CPU in seconds, plus optional `callbackExecutionMediaTime` from `CACurrentMediaTime()`). Each
    /// completed wall gap (`timestamp - previousTimestamp`) is evaluated against the refresh budget
    /// cached on the preceding tick (`previousTarget - previousTimestamp`), avoiding false hitches or
    /// masked drops across 60/120 Hz and ProMotion transitions. Supplying
    /// `callbackExecutionMediaTime` populates `callbackArrivalDelay` as a separate diagnostic without
    /// changing wall cadence, expected intervals, or hitch accounting.
    ///
    /// Continuous visibility (`visible`) is tracked separately from active-leg accumulation (`active`):
    /// - When `visible == false` (covered window), ticks update idle counters only, return `nil`,
    ///   and force a clean re-prime when visibility resumes so occlusion gaps never log as hitches.
    /// - When `visible == true` and `active == false` (stationary edge waits, between rounds, or
    ///   `HERMES_SCROLL_THEN_JUMP` waits), ticks still return their full `FrameClassification` for
    ///   continuous `FRAMELOG` and signpost diagnostics while leaving active leg totals unchanged.
    /// - When `active` transitions from `false` to `true` on an already-visible timeline, the
    ///   boundary interval still classifies for diagnostics without leaking a pre-movement gap into
    ///   the leg totals, and subsequent active ticks accumulate onto the same leg.
    @discardableResult
    public mutating func recordDisplayLinkTick(
        timestamp: TimeInterval,
        targetTimestamp: TimeInterval,
        threadCPU: TimeInterval,
        callbackExecutionMediaTime: TimeInterval? = nil,
        fallbackExpectedInterval: TimeInterval = FramePacingStats.defaultExpectedInterval,
        active: Bool = true,
        visible: Bool = true
    ) -> FrameClassification? {
        guard timestamp.isFinite else { return nil }
        let cpuNow = threadCPU.isFinite ? max(0, threadCPU) : 0
        let nextExpected = Self.sanitizedExpectedInterval(
            targetTimestamp - timestamp,
            fallback: fallbackExpectedInterval
        )

        guard visible else {
            if let prevTimestamp = lastTickTimestamp {
                let idleWall = timestamp - prevTimestamp
                if idleWall.isFinite, idleWall > 0 {
                    idleFrameCount += 1
                    idleWallDuration += idleWall
                }
            }
            lastTickTimestamp = timestamp
            lastTickThreadCPU = cpuNow
            pendingExpectedInterval = nextExpected
            lastTickWasVisible = false
            lastTickWasActive = false
            return nil
        }

        guard lastTickWasVisible,
              let prevTimestamp = lastTickTimestamp,
              let expectedForCompletedGap = pendingExpectedInterval else {
            lastTickTimestamp = timestamp
            lastTickThreadCPU = cpuNow
            pendingExpectedInterval = nextExpected
            lastTickWasVisible = true
            lastTickWasActive = active
            return nil
        }

        let wallInterval = timestamp - prevTimestamp
        let cpuDelta = max(0, cpuNow - (lastTickThreadCPU ?? cpuNow))
        let arrivalDelay = Self.callbackArrivalDelay(
            linkTimestamp: timestamp,
            callbackExecutionMediaTime: callbackExecutionMediaTime
        )
        let shouldAccumulateIntoLeg = active && lastTickWasActive

        lastTickTimestamp = timestamp
        lastTickThreadCPU = cpuNow
        pendingExpectedInterval = nextExpected
        lastTickWasVisible = true
        lastTickWasActive = active

        return recordFrame(
            wallInterval: wallInterval,
            expectedInterval: expectedForCompletedGap,
            mainCPU: cpuDelta,
            callbackArrivalDelay: arrivalDelay,
            fallbackExpectedInterval: fallbackExpectedInterval,
            active: shouldAccumulateIntoLeg
        )
    }

    /// Records one pre-measured display-link interval. Returns `nil` when `wallInterval` is not
    /// finite and positive.
    @discardableResult
    public mutating func recordFrame(
        wallInterval: TimeInterval,
        expectedInterval: TimeInterval,
        mainCPU: TimeInterval,
        callbackArrivalDelay: TimeInterval? = nil,
        fallbackExpectedInterval: TimeInterval = FramePacingStats.defaultExpectedInterval,
        active: Bool = true
    ) -> FrameClassification? {
        guard wallInterval.isFinite, wallInterval > 0 else { return nil }
        let expected = Self.sanitizedExpectedInterval(expectedInterval, fallback: fallbackExpectedInterval)
        let cpu = mainCPU.isFinite ? max(0, mainCPU) : 0
        let sanitizedArrivalDelay = Self.sanitizedCallbackArrivalDelay(callbackArrivalDelay)
        let hitchDuration = max(0, wallInterval - (expected + hitchTolerance))
        let isWallHitch = hitchDuration > 0
        let isTwoIntervalStall = wallInterval > expected * 2
        let isBusyCPU = cpu > busyCPUThreshold
        let isBlockedMainThreadStall = isWallHitch && !isBusyCPU

        if active {
            frameCount += 1
            activeWallDuration += wallInterval
            totalExpectedDuration += expected
            totalMainCPU += cpu
            totalHitchDuration += hitchDuration
            if isWallHitch { hitchFrameCount += 1 }
            if isTwoIntervalStall { twoIntervalStallCount += 1 }
            if isBusyCPU { busyCPUFrameCount += 1 }
            if isBlockedMainThreadStall { blockedMainThreadStallCount += 1 }
            if wallInterval > worstWallDuration { worstWallDuration = wallInterval }
            if cpu > worstMainCPU { worstMainCPU = cpu }
            minExpectedInterval = minExpectedInterval.map { min($0, expected) } ?? expected
            maxExpectedInterval = maxExpectedInterval.map { max($0, expected) } ?? expected
        } else {
            idleFrameCount += 1
            idleWallDuration += wallInterval
        }

        return FrameClassification(
            wallInterval: wallInterval,
            expectedInterval: expected,
            mainCPU: cpu,
            hitchDuration: hitchDuration,
            isWallHitch: isWallHitch,
            isTwoIntervalStall: isTwoIntervalStall,
            isBusyCPU: isBusyCPU,
            isBlockedMainThreadStall: isBlockedMainThreadStall,
            callbackArrivalDelay: sanitizedArrivalDelay
        )
    }

    /// Starts timing a new send at `timestamp` (`send.input`), replacing any prior active send.
    public mutating func beginSend(at timestamp: TimeInterval, generation: UInt64? = nil) {
        guard timestamp.isFinite else { return }
        activeSendStart = timestamp
        activeSendGeneration = generation
        activeSendRecordedPhases = [.input]
    }

    /// Cancels the in-progress send when its generation matches `generation`, clearing active send
    /// tracking without recording any milestone or clearing accumulated frame pacing or latency
    /// samples. Stale or unmatched generations are ignored and return `false`.
    @discardableResult
    public mutating func cancelSend(generation: UInt64) -> Bool {
        guard activeSendStart != nil, activeSendGeneration == generation else { return false }
        activeSendStart = nil
        activeSendGeneration = nil
        activeSendRecordedPhases.removeAll()
        return true
    }

    /// Records the first arrival of `phase` for the active send and returns its elapsed time since
    /// `send.input`. Calling with `.input` starts a new send and returns `0`. Subsequent arrivals
    /// of the same phase within one send return `nil` so streaming redraws do not duplicate samples.
    /// When `generation` is provided for a non-`.input` phase, it must match `activeSendGeneration`.
    @discardableResult
    public mutating func recordSendPhase(
        _ phase: SendPhase,
        at timestamp: TimeInterval,
        generation: UInt64? = nil
    ) -> TimeInterval? {
        guard timestamp.isFinite else { return nil }
        if phase == .input {
            beginSend(at: timestamp, generation: generation)
            return 0
        }
        guard let start = activeSendStart,
              timestamp >= start,
              generation == nil || activeSendGeneration == generation,
              !activeSendRecordedPhases.contains(phase) else { return nil }
        let elapsed = timestamp - start
        activeSendRecordedPhases.insert(phase)
        sendSamples[phase, default: []].append(elapsed)
        return elapsed
    }

    /// Appends a pre-measured latency sample directly for `phase` (ignoring `.input` and invalid
    /// values).
    public mutating func recordLatency(_ duration: TimeInterval, for phase: SendPhase) {
        guard phase != .input, duration.isFinite, duration >= 0 else { return }
        sendSamples[phase, default: []].append(duration)
    }

    /// Raw recorded latency samples for `phase`, in insertion order.
    public func latencySamples(for phase: SendPhase) -> [TimeInterval] {
        sendSamples[phase] ?? []
    }

    /// Deterministic p50, p95, and worst-outlier summary for `phase`, or `nil` when none exist.
    public func latencySummary(for phase: SendPhase) -> LatencySummary? {
        LatencySummary.from(sendSamples[phase] ?? [])
    }

    /// All non-empty milestone summaries in canonical `SendPhase` order.
    public func allLatencySummaries() -> [(phase: SendPhase, summary: LatencySummary)] {
        SendPhase.allCases.compactMap { phase in
            latencySummary(for: phase).map { (phase, $0) }
        }
    }

    /// Resets frame pacing counters for a new scroll leg or window without clearing send latencies.
    /// Pass `preserveTimeline: true` to keep continuous diagnostic classification unbroken across
    /// leg boundaries while still requiring a clean active boundary for the new leg's totals.
    public mutating func resetFrameWindow(preserveTimeline: Bool = false) {
        frameCount = 0
        idleFrameCount = 0
        activeWallDuration = 0
        idleWallDuration = 0
        totalExpectedDuration = 0
        totalMainCPU = 0
        totalHitchDuration = 0
        hitchFrameCount = 0
        twoIntervalStallCount = 0
        busyCPUFrameCount = 0
        blockedMainThreadStallCount = 0
        worstWallDuration = 0
        worstMainCPU = 0
        minExpectedInterval = nil
        maxExpectedInterval = nil
        if preserveTimeline {
            lastTickWasActive = false
        } else {
            reprimeDisplayLink()
        }
    }

    /// Clears recorded send latencies and any in-progress send start timestamp.
    public mutating func resetLatencies() {
        sendSamples.removeAll()
        activeSendStart = nil
        activeSendGeneration = nil
        activeSendRecordedPhases.removeAll()
    }

    /// Resets both frame pacing counters and send latency samples.
    public mutating func reset() {
        resetFrameWindow()
        resetLatencies()
    }
}
#endif
