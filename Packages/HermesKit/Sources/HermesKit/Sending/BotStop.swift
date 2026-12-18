import Foundation

/// The execution a Bot Chat's Stop names on Hermes's session authority (`docs/chat.md` §4c).
/// Hermes stamps each event with the generation it claimed for the turn and keeps that stamp until
/// it claims the next one (hermes-agent `gateway/session_authority.py` `_stamp_claim`), and its
/// `session.interrupt` stops only the generation it names. So Stop names the turn on screen's own
/// generation: once that turn has ended, a late Stop can't stop the queued message that runs next.
public struct ExecutionFence: Sendable, Equatable {
    private var turnID: String?
    private var generation: Int?

    public init() {}

    /// A generation stamped on one of the turn's events: the newest is the turn's.
    public mutating func event(_ generation: Int?, turn turnID: String?) {
        guard let generation, let turnID else { return }
        self.turnID = turnID
        self.generation = generation
    }

    /// The generation `session.resume` says runs now, for a turn none of whose events named one
    /// yet (it was attached mid-turn). It never replaces one the turn's events named: by the time
    /// the answer lands, Hermes may already run the next message while this turn still finishes.
    public mutating func resumed(_ generation: Int?, turn turnID: String?) {
        guard self.turnID != turnID else { return }
        event(generation, turn: turnID)
    }

    /// The generation `session.resume` proved for a queued successor that promoted onto an
    /// already-open `live` turn after truncated replay (no replayed turn-end or start events
    /// replaced `turnID`). Called only after verified successor promotion, leaving `resumed(_:turn:)`
    /// unchanged for ordinary stale-resume protection.
    public mutating func promoted(_ generation: Int?, turn turnID: String?) {
        event(generation, turn: turnID)
    }

    /// What Stop names for `turnID`, or nil while nothing has said yet.
    public func generation(for turnID: String) -> Int? {
        self.turnID == turnID ? generation : nil
    }
}

/// How a Bot Chat's Stop came back (`docs/follow-ups.md` §4), so the chat knows whether the turn
/// on screen is stopping, what became of Hermes's queue, and what to tell the person.
public enum BotStopOutcome: Sendable, Equatable {
    /// Hermes took it. The turn's own end arrives as its events. The legacy dispatcher also emptied
    /// its queue, so what the tray held comes back to Up Next; the session authority keeps its queue
    /// and runs the next message once the stopped turn settles.
    case taken(queueCleared: Bool)
    /// Hermes refused it. On the legacy dispatcher a refusal means nothing runs there. On the session
    /// authority the turn goes on: Stop named another turn than the running one
    /// (`stale_generation`), or the chat isn't this Bot's to stop.
    case refused(reason: String?, turnGoesOn: Bool)
    /// The Stop or its answer was lost: the turn may still be running.
    case unanswered

    /// - Parameters:
    ///   - authority: the socket speaks the session authority's contract (`GatewaySocket.sessionAuthority`).
    ///   - error: what `session.interrupt` threw, or nil when Hermes took it.
    public init(authority: Bool, error: (any Error)?) {
        guard let error else {
            self = .taken(queueCleared: !authority)
            return
        }
        if let refusal = error as? GatewayRPCError {
            self = .refused(reason: refusal.refusalReason, turnGoesOn: authority)
        } else if let failure = error as? GatewaySocket.Failure, failure == .missingExecutionGeneration {
            // Nothing went to Hermes: the turn on screen never said which execution it is.
            self = .refused(reason: nil, turnGoesOn: true)
        } else {
            self = .unanswered
        }
    }
}
