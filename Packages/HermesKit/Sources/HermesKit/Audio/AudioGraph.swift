@preconcurrency import AVFAudio
import Foundation
import os

/// The app's one `AVAudioEngine` (`docs/voice.md` §4.2, §7), owned by the coordinator.
///
/// - The microphone has a single tap, shared by everyone who listens: a voice message feeds its
///   encoder, its waveform and its transcriber from the same buffers.
/// - Speech plays on player nodes in the same engine, so with voice processing on (Talk) the echo
///   canceller hears the Bot and removes it from the microphone.
/// - Nothing here is rebuilt between turns of a call; the coordinator reconfigures it only when
///   the role changes.
///
/// Calls are serialised by a lock; taps and render callbacks run on audio threads and never touch
/// actor state.
public final class AudioGraph: @unchecked Sendable {
    private let lock = NSRecursiveLock()
    private static let logger = Logger(subsystem: "co.caffeinatedcode.hermes", category: "audio")
    private let input: any AudioInputUnit
    private let retry: InputRetry
    private var engine = AVAudioEngine()
    /// What the engine has; `wantsVoiceProcessing` is what the role asked for. They differ only when
    /// setting the input up afresh failed halfway, and then nobody listens until it's back: without
    /// the echo canceller, Talk would hear itself.
    private var voiceProcessing = false
    private var wantsVoiceProcessing = false
    private var usesInput = false
    private var tapInstalled = false
    private let consumers = OSAllocatedUnfairLock<[UUID: @Sendable (AVAudioPCMBuffer, AVAudioTime) -> Void]>(initialState: [:])
    /// Told when their microphone went away for good, by consumer.
    private var lostHandlers: [UUID: @Sendable (any Error) -> Void] = [:]
    private var mutedSpeechListener: (@Sendable (Bool) -> Void)?
    private var players: [UUID: AudioPlayerChain] = [:]
    private var sources: [AVAudioSourceNode] = []
    /// Counts releases of the audio: whoever still waits for the microphone then stops waiting.
    private var releases = 0
    /// Told when the input was set up afresh under players that have to schedule again.
    private var onInputReset: (@Sendable () -> Void)?

    public convenience init() {
        self.init(input: LiveAudioInput(), retry: .standard)
    }

    init(input: any AudioInputUnit, retry: InputRetry) {
        self.input = input
        self.retry = retry
    }

    #if DEBUG
    /// `-HERMES_VOICE_INPUT clip.caf@1.5,stop.caf@9`: spoken clips heard as if by the microphone,
    /// each at its second from when listening starts (simulators and UI tests have no microphone).
    nonisolated(unsafe) public static var simulatedInput: [(url: URL, at: TimeInterval)] = []
    /// `-HERMES_ENGINE_START_DELAY 12`: the engine's first start takes this many seconds more, as
    /// it can on a busy Mac (finding the audio units), to check that nothing counts on it.
    nonisolated(unsafe) public static var engineStartDelay: TimeInterval = 0
    /// `-HERMES_SPEAKER_ECHO 25`: what plays comes back into the simulated microphone this many
    /// dB quieter, as a loudspeaker's echo can get past the echo canceller (`docs/voice.md` §4.2).
    nonisolated(unsafe) public static var simulatedEcho: Float?
    private var simulated: SimulatedMicrophone?
    private var echoTapped = false
    /// Listening started before the simulated microphone had a consumer: its clips count from
    /// when it gets one.
    private var simulatedListening = false
    #endif

    // MARK: Configuration (the coordinator)

    /// Sets voice processing for the next role. The engine stops while it changes; players and
    /// the input tap are put back.
    func prepare(voiceProcessing: Bool, usesInput: Bool) throws {
        try lock.withLock {
            let hadInput = self.usesInput
            self.usesInput = usesInput
            wantsVoiceProcessing = voiceProcessing
            if !voiceProcessing { mutedSpeechListener = nil }
            if hadInput, !usesInput, players.isEmpty, consumers.withLock(\.isEmpty) {
                // From the microphone back to playback only: a fresh engine has no input unit.
                engine.stop()
                engine = AVAudioEngine()
                self.voiceProcessing = false
                tapInstalled = false
            }
            guard voiceProcessing != self.voiceProcessing else { return }
            #if DEBUG
            if Self.isSimulated {
                // The simulated microphone never touches the real input (a Mac build started from
                // a shell can't ask for it).
                self.voiceProcessing = voiceProcessing
                return
            }
            #endif
            let wasRunning = engine.isRunning
            engine.stop()
            removeTap()
            try setVoiceProcessing(voiceProcessing)
            if !consumers.withLock(\.isEmpty) {
                do {
                    try installTap()
                } catch {
                    // The role still starts; the coordinator waits for the microphone.
                    Self.log("the microphone isn't ready for the new role", error)
                }
            }
            if wasRunning || !players.isEmpty { try startLocked() }
        }
    }

