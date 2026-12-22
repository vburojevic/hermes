@preconcurrency import AVFoundation
import Foundation
import HermesKit
import HermesMarkdown
import NaturalLanguage
import Observation
import os

/// Turns one sentence into audio. The Bot's gateway voice and the device's voice both do.
/// Nonisolated: a voice's work runs on its own queues, and a requirement left to the app's default
/// main-actor isolation makes the closures it builds main-actor ones, which trap off main.
nonisolated protocol SentenceVoice: Sendable {
    /// Audio for `text`, in order; the stream ends when the sentence has been synthesised.
    func audio(for text: String) -> AsyncThrowingStream<AVAudioPCMBuffer, any Error>
}

/// The device's own voice (`docs/voice.md` §3: offline, or when the gateway can't speak):
/// `AVSpeechSynthesizer` rendered into buffers with `write(_:toBufferCallback:)`, so it plays on
/// the coordinator's engine (Talk's echo canceller hears it) instead of its own output.
nonisolated final class DeviceVoice: SentenceVoice, @unchecked Sendable {
    private let synthesizer = AVSpeechSynthesizer()
    private let language: String?
    private static let logger = Logger(subsystem: "co.caffeinatedcode.hermes", category: "audio")
    /// The synthesizer's calls run here, never on Swift's own threads: the speech service can hold
    /// a call for seconds (in the Simulator, for good), and every thread held there is one fewer
    /// for the rest of the app. A serial queue holds one at most.
    private let queue = DispatchQueue(label: "co.caffeinatedcode.hermes.device-voice", qos: .userInitiated)

    /// Instant: the best voice is looked up on its own queue, because the list of voices can take
    /// seconds to come (a call froze on it). Sentences never wait for it: until it's there, the
    /// default voice reads.
    init(language: String?) {
        self.language = language
        Self.lookUpVoice(for: language)
    }

    func audio(for text: String) -> AsyncThrowingStream<AVAudioPCMBuffer, any Error> {
        let (stream, continuation) = AsyncThrowingStream<AVAudioPCMBuffer, any Error>.makeStream()
        let language = language
        // Written to on the queue and stopped from the stream's termination: both are calls
        // AVSpeechSynthesizer takes from any thread.
        nonisolated(unsafe) let synthesizer = synthesizer
        // For the log: how much audio came, and when the synthesizer was asked for it.
        let count = OSAllocatedUnfairLock(initialState: 0)
        let asked = OSAllocatedUnfairLock<Duration?>(initialState: nil)
        let started = ContinuousClock.now
        let work = DispatchWorkItem { @Sendable in
            let utterance = AVSpeechUtterance(string: text)
            utterance.voice = Self.readyVoice(for: language)
            utterance.prefersAssistiveTechnologySettings = true
            asked.withLock { $0 = ContinuousClock.now - started }
            synthesizer.write(utterance) { @Sendable buffer in
                guard let pcm = buffer as? AVAudioPCMBuffer, pcm.frameLength > 0 else {
                    // A zero-length buffer ends the utterance.
                    continuation.finish()
                    return
                }
                count.withLock { $0 += 1 }
                continuation.yield(pcm)
            }
        }
        continuation.onTermination = { reason in
            work.cancel()
            let ended = if case .finished = reason { "ended" } else { "given up on" }
            let buffers = count.withLock { $0 }
            let written = asked.withLock { $0 }.map(Self.milliseconds) ?? -1
            Self.logger.debug("device voice: \(buffers) buffers, \(ended, privacy: .public) after \(Self.milliseconds(ContinuousClock.now - started)) ms, asked at \(written) ms")
            // Given up on (a stop, or the sentence's deadline): the synthesizer stops too, or it
            // keeps writing into a stream nobody reads and the next sentence waits behind it.
            if case .cancelled = reason { synthesizer.stopSpeaking(at: .immediate) }
        }
        queue.async(execute: work)
        return stream
    }

    private static func milliseconds(_ duration: Duration) -> Int64 {
        let parts = duration.components
        return parts.seconds * 1000 + parts.attoseconds / 1_000_000_000_000_000
    }

    /// Voices found, by language code: the lookup is slow, the answer doesn't change in a session.
    private static let found = OSAllocatedUnfairLock<[String: AVSpeechSynthesisVoice?]>(initialState: [:])
    /// The lookup's speech calls run here, never on the main thread or Swift's own threads: the
    /// list of voices can take seconds to come.
    private static let lookups = DispatchQueue(label: "co.caffeinatedcode.hermes.device-voice-lookup", qos: .utility)

    /// The person's language ("en-US"), from Foundation: the speech service's own
    /// `currentLanguageCode()` can wait on it for good (in the Simulator it never answered).
    private static var current: String {
        Locale.preferredLanguages.first ?? Locale.current.identifier(.bcp47)
    }

    private static func code(for language: String?) -> String {
        language ?? String(current.prefix(2))
    }

    /// The best voice for a language if it has been found, otherwise nil (the default voice).
    /// Called on the voice's queue.
    private static func readyVoice(for language: String?) -> AVSpeechSynthesisVoice? {
        let code = code(for: language)
        return found.withLock { $0[code] } ?? nil
    }

    /// Finds the best installed voice for a language, once: Premium, then Enhanced, then the
    /// default; the person's region first.
    private static func lookUpVoice(for language: String?) {
        lookups.async { @Sendable in
            let started = ContinuousClock.now
            let current = DeviceVoice.current
            let code = language ?? String(current.prefix(2))
            guard found.withLock({ $0[code] }) == nil else { return }
            let candidates = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix(code) }
            let best = candidates.max { lhs, rhs in
                if lhs.quality != rhs.quality { return lhs.quality.rawValue < rhs.quality.rawValue }
                return (lhs.language == current ? 1 : 0) < (rhs.language == current ? 1 : 0)
            }
            let voice = best ?? AVSpeechSynthesisVoice(language: current)
            found.withLock { $0[code] = .some(voice) }
            logger.debug("device voice: \(candidates.count) voices found after \(milliseconds(ContinuousClock.now - started)) ms")
        }
    }

    /// The language a reply is written in ("en", "hr"), for the device voice.
    static func language(of text: String) -> String? {
        NLLanguageRecognizer.dominantLanguage(for: text)?.rawValue
    }
}

