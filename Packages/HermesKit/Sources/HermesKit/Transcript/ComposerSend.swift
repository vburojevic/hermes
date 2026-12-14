import Foundation

/// What the composer's Send does with what's in the field, from the chat's turn flags
/// (`docs/chat.md` §4b). The composer is never dead: whenever there's something to send, one of
/// these takes it, and the button says which. A turn that's open but can't take a note (it runs
/// elsewhere, it's finishing, it's stopping, or the app lost track of its end) queues the message
/// for when it ends, rather than greying Send out. The one pause is a Bot's chat being archived for
/// a fresh start (`docs/bots-groups-skills.md` §1.5): what's typed goes to the new chat with the
/// person, so nothing is sent into the one being archived.
public enum ComposerSend: Equatable, Sendable {
    /// Nothing runs: a new turn.
    case send
    /// A live turn takes it now, the way the mode chip says (Steer by default).
    case steer
    /// A turn is open and can't take it: it waits in Up Next and goes when the turn ends.
    case queue
    /// The field is empty and nothing runs: Send sends the first message waiting in Up Next.
    case sendQueued
    /// A note to the helper the composer is writing to (`subagent.steer`), not to Hermes.
    case steerHelper
    /// The answer to the question on show, by its id (`ComposerRoute`, `docs/quick-actions.md` §1).
    case answer

    /// What the chat looks like to Send.
    public struct State: Equatable, Sendable {
        /// Text, attachments, files or skills in the field.
        public var hasContent: Bool
        /// A message in Up Next that a Send may send (not held for one, not being edited).
        public var hasQueued: Bool
        /// A turn streams here (`live` and not finished).
        public var isWorking: Bool
        /// Stop was pressed and the turn hasn't ended yet.
        public var isStopping: Bool
        /// The turn ended and its stored rows are being read.
        public var isFinishing: Bool
        /// A turn is open on the gateway (ours, or one started elsewhere) and hasn't settled.
        public var isTurnOpen: Bool
        /// The composer writes to a helper that can still read notes.
        public var steersHelper: Bool
        /// The gateway or API server is there to send to now.
        public var isReachable: Bool
        /// The words answer the question on show (`ComposerRoute.answers`).
        public var answersRequest: Bool
        /// The Bot's chat is being archived and a new one opens in its place.
        public var isStartingFresh: Bool

        public init(hasContent: Bool, hasQueued: Bool = false, isWorking: Bool = false, isStopping: Bool = false,
                    isFinishing: Bool = false, isTurnOpen: Bool = false, steersHelper: Bool = false, isReachable: Bool = true,
                    answersRequest: Bool = false, isStartingFresh: Bool = false) {
            self.hasContent = hasContent
            self.hasQueued = hasQueued
            self.isWorking = isWorking
            self.isStopping = isStopping
            self.isFinishing = isFinishing
            self.isTurnOpen = isTurnOpen
            self.steersHelper = steersHelper
            self.isReachable = isReachable
            self.answersRequest = answersRequest
            self.isStartingFresh = isStartingFresh
        }

        /// A turn holds the chat: a new one can't start until it ends.
        public var isBusy: Bool { isWorking || isFinishing || isTurnOpen }
    }

    /// What Send does now, or `nil` when there's nothing for it (the trailing button is Stop or
    /// Talk then).
    public static func decide(_ state: State) -> ComposerSend? {
        // Sent now, it would land in the chat being archived and vanish from view when the new
        // one opens; the draft moves to the new chat instead.
        if state.isStartingFresh { return nil }
        guard state.hasContent else {
            // An empty field sends the first queued message, once nothing holds the chat. Up Next
            // drains by itself when the turn ends; the stuck-turn check makes sure it does.
            return state.hasQueued && !state.isBusy && state.isReachable ? .sendQueued : nil
        }
        if state.steersHelper { return .steerHelper }
        // A question holds the turn until it's answered: the words answer it, whatever the turn
        // flags say, rather than going as a steer it never reads.
        if state.answersRequest { return .answer }
        if state.isWorking, !state.isStopping { return .steer }
        return state.isBusy ? .queue : .send
    }
}