    /// Stops everything (the session is being released).
    func stop() {
        lock.withLock {
            releases += 1
            engine.stop()
        }
    }

    func setInputResetHandler(_ handler: @escaping @Sendable () -> Void) {
        lock.withLock { onInputReset = handler }
    }

    /// The engine stopped for a hardware change (AirPods connected, a new sample rate): start it
    /// again, with the tap on the new input format. A microphone that isn't ready yet stays missing
    /// (`isMissingInput`), and the coordinator waits for it.
    func restartAfterConfigurationChange() {
        lock.withLock {
            removeTap()
            do {
                if !consumers.withLock(\.isEmpty), usesInput, !Self.isSimulated { try installTap() }
            } catch {
                Self.log("the microphone didn't come back after a configuration change", error)
            }
            guard !players.isEmpty || !sources.isEmpty || tapInstalled else { return }
            do {
                try startLocked()
            } catch {
                // Players find out when they next play (`startPlayer` throws) and move on. A tap on
                // an engine that isn't running hears nothing, so the microphone counts as missing.
                removeTap()
                Self.log("the engine didn't start again after a configuration change", error)
            }
        }
    }

    /// The media server restarted: every node is gone, so start from a new engine. Holders of the
    /// audio are told (`engineRestarted`) and make their players again; whoever listens to the
    /// microphone carries on, as the tap goes back once the role is set up again
    /// (`restartAfterConfigurationChange`).
    func rebuild() {
        lock.withLock {
            engine.stop()
            engine = AVAudioEngine()
            voiceProcessing = false
            tapInstalled = false
            players.removeAll()
            sources.removeAll()
        }
    }

    /// Whether `chain` still plays in this engine (a media services reset drops every player).
    public func contains(_ chain: AudioPlayerChain) -> Bool {
        lock.withLock { players[chain.id] != nil }
    }

    /// Whether `node` still renders in this engine.
    public func contains(_ node: AVAudioSourceNode) -> Bool {
        lock.withLock { sources.contains { $0 === node } }
    }

    // MARK: The microphone

    #if DEBUG
    /// Debug: the simulated microphone's clock, so scripted words arrive when their clip is
    /// heard, whenever the transcriber joined.
    public var simulatedClock: SimulatedClock? {
        lock.withLock { simulated?.clock }
    }

    /// Debug: listening has started (a call reaching Listening, dictation, a voice message, the
    /// wake word), so the simulated microphone's clips play from now. The first time counts.
    public func simulatedListeningStarted() {
        lock.withLock {
            if let simulated {
                simulated.begin()
            } else if Self.isSimulated {
                simulatedListening = true
            }
        }
    }
    #endif