/// Plays sentences one after another through a player on the coordinator's engine, fetching the
/// next ones while one plays (`docs/voice.md` §3, §4.2). It knows which sentence is playing (the
/// reply lights it up) and how loud it is (the Bot's face moves with it).
@MainActor
@Observable
final class SpokenPlayer {
    /// The sentence being heard, by its place in what was queued.
    var current: Int? { queue.current }
    private(set) var isSpeaking = false {
        didSet { if isSpeaking != oldValue { onSpeaking?(isSpeaking) } }
    }
    private(set) var isPaused = false
    /// The level of what's playing, 0…1, about 30 times a second while speaking.
    private(set) var level: Float = 0
    /// The sentences queued, read and to read.
    var queued: [SpokenSentence] { queue.sentences }
    /// What's been said of the reply being heard, and its next sentence.
    var heardReply: (said: ArraySlice<SpokenSentence>, next: SpokenSentence?)? { queue.heardReply }
    /// Where reading is in them, and which sentence the voice is asked for next.
    private var queue = SpokenQueue()
    /// When the first audio of the current run started playing (for the latency overlay).
    private(set) var startedAt: Date?
    /// Lowered while Talk checks whether the person is talking over it (`TalkEars`).
    private(set) var isDucked = false

    var rate: Float = 1 {
        didSet { chain?.rate = rate }
    }

    /// Only run the 30 Hz audio metering loop while a UI meter actually observes `level` (Talk),
    /// never during `ListenPlayer` playback where nothing reads audio levels.
    @ObservationIgnored var meteringEnabled: Bool {
        didSet {
            guard meteringEnabled != oldValue else { return }
            if meteringEnabled {
                if isSpeaking, !isPaused { startMetering() }
            } else {
                metering?.cancel()
                metering = nil
                if level != 0 { level = 0 }
            }
        }
    }

