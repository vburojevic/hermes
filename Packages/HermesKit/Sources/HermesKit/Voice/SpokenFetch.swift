import Foundation

/// What the player does with a sentence once its voice is done with it (`docs/voice.md` §4.2).
/// Every sentence ends, whatever the voice did: one that never ended held the queue, and the rest
/// of the call was silent while its replies showed as text.
public enum SpokenFetch: Equatable, Sendable {
    /// Play what came: the sentence ends after it.
    case play
    /// The voice failed: the rest of the call uses the fallback voice, and this sentence is read
    /// again by it unless some of it was already heard.
    case fallBack(readAgain: Bool)
    /// No voice could say it: the sentence ends after whatever came, so reading goes on.
    case skip

    /// - Parameters:
    ///   - buffers: how much audio the voice gave.
    ///   - heardAny: some of it was already scheduled to play (the first sentence streams).
    ///   - failed: the voice threw, or missed its deadline.
    ///   - canFallBack: another voice is there to try.
    public static func after(buffers: Int, heardAny: Bool, failed: Bool, text: String, canFallBack: Bool) -> SpokenFetch {
        // A voice that answered with no audio for words it should have said failed too
        // (a speak-stream that sent `start` and `end` and nothing between).
        guard failed || (buffers == 0 && isSpeakable(text)) else { return .play }
        return canFallBack ? .fallBack(readAgain: !heardAny) : .skip
    }

    /// The sentence has something to say: a letter or a digit.
    public static func isSpeakable(_ text: String) -> Bool {
        text.unicodeScalars.contains { CharacterSet.alphanumerics.contains($0) }
    }
}

/// Why a voice didn't speak a sentence, for the log (domain and code).
public enum SpokenVoiceFailure: Error, Equatable, Sendable {
    /// No audio came in time (a stalled speak-stream, a synthesizer that never answered).
    case timedOut
    /// The voice finished without audio for words it should have said.
    case noAudio
}

/// How long a voice gets for a sentence before it counts as failed (`docs/voice.md` §4.2). A
/// stalled speak-stream used to keep the sentence waiting for good, and the call with it.
public enum SpokenDeadline {
    /// The first audio: longer sentences take longer to synthesise.
    public static func firstAudio(characters: Int) -> Duration {
        .milliseconds(Int(min(30, max(8, 0.12 * Double(characters))) * 1000))
    }

    /// Each further piece of audio.
    public static let betweenBuffers: Duration = .seconds(8)
}