    #if DEBUG
    /// Debug: everything the engine plays goes into the simulated microphone, quieter.
    private func tapEcho(into microphone: SimulatedMicrophone, decibels: Float) {
        let gain = pow(10, -abs(decibels) / 20)
        // The mixer's own format, whatever it is once the engine runs (before, it may have none).
        engine.mainMixerNode.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, _ in
            guard let channel = buffer.floatChannelData?[0], buffer.format.sampleRate > 0 else { return }
            // To the microphone's rate by picking the nearest sample: an echo needs no fidelity.
            let step = buffer.format.sampleRate / SimulatedMicrophone.format.sampleRate
            let count = Int(Double(buffer.frameLength) / step)
            microphone.addEcho((0..<count).map { channel[min(Int(buffer.frameLength) - 1, Int(Double($0) * step))] * gain })
        }
        echoTapped = true
        Logger(subsystem: "co.caffeinatedcode.hermes", category: "audio").info("simulated echo: what plays comes back \(abs(decibels), privacy: .public) dB quieter")
    }
    #endif

    /// Debug: spoken clips stand in for the microphone (`-HERMES_VOICE_INPUT`).
    public static var isSimulated: Bool {
        #if DEBUG
        !simulatedInput.isEmpty
        #else
        false
        #endif
    }

    /// The microphone's format, or `nil` when there's no input (no permission, a playback role).
    public var inputFormat: AVAudioFormat? {
        lock.withLock {
            guard usesInput else { return nil }
            #if DEBUG
            if !Self.simulatedInput.isEmpty { return SimulatedMicrophone.format }
            #endif
            let format = engine.inputNode.outputFormat(forBus: 0)
            return format.sampleRate > 0 && format.channelCount > 0 ? format : nil
        }
    }

    /// Feeds every microphone buffer to `consumer` (on an audio thread) until the token is
    /// removed. Starts the engine. Fails at once when the microphone isn't ready; `MicrophoneHold`
    /// waits for it.
    public func addInputConsumer(_ consumer: @escaping @Sendable (AVAudioPCMBuffer, AVAudioTime) -> Void) throws -> UUID {
        do {
            return try attachConsumer(consumer)
        } catch AudioGraphError.inputUnavailable(var diagnostics) {
            diagnostics.device = input.deviceName()
            throw AudioGraphError.inputUnavailable(diagnostics)
        }
    }

    /// `addInputConsumer`, waiting for a microphone that isn't ready (`InputRetry`). `onLost` is
    /// called if it later goes away and doesn't come back. Canceling the task, or releasing the
    /// audio, ends the wait and leaves nothing behind.
    func addInputConsumerWhenReady(
        onLost: @escaping @Sendable (any Error) -> Void,
        consumer: @escaping @Sendable (AVAudioPCMBuffer, AVAudioTime) -> Void
    ) async throws -> UUID {
        let release = lock.withLock { releases }
        do {
            return try await retry.run { resetsInput in
                try self.lock.withLock {
                    guard self.releases == release else { throw CancellationError() }
                    // Someone else's tap works: leave the input alone.
                    if resetsInput, !self.tapInstalled { try self.resetInput() }
                    let id = try self.attachConsumer(consumer)
                    self.lostHandlers[id] = onLost
                    return id
                }
            }
        } catch {
            throw exhausted(error)
        }
    }

    /// Someone listens but there's no tap: the microphone went away under them.
    var isMissingInput: Bool {
        lock.withLock { isMissingInputLocked }
    }

    private var isMissingInputLocked: Bool {
        usesInput && !tapInstalled && !Self.isSimulated && !consumers.withLock(\.isEmpty)
    }

    /// Waits for a missing microphone and puts the tap back. Returns whether it's back; `false`
    /// when nobody listens any more. Throws once the tries are used up.
    func recoverInput() async throws -> Bool {
        let release = lock.withLock { releases }
        do {
            return try await retry.run { resetsInput in
                try self.lock.withLock {
                    guard self.releases == release else { throw CancellationError() }
                    guard self.isMissingInputLocked else { return self.tapInstalled }
                    if resetsInput { try self.resetInput() }
                    try self.installTap()
                    do {
                        try self.startLocked()
                    } catch {
                        self.removeTap()
                        throw error
                    }
                    return true
                }
            }
        } catch {
            throw exhausted(error)
        }
    }

    /// The microphone didn't come back: those who asked to know are told and stop listening. The
    /// others stay, and hear it again if a later configuration change brings it back.
    func inputLost(_ error: any Error) {
        let handlers = lock.withLock {
            let handlers = lostHandlers
            lostHandlers = [:]
            consumers.withLock { consumers in handlers.keys.forEach { consumers[$0] = nil } }
            return handlers.values
        }
        for handler in handlers { handler(error) }
    }

    /// The last error of a wait, with what the microphone reported. Reads the device's name, so
    /// it's never called with the lock held.
    private func exhausted(_ error: any Error) -> any Error {
        guard let failure = error as? AudioGraphError, failure.mayPass else { return error }
        var diagnostics = if case .inputUnavailable(let read) = failure { read } else { lock.withLock { diagnostics(input.formats(of: engine)) } }
        diagnostics.device = input.deviceName()
        Self.logger.error("the microphone didn't come back: \(diagnostics.technical, privacy: .public), device \(diagnostics.device ?? "-", privacy: .private)")
        return AudioGraphError.inputUnavailable(diagnostics)
    }

    private func diagnostics(_ formats: AudioInputFormats) -> InputDiagnostics {
        InputDiagnostics(output: formats.output, hardware: formats.hardware, voiceProcessing: voiceProcessing)
    }

    /// Sets the input up afresh. An input node that once read 0 Hz can keep saying so in the same
    /// engine, whatever the device does: a new engine reads the device again, and one that has
    /// players gets its voice processing turned off and on instead.
    private func resetInput() throws {
        Self.logger.notice("setting the microphone up afresh")
        removeTap()
        engine.stop()
        let isPlaying = !players.isEmpty || !sources.isEmpty
        do {
            if !isPlaying {
                engine = AVAudioEngine()
                voiceProcessing = false
            } else if voiceProcessing {
                try setVoiceProcessing(false)
            }
            if wantsVoiceProcessing { try setVoiceProcessing(true) }
        } catch {
            restartPlayers()
            Self.log("voice processing didn't start again", error)
            throw AudioGraphError.inputUnavailable(diagnostics(input.formats(of: engine)))
        }
        restartPlayers()
    }

    /// Whatever plays goes on after the engine was stopped for the input; its owner is told, as
    /// what it had scheduled is gone.
    private func restartPlayers() {
        guard !players.isEmpty || !sources.isEmpty else { return }
        do {
            try startLocked()
        } catch {
            Self.log("the engine didn't start again after the microphone was set up afresh", error)
        }
        onInputReset?()
    }

    private func setVoiceProcessing(_ enabled: Bool) throws {
        try input.setVoiceProcessing(enabled, on: engine)
        voiceProcessing = enabled
        if enabled, let mutedSpeechListener { Self.setMutedSpeechListener(mutedSpeechListener, on: engine) }
    }

    private func attachConsumer(_ consumer: @escaping @Sendable (AVAudioPCMBuffer, AVAudioTime) -> Void) throws -> UUID {
        try lock.withLock {
            guard usesInput else { throw AudioGraphError.noInput }
            let id = UUID()
            consumers.withLock { $0[id] = consumer }
            #if DEBUG
            if !Self.simulatedInput.isEmpty {
                if simulated == nil {
                    let microphone = SimulatedMicrophone(clips: Self.simulatedInput, consumers: consumers)
                    if simulatedListening { microphone.begin() }
                    simulatedListening = false
                    simulated = microphone
                    if let echo = Self.simulatedEcho { tapEcho(into: microphone, decibels: echo) }
                }
                return id
            }
            #endif
            if !tapInstalled {
                do {
                    try installTap()
                } catch {
                    consumers.withLock { $0[id] = nil }
                    throw error
                }
            }
            do {
                try startLocked()
            } catch {
                removeInputConsumer(id)
                throw error
            }
            return id
        }
    }

    public func removeInputConsumer(_ id: UUID) {
        lock.withLock {
            lostHandlers[id] = nil
            let empty = consumers.withLock {
                $0[id] = nil
                return $0.isEmpty
            }
            if empty {
                #if DEBUG
                simulated?.stop()
                simulated = nil
                simulatedListening = false
                if echoTapped {
                    engine.mainMixerNode.removeTap(onBus: 0)
                    echoTapped = false
                }
                #endif
                removeTap()
                if players.isEmpty { engine.stop() }
            }
        }
    }

    /// Voice processing only: told when the person talks while muted ("You're muted").
    public func setMutedSpeechListener(_ listener: (@Sendable (Bool) -> Void)?) {
        lock.withLock {
            guard voiceProcessing, !Self.isSimulated else { return }
            mutedSpeechListener = listener
            Self.setMutedSpeechListener(listener, on: engine)
        }
    }

    private static func setMutedSpeechListener(_ listener: (@Sendable (Bool) -> Void)?, on engine: AVAudioEngine) {
        if let listener {
            _ = engine.inputNode.setMutedSpeechActivityEventListener { event in
                listener(event == .started)
            }
        } else {
            _ = engine.inputNode.setMutedSpeechActivityEventListener(nil)
        }
    }

    /// Puts the one microphone tap on, in a format the engine accepts: its refusal is an exception
    /// Swift can't catch, so the format is chosen first (`TapFormat`).
    private func installTap() throws {
        // Clear the bus whatever the flag says: a second tap on it raises.
        input.removeTap(from: engine)
        tapInstalled = false
        if voiceProcessing != wantsVoiceProcessing { try resetInput() }
        let formats = input.formats(of: engine)
        let format = TapFormat.decide(output: formats.output, hardware: formats.hardware, voiceProcessing: voiceProcessing)
        switch format {
        case .output:
            break
        case .hardware(let sampleRate, _):
            Self.logger.info("microphone tap follows the hardware: \(formats.output.sampleRate, privacy: .public) Hz given, \(sampleRate, privacy: .public) Hz heard")
        case .noInput:
            throw AudioGraphError.inputUnavailable(diagnostics(formats))
        }
        try input.installTap(format, formats: formats, on: engine, deliver: Self.deliver(to: consumers))
        tapInstalled = true
    }

    private func removeTap() {
        guard tapInstalled else { return }
        input.removeTap(from: engine)
        tapInstalled = false
    }

    /// Formed outside any actor: the tap block runs on an audio thread.
    private static func deliver(
        to consumers: OSAllocatedUnfairLock<[UUID: @Sendable (AVAudioPCMBuffer, AVAudioTime) -> Void]>
    ) -> AVAudioNodeTapBlock {
        { buffer, time in
            let current = consumers.withLock { Array($0.values) }
            for consumer in current { consumer(buffer, time) }
        }
    }

    // MARK: Players

    /// A player for buffers in `format`, through a time-pitch unit (speed without the chipmunk
    /// voice) into the mixer.
    public func makePlayer(format: AVAudioFormat) throws -> AudioPlayerChain {
        try lock.withLock {
            let chain = AudioPlayerChain(format: format, graph: self)
            engine.attach(chain.player)
            engine.attach(chain.pitch)
            // The time-pitch unit doesn't resample: same format in and out, and the mixer
            // converts to the output's rate.
            engine.connect(chain.player, to: chain.pitch, format: format)
            engine.connect(chain.pitch, to: engine.mainMixerNode, format: format)
            players[chain.id] = chain
            try startLocked()
            return chain
        }
    }

    /// A node that renders its own audio (Realtime's playout), into the mixer at `format`.
    public func attachSource(_ node: AVAudioSourceNode, format: AVAudioFormat) throws {
        try lock.withLock {
            engine.attach(node)
            engine.connect(node, to: engine.mainMixerNode, format: format)
            sources.append(node)
            do {
                try startLocked()
            } catch {
                // Left attached, it rendered into nothing for the rest of the role.
                sources.removeAll { $0 === node }
                engine.detach(node)
                throw error
            }
        }
    }

    public func detachSource(_ node: AVAudioSourceNode) {
        lock.withLock {
            guard let index = sources.firstIndex(where: { $0 === node }) else { return }
            sources.remove(at: index)
            engine.detach(node)
            if players.isEmpty, sources.isEmpty, !tapInstalled { engine.stop() }
        }
    }

    public func removePlayer(_ chain: AudioPlayerChain) {
        lock.withLock {
            guard players.removeValue(forKey: chain.id) != nil else { return }
            chain.player.stop()
            engine.detach(chain.player)
            engine.detach(chain.pitch)
            if players.isEmpty, sources.isEmpty, !tapInstalled { engine.stop() }
        }
    }

    func startPlayer(_ chain: AudioPlayerChain) throws {
        try lock.withLock {
            guard players[chain.id] != nil else {
                // Gone with the engine (a media services reset): what was scheduled won't play.
                Self.logger.notice("a player that left the engine was asked to play")
                throw AudioGraphError.playerGone
            }
            try startLocked()
            chain.player.play()
        }
    }

    public var isRunning: Bool { lock.withLock { engine.isRunning } }

    private static func log(_ what: String, _ error: any Error) {
        let failure = error as NSError
        logger.error("\(what, privacy: .public): \(failure.domain, privacy: .public) \(failure.code)")
    }

    private func startLocked() throws {
        guard !engine.isRunning else { return }
        #if DEBUG
        if Self.engineStartDelay > 0 {
            let delay = Self.engineStartDelay
            Self.engineStartDelay = 0
            Thread.sleep(forTimeInterval: delay)
        }
        #endif
        try input.start(engine)
    }
}

