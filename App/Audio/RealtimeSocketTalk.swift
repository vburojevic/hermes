@preconcurrency import AVFoundation
import Foundation
import HermesKit
import Observation
import os
import Synchronization

// MARK: - Shared PCM16 Capture & Playout with AEC

/// Shared `AVAudioEngine` PCM16 capture and playout engine for WebSocket live voice transports
/// (Grok Voice 16 kHz, ElevenLabs 24 kHz, Gemini Live 16 kHz in / 24 kHz out).
///
/// Runs both microphone capture and speaker playout through the coordinator's single `AudioGraph`
/// (with `inputNode.setVoiceProcessingEnabled(true)` active under `AudioRole.liveSocket` on both
/// iOS and macOS), so hardware/OS echo cancellation hears the playout and removes it from the mic.
/// Live input/output RMS levels drive `BotFace(voiceLevel:)` and the listening rings.
@MainActor
final class LiveSocketAudioIO {
    private let graph: AudioGraph
    private let inputSampleRate: Int
    private(set) var outputSampleRate: Int
    private var outputFormat: AVAudioFormat
    private var microphone: MicrophoneHold?
    private var chain: AudioPlayerChain?
    private var assembler = PCMAssembler()
    private var meteringTask: Task<Void, Never>?
    private var captureContinuation: AsyncStream<LivePCMChunkGate.Chunk>.Continuation?

    private let capture = CaptureBridge()
    private var playoutTimeline = LivePlayoutTimeline()
    private var speakingSince: Date?
    private(set) var inputLevel: Float = 0
    private(set) var outputLevel: Float = 0
    private(set) var isSpeaking = false

    var onLevelsChanged: ((_ input: Float, _ output: Float, _ speaking: Bool) -> Void)?

    private static let logger = Logger(subsystem: "co.caffeinatedcode.hermes", category: "talk")

    /// Audio-thread capture bridge: zero main-actor touches on the audio render thread.
    /// Mute state, generation, and partial PCM16 buffering live inside one `Mutex` (`LivePCMChunkBuffer`)
    /// so a tap callback racing with `setMuted` can never stage stale pre-mute bytes across a transition.
    private nonisolated final class CaptureBridge: @unchecked Sendable {
        let inputLevel = Atomic<UInt32>(0)
        private let state = Mutex(State())

        private nonisolated struct State {
            var converter: AVAudioConverter?
            var targetFormat: AVAudioFormat?
            var buffer = LivePCMChunkBuffer()
            var continuation: AsyncStream<LivePCMChunkGate.Chunk>.Continuation?
        }

        nonisolated init() {}

        nonisolated func configure(sampleRate: Int, continuation: AsyncStream<LivePCMChunkGate.Chunk>.Continuation) {
            let format = AVAudioFormat(
                commonFormat: .pcmFormatInt16,
                sampleRate: Double(sampleRate),
                channels: 1,
                interleaved: true
            )!
            state.withLock {
                $0.converter = nil
                $0.targetFormat = format
                $0.buffer.configure(sampleRate: sampleRate)
                $0.continuation = continuation
            }
        }

        nonisolated var isMuted: Bool {
            state.withLock { $0.buffer.isMuted }
        }

        nonisolated func setMuted(_ isMuted: Bool) {
            state.withLock {
                $0.buffer.setMuted(isMuted)
            }
            if isMuted {
                inputLevel.store(Float(0).bitPattern, ordering: .relaxed)
            }
        }

        nonisolated func shouldSend(_ chunk: LivePCMChunkGate.Chunk) -> Bool {
            state.withLock { $0.buffer.shouldSend(chunk) }
        }

        nonisolated func stop() {
            let continuation: AsyncStream<LivePCMChunkGate.Chunk>.Continuation? = state.withLock {
                $0.converter = nil
                $0.buffer.reset()
                defer { $0.continuation = nil }
                return $0.continuation
            }
            continuation?.finish()
            inputLevel.store(Float(0).bitPattern, ordering: .relaxed)
        }

        nonisolated func process(_ buffer: AVAudioPCMBuffer) {
            let level = AudioLevel.level(of: buffer)
            let result: (chunks: [LivePCMChunkGate.Chunk], continuation: AsyncStream<LivePCMChunkGate.Chunk>.Continuation?, muted: Bool) = state.withLock { state in
                if state.buffer.isMuted {
                    state.buffer.reset()
                    return ([], nil, true)
                }
                guard let target = state.targetFormat, let continuation = state.continuation else {
                    return ([], nil, false)
                }
                let generation = state.buffer.generation
                if state.converter == nil || state.converter?.inputFormat != buffer.format {
                    let converter = AVAudioConverter(from: buffer.format, to: target)
                    converter?.primeMethod = .none
                    if buffer.format.channelCount > 1 { converter?.channelMap = [0] }
                    state.converter = converter
                }
                guard let converter = state.converter else { return ([], nil, false) }
                let capacity = AVAudioFrameCount(
                    (Double(buffer.frameLength) * target.sampleRate / max(1, buffer.format.sampleRate)).rounded(.up)
                ) + 16
                guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else {
                    return ([], nil, false)
                }
                var supplied = false
                var error: NSError?
                let status = converter.convert(to: output, error: &error) { _, inputStatus in
                    if supplied {
                        inputStatus.pointee = .noDataNow
                        return nil
                    }
                    supplied = true
                    inputStatus.pointee = .haveData
                    return buffer
                }
                guard status != .error, output.frameLength > 0, let samples = output.int16ChannelData?[0] else {
                    return ([], nil, false)
                }
                let pcmData = Data(bytes: samples, count: Int(output.frameLength) * 2)
                let ready = state.buffer.append(pcmData, expectedGeneration: generation)
                return (ready, continuation, false)
            }
            if result.muted {
                inputLevel.store(Float(0).bitPattern, ordering: .relaxed)
                return
            }
            inputLevel.store(level.bitPattern, ordering: .relaxed)
            if let continuation = result.continuation, !result.chunks.isEmpty {
                for chunk in result.chunks {
                    continuation.yield(chunk)
                }
            }
        }
    }

