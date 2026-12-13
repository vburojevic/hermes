import Foundation

/// A call ending by voice, from the closing the person said to the moment it ends
/// (`docs/voice.md` §4.7). `EndCallIntent` says whether words are a closing; this decides which
/// words count, and what calls the ending off before it happens.
///
/// Only a settled turn starts an ending, never with the setting off and never on words heard while
/// the Bot spoke (its echo could say goodbye). The call then waits a moment before it ends. With
/// Realtime the transcript of a turn can still be arriving after GPT-Live starts answering it,
/// so more of the person's words, or a request GPT-Live passes on, call the ending off unless
/// the whole turn is still a closing: "Thanks, bye. Actually, check my calendar first" carries on.
public struct EndCallTracker: Sendable {
    /// A closing was heard and the call is waiting to end.
    public private(set) var isEnding = false
    /// Counts endings, so a wait that wakes after its ending was called off ends nothing.
    public private(set) var generation = 0
    /// The person's turn as heard so far, while ending.
    private var turn = ""
    /// The Bot's name as it might be said ("bye, Hermes").
    public var names: [String]

    public init(names: [String] = []) {
        self.names = names
    }

    /// A settled turn: whether it starts the call ending (and so isn't sent). `overBot` is true
    /// when the words were heard while the Bot spoke.
    public mutating func settled(_ words: String, overBot: Bool, enabled: Bool) -> Bool {
        guard enabled, !isEnding, !overBot, EndCallIntent.isEndingCall(words, names: names) else { return false }
        isEnding = true
        generation += 1
        turn = words
        return true
    }

    /// More of the same turn's transcript arrived while ending (Realtime). It is judged with the
    /// rest when the wait ends, so a word cut in half doesn't call the ending off.
    public mutating func transcribed(_ delta: String) {
        guard isEnding else { return }
        turn += delta
    }

    /// Another whole turn or request arrived while ending (a Hermes Voice turn, or a request
    /// GPT-Live passes on, which carries the whole turn). Returns whether the ending stands and
    /// the words are dropped: only when they are a closing too. Otherwise the call carries on,
    /// and the words go ahead.
    public mutating func another(_ words: String) -> Bool {
        guard isEnding else { return false }
        if EndCallIntent.isEndingCall(words, names: names) { return true }
        if EndCallIntent.isEndingCall(turn + " " + words, names: names) {
            turn += " " + words
            return true
        }
        cancel()
        return false
    }

    /// The wait for `generation` is over: whether the call ends now. It doesn't when the ending
    /// was called off, a newer one started, or the turn heard since is no longer a closing.
    public mutating func confirm(_ generation: Int) -> Bool {
        guard isEnding, generation == self.generation else { return false }
        guard EndCallIntent.isEndingCall(turn, names: names) else {
            cancel()
            return false
        }
        return true
    }

    /// The call carries on.
    public mutating func cancel() {
        isEnding = false
        turn = ""
    }
}