/// One listener's hold on the microphone, which can be given up at any time: while it still waits
/// for a microphone that isn't ready, or while it listens.
public final class MicrophoneHold: Sendable {
    private enum State {
        case idle
        case starting(Task<UUID, any Error>)
        case listening(UUID)
        case stopped
    }

    private let graph: AudioGraph
    private let state = OSAllocatedUnfairLock(initialState: State.idle)

    public init(on graph: AudioGraph) {
        self.graph = graph
    }

    /// Feeds every microphone buffer to `consumer` (on an audio thread) until `stop()`. Throws
    /// `CancellationError` when stopped while it waited. `onLost` is called, off any actor, if the
    /// microphone later goes away and doesn't come back.
    public func start(
        onLost: @escaping @Sendable (any Error) -> Void,
        consumer: @escaping @Sendable (AVAudioPCMBuffer, AVAudioTime) -> Void
    ) async throws {
        let graph = graph
        let task = state.withLock { state -> Task<UUID, any Error>? in
            guard case .idle = state else { return nil }
            let task = Task { try await graph.addInputConsumerWhenReady(onLost: onLost, consumer: consumer) }
            state = .starting(task)
            return task
        }
        guard let task else { throw CancellationError() }
        let id = try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
        let isKept = state.withLock { state in
            guard case .starting = state else { return false }
            state = .listening(id)
            return true
        }
        guard isKept else {
            graph.removeInputConsumer(id)
            throw CancellationError()
        }
    }

