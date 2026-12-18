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
final class RealtimeTalk: NSObject {
    enum State: Equatable {
        case idle
        case connecting
        case live
        case ended(String)
    }

    private(set) var state: State = .idle
    /// What GPT-Live heard, and what it's saying, from the transcript deltas.
    private(set) var heard = ""
    private(set) var saying = ""
    private(set) var isSpeaking = false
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
    /// The person's turn so far, once GPT-Live starts answering it, and whether it was heard
    /// over GPT-Live (`heardOverBot`). Its transcript can still be arriving.
    var onPersonTurn: ((String, Bool) -> Void)?
    /// Each piece of the person's transcript as it arrives.
    var onPersonWords: ((String) -> Void)?
    /// The person's last turn started while GPT-Live had been speaking for a while: a barge-in
    /// or its own echo, not a transcript arriving late for the turn it is answering.
    private(set) var heardOverBot = false
    /// The session ended or failed (its reason).
    var onEnded: ((String) -> Void)?

    @ObservationIgnored private var factory: RTCPeerConnectionFactory?
    @ObservationIgnored private var connection: RTCPeerConnection?
    @ObservationIgnored private var channel: RTCDataChannel?
    @ObservationIgnored private var iceGathered: CheckedContinuation<Void, Never>?
    @ObservationIgnored private var fragments: [(isUser: Bool, text: String, at: Date)] = []
    @ObservationIgnored private var eventNumber = 0
    @ObservationIgnored private var speakingSince: Date?
    /// When GPT-Live started speaking this time.
    @ObservationIgnored private var speakingStarted: Date?
    @ObservationIgnored private var levelWatch: Task<Void, Never>?
    #if DEBUG && os(iOS)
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
        let source = factory.audioSource(with: constraints)
        let track = factory.audioTrack(with: source, trackId: "microphone")
        connection.add(track, streamIds: ["talk"])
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
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            connection.setLocalDescription(offer) { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
        await waitForIceGathering(connection)
        guard let sdp = connection.localDescription?.sdp else { throw Failure.couldNotConnect }
        let answer: String
        #if DEBUG && os(iOS)
        if RealtimeLoopback.isOn {
            // `-HERMES_REALTIME_LOOPBACK YES`: a peer in the app answers instead of GPT-Live.
            let loopback = RealtimeLoopback()
            self.loopback = loopback
            answer = try await loopback.answer(sdp)
        } else {
            answer = try await backend.voiceLiveSession(offer: sdp, history: history, profile: profile)
        }
        #else
        answer = try await backend.voiceLiveSession(offer: sdp, history: history, profile: profile)
        #endif
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            connection.setRemoteDescription(RTCSessionDescription(type: .answer, sdp: answer)) { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
        startLevelWatch()
    }

    /// Asks GPT-Live to close (`session.close`), then tears down.
    func close() {
        if !send(.object(["type": .string("session.close")])) { finish("close_requested") }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            self?.finish("close_requested")
        }
    }

    // MARK: The conversation

    /// Quiet progress for the voice ("Hermes is working: running a command. Not done yet.").
    /// Whether all of it went: the caller tries again when the channel is open.
    @discardableResult
    func think(_ delegation: String?, _ text: String) -> Bool {
        let content = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !content.isEmpty else { return true }
        for chunk in RealtimeChunks.split(content, limit: Self.appendLimit) {
            let sent = send(.object([
                "type": .string("session.thinking.append"), "delegation_id": delegation.map(JSONValue.string) ?? .null,
                "event_id": .string(nextEventID("think")), "content": .string(chunk.trimmingCharacters(in: .whitespaces)),
            ]))
            guard sent else { return false }
        }
        return true
    }

    /// A result for the voice to say (it paraphrases). Answers how many characters of `text`
    /// went, so what the channel refused is sent again rather than lost.
    @discardableResult
    func speak(_ delegation: String, _ text: String) -> Int {
        var delivered = 0
        for chunk in RealtimeChunks.split(text, limit: Self.appendLimit) {
            let content = chunk.trimmingCharacters(in: .whitespacesAndNewlines)
            if !content.isEmpty {
                let sent = send(.object([
                    "type": .string("session.commentary.append"), "delegation_id": .string(delegation),
                    "event_id": .string(nextEventID("say")), "content": .string(content),
                ]))
                guard sent else {
                    Self.logger.notice("a result didn't reach the voice; it goes again when the channel is open")
                    return delivered
                }
            }
            delivered += chunk.count
        }
        return delivered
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
        guard let channel, channel.readyState == .open, let data = try? JSONEncoder().encode(event) else { return false }
        return channel.sendData(RTCDataBuffer(data: data, isBinary: false))
    }

