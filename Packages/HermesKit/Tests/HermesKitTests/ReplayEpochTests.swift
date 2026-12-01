import Foundation
import Testing
@testable import HermesKit

/// Hermes Agent 0.23 numbers a session's events within a replay epoch, and replays them to a
/// `session.events.since` only under that epoch (gateway/session_events.py, session_controls.py).
/// The chat's cursor carries both, and a replay Hermes can't give is a hole the stored chat fills.
@Suite("A catch-up in the session's replay epoch")
struct ReplayEpochTests {
    private func event(_ type: String = "message.delta", seq: Int?, epoch: String? = nil) -> GatewayEvent {
        GatewayEvent(type: type, sessionID: "rt", seq: seq, payload: .object(["text": .string("x")]), replayEpoch: epoch)
    }

    private func replay(_ json: String, sentEpoch: String?) throws -> EventReplay {
        let result = try #require(JSONValue.parse(json))
        return try #require(EventReplay(result, runtime: "rt", sentEpoch: sentEpoch))
    }

    /// Admits each event in turn and answers which ones applied.
    private func admit(_ events: [GatewayEvent], to cursor: inout ReplayCursor) -> [Bool] {
        events.map { cursor.admit($0) }
    }

    @Test func aCatchUpNamesTheEpochOfTheEventsItApplied() {
        var cursor = ReplayCursor()
        let applied = admit([event(seq: 11, epoch: "e1"), event(seq: 12, epoch: "e1")], to: &cursor)
        #expect(applied == [true, true])
        let params = cursor.sinceParams(sessionID: "rt")
        #expect(params["session_id"] == .string("rt"))
        #expect(params["last_seen"] == .number(12))
        #expect(params["replay_epoch"] == .string("e1"))
    }

    @Test func anOlderGatewayGetsTheCallItAlwaysDid() {
        var cursor = ReplayCursor()
        #expect(cursor.sinceParams(sessionID: "rt") == ["session_id": .string("rt"), "last_seen": .number(0)])
        let applied = admit([event(seq: 7)], to: &cursor)
        #expect(applied == [true])
        #expect(cursor.sinceParams(sessionID: "rt") == ["session_id": .string("rt"), "last_seen": .number(7)])
    }