    /// Stops listening, or waiting to. A stopped hold doesn't start again.
    public func stop() {
        let previous = state.withLock { state in
            defer { state = .stopped }
            return state
        }
        switch previous {
        case .starting(let task): task.cancel()
        case .listening(let id): graph.removeInputConsumer(id)
        case .idle, .stopped: break
        }
    }
}

public enum AudioGraphError: LocalizedError, CustomNSError, Equatable {
    /// The role that holds the audio doesn't record.
    case noInput
    /// The microphone is between two routes or sample rates (AirPods connecting, a call).
    case inputChanging
    /// The player was dropped with the engine (a media services reset); its owner makes a new one.
    case playerGone
    /// The microphone reports no sample rate or no channels, with what it reported.
    case inputUnavailable(InputDiagnostics)

    /// A microphone that isn't ready can be a moment later.
    var mayPass: Bool {
        switch self {
        case .inputChanging, .inputUnavailable: true
        case .noInput, .playerGone: false
        }
    }

    public static var errorDomain: String { "HermesKit.AudioGraphError" }

    /// Spelled out, as logs and reports carry it: a case with a payload would renumber the others.
    public var errorCode: Int {
        switch self {
        case .noInput: 0
        case .inputChanging: 1
        case .playerGone: 2
        case .inputUnavailable: 3
        }
    }