    init(graph: AudioGraph, inputSampleRate: Int, outputSampleRate: Int) {
        self.graph = graph
        self.inputSampleRate = inputSampleRate
        self.outputSampleRate = outputSampleRate
        self.outputFormat = Self.makeOutputFormat(sampleRate: outputSampleRate)
    }

    private static func makeOutputFormat(sampleRate: Int) -> AVAudioFormat {
        AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(sampleRate), channels: 1, interleaved: false)!
    }

    /// Starts microphone capture on `graph` and returns generation-tagged ~100 ms Int16 mono PCM chunks.
    /// Waits for a microphone that isn't ready yet; `stop()` ends the wait with `CancellationError`.
    /// `onLost` is called when the microphone later goes away and doesn't come back.
    func startCapture(onLost: @escaping @MainActor () -> Void) async throws -> AsyncStream<LivePCMChunkGate.Chunk> {
        stopCapture()
        let (stream, continuation) = AsyncStream<LivePCMChunkGate.Chunk>.makeStream(bufferingPolicy: .bufferingNewest(64))
        captureContinuation = continuation
        capture.configure(sampleRate: inputSampleRate, continuation: continuation)
        let bridge = capture
        let hold = MicrophoneHold(on: graph)
        microphone = hold
        try await hold.start(onLost: { [weak self] _ in
            Task { @MainActor in
                guard let self, self.microphone === hold else { return }
                onLost()
            }
        }, consumer: { buffer, _ in
            bridge.process(buffer)
        })
        guard microphone === hold else { throw CancellationError() }
        #if DEBUG
        graph.simulatedListeningStarted()
        #endif
        startMetering()
        return stream
    }

    func setMuted(_ muted: Bool) {
        capture.setMuted(muted)
        if muted, inputLevel != 0 {
            inputLevel = 0
            onLevelsChanged?(inputLevel, outputLevel, isSpeaking)
        }
    }

    func shouldSend(_ chunk: LivePCMChunkGate.Chunk) -> Bool {
        capture.shouldSend(chunk)
    }

    /// Schedules a chunk of little-endian Int16 mono PCM onto `graph`'s player node so AEC hears it.
    /// Returns false if `itemID` was interrupted and its late audio delta was suppressed.
    @discardableResult
    func enqueue(pcm16: Data, itemID: String? = nil, sampleRate: Int? = nil) -> Bool {
        if let itemID, playoutTimeline.isSuppressed(itemID) { return false }
        if let sampleRate, sampleRate != outputSampleRate, (8_000...48_000).contains(sampleRate) {
            if let existing = chain {
                graph.removePlayer(existing)
                chain = nil
            }
            outputSampleRate = sampleRate
            outputFormat = Self.makeOutputFormat(sampleRate: sampleRate)
            assembler = PCMAssembler()
            playoutTimeline.reset()
        }
        let aligned = assembler.append(pcm16)
        guard !aligned.isEmpty else { return true }
        guard let chain = ensureChain() else { return false }

        let frameCount = aligned.count / 2
        guard frameCount > 0 else { return true }
        let durationSeconds = Double(frameCount) / Double(outputSampleRate)
        let playerNow = chain.isPlaying ? chain.currentTime : 0
        guard playoutTimeline.enqueue(itemID: itemID, durationSeconds: durationSeconds, playerCurrentTime: playerNow) else {
            return false
        }

        guard let buffer = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: AVAudioFrameCount(frameCount)),
              let dst = buffer.floatChannelData?[0] else { return false }
        buffer.frameLength = AVAudioFrameCount(frameCount)
        aligned.withUnsafeBytes { raw in
            let src = raw.bindMemory(to: Int16.self)
            for i in 0..<frameCount {
                dst[i] = Float(Int16(littleEndian: src[i])) / 32768.0
            }
        }
        chain.schedule(buffer)
        if !chain.isPlaying {
            try? chain.play()
        }
        speakingSince = .now
        if !isSpeaking {
            isSpeaking = true
            onLevelsChanged?(inputLevel, outputLevel, isSpeaking)
        }
        return true
    }

    var hasActivePlayback: Bool {
        if let chain, chain.queuedDuration > 0.02 { return true }
        return isSpeaking
    }

    /// Interrupts queued playout on barge-in, returning the actually audible item and heard
    /// millisecond offset on the scheduled audio timeline (and suppressing late deltas for every
    /// interrupted item).
    @discardableResult
    func interruptPlayout() -> LivePlayoutTimeline.TruncationTarget? {
        let playerNow = (chain?.isPlaying == true) ? (chain?.currentTime ?? 0) : 0
        let target = hasActivePlayback ? playoutTimeline.interrupt(at: playerNow) : nil
        stopPlayback(clearTimeline: target == nil)
        return target
    }

    /// Immediately flushes queued playout (barge-in, `interrupted`, reconnect, or call end).
    func stopPlayback(clearTimeline: Bool = true) {
        chain?.stop()
        assembler = PCMAssembler()
        if clearTimeline {
            playoutTimeline.reset()
        }
        speakingSince = nil
        let changed = outputLevel != 0 || isSpeaking
        outputLevel = 0
        isSpeaking = false
        if changed {
            onLevelsChanged?(inputLevel, outputLevel, isSpeaking)
        }
    }

    /// Recreates the playout node after a media services reset (the input tap is restored by `AudioGraph`).
    func engineRestarted() {
        if let existing = chain, !graph.contains(existing) {
            chain = nil
            assembler = PCMAssembler()
            playoutTimeline.reset()
        }
    }

    func stop() {
        meteringTask?.cancel()
        meteringTask = nil
        stopCapture()
        if let existing = chain {
            graph.removePlayer(existing)
            chain = nil
        }
        assembler = PCMAssembler()
        playoutTimeline.reset(clearSuppressed: true)
        speakingSince = nil
        inputLevel = 0
        outputLevel = 0
        isSpeaking = false
    }

    private func stopCapture() {
        microphone?.stop()
        microphone = nil
        capture.stop()
        captureContinuation = nil
    }

    private func ensureChain() -> AudioPlayerChain? {
        if let chain, graph.contains(chain) { return chain }
        do {
            let created = try graph.makePlayer(format: outputFormat)
            chain = created
            return created
        } catch {
            let ns = error as NSError
            Self.logger.error("liveSocket player failed: \(ns.domain, privacy: .public) \(ns.code)")
            return nil
        }
    }

    private func startMetering() {
        meteringTask?.cancel()
        meteringTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let rawInput = self.capture.isMuted
                    ? Float(0)
                    : Float(bitPattern: self.capture.inputLevel.load(ordering: .relaxed))
                let rawOutput = self.chain?.currentLevel ?? 0
                let queued = (self.chain?.queuedDuration ?? 0) > 0.02
                if queued || rawOutput > 0.05 {
                    self.speakingSince = .now
                }
                let speaking = self.speakingSince.map { Date.now.timeIntervalSince($0) < 0.35 } ?? false
                let changed = abs(rawInput - self.inputLevel) > 0.01
                    || abs(rawOutput - self.outputLevel) > 0.01
                    || speaking != self.isSpeaking
                if changed {
                    self.inputLevel = rawInput
                    self.outputLevel = rawOutput
                    self.isSpeaking = speaking
                    self.onLevelsChanged?(rawInput, rawOutput, speaking)
                }
                try? await Task.sleep(for: .milliseconds(33))
            }
        }
    }
}