    @Test func theEpochIsReadFromTheEventFrame() {
        let frame = JSONValue.parse(#"""
        {"type": "message.delta", "session_id": "rt", "seq": 3, "replay_epoch": "e9", "payload": {"text": "Hi"}}
        """#)!
        #expect(GatewayEvent(params: frame).replayEpoch == "e9")
        #expect(GatewayEvent(params: JSONValue.parse(#"{"type": "message.delta", "seq": 3}"#)!).replayEpoch == nil)
    }

    @Test func eachEventAppliesOnceWithinAnEpoch() {
        var cursor = ReplayCursor()
        let applied = admit([event(seq: 4, epoch: "e1"), event(seq: 4, epoch: "e1"),
                             event(seq: 2, epoch: "e1"), event("session.info", seq: nil)], to: &cursor)
        #expect(applied == [true, false, false, true])
        #expect(cursor.seq == 4)
    }

    /// Hermes released the session's replay while the chat stayed attached: the next turn's events
    /// count from 1 again in a new epoch, and none of them is one the chat already has.
    @Test func aNewEpochsEventsApplyThoughTheirSeqsStartAgain() {
        var cursor = ReplayCursor()
        let applied = admit([event(seq: 40, epoch: "e1"), event(seq: 1, epoch: "e2"), event(seq: 2, epoch: "e2")], to: &cursor)
        #expect(applied == [true, true, true])
        #expect(cursor == ReplayCursor(seq: 2, epoch: "e2"))
    }

    @Test func theRightEpochReplaysWhatWasMissed() throws {
        let answer = try replay(#"""
        {"events": [{"type": "message.delta", "session_id": "rt", "seq": 13, "replay_epoch": "e1", "payload": {"text": "b"}},
                    {"type": "message.delta", "session_id": "rt", "seq": 14, "replay_epoch": "e1", "payload": {"text": "c"}}],
         "latest_seq": 14, "last_sequence": 14, "epoch": "e1", "replay_epoch": "e1",
         "truncated": false, "snapshot_required": false, "count": 2, "open_requests": []}
        """#, sentEpoch: "e1")
        #expect(!answer.truncated)
        #expect(answer.events.map(\.seq) == [13, 14])
        #expect(answer.events.allSatisfy { $0.replayEpoch == "e1" })
        #expect(answer.latestSeq == 14)
    }

    /// 0.23.4 answers a stale epoch with no events, `latest_seq` in the new epoch, and both flags.
    @Test func aStaleEpochIsAHole() throws {
        let answer = try replay(#"""
        {"events": [], "latest_seq": 3, "last_sequence": 3, "epoch": "e2", "replay_epoch": "e2",
         "truncated": true, "snapshot_required": true, "count": 0, "open_requests": []}
        """#, sentEpoch: "e1")
        #expect(answer.truncated)
        #expect(answer.epoch == "e2")
        var live = LiveTurn(id: "live", sessionID: "stored")
        live.note(answer)
        #expect(live.needsReload)
    }

    /// An empty answer in another epoch than the one asked about is a hole even when it doesn't
    /// say so: nothing was replayed because nothing of the old epoch is left.
    @Test func anEmptyAnswerUnderAChangedEpochIsAHole() throws {
        let answer = try replay(#"""
        {"events": [], "latest_seq": 0, "replay_epoch": "e2", "count": 0}
        """#, sentEpoch: "e1")
        #expect(answer.truncated)
        let same = try replay(#"""
        {"events": [], "latest_seq": 12, "replay_epoch": "e1", "count": 0}
        """#, sentEpoch: "e1")
        #expect(!same.truncated)
    }

    @Test func snapshotRequiredAloneIsAHole() throws {
        let answer = try replay(#"{"events": [], "latest_seq": 5, "snapshot_required": true}"#, sentEpoch: nil)
        #expect(answer.truncated)
    }

    /// The older gateway's `epoch` names its process, not the session's numbering: an answer with
    /// only that is read as before.
    @Test func anOlderGatewaysProcessEpochIsNotAHole() throws {
        let answer = try replay(#"""
        {"events": [{"type": "message.delta", "session_id": "rt", "seq": 9, "payload": {"text": "b"}}],
         "latest_seq": 9, "truncated": false, "count": 1, "epoch": "a1b2c3d4", "open_requests": []}
        """#, sentEpoch: nil)
        #expect(!answer.truncated)
        #expect(answer.epoch == nil)
        #expect(answer.events.map(\.replayEpoch) == [nil])
    }

    /// A hole moves the cursor to the epoch Hermes answered in: the live events held during the
    /// catch-up apply, whatever their seqs, and with none it stands at Hermes's newest event.
    @Test func aHoleRejoinsTheAnsweredEpoch() throws {
        let answer = try replay(#"""
        {"events": [], "latest_seq": 3, "replay_epoch": "e2", "truncated": true, "snapshot_required": true}
        """#, sentEpoch: "e1")
        var cursor = ReplayCursor(seq: 40, epoch: "e1")
        cursor.rejoin(after: answer)
        let applied = admit([event(seq: 2, epoch: "e2"), event(seq: 4, epoch: "e2")], to: &cursor)
        #expect(applied == [true, true])
        cursor.settle(after: answer)
        #expect(cursor == ReplayCursor(seq: 4, epoch: "e2"))

        var idle = ReplayCursor(seq: 40, epoch: "e1")
        idle.rejoin(after: answer)
        idle.settle(after: answer)
        #expect(idle.sinceParams(sessionID: "rt") == ["session_id": .string("rt"), "last_seen": .number(3), "replay_epoch": .string("e2")])
    }

    @Test func aReplayGapMarksTheTurnForItsStoredRows() {
        var live = LiveTurn(id: "live", sessionID: "stored")
        #expect(!live.needsReload)
        live.noteGap()
        #expect(live.needsReload)
    }
}