    public var errorDescription: String? {
        switch self {
        case .noInput: String(localized: "The microphone isn't available.")
        case .inputChanging: String(localized: "The microphone is switching to another device. Try again in a moment.")
        case .playerGone: String(localized: "The audio stopped. Try again.")
        case .inputUnavailable(let diagnostics): String(localized: "The microphone isn't available. \(diagnostics.sentence)")
        }
    }
}

/// A player node and its time-pitch unit, with the level of what it's playing.
public final class AudioPlayerChain: @unchecked Sendable {
    public let id = UUID()
    public let format: AVAudioFormat
    let player = AVAudioPlayerNode()
    let pitch = AVAudioUnitTimePitch()
    private weak var graph: AudioGraph?
    private let state = OSAllocatedUnfairLock(initialState: State())

    struct State {
        /// Frames of the player's timeline scheduled since the last stop, silences included.
        var scheduledFrames: AVAudioFramePosition = 0
        /// Levels of the player's timeline, one per 1/30 s, found again by play time.
        var meter = LevelAccumulator()
        /// Where the timeline starts in the file (after a seek), in seconds.
        var offset: TimeInterval = 0
    }

    init(format: AVAudioFormat, graph: AudioGraph) {
        self.format = format
        self.graph = graph
    }

    /// 0.5…2.0, pitch kept.
    public var rate: Float {
        get { pitch.rate }
        set { pitch.rate = max(0.5, min(2, newValue)) }
    }

    public var volume: Float {
        get { player.volume }
        set { player.volume = newValue }
    }

    public var isPlaying: Bool { player.isPlaying }

    /// Queues a buffer after what's queued; `completion` runs when it has played (or was dropped
    /// by a stop).
    public func schedule(_ buffer: AVAudioPCMBuffer, completion: (@Sendable () -> Void)? = nil) {
        let window = max(1, Int(format.sampleRate / 30))
        let played = playedFrames
        state.withLock {
            // A player that ran out keeps its clock going: the silence goes on the timeline, so
            // levels are found again by play time (Talk tells its own echo by them).
            if let played, played > $0.scheduledFrames {
                $0.meter.addSilence(frames: Int(played - $0.scheduledFrames), window: window)
                $0.scheduledFrames = played
            }
            $0.scheduledFrames += AVAudioFramePosition(buffer.frameLength)
            $0.meter.add(buffer, window: window)
        }
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { _ in completion?() }
    }

    /// Plays `file` from `start` seconds (a voice message), with its levels read as it's scheduled.
    public func schedule(file: AVAudioFile, from start: TimeInterval, completion: (@Sendable () -> Void)? = nil) {
        let rate = file.processingFormat.sampleRate
        let startFrame = AVAudioFramePosition(max(0, start) * rate)
        guard startFrame < file.length else { return }
        state.withLock {
            $0.scheduledFrames = file.length - startFrame
            $0.meter = LevelAccumulator()
            $0.offset = Double(startFrame) / rate
        }
        // A gateway file can claim more than 2^32 frames: play what fits rather than stop the app (F38).
        player.scheduleSegment(file, startingFrame: startFrame, frameCount: AVAudioFrameCount(clamping: file.length - startFrame), at: nil,
                               completionCallbackType: .dataPlayedBack) { _ in completion?() }
    }

    public func play() throws {
        try graph?.startPlayer(self)
    }

    public func pause() {
        player.pause()
    }

    /// Stops and forgets everything queued.
    public func stop() {
        player.stop()
        state.withLock { $0 = State() }
    }

    /// Fades to silence over `duration` (barge-in: 80 ms), then stops.
    public func fadeOut(over duration: TimeInterval) async {
        let start = player.volume
        let steps = 8
        for step in 1...steps {
            player.volume = start * Float(steps - step) / Float(steps)
            try? await Task.sleep(for: .seconds(duration / Double(steps)))
        }
        stop()
        player.volume = start
    }

    /// Seconds played since the timeline started (plus the seek offset).
    public var currentTime: TimeInterval {
        let offset = state.withLock(\.offset)
        guard let nodeTime = player.lastRenderTime, let time = player.playerTime(forNodeTime: nodeTime) else { return offset }
        return offset + Double(time.sampleTime) / time.sampleRate
    }

