import Foundation
import HermesMarkdown

/// Which reply Talk reads, and how much of it has been read (`docs/voice.md` §11): the first
/// assistant turn that wasn't in the chat when the spoken message went, followed by id. A reply
/// that was already there is never read again (a message queued behind a finishing turn used to
/// re-read the previous answer), and a later turn never takes over from the one being read.
public struct SpokenReplyTracker: Sendable {
    private let earlier: Set<String>
    public private(set) var trackedTurnID: String?
    public private(set) var isDone = false
    private(set) var awaitsStoredReply = false
    private var stream: SpokenStream
    /// None of the turn being read has been given out yet: its first sentence starts the reply.
    private var isAtStart = true

    /// - Parameter earlierTurnIDs: the assistant turns in the chat when the spoken message was sent.
    public init(earlierTurnIDs: Set<String>, detail: SpokenDetail = .describe, descriptions: SpokenDescriptions = .english) {
        earlier = earlierTurnIDs
        stream = SpokenStream(detail: detail, descriptions: descriptions)
    }

    /// A spoken follow-up redirected the turn being read (the gateway answered `redirected`): the
    /// reply to it comes as a new live turn, read from its start. Without this the new id read as
    /// a newer turn, and that reply was never heard (`docs/voice.md` §4.2).
    /// - Returns: false when the reply being read can't continue there (it's over, or it isn't a
    ///   live turn).
    public mutating func redirect(to turnID: String) -> Bool {
        guard !isDone, !earlier.contains(turnID) else { return false }
        guard let trackedTurnID else { return true }
        guard trackedTurnID != turnID else { return true }
        guard trackedTurnID.hasPrefix("live-"), turnID.hasPrefix("live-") else { return false }
        self.trackedTurnID = turnID
        awaitsStoredReply = false
        stream = SpokenStream(detail: stream.detail, descriptions: stream.descriptions)
        isAtStart = true
        return true
    }

    /// The chat's newest assistant turn changed. Returns the sentences now ready to be spoken.
    /// - Parameter failure: the turn's error, read when it failed without an answer.
    /// - Parameter settled: the turn being read finished and left the live view: `turnID` is
    ///   the stored row it became (a new id for the same reply), so reading goes on.
    /// - Parameter awaitStoredReply: the live turn ended without text while the transcript is being recovered.
    public mutating func update(turnID: String, answer: String, isFinished: Bool, failure: String? = nil, settled: Bool = false, awaitStoredReply: Bool = false) -> [SpokenSentence] {
        guard !isDone, !earlier.contains(turnID) else { return [] }
        if let trackedTurnID, trackedTurnID != turnID, settled, trackedTurnID.hasPrefix("live-") {
            self.trackedTurnID = turnID
        } else if let trackedTurnID, trackedTurnID != turnID {
            // A newer turn (a queued message's) started: the one being read is over.
            isDone = true
            return []
        }
        trackedTurnID = turnID
        awaitsStoredReply = awaitStoredReply
        // Keep the text already queued so the saved reply only supplies the missing sentences.
        guard !awaitStoredReply else { return [] }
        var ready = stream.update(answer, isFinished: isFinished)
        if isFinished {
            isDone = true
            if ready.isEmpty, answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let failure, !failure.isEmpty {
                ready.append(SpokenSentence(text: failure, block: 0, range: 0..<0))
            }
        }
        if isAtStart, !ready.isEmpty {
            ready[0].startsReply = true
            isAtStart = false
        }
        return ready
    }
}
