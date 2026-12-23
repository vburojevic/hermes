@preconcurrency import AVFoundation
import Foundation
import HermesKit
import Observation
import os

/// Gemini Live WebSocket PCM transport (`BidiGenerateContentConstrained`, `docs/voice.md` §4.1a).
///
/// Captures 16 kHz PCM16 mono and plays 24 kHz PCM16 mono through `LiveSocketAudioIO` on the
/// shared `AudioGraph` with hardware/OS voice processing (AEC) on iOS and macOS. Supports
/// `{setup: ...}` handshake, `scheduling: "SILENT"` tool responses, `[Task result]` /
/// `[Task status]` turns, `resume_handle` + `goAway` auto-reconnection (up to 4 attempts showing
/// `talkReconnecting` copy), and startup quota fallback (first `no_search: true`, then
/// `gemini-2.5-flash-native-audio-latest`).
@MainActor
@Observable
final class GeminiLiveTalk: LiveVoiceTransport {
    var engine: VoiceLiveEngine { .geminiLive }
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

    var supportsVerifiedSpokenAnswers: Bool { false }
    var recentSpokenContext: String { turnCoordinator.recentSpokenContext() }

    /// Allowed only in `#if DEBUG` when `VoiceLiveLocalHostPolicy` verified a mock-bootstrapped loopback backend.
    @ObservationIgnored var allowLocalHosts = false
    /// Optional pre-warmed grant consumed once on initial connect (never on resumption/fallback).
    @ObservationIgnored var prewarmedAnswer: VoiceLiveSocketAnswer?
    @ObservationIgnored var configuredModel: String = VoiceLiveEngine.geminiLive.defaultModel
    @ObservationIgnored var configuredVoice: String = VoiceLiveEngine.geminiLive.defaultVoice
    @ObservationIgnored var turnDetection: String = "balanced"
    @ObservationIgnored var googleSearch: Bool = false

    @ObservationIgnored private var socket: VendorWebSocket?
    @ObservationIgnored private var audioIO: LiveSocketAudioIO?
    @ObservationIgnored private var backend: BackendClient?
    @ObservationIgnored private var profile: String?
    @ObservationIgnored private var history: [JSONValue] = []
    @ObservationIgnored private var receiveTask: Task<Void, Never>?
    @ObservationIgnored private var sendAudioTask: Task<Void, Never>?
    @ObservationIgnored private var reconnectTask: Task<Void, Never>?
    @ObservationIgnored private var setupTimeoutTask: Task<Void, Never>?
    @ObservationIgnored private var turnCoordinator = GeminiTurnCoordinator()
    @ObservationIgnored private var speakingStarted: Date?
    @ObservationIgnored private var quotaFallback = GeminiQuotaFallback(
        model: VoiceLiveEngine.geminiLive.defaultModel,
        googleSearch: false
    )
    @ObservationIgnored private var reconnectPolicy = GeminiReconnectPolicy()
    @ObservationIgnored private var setupGate = GeminiSetupAttemptGate()
    @ObservationIgnored private var reconnectQueue = GeminiReconnectQueue()
    @ObservationIgnored private var resumeHandle: String?
    @ObservationIgnored private var sawGoAway = false
    @ObservationIgnored private var goAwayTimeLeft: String?
    @ObservationIgnored private var earlySetupCloseError: SetupCloseError?
    @ObservationIgnored private var setupWaiter: (attemptID: UInt64, continuation: CheckedContinuation<Void, any Error>)?
    @ObservationIgnored private var pendingGreeting: String?
    @ObservationIgnored private var userHasSpoken = false
    @ObservationIgnored private var toolCallNames: [String: String] = [:]
    @ObservationIgnored private var isMuted = false
    @ObservationIgnored private var closeRequested = false
    @ObservationIgnored private var startGeneration = 0

    static let logger = Logger(subsystem: "co.caffeinatedcode.hermes", category: "talk")
    private static let setupTimeoutSeconds: TimeInterval = 15

