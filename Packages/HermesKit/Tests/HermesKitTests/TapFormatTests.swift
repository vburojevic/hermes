import AVFoundation
import os
import Testing
@testable import HermesKit

/// The microphone tap's format (`docs/voice.md` §7): never one `AVAudioEngine` refuses.
struct TapFormatTests {
    @Test(arguments: [false, true])
    func agreeingFormatsKeepTheNodesOwn(voiceProcessing: Bool) {
        #expect(TapFormat.decide(output: (48_000, 1), hardware: (48_000, 1), voiceProcessing: voiceProcessing) == .output)
        #expect(TapFormat.decide(output: (44_100, 2), hardware: (44_100, 2), voiceProcessing: voiceProcessing) == .output)
    }

    @Test func voiceProcessingCountsMoreMicrophonesThanItHandsOn() {
        // The hardware side counts every microphone; the node hands on the processed channel.
        #expect(TapFormat.decide(output: (48_000, 1), hardware: (48_000, 3), voiceProcessing: true) == .output)
    }

    @Test func aMismatchedRateFollowsTheHardwareWithoutVoiceProcessing() {
        // AirPods connected: the node still reports the old tap's rate.
        #expect(TapFormat.decide(output: (48_000, 2), hardware: (24_000, 1), voiceProcessing: false)
                == .hardware(sampleRate: 24_000, channels: 1))
        #expect(TapFormat.decide(output: (16_000, 1), hardware: (48_000, 1), voiceProcessing: false)
                == .hardware(sampleRate: 48_000, channels: 1))
    }

    @Test func aMismatchedRateKeepsTheProcessedChannelsWithVoiceProcessing() {
        #expect(TapFormat.decide(output: (48_000, 1), hardware: (24_000, 3), voiceProcessing: true)
                == .hardware(sampleRate: 24_000, channels: 1))
    }

    @Test(arguments: [false, true])
    func zeroChannelsIsNoInput(voiceProcessing: Bool) {
        #expect(TapFormat.decide(output: (48_000, 0), hardware: (48_000, 1), voiceProcessing: voiceProcessing) == .noInput)
        #expect(TapFormat.decide(output: (48_000, 1), hardware: (48_000, 0), voiceProcessing: voiceProcessing) == .noInput)
        #expect(TapFormat.decide(output: (48_000, 0), hardware: (24_000, 1), voiceProcessing: voiceProcessing) == .noInput)
    }

    @Test(arguments: [false, true])
    func zeroSampleRateIsNoInput(voiceProcessing: Bool) {
        #expect(TapFormat.decide(output: (0, 1), hardware: (48_000, 1), voiceProcessing: voiceProcessing) == .noInput)
        #expect(TapFormat.decide(output: (48_000, 1), hardware: (0, 1), voiceProcessing: voiceProcessing) == .noInput)
        #expect(TapFormat.decide(output: (0, 0), hardware: (0, 0), voiceProcessing: voiceProcessing) == .noInput)
    }
}

/// An input that says what a test scripts, instead of the Mac's microphone. It never touches the
/// engine's input node, so no test asks for the microphone.
final class ScriptedInput: AudioInputUnit, @unchecked Sendable {
    static let ready = AudioInputFormats(output: (48_000, 1), hardware: (48_000, 1))
    static let missing = AudioInputFormats(output: (0, 0), hardware: (48_000, 1))

    private let lock = NSLock()
    private var script: [AudioInputFormats]
    private var stuckEngine: AVAudioEngine?
    private var deliver: AVAudioNodeTapBlock?
    private var _voiceProcessing: [Bool] = []
    private var _waits: [Duration] = []
    private var _onWait: (@Sendable () async throws -> Void)?
    private var _onStart: (@Sendable () throws -> Void)?

    /// Each read answers the next of `formats`; the last one stays. With none, the first engine
    /// reads 0 Hz for good, as a stale input node does, and any later one is ready.
    init(_ formats: [AudioInputFormats]) {
        script = formats
    }

