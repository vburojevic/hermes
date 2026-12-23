@preconcurrency import AVFoundation
import Foundation
import HermesKit
import os
import Synchronization
@preconcurrency import WebRTC

/// One sentence from a live engine in one voice (`docs/voice.md` §6): the engine's own session,
/// opened for the sentence and closed as soon as it has been said. What is sent, what counts as
/// said and what gives the session back is HermesKit's `LiveVoicePreviewEngine`; this holds only
/// what needs WebRTC and the speakers.
@MainActor
final class LiveVoicePreviewPlayer {
    private nonisolated static let logger = Logger(subsystem: "co.caffeinatedcode.hermes", category: "voice-preview")

    /// Every preview's live sessions, so one waits for the last to be given back, whichever page
    /// asked for it.
    private static let sessions = LivePreviewSessions()

    private let engine: LiveVoicePreviewEngine
    private let backend: BackendClient

    /// `releaseSupport` hears whether the gateway can give a live session back.
    init(backend: BackendClient, profile: String?, releaseSupport: @escaping @MainActor @Sendable (Bool) -> Void) {
        self.backend = backend
        engine = LiveVoicePreviewEngine(
            backend: backend, profile: profile, allowLocalHosts: Self.allowsLocalHosts(backend),
            sessions: Self.sessions,
            release: { id in
                do {
                    _ = try await backend.releaseVoiceLiveSession(engine: .gptLive, releaseID: id, profile: profile)
                    await releaseSupport(true)
                } catch {
                    if case BackendClient.Failure.http(404, _) = error { await releaseSupport(false) }
                    Self.logger.error("voice-live release failed: \((error as NSError).domain, privacy: .public) \((error as NSError).code)")
                }
            })
    }

    /// `text` in `voice`. Nil when it was already heard while it was made: on the Mac, WebRTC plays
    /// GPT-Live itself and gives the app no audio to keep. `onSpeaking` runs when that starts.
    func sample(
        engine wanted: VoiceLiveEngine, voice: String, text: String, onSpeaking: @escaping @MainActor @Sendable () -> Void
    ) async throws -> VoicePreview.Clip? {
        guard wanted == .gptLive else {
            #if DEBUG
            // The loopback calls nobody (`docs/voice.md` §4.2), so neither does a preview.
            if RealtimeLoopback.isOn { throw VoiceLiveError.noAnswer(wanted) }
            #endif
            return try await engine.sample(engine: wanted, voice: voice, text: text)
        }
        #if DEBUG
        let loopback = VoiceLiveLoopbackPolicy.resolve(
            loopbackEnabled: RealtimeLoopback.isOn, mockHandshakeEnabled: RealtimeLoopback.allowsMockHandshake,
            backendURL: backend.baseURL)
        if let loopback, loopback != .mockHandshakeThenLocal { throw VoiceLiveError.noAnswer(.gptLive) }
        #endif
        #if os(macOS)
        let lease = try await AudioCoordinator.shared.acquire(.playback, owner: "voice-preview")
        defer { Task { await AudioCoordinator.shared.release(lease) } }
        #endif
        let peer = GPTLivePreviewPeer()
        defer { peer.hangUp() }
        let sdp = try await peer.offer()
        try Task.checkCancellation()
        return try await engine.withGPTLiveSession(sdp: sdp, hangUp: { await peer.hangUp() }) { answer in
            try await LiveVoicePreviewEngine.within(.seconds(20)) {
                try await peer.hear(text, answer: answer, onSpeaking: onSpeaking)
            }
        }
    }

    /// The mock's vendors are on this machine; only a Debug build that was launched against it may
    /// call them (`TalkSession`), or speak through its stand-in for OpenAI.
    static func allowsLocalHosts(_ backend: BackendClient) -> Bool {
        #if DEBUG
        let raw = ProcessInfo.processInfo.environment["HERMES_BOOTSTRAP_BACKEND"]
            ?? UserDefaults.standard.string(forKey: "HERMES_BOOTSTRAP_BACKEND")
        return VoiceLiveLocalHostPolicy.allows(
            isDebug: true, backendURL: backend.baseURL, bootstrapBackendURL: raw.flatMap(BackendLink.normalizedURL(from:)))
        #else
        return false
        #endif
    }
}

/// The WebRTC side of a GPT-Live preview. It sends no sound of the person's: on iPhone and iPad an
/// audio device of its own feeds silence and keeps what GPT-Live says; on the Mac the microphone
/// track is off, and WebRTC plays the sentence.
@MainActor
private final class GPTLivePreviewPeer: NSObject {
    private enum Event: Sendable {
        case opened, lost
        case message(Data)
        case heard(VoicePreview.SentenceMeter.Phase)
    }