    func start(graph: AudioGraph, backend: BackendClient, profile: String?, history: [JSONValue]) async throws {
        guard state == .idle else { return }
        startGeneration += 1
        let generation = startGeneration
        closeRequested = false
        self.backend = backend
        self.profile = profile
        self.history = history
        userHasSpoken = false
        reconnectQueue.discardAll()
        pendingGreeting = nil
        toolCallNames = [:]
        resumeHandle = nil
        sawGoAway = false
        goAwayTimeLeft = nil
        setupGate.invalidateAll()
        earlySetupCloseError = nil
        authFallback = nil
        heard = ""
        saying = ""
        lastResponseSpoke = false
        heardOverBot = false
        turnCoordinator.reset()
        quotaFallback = GeminiQuotaFallback(model: configuredModel, googleSearch: googleSearch)
        reconnectPolicy = GeminiReconnectPolicy()
        state = .connecting

        var lastError: any Error = VoiceLiveError.noAnswer(.geminiLive)
        var connected = false

        while !connected {
            guard startGeneration == generation, !closeRequested else { throw CancellationError() }
            do {
                try await openAndSetupSocket(generation: generation, isResume: false)
                connected = true
            } catch {
                guard startGeneration == generation, !closeRequested else { throw CancellationError() }
                lastError = error
                let canRetry: Bool
                if case let closeError as SetupCloseError = error {
                    canRetry = GeminiQuotaFallback.isRetryableClose(code: closeError.code, reason: closeError.reason)
                } else {
                    canRetry = GeminiQuotaFallback.isRetryableError(error)
                }
                if canRetry && quotaFallback.advance() {
                    Self.logger.info("gemini-live falling back (noSearch=\(self.quotaFallback.noSearch, privacy: .public))")
                    continue
                }
                finish(.connectionLost, userInitiated: true)
                throw lastError
            }
        }

        guard startGeneration == generation, !closeRequested else {
            finish(.closed, userInitiated: true)
            throw CancellationError()
        }

        let io = LiveSocketAudioIO(
            graph: graph,
            inputSampleRate: GeminiLiveWire.inputSampleRate,
            outputSampleRate: GeminiLiveWire.defaultOutputSampleRate
        )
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
            guard startGeneration == generation, !closeRequested, self.audioIO === io else {
                throw CancellationError()
            }
            startAudioSendLoop(pcmStream, generation: generation)
        } catch {
            if startGeneration == generation { finish(.connectionLost, userInitiated: true) }
            throw error
        }

        // A reconnect that began during that wait sets the state itself.
        if state == .connecting {
            reconnectPolicy.noteConnected(isResume: false)
            state = .live
        }
        if let greeting = pendingGreeting {
            pendingGreeting = nil
            _ = speakVerbatim(greeting, delegationID: nil)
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
        guard !closeRequested else { return }
        let collapsed = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !collapsed.isEmpty else { return }
        guard userHasSpoken, setupGate.isReady, state == .live, socket != nil else {
            reconnectQueue.enqueueNote(collapsed)
            return
        }
        if let frame = GeminiLiveWire.taskStatusFrame(collapsed) {
            sendFrame(frame)
        }
    }

    @discardableResult
    func speakVerbatim(_ text: String, delegationID: String?) -> Bool {
        guard !closeRequested else { return false }
        if state == .reconnecting {
            reconnectQueue.enqueueResult(text)
            return true
        }
        guard socket != nil, setupGate.isReady, state == .live else { return false }
        guard let frame = GeminiLiveWire.taskResultFrame(text) else { return false }
        sendFrame(frame)
        return true
    }

    func sendToolOutput(callID: String, output: JSONValue, respond: Bool) {
        guard socket != nil, setupGate.isReady else { return }
        let name = toolCallNames.removeValue(forKey: callID) ?? VoiceLiveDelegation.Tool.ask.rawValue
        let frame = GeminiLiveWire.toolResponseFrame(callID: callID, name: name, output: output, respond: respond)
        sendFrame(frame)
    }

    // MARK: Connection & Reconnection

    private nonisolated struct SetupCloseError: Error, Sendable {
        let code: Int
        let reason: String?
    }