    /// Called when everything queued has played.
    @ObservationIgnored var onFinished: (() -> Void)?
    /// Called when a sentence starts playing.
    @ObservationIgnored var onSentence: ((Int) -> Void)?
    /// Called when sound starts or stops (barge-in listens only while it plays).
    @ObservationIgnored var onSpeaking: ((Bool) -> Void)?
    /// Called when the gateway's voice failed and the device's took over, with why
    /// (`docs/voice.md` §6.1: the setup says so until it works again).
    @ObservationIgnored var onFellBack: ((String) -> Void)?

    @ObservationIgnored private var voice: any SentenceVoice
    /// The voice that takes over when `voice` fails, once: after that there's nothing behind it.
    @ObservationIgnored private var fallback: (any SentenceVoice)?
    @ObservationIgnored private let graph: AudioGraph
    @ObservationIgnored private var chain: AudioPlayerChain?
    @ObservationIgnored private var fetching: Task<Void, Never>?
    @ObservationIgnored private var metering: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    /// Whether all is queued, and what's queued while a stop fades out, read once it has: a
    /// barge-in's session has let go of the reply it talked over by then, so what still comes is
    /// the next thing to say.
    @ObservationIgnored private var hold = SpokenHold()
    @ObservationIgnored private let converter = PCMConverter()
    @ObservationIgnored private var ramp: Task<Void, Never>?
    /// About −14 dB: clearly yielding, still there if it was only the room.
    static let duckedVolume: Float = 0.2
    static let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24_000, channels: 1, interleaved: false)!
    static let logger = Logger(subsystem: "co.caffeinatedcode.hermes", category: "audio")

    init(graph: AudioGraph, voice: any SentenceVoice, fallback: (any SentenceVoice)? = nil, meteringEnabled: Bool = false) {
        self.graph = graph
        self.voice = voice
        self.fallback = fallback
        self.meteringEnabled = meteringEnabled
    }

    /// Adds sentences to read after the ones queued.
    func enqueue(_ sentences: [SpokenSentence]) {
        let now = hold.enqueue(sentences)
        guard !now.isEmpty else { return }
        queue.append(now)
        pump()
    }

    /// Nothing more will be queued: finish when the last sentence has played.
    func finishInput() {
        if hold.finishInput() { finishIfDone() }
    }

    func pause() {
        guard isSpeaking, !isPaused else { return }
        chain?.pause()
        isPaused = true
        metering?.cancel()
        metering = nil
        if level != 0 { level = 0 }
    }

    func resume() {
        guard isPaused else { return }
        try? chain?.play()
        isPaused = false
        startMetering()
    }

    /// Lowers the voice at once while Talk listens for words (`TalkEars`), or brings it back.
    func duck(_ on: Bool) {
        guard on != isDucked else { return }
        isDucked = on
        ramp?.cancel()
        guard let chain else { return }
        let from = chain.volume
        let target: Float = on ? Self.duckedVolume : 1
        // Down in 60 ms, so it yields as you start; back up gently.
        let seconds = on ? 0.06 : 0.2
        ramp = Task {
            for step in 1...6 {
                guard !Task.isCancelled else { return }
                chain.volume = from + (target - from) * Float(step) / 6
                try? await Task.sleep(for: .seconds(seconds / 6))
            }
        }
    }

    /// What it's reading and the sentences either side: what its echo could carry.
    var textAround: String {
        guard !queued.isEmpty else { return "" }
        let middle = min(current ?? queued.count - 1, queued.count - 1)
        return queued[max(0, middle - 1)...min(queued.count - 1, middle + 1)].map(\.text).joined(separator: " ")
    }

    /// Stops and forgets what's queued. `fade` is barge-in's 80 ms fade.
    func stop(fade: Bool = false) async {
        hold.beginStop()
        defer { readHeld() }
        generation += 1
        fetching?.cancel()
        fetching = nil
        metering?.cancel()
        metering = nil
        ramp?.cancel()
        ramp = nil
        if fade, let chain, chain.isPlaying {
            await chain.fadeOut(over: 0.08)
        } else {
            chain?.stop()
        }
        chain?.volume = 1
        isDucked = false
        queue.reset()
        _ = converter.flush()
        isSpeaking = false
        isPaused = false
        level = 0
        startedAt = nil
    }

    /// Stops from this moment, fading out: anything queued before the fade begins waits for it
    /// rather than going into the queue the stop forgets (a barge-in, `docs/voice.md` §11).
    func stopNow(fade: Bool) {
        hold.beginStop()
        Task {
            await stop(fade: fade)
            readHeld()
        }
    }

    /// A stop is done: when it was the last, reads what was queued meanwhile.
    private func readHeld() {
        guard let released = hold.endStop() else { return }
        if !released.sentences.isEmpty {
            queue.append(released.sentences)
            pump()
        }
        if released.inputDone { finishIfDone() }
    }

    /// Lets the player go (the role ended).
    func tearDown() {
        generation += 1
        hold.reset()
        fetching?.cancel()
        metering?.cancel()
        if let chain { graph.removePlayer(chain) }
        chain = nil
        isSpeaking = false
        level = 0
    }

    /// The engine restarted (a route change, or a media services reset that took the player with
    /// it): what was scheduled is gone, so read on from the sentence that was playing.
    func engineRestarted() {
        if let chain, !graph.contains(chain) {
            self.chain = nil
            metering?.cancel()
            metering = nil
        }
        guard let current else {
            // Nothing being heard: what's scheduled next starts the player again (`scheduleBuffer`).
            Self.logger.notice("engine restarted between sentences")
            return
        }
        // Held until the stop below is done, ahead of anything queued meanwhile; and if Talk
        // already said the reply is all queued, it still finishes (the phase waited for good).
        // Ignored while a stop is already under way (a barge-in fade or an earlier restart).
        guard hold.restart(remaining: Array(queued[current...])) else {
            Self.logger.notice("engine restarted while stopping: ignored")
            return
        }
        Self.logger.notice("engine restarted: reading again from the sentence that was playing")
        Task {
            await stop()
            readHeld()
        }
    }

    // MARK: Internals

    private func pump() {
        guard fetching == nil else { return }
        let generation = generation
        fetching = Task { [weak self] in
            // Fetch ahead of what's being heard, but not too far: a sentence ending pumps again.
            while let self, generation == self.generation, let index = self.queue.takeNextToFetch() {
                await self.fetch(index, generation: generation)
            }
            guard let self, generation == self.generation else { return }
            self.fetching = nil
            self.finishIfDone()
        }
    }

    private func fetch(_ index: Int, generation: Int) async {
        let text = queued[index].text
        // The first sentence plays as its audio arrives: that's the latency people hear.
        let streams = index == 0 || current == nil
        var read = await listen(to: voice, saying: text, sentence: index, streams: streams, generation: generation)
        guard generation == self.generation else { return }
        switch SpokenFetch.after(buffers: read.count, heardAny: read.heardAny, failed: read.failure != nil, text: text, canFallBack: fallback != nil) {
        case .play:
            break
        case .fallBack(let readAgain):
            Self.log("voice failed for a sentence, the device's voice takes over", read.failure ?? SpokenVoiceFailure.noAudio)
            // The gateway voice failed: this sentence and the rest of the call use the device's
            // voice. It's the last voice there is: trying it twice for a sentence kept the reply
            // waiting twice as long.
            guard let fallback else { break }
            voice = fallback
            self.fallback = nil
            onFellBack?(Self.failureSentence(read.failure ?? SpokenVoiceFailure.noAudio))
            guard readAgain else {
                read.buffers = []
                break
            }
            let again = await listen(to: fallback, saying: text, sentence: index, streams: false, generation: generation)
            guard generation == self.generation else { return }
            read.buffers = again.buffers
            if let failure = again.failure {
                Self.log("the device's voice failed too, sentence skipped", failure)
            } else if again.count == 0, SpokenFetch.isSpeakable(text) {
                Self.log("the device's voice failed too, sentence skipped", SpokenVoiceFailure.noAudio)
            }
        case .skip:
            Self.log("voice failed for a sentence, sentence skipped", read.failure ?? SpokenVoiceFailure.noAudio)
        }
        // Always ends the sentence, with a frame of silence when nothing came: a sentence that
        // never ended held the queue, and nothing more of the call was read.
        schedule(read.buffers, sentence: index, last: true, generation: generation)
    }

    /// Reads one sentence from a voice, within its deadline (`SpokenDeadline`): a voice that
    /// stops answering is given up on, and counts as failed.
    private func listen(to voice: any SentenceVoice, saying text: String, sentence: Int, streams: Bool, generation: Int) async -> VoiceRead {
        let box = VoiceReadBox()
        let watch = DeadlineWatch(due: ContinuousClock.now.advanced(by: SpokenDeadline.firstAudio(characters: text.count)))
        let reading = Task { [weak self] in
            do {
                for try await buffer in voice.audio(for: text) {
                    watch.due = ContinuousClock.now.advanced(by: SpokenDeadline.betweenBuffers)
                    guard let self, generation == self.generation else { return }
                    box.read.count += 1
                    if streams {
                        self.schedule([buffer], sentence: sentence, last: false, generation: generation)
                        box.read.heardAny = true
                    } else {
                        box.read.buffers.append(buffer)
                    }
                }
            } catch {
                box.read.failure = error
            }
        }
        let watchdog = Task {
            while !Task.isCancelled {
                let due = watch.due
                if ContinuousClock.now >= due {
                    watch.expired = true
                    reading.cancel()
                    return
                }
                try? await Task.sleep(until: due, clock: .continuous)
            }
        }
        await withTaskCancellationHandler {
            await reading.value
        } onCancel: {
            reading.cancel()
        }
        watchdog.cancel()
        if watch.expired, box.read.failure == nil { box.read.failure = SpokenVoiceFailure.timedOut }
        return box.read
    }

    private static func log(_ what: String, _ error: any Error) {
        let failure = error as NSError
        logger.error("\(what, privacy: .public): \(failure.domain, privacy: .public) \(failure.code)")
    }

    /// Why the gateway's voice didn't speak, for the setup: the gateway's own words when it gave any.
    static func failureSentence(_ error: any Error) -> String {
        if case BackendClient.Failure.http(_, let message?) = error, !message.isEmpty {
            return String(localized: "the gateway's voice didn't answer (\(message))")
        }
        return String(localized: "the gateway's voice didn't answer")
    }

    private func schedule(_ buffers: [AVAudioPCMBuffer], sentence: Int, last: Bool, generation: Int) {
        var converted = buffers.compactMap { converter.convert($0, to: Self.format) }
        if last, let tail = converter.flush() { converted.append(tail) }
        guard let chain = ensureChain() else {
            // No player: nothing fetched can be heard. Move on, so later sentences (and replies)
            // get their own try instead of waiting for this one to end.
            dropUnplayable()
            return
        }
        if converted.isEmpty, last {
            // Nothing more to hear: a frame of silence marks where the sentence ends.
            let silence = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: 1)!
            silence.frameLength = 1
            converted = [silence]
        }
        for (offset, buffer) in converted.enumerated() {
            guard scheduleBuffer(buffer, chain: chain, sentence: sentence, last: last && offset == converted.count - 1, generation: generation) else {
                return
            }
        }
    }

    @discardableResult
    private func scheduleBuffer(_ buffer: AVAudioPCMBuffer, chain: AudioPlayerChain, sentence: Int, last: Bool, generation: Int) -> Bool {
        if current == nil { begin(sentence) }
        chain.schedule(buffer) { [weak self] in
            guard last else { return }
            Task { @MainActor in self?.sentenceEnded(sentence, generation: generation) }
        }
        if !chain.isPlaying, !isPaused {
            do {
                try chain.play()
            } catch {
                // The engine didn't start (a route change it couldn't take): what's scheduled
                // never plays and never ends. Let this player go and move on.
                Self.log("player didn't start", error)
                dropUnplayable()
                return false
            }
            if startedAt == nil { startedAt = .now }
            startMetering()
        }
        isSpeaking = true
        return true
    }

    /// Nothing fetched so far can be heard (no player, or it wouldn't start): forget the player
    /// and count those sentences heard, so the next ones get a fresh player and the call goes on.
    private func dropUnplayable() {
        Self.logger.error("sentences dropped: the player can't play")
        generation += 1
        fetching?.cancel()
        fetching = nil
        metering?.cancel()
        metering = nil
        if let chain {
            chain.stop()
            graph.removePlayer(chain)
        }
        chain = nil
        _ = converter.flush()
        queue.skipFetched()
        isSpeaking = false
        level = 0
        // Later in this turn, not inside the schedule that found it: the fetch loop that called
        // it has to wind down first.
        Task { [weak self] in
            self?.pump()
            self?.finishIfDone()
        }
    }

    private func begin(_ sentence: Int) {
        if queue.begin(sentence) { onSentence?(sentence) }
    }

    private func sentenceEnded(_ sentence: Int, generation: Int) {
        guard generation == self.generation, current == sentence else { return }
        if let next = queue.ended(sentence) {
            // The next one is already on its way (or queued in the player).
            onSentence?(next)
        } else {
            // Caught up: quiet until more is queued (Talk's reply still streaming, or its next
            // reply) or done.
            isSpeaking = false
            level = 0
            metering?.cancel()
            metering = nil
        }
        pump()
        finishIfDone()
    }

    private func finishIfDone() {
        guard hold.inputDone, current == nil, fetching == nil, queue.isFetched else { return }
        isSpeaking = false
        level = 0
        metering?.cancel()
        metering = nil
        startedAt = nil
        let finished = onFinished
        hold.finished()
        finished?()
    }

    private func ensureChain() -> AudioPlayerChain? {
        if let chain { return chain }
        do {
            chain = try graph.makePlayer(format: Self.format)
        } catch {
            let failure = error as NSError
            Self.logger.error("no player: \(failure.domain, privacy: .public) \(failure.code)")
        }
        chain?.rate = rate
        return chain
    }

    private func startMetering() {
        guard meteringEnabled, metering == nil else { return }
        metering = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, let chain = self.chain else { return }
                let level = chain.currentLevel
                if abs(level - self.level) > 0.01 { self.level = level }
                try? await Task.sleep(for: .milliseconds(33))
            }
        }
    }

}

