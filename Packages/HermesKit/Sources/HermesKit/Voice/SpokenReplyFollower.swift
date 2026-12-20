import Foundation
import HermesMarkdown

/// Which reply a call reads, across the whole call (`docs/voice.md` §11): one reply for each turn
/// sent during the call, never a reply that was already in the chat, never one read twice. Each
/// reply is read through a `SpokenReplyTracker`.
public struct SpokenReplyFollower: Sendable {
    /// One look at the chat.
    public struct Look: Sendable, Equatable {
        /// The reply being written, or the one that just finished and hasn't been stored yet.
        public var live: AssistantTurn?
        /// The newest reply in the chat (the live one while there is one).
        public var latest: AssistantTurn?
        public var isWorking: Bool
        /// Turns sent from the chat so far.
        public var sentTurns: Int
        /// Times a follow-up redirected the running turn.
        public var redirects: Int
        /// The newest reply when the latest turn was sent. It came before that turn, so it never
        /// answers it, even when it settles after the person spoke.
        public var latestBeforeSent: String?

        public init(live: AssistantTurn?, latest: AssistantTurn?, isWorking: Bool, sentTurns: Int, redirects: Int, latestBeforeSent: String? = nil) {
            self.live = live
            self.latest = latest
            self.isWorking = isWorking
            self.sentTurns = sentTurns
            self.redirects = redirects
            self.latestBeforeSent = latestBeforeSent
        }
    }

    /// What one look gave.
    public struct Step: Sendable, Equatable {
        /// Sentences now ready to be read.
        public var sentences: [SpokenSentence] = []
        /// A new reply was taken up on this look: it's read from its start.
        public var adopted = false
        /// The reply being read is over.
        public var finished = false
    }

    /// Every assistant turn known when its reply would have been read, so none is read twice.
    public private(set) var knownTurns: Set<String>
    /// Turns sent during the call whose replies haven't been taken up yet.
    public private(set) var expectedReplies: Int
    /// The reply being read.
    public private(set) var reply: SpokenReplyTracker?
    private var sentTurns: Int
    private var redirects: Int

    /// - Parameters:
    ///   - knownTurns: the assistant rows in the chat as the call starts.
    ///   - live: the chat's live turn as the call starts. A finished one is known; a running one
    ///     is the reply the call reads first.
    public init(knownTurns: Set<String> = [], live: AssistantTurn? = nil, isWorking: Bool = false, sentTurns: Int = 0, redirects: Int = 0) {
        var known = knownTurns
        if let live, !Self.isRunning(live) { known.insert(live.id) }
        self.knownTurns = known
        self.expectedReplies = isWorking ? 1 : 0
        self.sentTurns = sentTurns
        self.redirects = redirects
    }

    /// A reply is being read or is still to come. Passive transcript recovery leaves Talk listening.
    public var isAwaiting: Bool { reply?.awaitsStoredReply == false || expectedReplies > 0 }

    public func isKnown(_ turnID: String) -> Bool { knownTurns.contains(turnID) }

    /// A turn whose reply went elsewhere (Realtime said it): never read it.
    public mutating func markKnown(_ turnID: String) { knownTurns.insert(turnID) }

    /// Counts turns sent since the last look. The reply that was newest when one was sent is
    /// known from then on.
    public mutating func countSends(_ look: Look) {
        guard look.sentTurns > sentTurns else { return }
        // A new send supersedes a reply that never recovered from the transcript.
        if reply?.awaitsStoredReply == true { reply = nil }
        expectedReplies += look.sentTurns - sentTurns
        sentTurns = look.sentTurns
        if let before = look.latestBeforeSent { knownTurns.insert(before) }
    }

    /// Realtime reads sent turns' replies itself: none is awaited here.
    public mutating func forgetExpected() { expectedReplies = 0 }

    /// The person talked over the reply being read: it's over and never read again, whatever id
    /// its row settles under.
    public mutating func bargedIn() {
        if let tracked = reply?.trackedTurnID { knownTurns.insert(tracked) }
        reply = nil
    }

    /// The call ended.
    public mutating func end() {
        reply = nil
        expectedReplies = 0
    }

    /// Follows the chat by one look: takes up the next reply when one is awaited and reads on.
    public mutating func follow(_ look: Look, detail: SpokenDetail = .describe, descriptions: SpokenDescriptions = .english) -> Step {
        countSends(look)
        if look.redirects > redirects {
            // A follow-up redirected the turn: its reply is a new live turn, and no turn was sent
            // for it. Read it in place of the one stopped, or as a reply of its own.
            redirects = look.redirects
            if var tracker = reply, let live = look.live, tracker.redirect(to: live.id) {
                reply = tracker
            } else if reply == nil {
                expectedReplies = max(expectedReplies, 1)
            }
        }
        if reply == nil, expectedReplies == 0, look.live == nil, let latest = look.latest {
            // A row that settles while no reply is awaited (one talked over, say) isn't one to read.
            knownTurns.insert(latest.id)
        }
        var step = Step()
        // A turn that started and finished between two looks at the chat (a fast reply) is never
        // live here: its stored row is the reply.
        let unread = look.live ?? (look.isWorking ? nil : look.latest)
        if reply == nil, expectedReplies > 0, let unread, !knownTurns.contains(unread.id) {
            expectedReplies -= 1
            reply = SpokenReplyTracker(earlierTurnIDs: knownTurns, detail: detail, descriptions: descriptions)
            step.adopted = true
        }
        guard var tracker = reply, let turn = unread else { return step }
        // Recovery can briefly create another live row for the same send. Wait for the
        // saved row so an unfamiliar live ID cannot end the pending reply.
        if tracker.awaitsStoredReply, look.live != nil, tracker.trackedTurnID != turn.id { return step }
        var failure: String?
        if case .failed(let message) = turn.state { failure = message }
        // A finished turn leaves `live` and comes back as a stored row with its own id: the same
        // reply, read on from where it was.
        let awaitStoredReply = look.live != nil && turn.state == .complete
            && turn.answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        step.sentences = tracker.update(turnID: turn.id, answer: turn.answer, isFinished: !Self.isRunning(turn),
                                        failure: failure, settled: look.live == nil, awaitStoredReply: awaitStoredReply)
        if let tracked = tracker.trackedTurnID { knownTurns.insert(tracked) }
        reply = tracker.isDone ? nil : tracker
        step.finished = tracker.isDone
        return step
    }

    private static func isRunning(_ turn: AssistantTurn) -> Bool {
        turn.state == .streaming || turn.state == .waitingForApproval
    }
}