    private func openAndSetupSocket(generation: Int, isResume: Bool) async throws {
        guard let backend else { throw VoiceLiveError.noAnswer(.geminiLive) }

        let answer: VoiceLiveSocketAnswer
        if !isResume, !quotaFallback.noSearch, quotaFallback.model == configuredModel, let cached = prewarmedAnswer {
            prewarmedAnswer = nil
            answer = cached
        } else {
            let request = VoiceLiveRequest(
                engine: .geminiLive,
                history: isResume ? [] : history,
                model: quotaFallback.model,
                voice: configuredVoice,
                resumeHandle: isResume ? resumeHandle : nil,
                noSearch: quotaFallback.noSearch
            )
            let response = try await backend.voiceLiveSession(request, profile: profile, allowLocalHosts: allowLocalHosts)
            guard startGeneration == generation, !closeRequested else { throw CancellationError() }
            guard case .socket(let socketAnswer) = response else { throw VoiceLiveError.noAnswer(.geminiLive) }
            answer = socketAnswer
        }

        guard startGeneration == generation, !closeRequested else { throw CancellationError() }
        guard VoiceLiveHosts.allows(answer.url, engine: .geminiLive, allowLocal: allowLocalHosts) else {
            throw VoiceLiveError.hostNotAllowed(.geminiLive)
        }

        if !isResume {
            authFallback = answer.authFallback
            pendingGreeting = answer.greeting.isEmpty ? nil : answer.greeting
        }

        let ws: VendorWebSocket
        do {
            ws = try VendorWebSocket(answer: answer, allowLocalHosts: allowLocalHosts)
        } catch {
            throw VoiceLiveError.hostNotAllowed(.geminiLive)
        }
        let attemptID = setupGate.beginAttempt()
        resumeSetupWaiter(throwing: CancellationError())
        self.socket = ws
        self.earlySetupCloseError = nil
        self.sawGoAway = false
        self.goAwayTimeLeft = nil

        do {
            try await ws.connect()
        } catch {
            await ws.close()
            if self.socket === ws { self.socket = nil }
            guard startGeneration == generation, !closeRequested else { throw CancellationError() }
            let ns = error as NSError
            Self.logger.error("gemini-live connect failed: \(ns.domain, privacy: .public) \(ns.code)")
            throw VoiceLiveError.noAnswer(.geminiLive)
        }
        guard startGeneration == generation, !closeRequested, setupGate.currentAttemptID == attemptID, self.socket === ws else {
            await ws.close()
            if self.socket === ws { self.socket = nil }
            throw CancellationError()
        }

        // Start receive loop before sending `{setup: ...}` so `setupComplete` is captured immediately.
        startReceiveLoop(ws, generation: generation, attemptID: attemptID)

        let effectiveModel = answer.model ?? quotaFallback.model
        let effectiveVoice = answer.voice ?? configuredVoice
        let setup = GeminiLiveWire.setupFrame(
            model: effectiveModel,
            voice: effectiveVoice,
            turnDetection: turnDetection,
            googleSearch: googleSearch,
            noSearch: quotaFallback.noSearch,
            resumeHandle: isResume ? resumeHandle : nil
        )
        do {
            try await ws.send(setup)
            try await waitForSetupComplete(ws: ws, generation: generation, attemptID: attemptID)
            guard startGeneration == generation, !closeRequested,
                  setupGate.currentAttemptID == attemptID, setupGate.isReady,
                  self.socket === ws else {
                throw CancellationError()
            }
        } catch {
            setupTimeoutTask?.cancel()
            setupTimeoutTask = nil
            await ws.close()
            if self.socket === ws { self.socket = nil }
            throw error
        }
    }