    private let events: AsyncStream<Event>
    nonisolated private let report: AsyncStream<Event>.Continuation
    #if os(iOS)
    private let recorder: SentenceAudioDevice
    #else
    private var levels: Task<Void, Never>?
    #endif
    private var factory: RTCPeerConnectionFactory?
    private var connection: RTCPeerConnection?
    private var channel: RTCDataChannel?
    private var wire = VoiceLiveProtocol.live
    private var gathered: CheckedContinuation<Void, Never>?
    private var didClose = false
    private var isHungUp = false
    #if DEBUG
    private var loopback: RealtimeLoopback?
    #endif

    override init() {
        let (events, report) = AsyncStream.makeStream(of: Event.self)
        self.events = events
        self.report = report
        #if os(iOS)
        recorder = SentenceAudioDevice { report.yield(.heard($0)) }
        #endif
        super.init()
    }

    func offer() async throws -> String {
        RTCInitializeSSL()
        #if os(iOS)
        let factory = RTCPeerConnectionFactory(encoderFactory: nil, decoderFactory: nil, audioDevice: recorder)
        #else
        let factory = RTCPeerConnectionFactory(encoderFactory: nil, decoderFactory: nil)
        #endif
        self.factory = factory
        let configuration = RTCConfiguration()
        configuration.sdpSemantics = .unifiedPlan
        configuration.bundlePolicy = .maxBundle
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        guard let connection = factory.peerConnection(with: configuration, constraints: constraints, delegate: self) else {
            throw RealtimeTalk.Failure.couldNotConnect
        }
        self.connection = connection
        // GPT-Live wants an audio track from the caller, even one that stays silent.
        if sendsTrack {
            let track = factory.audioTrack(with: factory.audioSource(with: constraints), trackId: "microphone")
            #if os(macOS)
            track.isEnabled = false
            #endif
            connection.add(track, streamIds: ["talk"])
        }
        channel = connection.dataChannel(forLabel: "oai-events", configuration: RTCDataChannelConfiguration())
        channel?.delegate = self
        let offer = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<RTCSessionDescription, any Error>) in
            connection.offer(for: constraints) { description, error in
                if let description {
                    continuation.resume(returning: description)
                } else {
                    continuation.resume(throwing: error ?? RealtimeTalk.Failure.couldNotConnect)
                }
            }
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            connection.setLocalDescription(offer) { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
        await waitForIceGathering(connection)
        guard let sdp = connection.localDescription?.sdp else { throw RealtimeTalk.Failure.couldNotConnect }
        return sdp
    }

    /// Has GPT-Live say `text`, and returns when it has: the clip, or nil where it was played.
    func hear(
        _ text: String, answer: VoiceLiveWebRTCAnswer, onSpeaking: @MainActor @Sendable () -> Void
    ) async throws -> VoicePreview.Clip? {
        guard !isHungUp, let connection else { throw CancellationError() }
        wire = answer.wire
        var sdp = answer.sdp
        #if DEBUG
        if RealtimeLoopback.isOn, let offer = connection.localDescription?.sdp {
            let loopback = RealtimeLoopback()
            self.loopback = loopback
            sdp = try await loopback.answer(offer)
        }
        #endif
        let description = RTCSessionDescription(type: .answer, sdp: sdp)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            connection.setRemoteDescription(description) { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
        for await event in events {
            switch event {
            case .opened:
                #if os(macOS)
                send(VoiceLiveWire.encode(.object(["type": .string("session.input_audio.mute")]), protocol: wire))
                #endif
                send(LiveVoicePreviewEngine.gptLiveSentenceEvents(text: text, protocol: wire))
                listen()
            case .lost:
                throw VoiceLiveError.noAnswer(.gptLive)
            case .message(let data):
                try check(data)
            case .heard(.speaking):
                onSpeaking()
            case .heard(.silent):
                throw VoicePreview.Failure.noAudio
            case .heard(.finished):
                close()
                #if os(iOS)
                return try recorder.clip()
                #else
                return nil
                #endif
            case .heard(.waiting):
                break
            }
        }
        // The stream only ends early for a stopped preview.
        throw CancellationError()
    }

    /// Asks GPT-Live to end the session, then takes the connection down once that has gone out.
    func hangUp() {
        guard !isHungUp else { return }
        close()
        isHungUp = true
        report.finish()
        #if os(macOS)
        levels?.cancel()
        #endif
        gathered?.resume()
        gathered = nil
        Task {
            try? await Task.sleep(for: .milliseconds(300))
            tearDown()
        }
    }

    private func close() {
        guard !didClose else { return }
        didClose = true
        #if os(macOS)
        // What it says after the sentence isn't part of the preview.
        for case let track as RTCAudioTrack in connection?.receivers.compactMap(\.track) ?? [] { track.isEnabled = false }
        #endif
        send(VoiceLiveWire.encode(.object(["type": .string("session.close")]), protocol: wire))
    }

    private func tearDown() {
        channel?.delegate = nil
        channel?.close()
        channel = nil
        connection?.close()
        connection = nil
        factory = nil
        #if DEBUG
        loopback?.close()
        loopback = nil
        #endif
    }

    /// The Mac's loopback runs without the microphone (`RealtimeTalk`).
    private var sendsTrack: Bool {
        #if DEBUG && os(macOS)
        !RealtimeLoopback.isOn
        #else
        true
        #endif
    }

    private func send(_ frames: [JSONValue]) {
        guard let channel, channel.readyState == .open else { return }
        for frame in frames {
            guard let data = try? JSONEncoder().encode(frame) else { continue }
            channel.sendData(RTCDataBuffer(data: data, isBinary: false))
        }
    }

    private func check(_ data: Data) throws {
        guard let raw = try? JSONValue.decode(data) else { return }
        let event = VoiceLiveWire.decode(raw)
        switch event["type"]?.stringValue {
        case "error", "session.error":
            throw VoiceLiveError.refused(event["error"]?["message"]?.stringValue ?? event["message"]?.stringValue
                ?? String(localized: "GPT-Live couldn't say the sentence."))
        case "session.closed":
            throw VoiceLiveError.noAnswer(.gptLive)
        default:
            break
        }
    }

    // MARK: Hearing it

    private func listen() {
        #if os(iOS)
        recorder.keep()
        #else
        levels = Task { [weak self] in
            var meter = VoicePreview.SentenceMeter()
            var last = meter.phase
            let start = ContinuousClock.now
            var tick = start
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard let sound = await self?.isSpeaking(since: start) else { return }
                let now = ContinuousClock.now
                let phase = meter.hear(sound: sound, for: (now - tick) / .seconds(1))
                tick = now
                if phase != last { self?.report.yield(.heard(phase)) }
                last = phase
            }
        }
        #endif
    }

