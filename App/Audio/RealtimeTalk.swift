@preconcurrency import AVFoundation
import Foundation
import HermesKit
import Observation
import os
@preconcurrency import WebRTC

/// Talk's Realtime engine (`docs/voice.md` §4.1): WebRTC from the device to OpenAI's GPT-Live,
/// set up through the gateway (`POST /api/audio/voice-live/session`, which holds the key). GPT-Live
/// listens, talks and handles overlap itself; when the person asks for something it delegates
/// (`session.delegation.created`), the app runs that as a Hermes turn, and the turn's progress and
/// reply go back on the `oai-events` channel (`session.thinking.append`,
/// `session.commentary.append`), as Hermes Desktop does.
///
/// On iPhone and iPad its audio runs through the coordinator's engine (`GraphAudioDevice`), so
/// voice processing removes the Bot from the microphone and the face moves with the real output,
/// and Talk's ears (`TalkEars`) keep the room out of what GPT-Live hears while it speaks: its own
/// barge-in would stop for a TV.
/// WebRTC's Mac SDK has no custom audio device: there it uses its own Core Audio module and echo
/// canceller, and the levels come from its statistics.
@MainActor
@Observable
final class RealtimeTalk: NSObject, LiveVoiceTransport {
    var engine: VoiceLiveEngine { .gptLive }
    private(set) var state: LiveVoiceTransportState = .idle
    /// What GPT-Live heard, and what it's saying, from the transcript deltas.
    private(set) var heard = ""
    private(set) var saying = ""
    private(set) var isSpeaking = false
    /// Whether the voice's last response said something aloud (used by `VoiceLiveDelegation`).
    private(set) var lastResponseSpoke = false
    /// Auth fallback reported by the session answer, if any.
    private(set) var authFallback: VoiceLiveAuthFallback?
    #if os(iOS)
    var outputLevel: Float { device?.outputLevel ?? 0 }
    var inputLevel: Float { device?.inputLevel ?? 0 }
    /// The room is as loud as the person (`TalkEars.isLoud`).
    private(set) var isLoudRoom = false
    @ObservationIgnored private var device: GraphAudioDevice?
    @ObservationIgnored private var ears = TalkEars()
    @ObservationIgnored private var hearing: Task<Void, Never>?
    /// The person said something since GPT-Live last spoke: their turn, for their level.
    @ObservationIgnored private var personSpoke = false
    #else
    private(set) var outputLevel: Float = 0
    private(set) var inputLevel: Float = 0
    /// WebRTC owns the Mac's microphone: there's nothing to hear the room with.
    var isLoudRoom: Bool { false }
    #endif

    /// The person asked for something: the delegation's id, what they said last and the recent
    /// spoken exchange (`voice_context`).
    var onDelegation: ((String, String, String) -> Void)?
    /// Tool call (`ask_hermes`, `steer_hermes`, `cancel_hermes`), if emitted on the channel.
    var onToolCall: ((String, String, JSONValue?) -> Void)?
    /// Fresh user speech began with a monotonic `utteranceID`.
    var onUserSpeechStarted: ((UInt64) -> Void)?
    /// The person's settled speech for `utteranceID` (nil when no verifiable `speech_started`
    /// onset preceded the transcript, so spoken approvals fail closed), and whether it was heard
    /// over GPT-Live (`heardOverBot`). Returns `true` if the speech was consumed.
    var onPersonTurn: ((UInt64?, String, Bool) -> Bool)?
    /// Each piece of the person's transcript as it arrives.
    var onPersonWords: ((String) -> Void)?
    /// Every spoken word, for the captions and the call's transcript (`docs/voice.md` §4.1b).
    var onTranscript: ((LiveVoiceCallTranscript.Event, Bool) -> Void)?
    /// Observed whether the gateway supports `POST /api/audio/voice-live/release`.
    var onReleaseSupportObserved: ((Bool) -> Void)?
    /// The person's last turn started while GPT-Live had been speaking for a while: a barge-in
    /// or its own echo, not a transcript arriving late for the turn it is answering.
    private(set) var heardOverBot = false
    /// The session ended or failed (classified end reason).
    var onEnded: ((VoiceLiveCall.EndReason) -> Void)?