// MARK: - Grok Voice & ElevenLabs WebSocket PCM Transport

/// Shared WebSocket PCM live voice transport for Grok Voice (16 kHz PCM16) and ElevenLabs
/// (24 kHz PCM16), plugging into `TalkSession`'s `LiveVoiceTransport` seam (`docs/voice.md` §4.1a).
@MainActor
@Observable
final class RealtimeSocketTalk: LiveVoiceTransport {
    let engine: VoiceLiveEngine
    private(set) var state: LiveVoiceTransportState = .idle
    private(set) var heard = ""
    private(set) var saying = ""
    private(set) var isSpeaking = false
    private(set) var outputLevel: Float = 0
    private(set) var inputLevel: Float = 0
    private(set) var isLoudRoom = false
    private(set) var heardOverBot = false
    private(set) var lastResponseSpoke = false
    private(set) var authFallback: VoiceLiveAuthFallback?

    var onDelegation: ((String, String, String) -> Void)?
    var onToolCall: ((String, String, JSONValue?) -> Void)?
    var onUserSpeechStarted: ((UInt64) -> Void)?
    var onPersonTurn: ((UInt64?, String, Bool) -> Bool)?
    var onPersonWords: ((String) -> Void)?
    var onTranscript: ((LiveVoiceCallTranscript.Event, Bool) -> Void)?
    var onReleaseSupportObserved: ((Bool) -> Void)?
    var onEnded: ((VoiceLiveCall.EndReason) -> Void)?