    /// Answers `formats` from now on.
    func report(_ formats: [AudioInputFormats]) { lock.withLock { script = formats } }

    var isTapped: Bool { lock.withLock { deliver != nil } }
    /// Each time voice processing was turned on or off.
    var voiceProcessing: [Bool] { lock.withLock { _voiceProcessing } }
    /// What the retries waited, without waiting.
    var waits: [Duration] { lock.withLock { _waits } }
    /// Runs during every wait.
    var onWait: (@Sendable () async throws -> Void)? {
        get { lock.withLock { _onWait } }
        set { lock.withLock { _onWait = newValue } }
    }

    /// Runs the next time the engine starts, and only then: a throw is a start that failed.
    func onNextStart(_ hook: @escaping @Sendable () throws -> Void) { lock.withLock { _onStart = hook } }

    var retry: InputRetry {
        InputRetry(sleep: { [self] duration in
            let hook = lock.withLock { _waits.append(duration); return _onWait }
            try await hook?()
        })
    }

    /// The microphone hears a moment of silence.
    func hear() throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16))
        lock.withLock { deliver }?(buffer, AVAudioTime(hostTime: 1))
    }

    func formats(of engine: AVAudioEngine) -> AudioInputFormats {
        lock.withLock {
            guard !script.isEmpty else {
                if stuckEngine == nil { stuckEngine = engine }
                return engine === stuckEngine ? Self.missing : Self.ready
            }
            return script.count > 1 ? script.removeFirst() : script[0]
        }
    }

    func installTap(_ format: TapFormat, formats: AudioInputFormats, on engine: AVAudioEngine, deliver: @escaping AVAudioNodeTapBlock) throws {
        lock.withLock { self.deliver = deliver }
    }

    func removeTap(from engine: AVAudioEngine) { lock.withLock { deliver = nil } }
    func setVoiceProcessing(_ enabled: Bool, on engine: AVAudioEngine) throws { lock.withLock { _voiceProcessing.append(enabled) } }
    func start(_ engine: AVAudioEngine) throws {
        let hook = lock.withLock { defer { _onStart = nil }; return _onStart }
        try hook?()
    }

    func deviceName() -> String? { "AirPods Pro" }
}

/// Waiting for a microphone that isn't ready (`docs/voice.md` §7).
struct InputRetryTests {
    private static let missing = InputDiagnostics(output: (0, 0), hardware: (48_000, 1), voiceProcessing: true)
    private static let lost = InputDiagnostics(device: "AirPods Pro", output: (0, 0), hardware: (48_000, 1), voiceProcessing: true)

    private func graph(_ input: ScriptedInput) throws -> AudioGraph {
        let graph = AudioGraph(input: input, retry: input.retry)
        try graph.prepare(voiceProcessing: true, usesInput: true)
        return graph
    }

