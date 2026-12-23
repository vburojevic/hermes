import Foundation

/// The format the microphone's tap goes on in (`docs/voice.md` §7).
///
/// `AVAudioEngine` raises an Objective-C exception, which Swift can't catch, when a tap's format
/// has no sample rate or channels, or when its rate differs from the input hardware's. A tap's
/// format is applied to the input node's output, so after AirPods connect or a call starts the
/// node can still report the old tap's rate while the hardware runs at the new one. The input node
/// does no conversion (its output must match the hardware), so the tap then goes on at the
/// hardware's rate.
public enum TapFormat: Equatable, Sendable {
    /// The node's own output format, unchanged.
    case output
    /// A format at the hardware's rate with this many channels.
    case hardware(sampleRate: Double, channels: UInt32)
    /// There's no input to tap (no microphone, no permission).
    case noInput

    /// - Parameters:
    ///   - output: the input node's output format (what a tap is given by default).
    ///   - hardware: the input hardware's format (the input node's input format).
    ///   - voiceProcessing: whether voice processing is on, so the node hands on its processed
    ///     channels rather than every microphone the hardware counts.
    public static func decide(
        output: (sampleRate: Double, channels: UInt32),
        hardware: (sampleRate: Double, channels: UInt32),
        voiceProcessing: Bool
    ) -> TapFormat {
        guard hardware.sampleRate > 0, hardware.channels > 0,
              output.sampleRate > 0, output.channels > 0 else { return .noInput }
        guard output.sampleRate != hardware.sampleRate else { return .output }
        // With voice processing on, the hardware side counts every microphone while the node hands
        // on the processed channels, and Apple documents no other count: keep the node's.
        return .hardware(sampleRate: hardware.sampleRate, channels: voiceProcessing ? output.channels : hardware.channels)
    }
}

/// What the microphone reported when it couldn't be used (`docs/voice.md` §7).
public struct InputDiagnostics: Sendable, Equatable {
    /// The input device's name ("AirPods Pro"), if the system gave one.
    public var device: String?
    /// The input node's output format: what a tap would be given.
    public var outputSampleRate: Double
    public var outputChannels: UInt32
    /// The input hardware's own format.
    public var hardwareSampleRate: Double
    public var hardwareChannels: UInt32
    public var voiceProcessing: Bool

    public init(
        device: String? = nil,
        output: (sampleRate: Double, channels: UInt32),
        hardware: (sampleRate: Double, channels: UInt32),
        voiceProcessing: Bool
    ) {
        self.device = device
        outputSampleRate = output.sampleRate
        outputChannels = output.channels
        hardwareSampleRate = hardware.sampleRate
        hardwareChannels = hardware.channels
        self.voiceProcessing = voiceProcessing
    }

    /// For logs and Copy Details. The device's name is left out: it can carry a person's name.
    public var technical: String {
        "output \(Int(outputSampleRate)) Hz \(outputChannels) ch, hardware \(Int(hardwareSampleRate)) Hz \(hardwareChannels) ch, "
            + "voice processing \(voiceProcessing ? "on" : "off")"
    }

    /// One sentence for the person: which microphone, and what it says about itself.
    public var sentence: String {
        let output = Self.format(outputSampleRate, outputChannels)
        let hardware = Self.format(hardwareSampleRate, hardwareChannels)
        if let device, !device.isEmpty {
            return String(localized: "“\(device)” reports \(output) (hardware: \(hardware)).")
        }
        return String(localized: "It reports \(output) (hardware: \(hardware)).")
    }

    private static func format(_ sampleRate: Double, _ channels: UInt32) -> String {
        let rate = String(Int(sampleRate))
        return channels == 1
            ? String(localized: "\(rate) Hz, 1 channel")
            : String(localized: "\(rate) Hz, \(String(channels)) channels")
    }
}

/// How long the app waits for a microphone that reports 0 Hz or no channels, or is between two
/// devices (`docs/voice.md` §7). It often comes back within a second or two, so listening tries
/// again a few times, and twice sets the input up afresh, before it says there's no microphone.
struct InputRetry: Sendable {
    enum Step: Equatable, Sendable {
        case retry(after: Duration, resetsInput: Bool)
        case giveUp
    }

    /// The wait before each new try.
    var waits: [Duration]
    /// The tries (1 is the first retry) that set the input up afresh first. Never the last one: a
    /// reset is followed by a configuration change of its own, which would undo it.
    var resets: Set<Int>
    var sleep: @Sendable (Duration) async throws -> Void

    static let standard = InputRetry()

    init(
        waits: [Duration] = [.milliseconds(100), .milliseconds(250), .milliseconds(500), .seconds(1), .milliseconds(1500)],
        resets: Set<Int> = [2, 4],
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.waits = waits
        self.resets = resets
        self.sleep = sleep
    }

    /// What to do after `failures` tries failed, the last one with `error`. Only an input that isn't
    /// ready is worth waiting for: a role that doesn't record, or an error from the system, is
    /// reported at once.
    func next(after error: any Error, failures: Int) -> Step {
        guard let error = error as? AudioGraphError, error.mayPass, failures >= 1, failures <= waits.count else { return .giveUp }
        return .retry(after: waits[failures - 1], resetsInput: resets.contains(failures) && failures < waits.count)
    }

    /// Runs `attempt` until it works, `next` gives up or the task is canceled.
    func run<Value: Sendable>(_ attempt: @Sendable (_ resetsInput: Bool) throws -> Value) async throws -> Value {
        var failures = 0
        var resetsInput = false
        while true {
            try Task.checkCancellation()
            do {
                return try attempt(resetsInput)
            } catch {
                failures += 1
                guard case .retry(let wait, let resets) = next(after: error, failures: failures) else { throw error }
                resetsInput = resets
                try await sleep(wait)
            }
        }
    }
}