    var supportsVerifiedSpokenAnswers: Bool { true }
    var recentSpokenContext: String { turnCoordinator.recentSpokenContext() }

    /// Allowed only in `#if DEBUG` when `VoiceLiveLocalHostPolicy` verified a mock-bootstrapped loopback backend.
    @ObservationIgnored var allowLocalHosts = false
    /// Optional pre-warmed grant consumed once on `start(...)`.
    @ObservationIgnored var prewarmedAnswer: VoiceLiveSocketAnswer?

    @ObservationIgnored private var socket: VendorWebSocket?
    @ObservationIgnored private var audioIO: LiveSocketAudioIO?
    @ObservationIgnored private var receiveTask: Task<Void, Never>?
    @ObservationIgnored private var sendAudioTask: Task<Void, Never>?
    @ObservationIgnored private var keepAliveTask: Task<Void, Never>?
    @ObservationIgnored private var readyGraceTask: Task<Void, Never>?
    @ObservationIgnored private var turnCoordinator = RealtimeSocketTurnCoordinator()
    @ObservationIgnored private var startupGate = RealtimeSocketStartupGate()
    @ObservationIgnored private var speakingStarted: Date?
    @ObservationIgnored private var connectedAt: Date?
    @ObservationIgnored private var lastOutboundAt: Date = .now
    @ObservationIgnored private var lastInboundAt: Date = .now
    @ObservationIgnored private var pendingGreeting: String?
    @ObservationIgnored private var pendingSessionUpdate: JSONValue?
    @ObservationIgnored private var sessionUpdateSent = false
    @ObservationIgnored private var readyWaiter: CheckedContinuation<Void, any Error>?
    @ObservationIgnored private var userHasSpoken = false
    /// The item `heard` shows a guess for, and the last one that got its final words: a guess that
    /// arrives after those is old.
    @ObservationIgnored private var guessedInputID: String?
    @ObservationIgnored private var lastCompletedInputID: String?
    @ObservationIgnored private var pendingNotes: [String] = []
    @ObservationIgnored private var sawSessionLimitError = false
    @ObservationIgnored private var isMuted = false
    @ObservationIgnored private var closeRequested = false
    @ObservationIgnored private var startGeneration = 0

    static let logger = Logger(subsystem: "co.caffeinatedcode.hermes", category: "talk")

    init(engine: VoiceLiveEngine) {
        precondition(engine == .grokLive || engine == .elevenLabsLive)
        self.engine = engine
    }