    private func waitForIceGathering(_ connection: RTCPeerConnection) async {
        guard connection.iceGatheringState != .complete else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            iceGathered = continuation
            Task { [weak self] in
                // Trickle is fine: the vendor answers with the candidates it has.
                try? await Task.sleep(for: .seconds(2))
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
        guard let event = JSONValue.parse(Data(text.utf8)), let type = event["type"]?.stringValue else { return }
        switch type {
        case "session.started":
            state = .live
        case "session.input_transcript.delta", "session.output_transcript.delta":
            let isUser = type == "session.input_transcript.delta"
            let delta = event["delta"]?.stringValue ?? ""
            fragments.append((isUser, delta, .now))
            if fragments.count > 2000 { fragments.removeFirst(500) }
            if isUser {
                if heard.isEmpty { heardOverBot = isOverBot }
                heard += delta
                saying = ""
                onPersonWords?(delta)
            } else {
                if !heard.isEmpty { onPersonTurn?(heard, heardOverBot) }
                saying += delta
                heard = ""
            }
            #if os(iOS)
            if isUser {
                personSpoke = true
                _ = ears.heard(HeardWords(volatile: heard), at: ProcessInfo.processInfo.systemUptime)
            }
            #endif
        case "session.delegation.created":
            guard let id = event["delegation"]?["id"]?.stringValue else { return }
            let (prompt, context) = delegationPrompt()
            heard = ""
            onDelegation?(id, prompt, context)
        case "error":
            let code = event["error"]?["code"]?.stringValue ?? ""
            // Late appends after our own close are expected.
            guard code != "context_injection_incomplete" else { return }
            Self.logger.error("realtime error \(code, privacy: .public)")
        case "session.closed":
            finish(event["reason"]?.stringValue ?? "closed")
        default:
            break
        }
    }

    /// The transcript of a turn often arrives after GPT-Live has started answering it, so only
    /// words that start once it has spoken for 2.5 s count as said over it.
    private var isOverBot: Bool {
        guard isSpeaking, let speakingStarted else { return false }
        return Date.now.timeIntervalSince(speakingStarted) > 2.5
    }

    /// What the person said last (the turn's text) and the spoken exchange of the last 5
    /// minutes, at most 80 fragments (Hermes Desktop's `delegationPrompt`).
    private func delegationPrompt() -> (String, String) {
        let recent = fragments.filter { Date.now.timeIntervalSince($0.at) < 300 }.suffix(80)
        var turns: [(isUser: Bool, text: String)] = []
        for fragment in recent {
            if let last = turns.last, last.isUser == fragment.isUser {
                turns[turns.count - 1].text += fragment.text
            } else {
                turns.append((fragment.isUser, fragment.text))
            }
        }
        let prompt = (turns.last(where: \.isUser)?.text ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let context = VoiceTurn.context(turns)
        return (prompt.isEmpty ? String(context.suffix(400)) : prompt, context)
    }

    private func finish(_ reason: String) {
        guard state != .ended(reason), state != .idle || connection != nil else { return }
        levelWatch?.cancel()
        channel?.close()
        connection?.close()
        channel = nil
        connection = nil
        #if DEBUG && os(iOS)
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
        if wasLive { onEnded?(reason) }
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
        Task { @MainActor in self.finish("connection_lost") }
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
            Task { @MainActor in if self.state == .connecting { self.state = .live } }
        case .closed:
            Task { @MainActor in self.finish("connection_lost") }
        default:
            break
        }
    }

    nonisolated func dataChannel(_ dataChannel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
        guard !buffer.isBinary, let text = String(data: buffer.data, encoding: .utf8) else { return }
        Task { @MainActor in self.handle(text) }
    }
}
