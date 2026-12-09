import Foundation

/// Where a chat stands in its session's event stream: the newest event it applied and the replay
/// epoch that event came from. Hermes Agent 0.23 numbers a session's events within an epoch: when
/// it releases a session's replay (the gateway restarted, or the session went quiet long enough),
/// a new epoch starts and its seqs start again at 1 (gateway/session_events.py). A seq alone then
/// reads every new event as one already applied, so the cursor tracks both, and a catch-up asks
/// `session.events.since` with both (`sinceParams`). Older gateways send no epoch: the cursor is a
/// seq then, as it always was (`docs/chat.md` §2).
public struct ReplayCursor: Sendable, Equatable {
    /// The newest event applied in `epoch`, or nil before the first.
    public private(set) var seq: Int?
    /// The replay epoch of the events applied, or nil while Hermes hasn't named one.
    public private(set) var epoch: String?

    public init(seq: Int? = nil, epoch: String? = nil) {
        self.seq = seq
        self.epoch = epoch
    }

    /// Whether `event` is new here, and if so it moves the cursor to it. Replays and live delivery
    /// overlap after a reconnect, so each event applies once. An event from another epoch starts
    /// the count again from its own seq: its numbers say nothing about the old epoch's.
    public mutating func admit(_ event: GatewayEvent) -> Bool {
        if let eventEpoch = event.replayEpoch, eventEpoch != epoch {
            epoch = eventEpoch
            seq = event.seq
            return true
        }
        guard let eventSeq = event.seq else { return true }
        if let seq, eventSeq <= seq { return false }
        seq = eventSeq
        return true
    }

    /// The params of a `session.events.since` from here: the epoch goes only once Hermes has named
    /// one, so an older gateway gets the call it always did. Hermes Agent 0.23 replays nothing to
    /// a call without the session's current epoch and answers `snapshot_required`
    /// (gateway/session_controls.py). `profile` names a Bot's session to the authority, which
    /// otherwise looks for it in the main profile and answers `not_found`; pass it only there.
    public func sinceParams(sessionID: String, profile: String? = nil) -> [String: JSONValue] {
        var params: [String: JSONValue] = [
            "session_id": .string(sessionID),
            "last_seen": .number(Double(seq ?? 0)),
        ]
        if let epoch { params["replay_epoch"] = .string(epoch) }
        if let profile { params["profile"] = .string(profile) }
        return params
    }

    /// A replay with a hole: the stored chat stands in for what it missed. The cursor moves to the
    /// epoch Hermes answered in and takes the next event that arrives, whatever its seq, so the
    /// live events held during the catch-up still apply (`settle`).
    public mutating func rejoin(after replay: EventReplay) {
        if let answered = replay.epoch { epoch = answered }
        seq = nil
    }

    /// After a rejoin's held events: with none applied, the cursor stands at the newest event
    /// Hermes had when it answered, so the next catch-up doesn't replay what the stored chat
    /// already gave.
    public mutating func settle(after replay: EventReplay) {
        if seq == nil { seq = replay.latestSeq }
    }
}