    func start(graph: AudioGraph, backend: BackendClient, profile: String?, history: [JSONValue]) async throws {
        guard state == .idle else { return }
        startGeneration += 1
        let generation = startGeneration
        closeRequested = false
        userHasSpoken = false
        pendingNotes = []
        pendingGreeting = nil
        pendingSessionUpdate = nil
        sessionUpdateSent = false
        sawSessionLimitError = false
        authFallback = nil
        heard = ""
        saying = ""
        lastResponseSpoke = false
        heardOverBot = false
        turnCoordinator.reset()
        startupGate = RealtimeSocketStartupGate()
        state = .connecting

        let answer: VoiceLiveSocketAnswer
        if let cached = prewarmedAnswer {
            prewarmedAnswer = nil
            answer = cached
        } else {
            let request = VoiceLiveRequest(engine: engine, history: history)
            let response = try await backend.voiceLiveSession(request, profile: profile, allowLocalHosts: allowLocalHosts)
            guard startGeneration == generation, !closeRequested else { throw CancellationError() }
            guard case .socket(let socketAnswer) = response else { throw VoiceLiveError.noAnswer(engine) }
            answer = socketAnswer
        }

        guard startGeneration == generation, !closeRequested else { throw CancellationError() }
        guard VoiceLiveHosts.allows(answer.url, engine: engine, allowLocal: allowLocalHosts) else {
            throw VoiceLiveError.hostNotAllowed(engine)
        }
        guard startupGate.begin(hasSessionUpdate: answer.sessionUpdate != nil),
              let sessionUpdate = answer.sessionUpdate else {
            throw VoiceLiveError.noAnswer(engine)
        }

        authFallback = answer.authFallback
        pendingGreeting = answer.greeting.isEmpty ? nil : answer.greeting
        pendingSessionUpdate = sessionUpdate

        let ws: VendorWebSocket
        do {
            ws = try VendorWebSocket(answer: answer, allowLocalHosts: allowLocalHosts)
        } catch {
            throw VoiceLiveError.hostNotAllowed(engine)
        }
        self.socket = ws

        do {
            try await ws.connect()
        } catch {
            await ws.close()
            if self.socket === ws { self.socket = nil }
            guard startGeneration == generation, !closeRequested else { throw CancellationError() }
            let ns = error as NSError
            Self.logger.error("live socket \(self.engine.rawValue, privacy: .public) connect failed: \(ns.domain, privacy: .public) \(ns.code)")
            throw VoiceLiveError.noAnswer(engine)
        }
        guard startGeneration == generation, !closeRequested else {
            await ws.close()
            if self.socket === ws { self.socket = nil }
            throw CancellationError()
        }

        connectedAt = .now
        lastOutboundAt = .now
        lastInboundAt = .now

        // Start receive loop before sending `session.update` so `session.created`, `session.updated`,
        // and explicit vendor startup errors are never missed.
        startReceiveLoop(ws, generation: generation)

        sessionUpdateSent = true
        do {
            try await ws.send(sessionUpdate)
            try await waitForSessionReady(ws: ws, generation: generation)
        } catch {
            finish(.connectionLost, userInitiated: true)
            throw error
        }
        guard startGeneration == generation, !closeRequested, self.socket === ws, startupGate.state == .ready else {
            finish(.closed, userInitiated: true)
            throw CancellationError()
        }

        let rates = RealtimeSocketWire.sampleRates(for: engine, sessionUpdate: sessionUpdate)
        let io = LiveSocketAudioIO(graph: graph, inputSampleRate: rates.input, outputSampleRate: rates.output)
        io.setMuted(isMuted)
        io.onLevelsChanged = { [weak self] input, output, speaking in
            guard let self else { return }
            self.inputLevel = input
            self.outputLevel = output
            if speaking != self.isSpeaking {
                self.isSpeaking = speaking
                self.speakingStarted = speaking ? .now : nil
            }
        }
        self.audioIO = io
        do {
            let pcmStream = try await io.startCapture { [weak self, weak io] in
                guard let self, let io, self.audioIO === io else { return }
                self.finish(.microphoneLost, userInitiated: self.closeRequested)
            }
            // The call can end while the microphone is waited for.
            guard startGeneration == generation, !closeRequested, self.audioIO === io, self.socket === ws else {
                throw CancellationError()
            }
            startAudioSendLoop(pcmStream, generation: generation)
        } catch {
            if startGeneration == generation { finish(.connectionLost, userInitiated: true) }
            throw error
        }

        startKeepAliveIfNeeded(generation: generation)
        markLive()
    }