    /// The level of what's playing now, 0…1: what the Bot's face moves with.
    public var currentLevel: Float {
        guard player.isPlaying, let nodeTime = player.lastRenderTime, let time = player.playerTime(forNodeTime: nodeTime) else { return 0 }
        let index = Int(Double(time.sampleTime) / time.sampleRate * 30)
        return state.withLock { index >= 0 && index < $0.meter.levels.count ? $0.meter.levels[index] : 0 }
    }

    /// Seconds of audio queued and not yet played.
    public var queuedDuration: TimeInterval {
        let frames = state.withLock(\.scheduledFrames)
        return max(0, Double(frames - (playedFrames ?? 0)) / format.sampleRate)
    }

    /// Where the player's clock is, in frames of `format`, while it plays: it keeps counting
    /// when there's nothing left to play.
    private var playedFrames: AVAudioFramePosition? {
        guard player.isPlaying, let nodeTime = player.lastRenderTime, let time = player.playerTime(forNodeTime: nodeTime) else { return nil }
        return AVAudioFramePosition(Double(time.sampleTime) * format.sampleRate / time.sampleRate)
    }

}

/// RMS levels per fixed window of a timeline that arrives in buffers of any length.
struct LevelAccumulator {
    private(set) var levels: [Float] = []
    private var sum: Float = 0
    private var count = 0

    mutating func add(_ buffer: AVAudioPCMBuffer, window: Int) {
        let frames = Int(buffer.frameLength)
        if let samples = buffer.floatChannelData?[0] {
            for index in 0..<frames { add(sample: samples[index], window: window) }
        } else if let samples = buffer.int16ChannelData?[0] {
            for index in 0..<frames { add(sample: Float(samples[index]) / 32768, window: window) }
        }
    }

    /// Silence on the timeline: the player had nothing to play.
    mutating func addSilence(frames: Int, window: Int) {
        var left = frames
        // Finish the window in progress, then whole windows at once.
        while left > 0, count > 0 {
            add(sample: 0, window: window)
            left -= 1
        }
        levels += [Float](repeating: 0, count: left / window)
        for _ in 0..<(left % window) { add(sample: 0, window: window) }
    }

    mutating func add(sample: Float, window: Int) {
        sum += sample * sample
        count += 1
        if count >= window {
            levels.append(AudioLevel.normalised(rms: (sum / Float(count)).squareRoot()))
            sum = 0
            count = 0
        }
    }
}

/// Loudness of audio buffers, 0…1, as the meters and faces show it.
public enum AudioLevel {
    /// −50…0 dB mapped to 0…1.
    public static func normalised(rms: Float) -> Float {
        normalised(decibels: 20 * log10(max(rms, 0.000_01)))
    }

    public static func normalised(decibels: Float) -> Float {
        max(0, min(1, (decibels + 50) / 50))
    }

    /// RMS per `size` frames of the first channel in dBFS, down to −120: Talk's ears tell the
    /// quiet of a room from the quiet of a pause.
    public static func decibelWindows(of buffer: AVAudioPCMBuffer, size: Int) -> [Float] {
        powerWindows(of: buffer, size: size).map { 10 * log10(max($0, 1e-12)) }
    }

    /// RMS of the whole first channel.
    public static func level(of buffer: AVAudioPCMBuffer) -> Float {
        windows(of: buffer, size: Int(buffer.frameLength)).first ?? 0
    }

    /// RMS per `size` frames of the first channel, for float or int16 audio.
    public static func windows(of buffer: AVAudioPCMBuffer, size: Int) -> [Float] {
        powerWindows(of: buffer, size: size).map { normalised(rms: $0.squareRoot()) }
    }

    /// Mean power per `size` frames of the first channel.
    private static func powerWindows(of buffer: AVAudioPCMBuffer, size: Int) -> [Float] {
        let count = Int(buffer.frameLength)
        guard count > 0, size > 0 else { return [] }
        var result: [Float] = []
        result.reserveCapacity(count / size + 1)
        var start = 0
        while start < count {
            let end = min(count, start + size)
            var sum: Float = 0
            if let samples = buffer.floatChannelData?[0] {
                for index in start..<end { sum += samples[index] * samples[index] }
            } else if let samples = buffer.int16ChannelData?[0] {
                for index in start..<end {
                    let value = Float(samples[index]) / 32768
                    sum += value * value
                }
            }
            result.append(sum / Float(end - start))
            start = end
        }
        return result
    }
}

