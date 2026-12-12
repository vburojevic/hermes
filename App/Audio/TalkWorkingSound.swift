@preconcurrency import AVFoundation
import Foundation
import HermesKit

/// Talk's quiet working sound (`docs/voice.md` §4.2), made here rather than shipped: a low, soft
/// pulse and a lighter tick (`WorkingCue` decides when). It plays on its own player in the call's
/// engine, so the echo canceller has it, and stopping it never touches the Bot's voice or the
/// other cues. While it sounds, and just after, Talk's ears skip the microphone (`isSounding`), so
/// it can't be taken for the person.
@MainActor
final class TalkWorkingSound {
    private var chain: AudioPlayerChain?
    /// Until when (system uptime) the sound, and its echo, may reach the microphone.
    private var soundingUntil: TimeInterval = 0

    /// The echo of the last sound can still be arriving this long after it ends.
    private static let tail: TimeInterval = 0.15

    var isSounding: Bool { ProcessInfo.processInfo.systemUptime < soundingUntil }

    func play(_ sound: WorkingCue.Sound, on graph: AudioGraph) {
        if let chain, !graph.contains(chain) { self.chain = nil }
        if chain == nil { chain = try? graph.makePlayer(format: SpokenPlayer.format) }
        guard let chain, let buffer = Self.buffer(for: sound) else { return }
        let seconds = Double(buffer.frameLength) / buffer.format.sampleRate
        soundingUntil = ProcessInfo.processInfo.systemUptime + seconds + Self.tail
        chain.schedule(buffer)
        try? chain.play()
    }

    /// Silent at once: someone spoke, or the work ended.
    func stop() {
        chain?.stop()
        soundingUntil = 0
    }

    func remove(from graph: AudioGraph?) {
        if let chain { graph?.removePlayer(chain) }
        chain = nil
        soundingUntil = 0
    }

    /// A pulse is a low hum that swells and fades (196 Hz, 0.16 s); a tick is short and higher
    /// (660 Hz, 30 ms). Both are well under the Bot's voice and the other cues.
    static func buffer(for sound: WorkingCue.Sound) -> AVAudioPCMBuffer? {
        let (frequency, seconds, volume): (Double, Double, Float) = switch sound {
        case .pulse: (196, 0.16, 0.05)
        case .tick: (660, 0.03, 0.035)
        }
        let format = SpokenPlayer.format
        let frames = AVAudioFrameCount(seconds * format.sampleRate)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames), let samples = buffer.floatChannelData?[0] else { return nil }
        buffer.frameLength = frames
        for index in 0..<Int(frames) {
            let progress = Double(index) / Double(frames)
            // A raised cosine: no click at either end.
            let envelope = 0.5 - 0.5 * cos(2 * .pi * progress)
            samples[index] = Float(sin(2 * .pi * frequency * Double(index) / format.sampleRate) * envelope) * volume
        }
        return buffer
    }
}