    @ObservationIgnored private var factory: RTCPeerConnectionFactory?
    @ObservationIgnored private var connection: RTCPeerConnection?
    @ObservationIgnored private var channel: RTCDataChannel?
    @ObservationIgnored private var iceGathered: CheckedContinuation<Void, Never>?
    @ObservationIgnored private var eventNumber = 0
    @ObservationIgnored private var speakingSince: Date?
    /// When GPT-Live started speaking this time.
    @ObservationIgnored private var speakingStarted: Date?
    @ObservationIgnored private var levelWatch: Task<Void, Never>?
    /// Wire dialect negotiated by `POST /api/audio/voice-live/session` (`live` vs `frameless_bidi`).
    @ObservationIgnored private var wireProtocol: VoiceLiveProtocol = .live
    /// Nous-credit release handle to settle at hang-up (`POST /api/audio/voice-live/release`).
    @ObservationIgnored private var releaseID: String?
    @ObservationIgnored private var releaseBackend: BackendClient?
    @ObservationIgnored private var releaseProfile: String?
    /// Greeting from the session answer, spoken once when the channel opens.
    @ObservationIgnored private var pendingGreeting: String?
    /// Thinking notes are held until the person has spoken at least once.
    @ObservationIgnored private var userHasSpoken = false
    @ObservationIgnored private var pendingThinks: [(delegation: String?, text: String)] = []
    @ObservationIgnored private var closeRequested = false
    @ObservationIgnored private var startGeneration = 0
    @ObservationIgnored private var speechTracker = LiveSpeechTurnTracker()
    /// Set by `TalkSession` when the selected GPT-Live row runs on Nous credits, so an absent
    /// `release_id` on `POST session` records lack of `/release` support.
    var expectsNousRelease = false
    #if DEBUG
    @ObservationIgnored private var loopback: RealtimeLoopback?
    #endif
    static let logger = Logger(subsystem: "co.caffeinatedcode.hermes", category: "talk")

    /// GPT-Live keeps appended text to this many characters a message.
    static let appendLimit = 1400

    // MARK: Starting and ending

