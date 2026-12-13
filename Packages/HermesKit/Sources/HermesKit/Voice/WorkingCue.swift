import Foundation

/// When Talk plays its quiet working sound (`docs/voice.md` §4.2): a soft pulse every few seconds
/// while Hermes thinks or runs tools, and a lighter tick when a new step starts. A reply that
/// comes quickly stays silent, and the sound gives way at once to anyone speaking.
///
/// Pure: the call feeds it what's happening (`Moment`) and the time, and plays what it returns.
public struct WorkingCue: Sendable {
    public struct Tuning: Sendable {
        /// Quiet this long after the work starts (or after anyone last spoke), so quick replies
        /// never hear it.
        public var grace: TimeInterval = 2
        /// A pulse this often while the work goes on.
        public var period: TimeInterval = 2.8
        /// A tick no sooner than this after the last sound.
        public var tickGap: TimeInterval = 0.8

        public init() {}
    }

    /// What's happening in the call now.
    public struct Moment: Sendable, Equatable {
        /// The setting is on and the call's sounds are on.
        public var isEnabled: Bool
        /// Hermes is thinking or running tools for the person, and nothing waits on them.
        public var isWorking: Bool
        public var isBotSpeaking: Bool
        public var isPersonSpeaking: Bool
        public var isMuted: Bool
        /// The step running now (a tool call's id), if any.
        public var step: String?

        public init(isEnabled: Bool, isWorking: Bool, isBotSpeaking: Bool = false, isPersonSpeaking: Bool = false, isMuted: Bool = false, step: String? = nil) {
            self.isEnabled = isEnabled
            self.isWorking = isWorking
            self.isBotSpeaking = isBotSpeaking
            self.isPersonSpeaking = isPersonSpeaking
            self.isMuted = isMuted
            self.step = step
        }
    }

    public enum Sound: Sendable, Equatable {
        /// The low, soft pulse while the work goes on.
        case pulse
        /// A lighter tick when a new step starts.
        case tick
    }

    public var tuning: Tuning
    /// Since when the work has gone on with nobody speaking; nil while quiet.
    public private(set) var quietSince: TimeInterval?
    private var lastSound: TimeInterval?
    private var lastStep: String?

    public init(tuning: Tuning = Tuning()) {
        self.tuning = tuning
    }

    /// Whether the cue can sound at all now: the loop that drives it runs only while it can.
    public static func isActive(_ moment: Moment) -> Bool {
        moment.isEnabled && moment.isWorking
    }

    /// The sound to play at `time`, if any. Call it on every change and a few times a second
    /// while the work goes on.
    public mutating func update(_ moment: Moment, at time: TimeInterval) -> Sound? {
        guard Self.isActive(moment) else {
            reset()
            return nil
        }
        // Anyone speaking, or a muted microphone, silences it; the grace starts again after.
        if moment.isBotSpeaking || moment.isPersonSpeaking || moment.isMuted {
            quietSince = nil
            lastSound = nil
            lastStep = moment.step
            return nil
        }
        guard let since = quietSince else {
            quietSince = time
            lastStep = moment.step
            return nil
        }
        guard time - since >= tuning.grace else {
            lastStep = moment.step
            return nil
        }
        if let step = moment.step, step != lastStep {
            lastStep = step
            if let last = lastSound, time - last < tuning.tickGap { return nil }
            lastSound = time
            return .tick
        }
        lastStep = moment.step
        if let last = lastSound, time - last < tuning.period { return nil }
        lastSound = time
        return .pulse
    }

    /// The work stopped: the next work waits out the grace again.
    public mutating func reset() {
        quietSince = nil
        lastSound = nil
        lastStep = nil
    }
}