    private func waitForSessionReady(ws: VendorWebSocket, generation: Int) async throws {
        switch startupGate.state {
        case .ready: return
        case .failed: throw VoiceLiveError.noAnswer(engine)
        case .waiting: break
        }
        guard socket === ws else { throw VoiceLiveError.noAnswer(engine) }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            readyWaiter = continuation
            readyGraceTask?.cancel()
            readyGraceTask = Task { [weak self] in
                // Some vendors omit `session.updated`; proceed after a short grace window ONLY if
                // still open with no explicit vendor rejection.
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled,
                      let self,
                      self.startGeneration == generation,
                      self.socket === ws,
                      self.startupGate.noteGraceTimeout() else { return }
                self.resumeReadyWaiter()
            }
        }
    }

    private func resumeReadyWaiter(throwing error: (any Error)? = nil) {
        readyGraceTask?.cancel()
        readyGraceTask = nil
        guard let waiter = readyWaiter else { return }
        readyWaiter = nil
        if let error {
            waiter.resume(throwing: error)
        } else {
            waiter.resume()
        }
    }

    func close() {
        closeRequested = true
        startGeneration += 1
        finish(.closed, userInitiated: true)
    }

    func setMuted(_ muted: Bool) {
        isMuted = muted
        audioIO?.setMuted(muted)
    }

    func engineRestarted() {
        audioIO?.engineRestarted()
    }

    func sendSystemNote(_ text: String, delegationID: String?) {
        let collapsed = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !collapsed.isEmpty else { return }
        guard userHasSpoken else {
            if pendingNotes.count >= 8 { pendingNotes.removeFirst() }
            pendingNotes.append(collapsed)
            return
        }
        if let frame = RealtimeSocketWire.systemNoteFrame(collapsed) {
            sendFrame(frame)
        }
    }

    @discardableResult
    func speakVerbatim(_ text: String, delegationID: String?) -> Bool {
        guard socket != nil, state == .live || state == .connecting else { return false }
        let frames = RealtimeSocketWire.speakVerbatimFrames(engine: engine, text: text)
        guard !frames.isEmpty else { return false }
        for frame in frames {
            sendFrame(frame)
        }
        return true
    }

    func sendToolOutput(callID: String, output: JSONValue, respond: Bool) {
        guard socket != nil else { return }
        let frames = RealtimeSocketWire.toolOutputFrames(callID: callID, output: output, respond: respond)
        for frame in frames {
            sendFrame(frame)
        }
    }

    // MARK: Internals

    private var isOverBot: Bool {
        guard isSpeaking, let speakingStarted else { return false }
        return Date.now.timeIntervalSince(speakingStarted) > 2.5
    }

    private func markLive() {
        if state == .connecting { state = .live }
        if state == .live, let greeting = pendingGreeting {
            pendingGreeting = nil
            _ = speakVerbatim(greeting, delegationID: nil)
        }
    }

    private func flushPendingNotes() {
        guard userHasSpoken, !pendingNotes.isEmpty else { return }
        let notes = pendingNotes
        pendingNotes = []
        for note in notes {
            if let frame = RealtimeSocketWire.systemNoteFrame(note) {
                sendFrame(frame)
            }
        }
    }

    private func sendFrame(_ frame: JSONValue) {
        guard let ws = socket else { return }
        lastOutboundAt = .now
        Task { [weak self] in
            do {
                try await ws.send(frame)
            } catch {
                guard let self, !self.closeRequested else { return }
                let ns = error as NSError
                Self.logger.error("live socket \(self.engine.rawValue, privacy: .public) send failed: \(ns.domain, privacy: .public) \(ns.code)")
            }
        }
    }

    private func startReceiveLoop(_ ws: VendorWebSocket, generation: Int) {
        receiveTask?.cancel()
        receiveTask = Task { [weak self] in
            for await event in ws.events() {
                guard let self, self.startGeneration == generation else { return }
                switch event {
                case .message(let json):
                    self.lastInboundAt = .now
                    self.handle(json)
                case .closed(let code, _):
                    guard self.socket === ws else { return }
                    self.socket = nil
                    if self.startupGate.noteClosed() {
                        self.resumeReadyWaiter(throwing: VoiceLiveError.noAnswer(self.engine))
                        return
                    }
                    let elapsed = self.connectedAt.map { Date.now.timeIntervalSince($0) } ?? 0
                    let reason = RealtimeSocketWire.classifyEndReason(
                        closeCode: code,
                        sawSessionLimitError: self.sawSessionLimitError,
                        elapsed: elapsed,
                        limit: self.engine.sessionLimit
                    )
                    self.finish(reason, userInitiated: self.closeRequested)
                    return
                }
            }
        }
    }

    private func startAudioSendLoop(_ stream: AsyncStream<LivePCMChunkGate.Chunk>, generation: Int) {
        sendAudioTask?.cancel()
        sendAudioTask = Task { [weak self] in
            for await chunk in stream {
                guard let self, self.startGeneration == generation, !self.closeRequested else { return }
                guard !self.isMuted, let io = self.audioIO, io.shouldSend(chunk) else { continue }
                guard let ws = self.socket, self.state == .live else { continue }
                self.lastOutboundAt = .now
                do {
                    try await ws.send(RealtimeSocketWire.audioAppendFrame(pcm16: chunk.data))
                } catch {
                    return
                }
            }
        }
    }

    /// ElevenLabs closes an idle socket after 60 s: send an empty audio append after 45 s without
    /// outbound traffic, and ping after 60 s without inbound traffic to detect half-open drops.
    private func startKeepAliveIfNeeded(generation: Int) {
        keepAliveTask?.cancel()
        guard let keepAliveInterval = engine.keepAlive else { return }
        let idleTimeout = RealtimeSocketWire.elevenLabsIdleTimeout
        keepAliveTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard let self, self.startGeneration == generation, !self.closeRequested,
                      let ws = self.socket else { return }
                if Date.now.timeIntervalSince(self.lastOutboundAt) >= keepAliveInterval {
                    self.sendFrame(RealtimeSocketWire.emptyKeepAliveFrame())
                }
                if Date.now.timeIntervalSince(self.lastInboundAt) >= idleTimeout {
                    let alive = await ws.ping()
                    guard self.startGeneration == generation, !self.closeRequested else { return }
                    if alive {
                        self.lastInboundAt = .now
                    } else {
                        self.finish(.connectionLost, userInitiated: false)
                        return
                    }
                }
            }
        }
    }

    private func handle(_ json: JSONValue) {
        let event = RealtimeSocketWire.decode(json)
        // The captions and the call's transcript read every word (`docs/voice.md` §4.1b). Audio
        // counts below, once it is known to play.
        let words = LiveVoiceCallTranscript.Event(socket: event, outputSampleRate: Double(audioIO?.outputSampleRate ?? 24_000))
        if let words, !words.isAudio { onTranscript?(words, isOverBot) }
        switch event {
        case .sessionCreated:
            if !sessionUpdateSent, let update = pendingSessionUpdate {
                sessionUpdateSent = true
                sendFrame(update)
            }

        case .sessionUpdated:
            if startupGate.noteSessionUpdated() {
                resumeReadyWaiter()
            }
            if audioIO != nil { markLive() }

        case .speechStarted(let itemID, let audioStartMS):
            // Capture overlap BEFORE flushing playout, because stopping playout synchronously
            // clears `isSpeaking` and `speakingStarted`.
            let overlapAtOnset = isOverBot
            if let target = audioIO?.interruptPlayout() {
                sendFrame(RealtimeSocketWire.truncateFrame(itemID: target.itemID, audioEndMS: target.heardMS))
                onTranscript?(.voiceInterrupted(itemID: target.itemID, heardMS: target.heardMS), overlapAtOnset)
            }
            let outputs = turnCoordinator.handleSpeechStarted(
                itemID: itemID,
                audioStartMS: audioStartMS,
                isOverBot: overlapAtOnset
            )
            apply(outputs)

        case .speechStopped, .inputAudioCommitted, .outputAudioDone, .truncated, .ignored:
            break

        case .inputTranscriptDelta(let itemID, let delta):
            let outputs = turnCoordinator.handleInputTranscriptDelta(
                itemID: itemID,
                delta: delta,
                isOverBot: isOverBot
            )
            apply(outputs)

        case .inputTranscriptUpdated(let itemID, let transcript):
            // Grok's guess at the words so far, which it still rewrites. Shown, never acted on:
            // approvals and goodbyes wait for the item's own transcript.
            if itemID == nil || itemID != lastCompletedInputID,
               !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                guessedInputID = itemID
                heard = transcript
            }

        case .inputTranscriptCompleted(let itemID, let transcript):
            // The coordinator may have nothing to say about this item; its guess goes either way.
            if guessedInputID == itemID { heard = "" }
            guessedInputID = nil
            lastCompletedInputID = itemID
            let outputs = turnCoordinator.handleInputTranscriptCompleted(
                itemID: itemID,
                transcript: transcript,
                isOverBot: isOverBot,
                onPersonTurn: { [weak self] verifiedUID, spoken, overBot in
                    guard let self else { return false }
                    self.heard = ""
                    return self.onPersonTurn?(verifiedUID, spoken, overBot) ?? false
                }
            )
            apply(outputs)

        case .outputItemAdded(_, let itemType):
            if itemType == nil || itemType == "message" {
                turnCoordinator.clearSaying()
                saying = ""
            }

        case .outputAudioDelta(let itemID, let pcm16):
            if audioIO?.enqueue(pcm16: pcm16, itemID: itemID) == true {
                lastResponseSpoke = true
                if let words { onTranscript?(words, false) }
            }

        case .outputTranscriptDelta(_, let delta):
            apply(turnCoordinator.handleOutputTranscriptDelta(delta))

        case .outputTranscriptDone(_, let transcript):
            apply(turnCoordinator.handleOutputTranscriptDone(transcript))

        case .functionCallDone(let name, let callID, let arguments):
            // Never settle unfinished user speech here: approvals authorize strictly from matching
            // final `input_audio_transcription.completed` events.
            userHasSpoken = true
            flushPendingNotes()
            onToolCall?(name, callID, arguments)

        case .responseDone:
            break

        case .error(_, _, let isSessionLimit):
            if isSessionLimit { sawSessionLimitError = true }
            let duringStartup = startupGate.state == .waiting
            let category = RealtimeSocketStartupGate.safeErrorCategory(
                isSessionLimit: isSessionLimit,
                duringStartup: duringStartup
            )
            Self.logger.error("live socket \(self.engine.rawValue, privacy: .public) error (\(category, privacy: .public))")
            if startupGate.noteVendorError() {
                let ws = socket
                socket = nil
                if let ws { Task { await ws.close() } }
                resumeReadyWaiter(throwing: VoiceLiveError.noAnswer(engine))
            }
        }
    }

    private func apply(_ outputs: [RealtimeSocketTurnCoordinator.Output]) {
        for output in outputs {
            switch output {
            case .speechStarted(let uid):
                onUserSpeechStarted?(uid)
            case .caption(let fullHeard, let delta, let overBot):
                userHasSpoken = true
                lastResponseSpoke = false
                flushPendingNotes()
                heardOverBot = overBot
                heard = fullHeard
                saying = ""
                onPersonWords?(delta)
            case .settledUserTurn(let overBot):
                userHasSpoken = true
                flushPendingNotes()
                heardOverBot = overBot
                heard = ""
            case .outputDelta(let delta):
                if !delta.isEmpty {
                    lastResponseSpoke = true
                    saying += delta
                }
            case .outputDone(let transcript):
                if !transcript.isEmpty {
                    lastResponseSpoke = true
                    saying = transcript
                }
            }
        }
    }

    private func finish(_ reason: VoiceLiveCall.EndReason, userInitiated: Bool) {
        if case .ended = state, socket == nil, audioIO == nil { return }
        _ = startupGate.noteClosed()
        resumeReadyWaiter(throwing: CancellationError())
        receiveTask?.cancel()
        receiveTask = nil
        sendAudioTask?.cancel()
        sendAudioTask = nil
        keepAliveTask?.cancel()
        keepAliveTask = nil
        let ws = socket
        socket = nil
        if let ws {
            Task { await ws.close() }
        }
        audioIO?.stop()
        audioIO = nil
        pendingNotes = []
        pendingGreeting = nil
        pendingSessionUpdate = nil
        inputLevel = 0
        outputLevel = 0
        isSpeaking = false
        let wasActive = state == .live || state == .connecting || state == .reconnecting
        state = .ended(reason)
        if wasActive && !userInitiated {
            onEnded?(reason)
        }
    }
}