    /// Connects: the offer goes to the gateway, the answer comes back, audio flows. `history` is
    /// the recent chat as GPT-Live items.
    func start(graph: AudioGraph, backend: BackendClient, profile: String?, history: [JSONValue]) async throws {
        guard state == .idle else { return }
        startGeneration += 1
        let generation = startGeneration
        closeRequested = false
        userHasSpoken = false
        pendingThinks = []
        pendingGreeting = nil
        authFallback = nil
        wireProtocol = .live
        releaseID = nil
        releaseBackend = backend
        releaseProfile = profile
        speechTracker.reset()
        state = .connecting
        RTCInitializeSSL()
        #if os(iOS)
        let device = GraphAudioDevice(graph: graph)
        self.device = device
        let (frames, continuation) = AsyncStream<(TimeInterval, [Float])>.makeStream(bufferingPolicy: .bufferingNewest(64))
        device.onFrames { start, levels in continuation.yield((start, levels)) }
        hearing = Task { [weak self] in
            for await (start, levels) in frames { self?.hear(levels, from: start) }
        }
        let factory = RTCPeerConnectionFactory(encoderFactory: nil, decoderFactory: nil, audioDevice: device)
        #else
        let factory = RTCPeerConnectionFactory(encoderFactory: nil, decoderFactory: nil)
        #endif
        self.factory = factory
        let configuration = RTCConfiguration()
        configuration.sdpSemantics = .unifiedPlan
        configuration.bundlePolicy = .maxBundle
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        guard let connection = factory.peerConnection(with: configuration, constraints: constraints, delegate: self) else {
            throw Failure.couldNotConnect
        }
        self.connection = connection
        #if DEBUG && os(macOS)
        if !RealtimeLoopback.isOn {
            let source = factory.audioSource(with: constraints)
            let track = factory.audioTrack(with: source, trackId: "microphone")
            connection.add(track, streamIds: ["talk"])
        }
        #else
        let source = factory.audioSource(with: constraints)
        let track = factory.audioTrack(with: source, trackId: "microphone")
        connection.add(track, streamIds: ["talk"])
        #endif
        // The channel goes in before the offer, so its m-line is negotiated.
        let channelConfiguration = RTCDataChannelConfiguration()
        let channel = connection.dataChannel(forLabel: "oai-events", configuration: channelConfiguration)
        channel?.delegate = self
        self.channel = channel

        let offer = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<RTCSessionDescription, any Error>) in
            connection.offer(for: constraints) { description, error in
                if let description { continuation.resume(returning: description) } else { continuation.resume(throwing: error ?? Failure.couldNotConnect) }
            }
        }
        guard startGeneration == generation else { throw CancellationError() }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            connection.setLocalDescription(offer) { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
        guard startGeneration == generation else { throw CancellationError() }
        await waitForIceGathering(connection)
        guard startGeneration == generation else { throw CancellationError() }
        guard let sdp = connection.localDescription?.sdp else { throw Failure.couldNotConnect }
        let answerSDP: String
        #if DEBUG
        if let loopbackAction = VoiceLiveLoopbackPolicy.resolve(
            loopbackEnabled: RealtimeLoopback.isOn,
            mockHandshakeEnabled: RealtimeLoopback.allowsMockHandshake,
            backendURL: backend.baseURL
        ) {
            switch loopbackAction {
            case .isolatedLocalOnly:
                // Default `-HERMES_REALTIME_LOOPBACK YES`: zero network calls, never sending SDP
                // or chat history to any backend (`docs/development.md`).
                break
            case .mockHandshakeThenLocal:
                // Explicit mock-only opt-in against a verified local loopback host; propagate real
                // rejections instead of swallowing them.
                let answer = try await requestSession(sdp: sdp, history: history, backend: backend, profile: profile)
                apply(answer)
            case .refusedNonMockHost:
                throw VoiceLiveError.noAnswer(.gptLive)
            }
            let loopback = RealtimeLoopback()
            self.loopback = loopback
            answerSDP = try await loopback.answer(sdp)
        } else {
            let answer = try await requestSession(sdp: sdp, history: history, backend: backend, profile: profile)
            answerSDP = answer.sdp
            apply(answer)
        }
        #else
        let answer = try await requestSession(sdp: sdp, history: history, backend: backend, profile: profile)
        answerSDP = answer.sdp
        apply(answer)
        #endif
        guard startGeneration == generation else {
            releaseSessionIfNeeded()
            throw CancellationError()
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            connection.setRemoteDescription(RTCSessionDescription(type: .answer, sdp: answerSDP)) { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
        guard startGeneration == generation else {
            releaseSessionIfNeeded()
            throw CancellationError()
        }
        startLevelWatch()
    }

    private func requestSession(sdp: String, history: [JSONValue], backend: BackendClient, profile: String?) async throws -> VoiceLiveWebRTCAnswer {
        let request = VoiceLiveRequest(engine: .gptLive, sdp: sdp, history: history)
        let answer = try await backend.voiceLiveSession(request, profile: profile)
        guard case .webRTC(let webRTC) = answer else { throw VoiceLiveError.noAnswer(.gptLive) }
        return webRTC
    }

    private func apply(_ answer: VoiceLiveWebRTCAnswer) {
        wireProtocol = answer.wire
        releaseID = answer.releaseID
        authFallback = answer.authFallback
        pendingGreeting = answer.greeting.isEmpty ? nil : answer.greeting
        if answer.releaseID != nil {
            onReleaseSupportObserved?(true)
        } else if expectsNousRelease || answer.authFallback?.to == .nous {
            onReleaseSupportObserved?(false)
        }
    }

    /// Asks GPT-Live to close (`session.close`), releases any Nous session, then tears down.
    func close() {
        closeRequested = true
        startGeneration += 1
        releaseSessionIfNeeded()
        if !send(.object(["type": .string("session.close")])) { finish(.closed, userInitiated: true) }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            self?.finish(.closed, userInitiated: true)
        }
    }

    // MARK: The conversation

    /// Quiet progress for the voice ("Status (do not read out): …"), held until the person speaks.
    func sendSystemNote(_ text: String, delegationID: String?) {
        let content = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !content.isEmpty else { return }
        guard userHasSpoken else {
            if pendingThinks.count >= 8 { pendingThinks.removeFirst() }
            pendingThinks.append((delegationID, content))
            return
        }
        sendThinkingNow(delegationID, content)
    }

    func think(_ delegation: String?, _ text: String) {
        sendSystemNote(text, delegationID: delegation)
    }

    /// A result or ask for the voice to say aloud.
    @discardableResult
    func speakVerbatim(_ text: String, delegationID: String?) -> Bool {
        guard channel?.readyState == .open else { return false }
        var ok = true
        for chunk in RealtimeChunks.split(text, limit: Self.appendLimit) {
            let content = chunk.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !content.isEmpty else { continue }
            var fields: [String: JSONValue] = [
                "type": .string("session.commentary.append"),
                "event_id": .string(nextEventID("say")),
                "content": .string(content),
            ]
            if let delegationID, !delegationID.isEmpty { fields["delegation_id"] = .string(delegationID) }
            if !send(.object(fields)) { ok = false }
        }
        return ok
    }

    func speak(_ delegation: String, _ text: String) {
        _ = speakVerbatim(text, delegationID: delegation)
    }

    /// GPT-Live client delegation has no OpenAI function-call item, so routine acknowledgements
    /// emit nothing and busy/error notes go through `VoiceLiveWire.gptClientDelegationEvents`.
    func sendToolOutput(callID: String, output: JSONValue, respond: Bool) {
        let frames = VoiceLiveWire.gptClientDelegationEvents(toolOutput: output, delegationID: callID, protocol: wireProtocol)
        for frame in frames {
            _ = sendRawFrame(frame)
        }
    }

    private func sendThinkingNow(_ delegation: String?, _ content: String) {
        for chunk in RealtimeChunks.split(content, limit: Self.appendLimit) {
            let trimmed = chunk.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            var fields: [String: JSONValue] = [
                "type": .string("session.thinking.append"),
                "event_id": .string(nextEventID("think")),
                "content": .string(trimmed),
            ]
            if let delegation, !delegation.isEmpty { fields["delegation_id"] = .string(delegation) }
            _ = send(.object(fields))
        }
    }

    private func flushPendingThinks() {
        guard userHasSpoken, !pendingThinks.isEmpty else { return }
        let queued = pendingThinks
        pendingThinks = []
        for item in queued { sendThinkingNow(item.delegation, item.text) }
    }

    private func markLive() {
        if state == .connecting { state = .live }
        if state == .live, let greeting = pendingGreeting {
            pendingGreeting = nil
            _ = speakVerbatim(greeting, delegationID: nil)
        }
    }

    /// Best-effort `POST /api/audio/voice-live/release` with a 25 s timeout when `release_id` was
    /// returned, so a Nous-credit call stops billing at hang-up.
    private func releaseSessionIfNeeded() {
        guard let id = releaseID, let backend = releaseBackend else { return }
        let profile = releaseProfile
        releaseID = nil
        releaseBackend = nil
        releaseProfile = nil
        Task {
            let releaseTask = Task {
                try await backend.releaseVoiceLiveSession(engine: .gptLive, releaseID: id, profile: profile)
            }
            let timeoutTask = Task {
                try? await Task.sleep(for: .seconds(25))
                releaseTask.cancel()
            }
            do {
                _ = try await releaseTask.value
            } catch {
                if case BackendClient.Failure.http(404, _) = error {
                    onReleaseSupportObserved?(false)
                }
                let failure = error as NSError
                Self.logger.error("voice-live release failed: \(failure.domain, privacy: .public) \(failure.code)")
            }
            timeoutTask.cancel()
        }
    }

    func setMuted(_ muted: Bool) {
        #if os(iOS)
        device?.isMuted = muted
        #endif
        send(.object(["type": .string(muted ? "session.input_audio.mute" : "session.input_audio.unmute"), "event_id": .string(nextEventID(muted ? "mute" : "unmute"))]))
    }

    /// The engine restarted: after a media services reset the playout node is made again.
    func engineRestarted() {
        #if os(iOS)
        device?.engineRestarted()
        #endif
    }

    // MARK: Internals

    enum Failure: LocalizedError {
        case couldNotConnect

        var errorDescription: String? { String(localized: "Realtime couldn't connect.") }
    }

    private func nextEventID(_ prefix: String) -> String {
        eventNumber += 1
        return "\(prefix)_\(eventNumber)"
    }

    @discardableResult
    private func send(_ event: JSONValue) -> Bool {
        var sentAll = true
        for frame in VoiceLiveWire.encode(event, protocol: wireProtocol) {
            if !sendRawFrame(frame) { sentAll = false }
        }
        return sentAll
    }

    @discardableResult
    private func sendRawFrame(_ frame: JSONValue) -> Bool {
        guard let channel, channel.readyState == .open,
              let data = try? JSONEncoder().encode(frame) else { return false }
        return channel.sendData(RTCDataBuffer(data: data, isBinary: false))
    }

    private func waitForIceGathering(_ connection: RTCPeerConnection) async {
        guard connection.iceGatheringState != .complete else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            iceGathered = continuation
            Task { [weak self] in
                // Trickle is fine: Desktop caps ICE gathering at 400 ms.
                try? await Task.sleep(for: .milliseconds(400))
                self?.resumeIceWait()
            }
        }
    }

    private func resumeIceWait() {
        iceGathered?.resume()
        iceGathered = nil
    }

    /// GPT-Live is speaking while its audio is loud, or was in the last 0.4 s.
    private func startLevelWatch() {
        levelWatch = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                #if os(macOS)
                await self.readLevels()
                #endif
                let loud = self.outputLevel > 0.12
                if loud { self.speakingSince = .now }
                let speaking = self.speakingSince.map { Date.now.timeIntervalSince($0) < 0.4 } ?? false
                if speaking != self.isSpeaking {
                    self.isSpeaking = speaking
                    self.speakingStarted = speaking ? .now : nil
                    #if os(iOS)
                    self.speakingChanged(speaking)
                    #endif
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    #if os(iOS)
    /// The microphone's 20 ms levels: the ears learn the room and the person, and the gate gets
    /// their threshold.
    private func hear(_ levels: [Float], from start: TimeInterval) {
        // The Bot's level as the face shows it (0…1 over −50…0 dB), back in dBFS.
        let bot = isSpeaking && outputLevel > 0 ? outputLevel * 50 - 50 : nil
        for (index, level) in levels.enumerated() {
            _ = ears.frame(level: level, at: start + Double(index) * 0.02, botLevel: bot)
        }
        device?.nearThreshold = ears.nearThreshold
        if ears.isLoud != isLoudRoom {
            isLoudRoom = ears.isLoud
            let ceiling = Int(ears.ceiling.rounded()), person = Int((ears.personLevel ?? 0).rounded())
            Self.logger.info("realtime: \(self.isLoudRoom ? "loud room" : "room quieter", privacy: .public): ceiling \(ceiling) dB, person \(person) dB")
        }
    }

    /// GPT-Live started or stopped: the person's turn before it teaches the ears how loud they
    /// are, and the gate shuts on the room while it talks.
    private func speakingChanged(_ speaking: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        if speaking {
            ears.botAnswered(at: now)
            ears.turnEnded(at: now, sent: personSpoke)
            personSpoke = false
            ears.botStarted(at: now, saying: saying)
            let person = ears.personLevel.map { "\(Int($0.rounded())) dB" } ?? "not known yet"
            Self.logger.info("realtime: gate at \(Int(self.ears.nearThreshold.rounded())) dB while it speaks, floor \(Int(self.ears.floor.rounded())) dB, person \(person, privacy: .public)")
        } else {
            _ = ears.botStopped(at: now)
            Self.logger.info("realtime: it stopped speaking, the gate is open")
        }
    }
    #endif

    #if os(macOS)
    /// The audio levels WebRTC reports (0…1 linear), as the meters show them.
    private func readLevels() async {
        guard let connection else { return }
        let report = await withCheckedContinuation { (continuation: CheckedContinuation<RTCStatisticsReport, Never>) in
            connection.statistics { continuation.resume(returning: $0) }
        }
        var output: Float = 0
        var input: Float = 0
        for stats in report.statistics.values {
            guard let level = (stats.values["audioLevel"] as? NSNumber)?.floatValue else { continue }
            if stats.type == "inbound-rtp" { output = level }
            if stats.type == "media-source" { input = level }
        }
        outputLevel = AudioLevel.normalised(rms: output)
        inputLevel = AudioLevel.normalised(rms: input)
    }
    #endif

    private func handle(_ text: String) {
        guard let raw = JSONValue.parse(Data(text.utf8)) else { return }
        let event = VoiceLiveWire.decode(raw)
        guard let type = event["type"]?.stringValue else { return }
        // Before the approval gate reads it, which drops words that no longer belong to an
        // answer: the transcript keeps them.
        if let words = LiveVoiceCallTranscript.Event(voiceLive: raw) { onTranscript?(words, isOverBot) }
        switch type {
        case "session.started":
            markLive()
        case "input_audio_buffer.speech_started",
             "session.input_transcript.delta",
             "session.output_transcript.delta",
             "session.delegation.created":
            let actions = speechTracker.ingest(
                rawEvent: raw,
                isOverBot: isOverBot,
                onPersonTurn: { [weak self] verifiedUID, spoken, overBot in
                    guard let self else { return false }
                    self.heard = ""
                    return self.onPersonTurn?(verifiedUID, spoken, overBot) ?? false
                }
            )
            for action in actions {
                switch action {
                case .speechStarted(let uid):
                    onUserSpeechStarted?(uid)
                case .userWords(let delta, let fullHeard, let overBot):
                    userHasSpoken = true
                    lastResponseSpoke = false
                    flushPendingThinks()
                    heardOverBot = overBot
                    heard = fullHeard
                    saying = ""
                    onPersonWords?(delta)
                    #if os(iOS)
                    personSpoke = true
                    _ = ears.heard(HeardWords(volatile: heard), at: ProcessInfo.processInfo.systemUptime)
                    #endif
                case .outputDelta(let delta):
                    if !delta.isEmpty { lastResponseSpoke = true }
                    saying += delta
                case .delegate(let id):
                    userHasSpoken = true
                    flushPendingThinks()
                    if let (prompt, context) = speechTracker.delegationPrompt(now: .now) {
                        onDelegation?(id, prompt, context)
                    }
                }
            }
        case "response.function_call_arguments.done":
            guard let name = event["name"]?.stringValue, let callID = event["call_id"]?.stringValue else { return }
            userHasSpoken = true
            flushPendingThinks()
            onToolCall?(name, callID, event["arguments"])
        case "delegation.ignored":
            break
        case "error":
            let code = event["error"]?["code"]?.stringValue ?? ""
            // Late appends after our own close are expected.
            guard code != "context_injection_incomplete" else { return }
            Self.logger.error("realtime error \(code, privacy: .public)")
        case "session.closed":
            let reason = Self.classifyCloseReason(event["reason"]?.stringValue)
            finish(reason, userInitiated: closeRequested)
        default:
            break
        }
    }

    private static func classifyCloseReason(_ raw: String?) -> VoiceLiveCall.EndReason {
        switch raw?.lowercased() {
        case "session_limit", "session_expired": .sessionLimit
        case "closed", "normal", "close_requested", nil: .closed
        default: .connectionLost
        }
    }

    /// The transcript of a turn often arrives after GPT-Live has started answering it, so only
    /// words that start once it has spoken for 2.5 s count as said over it.
    private var isOverBot: Bool {
        guard isSpeaking, let speakingStarted else { return false }
        return Date.now.timeIntervalSince(speakingStarted) > 2.5
    }

    private func finish(_ reason: VoiceLiveCall.EndReason, userInitiated: Bool) {
        guard state != .ended(reason), state != .idle || connection != nil else { return }
        releaseSessionIfNeeded()
        levelWatch?.cancel()
        levelWatch = nil
        channel?.close()
        connection?.close()
        channel = nil
        connection = nil
        pendingThinks = []
        pendingGreeting = nil
        #if DEBUG
        loopback?.close()
        loopback = nil
        #endif
        #if os(iOS)
        hearing?.cancel()
        hearing = nil
        device?.onFrames(nil)
        device?.shutDown()
        device = nil
        #endif
        factory = nil
        let wasLive = state == .live || state == .connecting
        state = .ended(reason)
        resumeIceWait()
        if wasLive && !userInitiated { onEnded?(reason) }
    }
}

extension RealtimeTalk: RTCPeerConnectionDelegate {
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    nonisolated func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {}

    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {
        guard newState == .failed || newState == .disconnected || newState == .closed else { return }
        Task { @MainActor in self.finish(.connectionLost, userInitiated: self.closeRequested) }
    }

    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {
        guard newState == .complete else { return }
        Task { @MainActor in self.resumeIceWait() }
    }
}

extension RealtimeTalk: RTCDataChannelDelegate {
    nonisolated func dataChannelDidChangeState(_ dataChannel: RTCDataChannel) {
        switch dataChannel.readyState {
        case .open:
            // Connected: GPT-Live hears from now on (its `session.started` may come later).
            Task { @MainActor in self.markLive() }
        case .closed:
            Task { @MainActor in self.finish(.connectionLost, userInitiated: self.closeRequested) }
        default:
            break
        }
    }

    nonisolated func dataChannel(_ dataChannel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
        guard !buffer.isBinary, let text = String(data: buffer.data, encoding: .utf8) else { return }
        Task { @MainActor in self.handle(text) }
    }
}