    /// Waits until `condition` holds: briefly, unless the Mac is busy.
    private func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<4_000 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
        return condition()
    }

    // MARK: The decision

    @Test func onlyAMicrophoneThatIsntReadyIsWaitedFor() {
        let retry = InputRetry(waits: [.milliseconds(1), .milliseconds(2)], resets: [])
        #expect(retry.next(after: AudioGraphError.inputUnavailable(Self.missing), failures: 1) == .retry(after: .milliseconds(1), resetsInput: false))
        #expect(retry.next(after: AudioGraphError.inputChanging, failures: 2) == .retry(after: .milliseconds(2), resetsInput: false))
        #expect(retry.next(after: AudioGraphError.noInput, failures: 1) == .giveUp)
        #expect(retry.next(after: AudioGraphError.playerGone, failures: 1) == .giveUp)
        #expect(retry.next(after: CancellationError(), failures: 1) == .giveUp)
        #expect(retry.next(after: NSError(domain: "com.apple.coreaudio.avfaudio", code: -10868), failures: 1) == .giveUp)
    }

    @Test func theWaitGrowsAndEnds() {
        let retry = InputRetry.standard
        #expect(retry.waits == retry.waits.sorted())
        #expect(retry.waits.reduce(.zero, +) < .seconds(5))
        #expect(retry.next(after: AudioGraphError.inputChanging, failures: retry.waits.count + 1) == .giveUp)
        #expect(InputRetry(waits: []).next(after: AudioGraphError.inputChanging, failures: 1) == .giveUp)
    }

    @Test func theLastTryNeverSetsTheInputUpAfresh() {
        let retry = InputRetry(waits: [.zero, .zero], resets: [1, 2])
        #expect(retry.next(after: AudioGraphError.inputChanging, failures: 1) == .retry(after: .zero, resetsInput: true))
        #expect(retry.next(after: AudioGraphError.inputChanging, failures: 2) == .retry(after: .zero, resetsInput: false))
    }

    // MARK: Starting

    @Test func listeningStartsOnceTheMicrophoneIsReady() async throws {
        let input = ScriptedInput([ScriptedInput.missing, ScriptedInput.missing, ScriptedInput.ready])
        let graph = try graph(input)
        let heard = OSAllocatedUnfairLock(initialState: 0)
        let hold = MicrophoneHold(on: graph)
        try await hold.start(onLost: { _ in }, consumer: { _, _ in heard.withLock { $0 += 1 } })
        #expect(input.waits == Array(InputRetry.standard.waits.prefix(2)))
        try input.hear()
        #expect(heard.withLock { $0 } == 1)
        hold.stop()
        #expect(!input.isTapped)
    }

    /// The input node of an engine can go on reading 0 Hz after the device is back.
    @Test func aStaleInputNodeIsSetUpAfresh() async throws {
        let input = ScriptedInput([])
        let graph = try graph(input)
        try await MicrophoneHold(on: graph).start(onLost: { _ in }, consumer: { _, _ in })
        #expect(input.isTapped)
        #expect(input.waits.count == 2)
        #expect(input.voiceProcessing == [true, true], "the new engine gets voice processing too")
    }

    @Test func stoppingWhileItWaitsLeavesNothingBehind() async throws {
        let input = ScriptedInput([ScriptedInput.missing])
        let graph = try graph(input)
        let hold = MicrophoneHold(on: graph)
        input.onWait = {
            hold.stop()
            input.report([ScriptedInput.ready])
        }
        await #expect(throws: CancellationError.self) {
            try await hold.start(onLost: { _ in Issue.record("nothing was lost") }, consumer: { _, _ in })
        }
        #expect(input.waits.count == 1)
        #expect(!input.isTapped)
        #expect(!graph.isMissingInput)
    }

    @Test func cancelingTheTaskEndsTheWait() async throws {
        let input = ScriptedInput([ScriptedInput.missing])
        let graph = try graph(input)
        let (waiting, isWaiting) = AsyncStream.makeStream(of: Void.self)
        input.onWait = {
            isWaiting.yield()
            try await Task.sleep(for: .seconds(60))
        }
        let start = Task { try await MicrophoneHold(on: graph).start(onLost: { _ in }, consumer: { _, _ in }) }
        for await _ in waiting { break }
        start.cancel()
        await #expect(throws: CancellationError.self) { try await start.value }
        #expect(!input.isTapped)
        #expect(!graph.isMissingInput)
    }

    @Test func aHoldStoppedBeforeItStartsNeverListens() async throws {
        let input = ScriptedInput([ScriptedInput.ready])
        let hold = MicrophoneHold(on: try graph(input))
        hold.stop()
        await #expect(throws: CancellationError.self) { try await hold.start(onLost: { _ in }, consumer: { _, _ in }) }
        #expect(!input.isTapped)
    }

    @Test func releasingTheAudioEndsTheWait() async throws {
        let input = ScriptedInput([ScriptedInput.missing])
        let graph = try graph(input)
        input.onWait = {
            graph.stop()
            input.report([ScriptedInput.ready])
        }
        await #expect(throws: CancellationError.self) {
            try await MicrophoneHold(on: graph).start(onLost: { _ in }, consumer: { _, _ in })
        }
        #expect(input.waits.count == 1)
        #expect(!input.isTapped)
    }

    @Test func aMicrophoneThatStaysAwaySaysWhatItReported() async throws {
        let input = ScriptedInput([ScriptedInput.missing])
        let graph = try graph(input)
        await #expect(throws: AudioGraphError.inputUnavailable(Self.lost)) {
            try await MicrophoneHold(on: graph).start(onLost: { _ in }, consumer: { _, _ in })
        }
        #expect(input.waits == InputRetry.standard.waits)
        #expect(!input.isTapped)
        #expect(!graph.isMissingInput)
    }

    @Test func aRoleThatDoesntRecordFailsAtOnce() async throws {
        let input = ScriptedInput([ScriptedInput.ready])
        let graph = AudioGraph(input: input, retry: input.retry)
        await #expect(throws: AudioGraphError.noInput) {
            try await MicrophoneHold(on: graph).start(onLost: { _ in }, consumer: { _, _ in })
        }
        #expect(input.waits.isEmpty)
    }

    // MARK: A configuration change while listening

    @Test func listeningCarriesOnWhenTheMicrophoneComesBack() async throws {
        let input = ScriptedInput([ScriptedInput.ready])
        let graph = try graph(input)
        let platform = FakeAudioPlatform()
        let coordinator = AudioCoordinator(platform: platform, graph: graph)
        let lease = try await coordinator.acquire(.talk, owner: "talk")
        let heard = OSAllocatedUnfairLock(initialState: 0)
        let hold = MicrophoneHold(on: graph)
        try await hold.start(onLost: { _ in Issue.record("the microphone came back") }, consumer: { _, _ in heard.withLock { $0 += 1 } })

        input.report([ScriptedInput.missing, ScriptedInput.missing, ScriptedInput.ready])
        platform.send(.engineConfigurationChanged)
        #expect(await eventually { !input.waits.isEmpty && input.isTapped })
        try input.hear()
        #expect(heard.withLock { $0 } == 1)
        #expect(!lease.isFinished)
        hold.stop()
        await coordinator.release(lease)
    }

    @Test func aMicrophoneThatDoesntComeBackIsReportedOnce() async throws {
        let input = ScriptedInput([ScriptedInput.ready])
        let graph = try graph(input)
        let platform = FakeAudioPlatform()
        let coordinator = AudioCoordinator(platform: platform, graph: graph)
        let lease = try await coordinator.acquire(.talk, owner: "talk")
        let errors = OSAllocatedUnfairLock(initialState: [AudioGraphError?]())
        try await MicrophoneHold(on: graph).start(
            onLost: { error in errors.withLock { $0.append(error as? AudioGraphError) } }, consumer: { _, _ in })

        input.report([ScriptedInput.missing])
        platform.send(.engineConfigurationChanged)
        #expect(await eventually { !errors.withLock(\.isEmpty) })
        #expect(errors.withLock { $0 } == [.inputUnavailable(Self.lost)])
        #expect(input.waits == InputRetry.standard.waits)
        #expect(!graph.isMissingInput, "who was told no longer listens")
        await coordinator.release(lease)
    }

    @Test func anEngineThatDoesntStartAgainAfterAChangeIsTriedAgain() async throws {
        let input = ScriptedInput([ScriptedInput.ready])
        let graph = try graph(input)
        let platform = FakeAudioPlatform()
        let coordinator = AudioCoordinator(platform: platform, graph: graph)
        let lease = try await coordinator.acquire(.talk, owner: "talk")
        let heard = OSAllocatedUnfairLock(initialState: 0)
        let failed = OSAllocatedUnfairLock(initialState: false)
        let hold = MicrophoneHold(on: graph)
        try await hold.start(onLost: { _ in Issue.record("the engine started again") }, consumer: { _, _ in heard.withLock { $0 += 1 } })

        input.onNextStart {
            failed.withLock { $0 = true }
            throw NSError(domain: NSOSStatusErrorDomain, code: -10875)
        }
        platform.send(.engineConfigurationChanged)
        #expect(await eventually { failed.withLock { $0 } && input.isTapped && !graph.isMissingInput })
        try input.hear()
        #expect(heard.withLock { $0 } == 1)
        hold.stop()
        await coordinator.release(lease)
    }

    @Test func anEngineThatNeverStartsAgainIsReported() async throws {
        let input = ScriptedInput([ScriptedInput.ready])
        let graph = try graph(input)
        let platform = FakeAudioPlatform()
        let coordinator = AudioCoordinator(platform: platform, graph: graph)
        let lease = try await coordinator.acquire(.talk, owner: "talk")
        let codes = OSAllocatedUnfairLock(initialState: [Int]())
        try await MicrophoneHold(on: graph).start(
            onLost: { error in codes.withLock { $0.append((error as NSError).code) } }, consumer: { _, _ in })

        // The start after the change fails, and so does the one the wait makes.
        input.onNextStart {
            input.onNextStart { throw NSError(domain: NSOSStatusErrorDomain, code: -10868) }
            throw NSError(domain: NSOSStatusErrorDomain, code: -10875)
        }
        platform.send(.engineConfigurationChanged)
        #expect(await eventually { !codes.withLock(\.isEmpty) })
        #expect(codes.withLock { $0 } == [-10868])
        await coordinator.release(lease)
    }

    @Test func aMicrophoneLostAgainAsItComesBackIsWaitedForAgain() async throws {
        let input = ScriptedInput([ScriptedInput.ready])
        let graph = try graph(input)
        let platform = FakeAudioPlatform()
        let coordinator = AudioCoordinator(platform: platform, graph: graph)
        let lease = try await coordinator.acquire(.talk, owner: "talk")
        let heard = OSAllocatedUnfairLock(initialState: 0)
        let hold = MicrophoneHold(on: graph)
        try await hold.start(onLost: { _ in Issue.record("the microphone came back") }, consumer: { _, _ in heard.withLock { $0 += 1 } })

        // The second change arrives while the first wait is still starting the engine, so the
        // coordinator loses the microphone again before it hears that the wait ended.
        input.onWait = {
            input.onWait = nil
            input.onNextStart {
                input.report([ScriptedInput.missing, ScriptedInput.missing, ScriptedInput.ready])
                platform.send(.engineConfigurationChanged)
                Thread.sleep(forTimeInterval: 0.05)
            }
        }
        input.report([ScriptedInput.missing, ScriptedInput.missing, ScriptedInput.ready])
        platform.send(.engineConfigurationChanged)
        #expect(await eventually { input.waits.count > 1 && input.isTapped })
        try input.hear()
        #expect(heard.withLock { $0 } == 1)
        hold.stop()
        await coordinator.release(lease)
    }

    @Test func stoppingWhileItComesBackEndsTheWait() async throws {
        let input = ScriptedInput([ScriptedInput.ready])
        let graph = try graph(input)
        let hold = MicrophoneHold(on: graph)
        try await hold.start(onLost: { _ in Issue.record("nobody listens any more") }, consumer: { _, _ in })
        input.report([ScriptedInput.missing])
        graph.restartAfterConfigurationChange()
        #expect(graph.isMissingInput)
        input.onWait = {
            hold.stop()
            input.report([ScriptedInput.ready])
        }
        #expect(try await graph.recoverInput() == false)
        #expect(input.waits.count == 1)
        #expect(!input.isTapped)
    }
}