    private func waitForSetupComplete(ws: VendorWebSocket, generation: Int, attemptID: UInt64) async throws {
        guard setupGate.currentAttemptID == attemptID else { throw CancellationError() }
        if setupGate.isReady { return }
        if let early = earlySetupCloseError { throw early }
        guard socket === ws else { throw VoiceLiveError.noAnswer(.geminiLive) }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            setupWaiter = (attemptID: attemptID, continuation: continuation)
            setupTimeoutTask?.cancel()
            setupTimeoutTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(Self.setupTimeoutSeconds))
                guard !Task.isCancelled,
                      let self,
                      self.startGeneration == generation,
                      self.socket === ws,
                      self.setupGate.shouldTimeout(attemptID: attemptID) else { return }
                self.resumeSetupWaiter(forAttempt: attemptID, throwing: VoiceLiveError.noAnswer(.geminiLive))
            }
        }
    }

    private func resumeSetupWaiter(forAttempt attemptID: UInt64? = nil, throwing error: (any Error)? = nil) {
        if let attemptID, setupWaiter?.attemptID != attemptID {
            return
        }
        setupTimeoutTask?.cancel()
        setupTimeoutTask = nil
        guard let waiter = setupWaiter else { return }
        setupWaiter = nil
        if let error {
            waiter.continuation.resume(throwing: error)
        } else {
            waiter.continuation.resume()
        }
    }

    private func startReceiveLoop(_ ws: VendorWebSocket, generation: Int, attemptID: UInt64) {
        receiveTask?.cancel()
        receiveTask = Task { [weak self] in
            for await event in ws.events() {
                guard let self, self.startGeneration == generation,
                      self.socket === ws, self.setupGate.currentAttemptID == attemptID else { return }
                switch event {
                case .message(let json):
                    self.handle(json, attemptID: attemptID)
                case .closed(let code, let reason):
                    self.socket = nil
                    if !self.setupGate.isReady {
                        let closeError = SetupCloseError(code: code, reason: reason)
                        self.earlySetupCloseError = closeError
                        self.resumeSetupWaiter(forAttempt: attemptID, throwing: closeError)
                        return
                    }
                    self.handleSocketClosed(code: code, reason: reason, generation: generation)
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
                guard let ws = self.socket, self.setupGate.isReady, self.state == .live else { continue }
                do {
                    try await ws.send(GeminiLiveWire.audioInputFrame(pcm16: chunk.data))
                } catch {
                    // Socket closed or reconnecting; the next connected socket resumes sending.
                    continue
                }
            }
        }
    }

    private func handleSocketClosed(code: Int, reason: String?, generation: Int) {
        guard startGeneration == generation else { return }
        let action = reconnectPolicy.nextAction(
            closeCode: code,
            closeReason: reason,
            sawGoAway: sawGoAway,
            goAwayTimeLeft: goAwayTimeLeft,
            hasResumeHandle: resumeHandle != nil,
            userInitiated: closeRequested
        )
        switch action {
        case .end(let endReason):
            finish(endReason, userInitiated: closeRequested)
        case .reconnect(let attempt, let delaySeconds):
            beginReconnect(attempt: attempt, delaySeconds: delaySeconds, generation: generation)
        }
    }

    private func beginReconnect(attempt: Int, delaySeconds: TimeInterval, generation: Int) {
        audioIO?.stopPlayback()
        setupGate.invalidateAll()
        resumeSetupWaiter(throwing: CancellationError())
        state = .reconnecting
        Self.logger.info("gemini-live reconnecting (attempt \(attempt) of \(GeminiReconnectPolicy.maxAttempts))")
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            if delaySeconds > 0 {
                try? await Task.sleep(for: .seconds(delaySeconds))
            }
            guard let self, self.startGeneration == generation, !self.closeRequested, !Task.isCancelled else { return }
            do {
                try await self.openAndSetupSocket(generation: generation, isResume: true)
                guard self.startGeneration == generation, !self.closeRequested else {
                    self.finish(.closed, userInitiated: true)
                    return
                }
                self.reconnectPolicy.noteConnected(isResume: true)
                self.state = .live
                self.flushReconnectQueue()
            } catch {
                guard self.startGeneration == generation, !self.closeRequested else { return }
                let ns = error as NSError
                Self.logger.error("gemini-live reconnect attempt \(attempt) failed: \(ns.domain, privacy: .public) \(ns.code)")
                if let classified = VoiceLiveError.classify(error) {
                    switch classified {
                    case .apiKeyRejected, .missingCredential, .hostNotAllowed:
                        self.finish(.connectionLost, userInitiated: self.closeRequested)
                        return
                    case .refused, .badRequest, .noAnswer:
                        break
                    }
                }
                self.handleSocketClosed(code: 1006, reason: nil, generation: generation)
            }
        }
    }

    // MARK: Event Handling

    private var isOverBot: Bool {
        guard isSpeaking, let speakingStarted else { return false }
        return Date.now.timeIntervalSince(speakingStarted) > 2.5
    }

    private func sendFrame(_ frame: JSONValue) {
        guard let ws = socket else { return }
        Task { [weak self] in
            do {
                try await ws.send(frame)
            } catch {
                guard let self, !self.closeRequested else { return }
                let ns = error as NSError
                Self.logger.error("gemini-live send failed: \(ns.domain, privacy: .public) \(ns.code)")
            }
        }
    }

    private func flushReconnectQueue() {
        guard setupGate.isReady, state == .live, socket != nil else { return }
        let drained = reconnectQueue.drainForFlush()
        for result in drained.results {
            if let frame = GeminiLiveWire.taskResultFrame(result) {
                sendFrame(frame)
            }
        }
        guard userHasSpoken else {
            for note in drained.notes { reconnectQueue.enqueueNote(note) }
            return
        }
        for note in drained.notes {
            if let frame = GeminiLiveWire.taskStatusFrame(note) {
                sendFrame(frame)
            }
        }
    }

    private func handle(_ json: JSONValue, attemptID: UInt64) {
        for event in GeminiLiveWire.decode(json) {
            // The captions and the call's transcript read every word (`docs/voice.md` §4.1b).
            if let words = LiveVoiceCallTranscript.Event(gemini: event) { onTranscript?(words, isOverBot) }
            switch event {
            case .setupComplete:
                if setupGate.complete(attemptID: attemptID) {
                    resumeSetupWaiter(forAttempt: attemptID)
                }

            case .sessionResumptionUpdate(let handle, let resumable):
                if resumable, let handle {
                    resumeHandle = handle
                }

            case .goAway(let timeLeft):
                sawGoAway = true
                goAwayTimeLeft = timeLeft

            case .interrupted:
                audioIO?.stopPlayback()

            case .inputTranscription(let text):
                if let update = turnCoordinator.appendUserWords(text, isOverBot: isOverBot) {
                    userHasSpoken = true
                    lastResponseSpoke = false
                    flushReconnectQueue()
                    heardOverBot = update.overBot
                    heard = update.fullHeard
                    saying = ""
                    onPersonWords?(text)
                }

            case .outputTranscription(let text):
                settleGeminiUserTurn()
                turnCoordinator.appendOutputWords(text)
                if !text.isEmpty {
                    lastResponseSpoke = true
                    saying = turnCoordinator.saying
                }

            case .outputAudio(let pcm16, let sampleRate):
                settleGeminiUserTurn()
                lastResponseSpoke = true
                audioIO?.enqueue(pcm16: pcm16, sampleRate: sampleRate)

            case .generationComplete, .turnComplete:
                break

            case .toolCall(let id, let name, let arguments):
                settleGeminiUserTurn()
                toolCallNames[id] = name
                userHasSpoken = true
                flushReconnectQueue()
                onToolCall?(name, id, arguments)

            case .toolCallCancellation(let ids):
                for id in ids {
                    toolCallNames.removeValue(forKey: id)
                }
            }
        }
    }

    private func settleGeminiUserTurn() {
        turnCoordinator.settleUserTurnIfNeeded { [weak self] verifiedUID, spoken, overBot in
            guard let self else { return false }
            self.heard = ""
            return self.onPersonTurn?(verifiedUID, spoken, overBot) ?? false
        }
    }

    private func finish(_ reason: VoiceLiveCall.EndReason, userInitiated: Bool) {
        if case .ended = state, socket == nil, audioIO == nil { return }
        setupGate.invalidateAll()
        resumeSetupWaiter(throwing: CancellationError())
        setupTimeoutTask?.cancel()
        setupTimeoutTask = nil
        reconnectTask?.cancel()
        reconnectTask = nil
        receiveTask?.cancel()
        receiveTask = nil
        sendAudioTask?.cancel()
        sendAudioTask = nil
        let ws = socket
        socket = nil
        if let ws {
            Task { await ws.close() }
        }
        audioIO?.stop()
        audioIO = nil
        reconnectQueue.discardAll()
        pendingGreeting = nil
        toolCallNames = [:]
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