    #if os(macOS)
    /// Whether GPT-Live is being heard now, by the level WebRTC reports (0…1).
    private func isSpeaking(since start: ContinuousClock.Instant) async -> Bool {
        guard let connection, !isHungUp else { return false }
        #if DEBUG
        // The Mac's loopback is silent: two seconds stand in for the sentence.
        if RealtimeLoopback.isOn { return ContinuousClock.now - start < .seconds(2) }
        #endif
        let report = await withCheckedContinuation { (continuation: CheckedContinuation<RTCStatisticsReport, Never>) in
            connection.statistics { continuation.resume(returning: $0) }
        }
        return report.statistics.values.contains {
            $0.type == "inbound-rtp" && (($0.values["audioLevel"] as? NSNumber)?.floatValue ?? 0) > 0.01
        }
    }
    #endif

    private func waitForIceGathering(_ connection: RTCPeerConnection) async {
        guard connection.iceGatheringState != .complete else { return }
        await withCheckedContinuation { continuation in
            gathered = continuation
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(400))
                self?.didGather()
            }
        }
    }

    private func didGather() {
        gathered?.resume()
        gathered = nil
    }
}

extension GPTLivePreviewPeer: RTCPeerConnectionDelegate {
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    nonisolated func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {}

    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {
        // "Disconnected" can mend itself; the time limit covers one that doesn't.
        if newState == .failed || newState == .closed { report.yield(.lost) }
    }

    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {
        guard newState == .complete else { return }
        Task { @MainActor in self.didGather() }
    }
}

extension GPTLivePreviewPeer: RTCDataChannelDelegate {
    nonisolated func dataChannelDidChangeState(_ dataChannel: RTCDataChannel) {
        switch dataChannel.readyState {
        case .open: report.yield(.opened)
        case .closed: report.yield(.lost)
        default: break
        }
    }

    nonisolated func dataChannel(_ dataChannel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
        report.yield(.message(buffer.data))
    }
}

