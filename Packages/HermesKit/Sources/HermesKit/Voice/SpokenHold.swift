import HermesMarkdown


/// What the player is told to read while it stops (`docs/voice.md` §4.2): sentences and "that's
/// all" arriving during a stop wait for it instead of being wiped with what it stops, and are read
/// once the last stop under way is done.
///
/// A barge-in's stop fades out for 80 ms, and an engine restart stops and reads again from the
/// sentence that was playing. Talk can queue the next thing to say meanwhile; read straight away
/// it went into the queue the stop was about to forget, and a reply's first sentences were never
/// heard.
public struct SpokenHold: Sendable {
    /// Nothing more will be queued: the player finishes when what's queued has played.
    public private(set) var inputDone = false
    /// Stops under way.
    public private(set) var stopping = 0
    /// What waits for the stops to end, in the order it's to be read.
    public private(set) var held: [SpokenSentence] = []
    /// Whether "that's all" came after the last of `held`.
    public private(set) var heldInputDone = false

    public init() {}

    public var isHolding: Bool { stopping > 0 }

    /// Sentences to read after the ones queued. Returns the ones to queue now: none while a stop
    /// is under way, when they wait for it.
    public mutating func enqueue(_ sentences: [SpokenSentence]) -> [SpokenSentence] {
        guard !sentences.isEmpty else { return [] }
        guard stopping == 0 else {
            held += sentences
            heldInputDone = false
            return []
        }
        inputDone = false
        return sentences
    }

    /// Nothing more will be queued. Returns whether that holds now (false while a stop is under
    /// way: it holds once the stop is done).
    public mutating func finishInput() -> Bool {
        guard stopping == 0 else {
            heldInputDone = true
            return false
        }
        inputDone = true
        return true
    }

    /// A stop starts: what it stops was never all queued, and what comes next waits for it.
    public mutating func beginStop() {
        stopping += 1
        inputDone = false
    }

    /// A stop is done. When it was the last one under way, returns what waited for it (possibly
    /// nothing) and whether that's all; `nil` while another stop still holds it.
    public mutating func endStop() -> (sentences: [SpokenSentence], inputDone: Bool)? {
        stopping = max(0, stopping - 1)
        guard stopping == 0 else { return nil }
        let released = (sentences: held, inputDone: heldInputDone)
        held = []
        heldInputDone = false
        inputDone = released.inputDone
        return released
    }

    /// The engine restarted while `remaining` (the sentence that was playing and the ones after
    /// it) were still to be heard: they're read again once the stop is done, ahead of anything
    /// queued meanwhile, and a reply already all queued still finishes.
    ///
    /// Returns `false` while a stop is already under way (a barge-in fade or an earlier restart):
    /// a reply being stopped is never brought back, and a second restart before the first clears
    /// the queue never duplicates what's already held.
    @discardableResult
    public mutating func restart(remaining: [SpokenSentence]) -> Bool {
        guard stopping == 0 else { return false }
        let done = inputDone
        beginStop()
        held.insert(contentsOf: remaining, at: 0)
        if done { heldInputDone = true }
        return true
    }

    /// The player finished what it was told to read.
    public mutating func finished() {
        inputDone = false
    }

    /// The player is let go: nothing waits any more (a stop still under way ends as usual).
    public mutating func reset() {
        held = []
        heldInputDone = false
        inputDone = false
    }
}