/// Converts synthesiser audio to the player's format, keeping resampling state across the
/// buffers of a sentence so there are no clicks between them.
nonisolated final class PCMConverter {
    private var converter: AVAudioConverter?
    private var target: AVAudioFormat?

    func convert(_ buffer: AVAudioPCMBuffer, to format: AVAudioFormat) -> AVAudioPCMBuffer? {
        if buffer.format == format { return buffer }
        if converter == nil || converter?.inputFormat != buffer.format || target != format {
            converter = AVAudioConverter(from: buffer.format, to: format)
            converter?.primeMethod = .none
            if buffer.format.channelCount > 1, format.channelCount == 1 { converter?.channelMap = [0] }
            target = format
        }
        return run(input: buffer, endOfStream: false)
    }

    /// What the converter still holds at the end of a sentence.
    func flush() -> AVAudioPCMBuffer? {
        guard converter != nil else { return nil }
        let tail = run(input: nil, endOfStream: true)
        converter?.reset()
        return tail
    }

    private func run(input: AVAudioPCMBuffer?, endOfStream: Bool) -> AVAudioPCMBuffer? {
        guard let converter, let target else { return nil }
        let frames = Double(input?.frameLength ?? 512)
        let capacity = AVAudioFrameCount((frames * target.sampleRate / converter.inputFormat.sampleRate).rounded(.up)) + 64
        guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return nil }
        var supplied = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, status in
            if supplied || input == nil {
                status.pointee = endOfStream ? .endOfStream : .noDataNow
                return nil
            }
            supplied = true
            status.pointee = .haveData
            return input
        }
        return status == .error || output.frameLength == 0 ? nil : output
    }
}

/// What a voice gave for one sentence.
private struct VoiceRead {
    var buffers: [AVAudioPCMBuffer] = []
    var count = 0
    /// Some of it was scheduled as it came (the sentence streams).
    var heardAny = false
    var failure: (any Error)?
}

/// A sentence's reading, filled in as it goes.
private final class VoiceReadBox {
    var read = VoiceRead()
}

/// When a voice must have given its next audio by.
private final class DeadlineWatch {
    var due: ContinuousClock.Instant
    var expired = false

    init(due: ContinuousClock.Instant) {
        self.due = due
    }
}