#if os(iOS)
/// WebRTC's audio device for a preview: it feeds silence, plays nothing and keeps the sentence it
/// is given, so no microphone, permission or audio session is involved. The clip plays afterwards
/// through `ClipPlayer`, like every other preview.
nonisolated private final class SentenceAudioDevice: NSObject, RTCAudioDevice, @unchecked Sendable {
    private static let rate: Double = 48_000
    private static let frames = 480

    private struct State {
        var delegate: (any RTCAudioDeviceDelegate)?
        var initialized = false
        var playoutInitialized = false
        var playing = false
        var recordingInitialized = false
        var recording = false
        var thread: Thread?
        /// Nil until the sentence has been asked for.
        var sentence: VoicePreview.SentenceRecording?
    }

    private let state = Mutex(State())
    private let onPhase: @Sendable (VoicePreview.SentenceMeter.Phase) -> Void

    init(onPhase: @escaping @Sendable (VoicePreview.SentenceMeter.Phase) -> Void) {
        self.onPhase = onPhase
    }

    /// Starts keeping what is heard.
    func keep() {
        state.withLock { $0.sentence = VoicePreview.SentenceRecording(sampleRate: Int(Self.rate)) }
    }

    func clip() throws -> VoicePreview.Clip {
        guard let sentence = state.withLock({ $0.sentence }) else { throw VoicePreview.Failure.noAudio }
        return try sentence.clip()
    }

    var deviceInputSampleRate: Double { Self.rate }
    var inputIOBufferDuration: TimeInterval { 0.01 }
    var inputNumberOfChannels: Int { 1 }
    var inputLatency: TimeInterval { 0 }
    var deviceOutputSampleRate: Double { Self.rate }
    var outputIOBufferDuration: TimeInterval { 0.01 }
    var outputNumberOfChannels: Int { 1 }
    var outputLatency: TimeInterval { 0 }
    var isInitialized: Bool { state.withLock { $0.initialized } }
    var isPlayoutInitialized: Bool { state.withLock { $0.playoutInitialized } }
    var isPlaying: Bool { state.withLock { $0.playing } }
    var isRecordingInitialized: Bool { state.withLock { $0.recordingInitialized } }
    var isRecording: Bool { state.withLock { $0.recording } }

    func initialize(with delegate: any RTCAudioDeviceDelegate) -> Bool {
        state.withLock {
            $0.delegate = delegate
            $0.initialized = true
        }
        return true
    }

    func terminateDevice() -> Bool {
        state.withLock {
            $0.thread?.cancel()
            $0.thread = nil
            $0.delegate = nil
            $0.initialized = false
        }
        return true
    }

    func initializePlayout() -> Bool {
        state.withLock { $0.playoutInitialized = true }
        return true
    }

    func startPlayout() -> Bool {
        state.withLock { $0.playing = true }
        startThread()
        return true
    }

    func stopPlayout() -> Bool {
        state.withLock { $0.playing = false }
        return true
    }

    func initializeRecording() -> Bool {
        state.withLock { $0.recordingInitialized = true }
        return true
    }

    func startRecording() -> Bool {
        state.withLock { $0.recording = true }
        startThread()
        return true
    }

    func stopRecording() -> Bool {
        state.withLock { $0.recording = false }
        return true
    }

    private func startThread() {
        state.withLock { state in
            guard state.thread == nil else { return }
            let thread = Thread { [weak self] in self?.run() }
            thread.name = "Voice preview"
            thread.qualityOfService = .userInteractive
            state.thread = thread
            thread.start()
        }
    }

    /// Ten milliseconds at a time, on the clock WebRTC expects a sound card to keep.
    private func run() {
        let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Self.rate, channels: 1, interleaved: true)!
        guard let silence = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(Self.frames)),
              let heard = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(Self.frames)),
              let samples = heard.int16ChannelData?[0], let zeros = silence.int16ChannelData?[0] else { return }
        silence.frameLength = AVAudioFrameCount(Self.frames)
        heard.frameLength = AVAudioFrameCount(Self.frames)
        zeros.update(repeating: 0, count: Self.frames)
        var sample = 0
        var last = VoicePreview.SentenceMeter.Phase.waiting
        while !Thread.current.isCancelled {
            let tick = Date.now
            let (delegate, recording, playing) = state.withLock { ($0.delegate, $0.recording, $0.playing) }
            var flags = AudioUnitRenderActionFlags()
            var timestamp = AudioTimeStamp()
            timestamp.mSampleTime = Double(sample)
            timestamp.mFlags = .sampleTimeValid
            if recording, let delegate {
                _ = delegate.deliverRecordedData(&flags, &timestamp, 1, UInt32(Self.frames), silence.audioBufferList, nil, nil)
            }
            if playing, let delegate {
                _ = delegate.getPlayoutData(&flags, &timestamp, 0, UInt32(Self.frames), heard.mutableAudioBufferList)
                let slice = Data(bytes: samples, count: Self.frames * MemoryLayout<Int16>.size)
                let phase = state.withLock { $0.sentence?.append(slice) } ?? .waiting
                if phase != last { onPhase(phase) }
                last = phase
            }
            sample += Self.frames
            let wait = 0.01 - Date.now.timeIntervalSince(tick)
            if wait > 0 { Thread.sleep(forTimeInterval: wait) }
        }
    }
}
#endif