#if DEBUG
/// Plays clips into the microphone's consumers in real time, 50 ms at a time, with silence
/// between them, as if someone were talking to the device. The clips wait for listening to start
/// (`SimulatedClock`).
final class SimulatedMicrophone: @unchecked Sendable {
    static let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false)!

    private let timer: any DispatchSourceTimer
    private var samples: [Float] = []
    /// How many samples have been played, on the timer's queue.
    private var played = 0
    private let clockState: OSAllocatedUnfairLock<SimulatedClock>
    private let consumers: OSAllocatedUnfairLock<[UUID: @Sendable (AVAudioPCMBuffer, AVAudioTime) -> Void]>
    /// What the loudspeaker sent back (`AudioGraph.simulatedEcho`), still to be heard.
    private let echo = OSAllocatedUnfairLock<[Float]>(initialState: [])

    var clock: SimulatedClock { clockState.withLock { $0 } }

    init(clips: [(url: URL, at: TimeInterval)], consumers: OSAllocatedUnfairLock<[UUID: @Sendable (AVAudioPCMBuffer, AVAudioTime) -> Void]>) {
        // One timeline: silence, and each clip at its time, mixed where they overlap (a TV with
        // someone talking over it).
        var timeline: [Float] = []
        for clip in clips {
            let offset = Int(clip.at * Self.format.sampleRate)
            let audio = Self.read(clip.url)
            if timeline.count < offset + audio.count { timeline += [Float](repeating: 0, count: offset + audio.count - timeline.count) }
            for (index, sample) in audio.enumerated() { timeline[offset + index] += sample }
        }
        samples = timeline
        self.consumers = consumers
        clockState = OSAllocatedUnfairLock(initialState: SimulatedClock(origin: ProcessInfo.processInfo.systemUptime))
        timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "simulated-microphone"))
        timer.schedule(deadline: .now(), repeating: .milliseconds(50))
        timer.setEventHandler { [weak self] in self?.play() }
        timer.resume()
    }

    /// The loudspeaker's echo, heard after what's waiting (a second at most: it never lags behind).
    func addEcho(_ samples: [Float]) {
        echo.withLock {
            $0 += samples
            if $0.count > Int(Self.format.sampleRate) { $0.removeFirst($0.count - Int(Self.format.sampleRate)) }
        }
    }

    /// Listening started: the clips count from now.
    func begin() {
        clockState.withLock { $0.begin(at: ProcessInfo.processInfo.systemUptime) }
    }

    /// Plays what's due by now, in buffers of at most 50 ms, each stamped with when it's heard:
    /// a timer that fires late (a busy Mac) catches up rather than falling behind the words.
    private func play() {
        let clock = self.clock
        let rate = Self.format.sampleRate
        let due = clock.samplesDue(at: ProcessInfo.processInfo.systemUptime, sampleRate: rate)
        let chunk = Int(rate / 20)
        while played < due {
            let count = min(chunk, due - played)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: AVAudioFrameCount(count)) else { return }
            buffer.frameLength = AVAudioFrameCount(count)
            let out = buffer.floatChannelData![0]
            let first = clock.timelineIndex(ofSample: played, sampleRate: rate)
            let echoed = echo.withLock { pending -> [Float] in
                let taken = Array(pending.prefix(count))
                pending.removeFirst(taken.count)
                return taken
            }
            for index in 0..<count {
                let position = first.map { $0 + index } ?? -1
                let sample = position >= 0 && position < samples.count ? samples[position] : 0
                // A little room noise, so voice activity has a floor to stand on.
                out[index] = sample + (index < echoed.count ? echoed[index] : 0) + Float.random(in: -0.0005...0.0005)
            }
            let time = AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: clock.uptime(ofSample: played, sampleRate: rate)))
            played += count
            for consumer in consumers.withLock({ Array($0.values) }) { consumer(buffer, time) }
        }
    }

    func stop() {
        timer.cancel()
    }

    private static func read(_ url: URL) -> [Float] {
        guard FileManager.default.isReadableFile(atPath: url.path) else {
            Logger(subsystem: "co.caffeinatedcode.hermes", category: "audio").error("simulated microphone can't read \(url.lastPathComponent, privacy: .public)")
            return []
        }
        guard let file = try? AVAudioFile(forReading: url),
              let source = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: source)) != nil,
              let converter = AVAudioConverter(from: file.processingFormat, to: format) else { return [] }
        let capacity = AVAudioFrameCount(Double(source.frameLength) * format.sampleRate / file.processingFormat.sampleRate) + 1024
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return [] }
        var supplied = false
        _ = converter.convert(to: output, error: nil) { _, status in
            if supplied {
                status.pointee = .endOfStream
                return nil
            }
            supplied = true
            status.pointee = .haveData
            return source
        }
        return Array(UnsafeBufferPointer(start: output.floatChannelData![0], count: Int(output.frameLength)))
    }
}
#endif
