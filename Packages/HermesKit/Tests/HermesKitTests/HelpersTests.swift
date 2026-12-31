import Foundation
import Testing
@testable import HermesKit

private func payload(_ text: String) -> JSONValue {
    JSONValue.parse(text) ?? .null
}

@Suite("Helpers")
struct HelpersTests {
    /// A helper's typing and Passwords steps never show what Hermes previewed (`docs/web.md` §4.1).
    @Test func typingStepsShowNoPreview() throws {
        var tracker = HelperTracker()
        let t0 = Date(timeIntervalSince1970: 1_000)
        tracker.delegationStarted(callID: "call_1")
        tracker.apply(type: "subagent.start", payload: payload("""
        {"subagent_id": "sa-0-bbbb", "goal": "Sign in", "task_index": 0, "task_count": 1, "delegation_id": "deleg_1"}
        """), now: t0)
        tracker.apply(type: "subagent.tool", payload: payload("""
        {"subagent_id": "sa-0-bbbb", "task_index": 0, "task_count": 1, "tool_name": "browser_type", "tool_preview": "sam@example.com"}
        """), now: t0.addingTimeInterval(1))
        tracker.apply(type: "subagent.complete", payload: payload("""
        {"subagent_id": "sa-0-bbbb", "task_index": 0, "task_count": 1, "status": "completed",
         "output_tail": [{"tool": "browser_vault", "preview": "github.com sam-k", "is_error": false}]}
        """), now: t0.addingTimeInterval(2))
        let helper = try #require(tracker.orderedTeams.first?.topLevel.first)
        #expect(helper.recentTools.allSatisfy { $0.preview.isEmpty })
        #expect(helper.outputTail.allSatisfy { $0.preview.isEmpty })
    }

    /// A background delegation as Hermes sends it: the call returns, then events on the parent.
    @Test func buildsATeamFromEvents() throws {
        var tracker = HelperTracker()
        let t0 = Date(timeIntervalSince1970: 1_000)
        tracker.delegationStarted(callID: "call_1")
        // Workers can start before the call returns.
        tracker.apply(type: "subagent.start", payload: payload("""
        {"subagent_id": "sa-1-aaaa", "goal": "Summarise the release notes", "task_index": 1, "task_count": 4, "depth": 0,
         "delegation_id": "deleg_1", "model": "claude-haiku-4.5", "tool_count": 0, "text": "Summarise the release notes"}
        """), now: t0)
        tracker.delegationReturned(callID: "call_1", result: .string("""
        {"status": "dispatched", "mode": "background", "count": 4, "delegation_id": "deleg_1",
         "goals": ["Audit targets", "Summarise the release notes", "Run tests", "Draft checklist"],
         "subagent_ids": ["sa-0-bbbb", "sa-1-aaaa", "sa-2-cccc", "sa-3-dddd"]}
        """), sessionID: "rt1", now: t0)
        tracker.apply(type: "subagent.start", payload: payload("""
        {"subagent_id": "sa-0-bbbb", "goal": "Audit targets", "task_index": 0, "task_count": 4, "delegation_id": "deleg_1", "tool_count": 0}
        """), now: t0.addingTimeInterval(1))
        tracker.apply(type: "subagent.tool", payload: payload("""
        {"subagent_id": "sa-0-bbbb", "goal": "Audit targets", "task_index": 0, "task_count": 4, "tool_name": "terminal",
         "tool_preview": "rg -n \\"@MainActor\\" Sources/", "tool_count": 12}
        """), now: t0.addingTimeInterval(2))
        tracker.apply(type: "subagent.complete", payload: payload("""
        {"subagent_id": "sa-1-aaaa", "goal": "Summarise the release notes", "task_index": 1, "task_count": 4, "status": "completed",
         "summary": "Three changes matter.", "duration_seconds": 58, "input_tokens": 8000, "output_tokens": 1000,
         "files_written": ["notes/swift-6.4.md"], "output_tail": [{"tool": "web_extract", "preview": "swift.org", "is_error": false}]}
        """), now: t0.addingTimeInterval(58))
        tracker.apply(type: "subagent.start", payload: payload("""
        {"subagent_id": "sa-2-cccc", "goal": "Run tests", "task_index": 2, "task_count": 4, "delegation_id": "deleg_1"}
        """), now: t0)
        tracker.apply(type: "subagent.complete", payload: payload("""
        {"subagent_id": "sa-2-cccc", "goal": "Run tests", "task_index": 2, "task_count": 4, "status": "timeout",
         "text": "Timed out after 600s", "duration_seconds": 600}
        """), now: t0.addingTimeInterval(600))

        let team = try #require(tracker.team(forCall: "call_1"))
        #expect(team.id == "deleg_1")
        #expect(tracker.orderedTeams.count == 1)
        #expect(team.topLevel.map(\.taskIndex) == [0, 1, 2, 3])
        #expect(team.total == 4)
        let audit = try #require(team.helpers["sa-0-bbbb"])
        #expect(audit.status == .running)
        #expect(audit.toolCount == 12)
        #expect(audit.currentTool == "terminal")
        #expect(audit.recentTools.last?.preview.contains("@MainActor") == true)
        #expect(team.helpers["sa-1-aaaa"]?.status == .completed)
        #expect(team.helpers["sa-1-aaaa"]?.filesWritten == ["notes/swift-6.4.md"])
        #expect(team.helpers["sa-1-aaaa"]?.totalTokens == 9000)
        #expect(team.helpers["sa-2-cccc"]?.status == .timeout)
        #expect(team.helpers["sa-2-cccc"]?.failureText == "Timed out after 600s")
        // Listed by the call but never started: waiting for a slot.
        #expect(team.helpers["sa-3-dddd"]?.status == .queued)
        #expect(team.helpers.values.filter { $0.status == .running }.count == 1)
        #expect(team.helpers.values.filter { $0.status == .queued }.count == 1)
        #expect(team.helpers.values.filter { $0.status.isFinished && !$0.endedUnseen }.count == 2)
        #expect(team.failedCount == 1)
        #expect(team.isLive)
    }

    /// Real Hermes stamps `delegation_id` on each child after building it, so the queued
    /// `subagent.spawn_requested` (and anything a nested helper sends before the call returns)
    /// carries none; `delegate_task`'s result names the delegation afterwards. One helper id
    /// lives in one team: the card keeps its goal, session id and progress already seen, and the
    /// closed bar counts three helpers, not six.
    @Test(arguments: [(true, true), (true, false), (false, true), (false, false)])
    func twoOpenCallsKeepTheirOwnHelpers(bFirst: Bool, startB: Bool) throws {
        var tracker = HelperTracker()
        let t0 = Date(timeIntervalSince1970: 1_000)
        tracker.delegationStarted(callID: "call_a")
        tracker.delegationStarted(callID: "call_b")
        for id in ["a0", "a1", "b0"] {
            tracker.apply(type: "subagent.spawn_requested", payload: payload("""
            {"subagent_id": "\(id)", "goal": "Task \(id)", "task_index": 0, "task_count": 1, "depth": 0, "status": "queued"}
            """), sessionID: "rt1", now: t0)
        }
        for (id, deleg) in [("a0", "deleg_a"), ("a1", "deleg_a")] + (startB ? [("b0", "deleg_b")] : []) {
            tracker.apply(type: "subagent.start", payload: payload("""
            {"subagent_id": "\(id)", "goal": "Task \(id)", "task_index": 0, "task_count": 1, "depth": 0, "delegation_id": "\(deleg)"}
            """), sessionID: "rt1", now: t0.addingTimeInterval(1))
        }
        func result(_ call: String, _ deleg: String, _ ids: String) {
            tracker.delegationReturned(callID: call, result: payload("""
            {"status": "dispatched", "delegation_id": "\(deleg)", "subagent_ids": \(ids), "goals": [\(ids.contains("a0") ? "\"x\", \"y\"" : "\"z\"")], "count": 1}
            """), sessionID: "rt1", now: t0.addingTimeInterval(2))
        }
        if bFirst { result("call_b", "deleg_b", "[\"b0\"]") }
        result("call_a", "deleg_a", "[\"a0\", \"a1\"]")
        if !bFirst { result("call_b", "deleg_b", "[\"b0\"]") }
        #expect(Set(tracker.orderedTeams.compactMap { $0.helpers.keys.sorted().joined(separator: ",") }) == ["a0,a1", "b0"])
        #expect(tracker.team(forCall: "call_a")?.helpers.keys.sorted() == ["a0", "a1"])
        #expect(tracker.team(forCall: "call_b")?.helpers.keys.sorted() == ["b0"])
        #expect(tracker.orderedTeams.count == 2)
        #expect(HelperBarState(teams: tracker.orderedTeams, seenFailureKeys: []).tray.count == 3)
    }

    @Test func helpersSeenBeforeTheCallReturnsJoinItsTeam() throws {
        var tracker = HelperTracker()
        let t0 = Date(timeIntervalSince1970: 1_000)
        tracker.delegationStarted(callID: "call_2")
        for index in 0..<3 {
            tracker.apply(type: "subagent.spawn_requested", payload: payload("""
            {"subagent_id": "sa-\(index)-h\(index)", "goal": "Check sample \(index + 1)", "task_index": \(index), "task_count": 3, "depth": 0,
             "model": "anthropic/claude-haiku-4.5", "tool_count": 0, "child_session_id": "child_sa-\(index)-h\(index)", "status": "queued"}
            """), sessionID: "rt1", now: t0)
        }
        tracker.apply(type: "subagent.start", payload: payload("""
        {"subagent_id": "sa-0-h0", "goal": "Check sample 1", "task_index": 0, "task_count": 3, "depth": 0, "delegation_id": "deleg_2",
         "model": "anthropic/claude-haiku-4.5", "tool_count": 0, "child_session_id": "child_sa-0-h0", "text": "Check sample 1"}
        """), sessionID: "rt1", now: t0.addingTimeInterval(1))
        tracker.apply(type: "subagent.tool", payload: payload("""
        {"subagent_id": "sa-0-h0", "task_index": 0, "task_count": 3, "depth": 0, "delegation_id": "deleg_2",
         "tool_name": "read_file", "tool_preview": "sample-1.txt", "tool_count": 1}
        """), sessionID: "rt1", now: t0.addingTimeInterval(2))
        // A helper the first helper started, before the parent call returned: its own delegation
        // id, its parent's id, and a placeholder team until the result names the real one.
        tracker.apply(type: "subagent.spawn_requested", payload: payload("""
        {"subagent_id": "sa-0-kid", "goal": "Folder 1", "task_index": 0, "task_count": 1, "depth": 1, "parent_id": "sa-0-h0", "tool_count": 0}
        """), sessionID: "rt1", now: t0.addingTimeInterval(2))
        tracker.apply(type: "subagent.start", payload: payload("""
        {"subagent_id": "sa-0-kid", "goal": "Folder 1", "task_index": 0, "task_count": 1, "depth": 1, "parent_id": "sa-0-h0",
         "delegation_id": "deleg_kid", "child_session_id": "child_sa-0-kid", "tool_count": 0}
        """), sessionID: "rt1", now: t0.addingTimeInterval(3))
        tracker.delegationReturned(callID: "call_2", result: .string("""
        {"status": "dispatched", "mode": "background", "count": 3, "delegation_id": "deleg_2",
         "goals": ["Check sample 1", "Check sample 2", "Check sample 3"],
         "subagent_ids": ["sa-0-h0", "sa-1-h1", "sa-2-h2"]}
        """), sessionID: "rt1", now: t0.addingTimeInterval(0.6))
        // The events after the result carry the delegation id.
        tracker.apply(type: "subagent.start", payload: payload("""
        {"subagent_id": "sa-1-h1", "goal": "Check sample 2", "task_index": 1, "task_count": 3, "delegation_id": "deleg_2", "tool_count": 0}
        """), sessionID: "rt1", now: t0.addingTimeInterval(4))
        tracker.apply(type: "subagent.complete", payload: payload("""
        {"subagent_id": "sa-0-h0", "delegation_id": "deleg_2", "task_index": 0, "task_count": 3, "status": "failed",
         "text": "Sample check failed.", "duration_seconds": 6}
        """), sessionID: "rt1", now: t0.addingTimeInterval(7))

        #expect(tracker.orderedTeams.count == 1)
        let team = try #require(tracker.team(forCall: "call_2"))
        #expect(team.id == "deleg_2")
        #expect(tracker.team(id: "call-call_2") == nil)
        #expect(team.total == 3)
        #expect(team.topLevel.map(\.id) == ["sa-0-h0", "sa-1-h1", "sa-2-h2"])
        #expect(team.everyone == 4)
        let lead = try #require(team.helpers["sa-0-h0"])
        #expect(lead.status == .failed)
        #expect(lead.delegationID == "deleg_2")
        #expect(lead.childSessionID == "child_sa-0-h0")
        #expect(lead.toolCount == 1)
        #expect(lead.recentTools.last?.tool == "read_file")
        #expect(lead.startedAt == t0.addingTimeInterval(1))
        let kid = try #require(team.helpers["sa-0-kid"])
        #expect(kid.parentID == "sa-0-h0")
        #expect(kid.status == .running)
        #expect(kid.delegationID == "deleg_kid")
        #expect(team.children(of: "sa-0-h0").map(\.id) == ["sa-0-kid"])
        let bar = HelperBarState(teams: tracker.orderedTeams, seenFailureKeys: [])
        #expect(bar.live.map(\.id) == ["sa-1-h1", "sa-2-h2"])
        #expect(bar.failures.map(\.id) == ["sa-0-h0"])
        #expect(bar.tray.count == 3)
    }

    /// A new chat's first turn runs while nothing is loaded yet: a reconnect must re-attach when
    /// a turn is working or finishing, or a helper the chat started is still live, and leave a
    /// chat with nothing in flight alone.
    @Test func newChatWithWorkInFlightReattaches() throws {
        var idle = HelperTracker()
        #expect(!ChatReattach.isNeeded(working: false, finishing: false, hasLiveHelpers: idle.hasLiveHelpers))
        #expect(ChatReattach.isNeeded(working: true, finishing: false, hasLiveHelpers: idle.hasLiveHelpers))
        #expect(ChatReattach.isNeeded(working: false, finishing: true, hasLiveHelpers: idle.hasLiveHelpers))
        // The parent turn ended during the outage; its helper still runs on the gateway.
        idle.apply(type: "subagent.start", payload: payload("""
        {"subagent_id": "sa-0-x", "goal": "Check sample 1", "task_index": 0, "task_count": 1, "delegation_id": "deleg_3"}
        """))
        #expect(ChatReattach.isNeeded(working: false, finishing: false, hasLiveHelpers: idle.hasLiveHelpers))
        // Once the helper has ended there is nothing to re-attach for.
        idle.apply(type: "subagent.complete", payload: payload("""
        {"subagent_id": "sa-0-x", "status": "failed", "text": "Sample check failed.", "duration_seconds": 5}
        """))
        #expect(!ChatReattach.isNeeded(working: false, finishing: false, hasLiveHelpers: idle.hasLiveHelpers))
    }

    @Test func mapsEveryStatus() {
        #expect(HelperStatus(wire: "queued") == .queued)
        #expect(HelperStatus(wire: "running") == .running)
        #expect(HelperStatus(wire: "completed") == .completed)
        #expect(HelperStatus(wire: "failed") == .failed)
        #expect(HelperStatus(wire: "error") == .error)
        #expect(HelperStatus(wire: "timeout") == .timeout)
        #expect(HelperStatus(wire: "interrupted") == .interrupted)
        #expect(HelperStatus(wire: "stalled") == .timeout)
        #expect(HelperStatus.allCases.filter(\.isFinished).count == 5)
        #expect(HelperStatus.timeout.isFailure && !HelperStatus.interrupted.isFailure)
    }

    @Test func nestsHelpersUnderTheirLead() throws {
        var tracker = HelperTracker()
        tracker.apply(type: "subagent.start", payload: payload("""
        {"subagent_id": "sa-0-lead", "goal": "Audit every folder", "task_index": 0, "task_count": 2, "depth": 0, "delegation_id": "deleg_top"}
        """))
        for index in 0..<3 {
            tracker.apply(type: "subagent.start", payload: payload("""
            {"subagent_id": "sa-\(index)-kid\(index)", "goal": "Folder \(index)", "task_index": \(index), "task_count": 3, "depth": 1,
             "parent_id": "sa-0-lead", "delegation_id": "deleg_nested"}
            """))
        }
        tracker.apply(type: "subagent.complete", payload: payload("""
        {"subagent_id": "sa-1-kid1", "goal": "Folder 1", "task_index": 1, "task_count": 3, "depth": 1, "parent_id": "sa-0-lead", "status": "completed"}
        """))
        // Grandchildren join their lead's team, not a team of their own.
        #expect(tracker.orderedTeams.count == 1)
        let team = try #require(tracker.team(id: "deleg_top"))
        #expect(team.topLevel.map(\.id) == ["sa-0-lead"])
        let kids = team.children(of: "sa-0-lead")
        #expect(kids.map { team.number(of: $0) } == ["1.1", "1.2", "1.3"])
        #expect(kids[1].status == .completed)
        #expect(team.number(of: team.topLevel[0]) == "1")
        // "Team · 5 helpers" counts everyone: the delegation's two and the lead's three.
        #expect(team.total == 2)
        #expect(team.everyone == 5)
    }

    @Test func reconcilesWithTheLiveList() throws {
        var tracker = HelperTracker()
        tracker.apply(type: "subagent.start", payload: payload("""
        {"subagent_id": "sa-0-x", "goal": "A", "task_index": 0, "task_count": 2, "delegation_id": "deleg_r"}
        """), sessionID: "rt")
        tracker.apply(type: "subagent.start", payload: payload("""
        {"subagent_id": "sa-1-y", "goal": "B", "task_index": 1, "task_count": 2, "delegation_id": "deleg_r"}
        """), sessionID: "rt")
        // Back after a while: only A is still live; B finished unseen; a failed delegation is reported.
        tracker.reconcile(list: payload("""
        {"subagents": [{"subagent_id": "sa-0-x", "parent_id": null, "depth": 0, "goal": "A", "delegation_id": "deleg_r",
                        "model": "m", "started_at": 1000.0, "status": "running", "tool_count": 7, "last_tool": "grep", "accepting_steer": false}],
         "delegations": [{"delegation_id": "deleg_r", "task_index": 1, "status": "timeout", "goal": "B", "error": "child exceeded 600 s"}]}
        """), sessionID: "rt")
        let team = try #require(tracker.team(id: "deleg_r"))
        #expect(team.helpers["sa-0-x"]?.status == .running)
        #expect(team.helpers["sa-0-x"]?.toolCount == 7)
        #expect(team.helpers["sa-0-x"]?.acceptingSteer == false)
        #expect(team.helpers["sa-1-y"]?.status == .timeout)
        #expect(team.helpers["sa-1-y"]?.failureText == "child exceeded 600 s")
    }

    @Test func helperUnlistedOnResumeFinishedUnseen() throws {
        var tracker = HelperTracker()
        tracker.apply(type: "subagent.start", payload: payload("""
        {"subagent_id": "sa-0-z", "goal": "Z", "task_index": 0, "task_count": 1, "delegation_id": "deleg_z"}
        """), sessionID: "rt")
        tracker.reconcile(list: payload(#"{"subagents": [], "delegations": []}"#), sessionID: "rt")
        let helper = try #require(tracker.helper("sa-0-z"))
        #expect(helper.status.isFinished)
        #expect(helper.endedUnseen)
        #expect(tracker.team(id: "deleg_z")?.isFinished == true)
    }

    @Test func confirmedCompletionUpdatesTeamFinishTime() {
        var tracker = HelperTracker()
        let t = Date(timeIntervalSince1970: 1000)
        tracker.apply(type: "subagent.start", payload: payload(#"{"subagent_id":"sa-0-x","delegation_id":"deleg_r"}"#), sessionID: "rt", now: t)
        tracker.reconcile(list: payload(#"{"subagents":[],"outcomes":[]}"#), sessionID: "rt", now: t.addingTimeInterval(1))
        tracker.apply(type: "subagent.complete", payload: payload(#"{"subagent_id":"sa-0-x","status":"completed"}"#), sessionID: "rt", now: t.addingTimeInterval(2))
        #expect(tracker.helper("sa-0-x")?.finishedAt == t.addingTimeInterval(2))
        #expect(tracker.team(id: "deleg_r")?.finishedAt == t.addingTimeInterval(2))
        tracker.apply(type: "subagent.complete", payload: payload(#"{"subagent_id":"sa-0-x","status":"completed"}"#), sessionID: "rt", now: t.addingTimeInterval(3))
        #expect(tracker.team(id: "deleg_r")?.finishedAt == t.addingTimeInterval(2))
    }

    @Test func teamFinishTimeFollowsHelpers() {
        let t = Date(timeIntervalSince1970: 1000)
        let a = payload(#"{"subagent_id":"sa-0-x","delegation_id":"deleg_r"}"#)
        let b = payload(#"{"subagent_id":"sa-1-y","delegation_id":"deleg_r"}"#)
        var tracker = HelperTracker()
        tracker.apply(type: "subagent.start", payload: a, now: t)
        tracker.apply(type: "subagent.start", payload: b, now: t)
        tracker.apply(type: "subagent.complete", payload: a, now: t.addingTimeInterval(1))
        #expect(tracker.team(id: "deleg_r")?.finishedAt == nil)
        tracker.apply(type: "subagent.complete", payload: b, now: t.addingTimeInterval(2))
        #expect(tracker.team(id: "deleg_r")?.finishedAt == t.addingTimeInterval(2))

        var revived = HelperTracker()
        revived.apply(type: "subagent.start", payload: a, now: t)
        revived.reconcile(list: payload(#"{"subagents":[]}"#), sessionID: nil, now: t.addingTimeInterval(1))
        revived.apply(type: "subagent.start", payload: a, now: t.addingTimeInterval(2))
        #expect(revived.team(id: "deleg_r")?.finishedAt == nil)
        revived.apply(type: "subagent.complete", payload: a, now: t.addingTimeInterval(3))
        #expect(revived.team(id: "deleg_r")?.finishedAt == t.addingTimeInterval(3))

        var snapshot = HelperTracker()
        snapshot.reconcile(list: payload(#"{"subagents":[],"outcomes":[{"delegation_id":"deleg_r","task_index":0,"status":"completed","completed_at":1001}]}"#), sessionID: nil, now: t.addingTimeInterval(5))
        #expect(snapshot.team(id: "deleg_r")?.finishedAt == t.addingTimeInterval(1))

        var saved = HelperTeam(id: "saved")
        var savedHelper = Helper(id: "h", goal: "", status: .completed)
        savedHelper.finishedAt = t
        saved.upsert(savedHelper)
        saved.finishedAt = t.addingTimeInterval(7)
        var loaded = HelperTracker()
        loaded.load(tree: saved)
        #expect(loaded.team(id: "saved")?.finishedAt == t.addingTimeInterval(7))
    }

    @Test func snapshotOutcomeFindsMissedFailure() throws {
        var tracker = HelperTracker()
        tracker.apply(type: "subagent.start", payload: payload(#"{"subagent_id":"sa-0-x","goal":"A","task_index":0,"delegation_id":"deleg_r"}"#), sessionID: "rt")
        let missed = payload(#"{"subagents":[],"delegations":[],"outcomes":[{"delegation_id":"deleg_r","task_index":0,"status":"failed"}]}"#)
        tracker.reconcile(list: missed, sessionID: "rt")
        let helper = try #require(tracker.helper("sa-0-x"))
        #expect(helper.status == .failed)
        #expect(helper.endedUnseen == false)
        #expect(helper.childSessionID == nil)
        #expect(HelperBarState(teams: tracker.orderedTeams, seenFailureKeys: []).failures.map(\.id) == ["sa-0-x"])
        // No saved thread to load: opening its page shows its own details, which clears the mark.
        #expect(helper.failureClears(on: .noSession))
        let seen: Set<String> = helper.failureClears(on: .noSession) ? [helper.failureKey] : []
        #expect(HelperBarState(teams: tracker.orderedTeams, seenFailureKeys: seen).failures.isEmpty)
        // Reconciling again does not bring the seen failure back.
        tracker.reconcile(list: missed, sessionID: "rt")
        #expect(HelperBarState(teams: tracker.orderedTeams, seenFailureKeys: seen).failures.isEmpty)

        // A failure with a child session waits for its thread: no load never clears it by itself.
        var threaded = HelperTracker()
        threaded.apply(type: "subagent.start", payload: payload(#"{"subagent_id":"sa-0-y","goal":"B","task_index":0,"delegation_id":"deleg_c","child_session_id":"child_y"}"#), sessionID: "rt")
        threaded.reconcile(list: payload(#"{"subagents":[],"delegations":[],"outcomes":[{"delegation_id":"deleg_c","task_index":0,"status":"failed"}]}"#), sessionID: "rt")
        let child = try #require(threaded.helper("sa-0-y"))
        #expect(child.status == .failed)
        #expect(!child.failureClears(on: .noSession))
        // A failed read (network, timeout, server error, missing connection) does not clear it.
        #expect(!child.failureClears(on: .failed))
        #expect(!child.failureClears(on: HelperPageLoad(BackendClient.Failure.http(502, "Bad Gateway"))))
        #expect(!child.failureClears(on: HelperPageLoad(BackendClient.Failure.http(404, "No such API endpoint: /api/sessions/child_y/messages"))))
        // The thread loaded, or the server says the session does not exist.
        #expect(child.failureClears(on: .loaded))
        #expect(child.failureClears(on: HelperPageLoad(BackendClient.Failure.http(404, "Session not found"))))
        #expect(HelperPageLoad(BackendClient.Failure.http(404, "Session not found")) == .notFound)
        // A live helper never clears a failure mark.
        let live = Helper(id: "sa-0-live", goal: "C", status: .running)
        #expect(!live.failureClears(on: .loaded))
        var unknownResult = Helper(id: "sa-0-u", goal: "D", status: .completed)
        unknownResult.endedUnseen = true
        #expect(!unknownResult.failureClears(on: .loaded))
    }

    @Test func unknownOutcomesStayUnknownUntilARealResult() throws {
        for field in ["outcomes", "delegations"] {
            for status in ["unknown", "future_status"] {
                var tracker = HelperTracker()
                tracker.apply(type: "subagent.start", payload: payload(#"{"subagent_id":"sa-0-x","delegation_id":"deleg_r"}"#), sessionID: "rt")
                tracker.reconcile(list: payload("""
                {"subagents":[],"\(field)":[{"delegation_id":"deleg_r","task_index":0,"status":"\(status)"}]}
                """), sessionID: "rt")
                let team = try #require(tracker.team(id: "deleg_r"))
                let helper = try #require(tracker.helper("sa-0-x"))
                #expect(helper.endedUnseen)
                #expect(!helper.status.isLive && !helper.status.isFailure)
                #expect(team.helpers.values.filter { $0.status.isFinished && !$0.endedUnseen }.count == 0)
                #expect(HelperBarState(teams: [team], seenFailureKeys: []).isEmpty)
                tracker.reconcile(list: payload(#"{"subagents":[],"outcomes":[{"delegation_id":"deleg_r","task_index":0,"status":"failed"}]}"#), sessionID: "rt")
                #expect(tracker.helper("sa-0-x")?.status == .failed)
                #expect(tracker.helper("sa-0-x")?.endedUnseen == false)
            }
        }
    }

    @Test func liveEvidenceRevivesOnlyUnconfirmedResults() throws {
        let start = payload(#"{"subagent_id":"sa-0-x","delegation_id":"deleg_r"}"#)
        let empty = payload(#"{"subagents":[],"outcomes":[]}"#)
        let live = payload(#"{"subagents":[{"subagent_id":"sa-0-x","delegation_id":"deleg_r","status":"running"}],"outcomes":[]}"#)
        let t = Date(timeIntervalSince1970: 1000)
        for event in [true, false] {
            var tracker = HelperTracker()
            tracker.apply(type: "subagent.start", payload: start, sessionID: "rt", now: t)
            tracker.reconcile(list: empty, sessionID: "rt", now: t.addingTimeInterval(1))
            if event {
                tracker.apply(type: "subagent.start", payload: start, sessionID: "rt", now: t.addingTimeInterval(2))
            } else {
                tracker.reconcile(list: live, sessionID: "rt", now: t.addingTimeInterval(2))
            }
            let helper = try #require(tracker.helper("sa-0-x"))
            #expect(helper.status == .running && !helper.endedUnseen && helper.finishedAt == nil)
            #expect(tracker.team(id: "deleg_r")?.finishedAt == nil)
            tracker.apply(type: "subagent.complete", payload: payload(#"{"subagent_id":"sa-0-x","status":"failed"}"#), sessionID: "rt")
            if event {
                tracker.apply(type: "subagent.start", payload: start, sessionID: "rt")
            } else {
                tracker.reconcile(list: live, sessionID: "rt")
            }
            #expect(tracker.helper("sa-0-x")?.status == .failed)
            #expect(tracker.helper("sa-0-x")?.endedUnseen == false)
        }
    }

    @Test func delegationResultAddsMetadataToAdoptedOutcomes() throws {
        var tracker = HelperTracker()
        let t = Date(timeIntervalSince1970: 1000)
        tracker.reconcile(list: payload(#"{"subagents":[],"outcomes":[{"delegation_id":"deleg_r","task_index":0,"status":"failed"},{"delegation_id":"deleg_r","task_index":1,"status":"completed"}]}"#), sessionID: "rt", now: t)
        let before = try #require(tracker.team(id: "deleg_r"))
        tracker.delegationReturned(callID: "call", result: payload(#"{"delegation_id":"deleg_r","goals":["A","B"],"subagent_ids":["sa-0-x","sa-1-y"]}"#), sessionID: "rt", now: t.addingTimeInterval(1))
        let after = try #require(tracker.team(id: "deleg_r"))
        #expect(after.order == ["sa-0-x", "sa-1-y"])
        for (index, id) in after.order.enumerated() {
            let old = try #require(before.helpers[before.order[index]])
            let helper = try #require(after.helpers[id])
            #expect(helper.goal == ["A", "B"][index] && helper.taskCount == 2)
            #expect(helper.status == old.status && helper.startedAt == old.startedAt && helper.finishedAt == old.finishedAt)
        }
    }

    @Test func barProjectsLiveAndUnseenFailures() {
        var team = HelperTeam(id: "team")
        for index in 0..<7 {
            team.upsert(Helper(id: "h\(index)", goal: "Goal", taskIndex: index,
                               status: index == 6 ? .queued : .running,
                               startedAt: Date(timeIntervalSince1970: Double(index))))
        }
        team.upsert(Helper(id: "kid", parentID: "h0", depth: 1, goal: "Nested", status: .timeout))
        team.upsert(Helper(id: "stopped", goal: "Stopped", status: .interrupted))
        let state = HelperBarState(teams: [team], seenFailureKeys: [])
        #expect(state.live.count == 7)
        #expect(state.faces.count == 5)
        #expect(state.failures.map(\.id) == ["kid"])
        #expect(state.tray.map(\.id) == (0..<7).map { "h\($0)" } + ["kid"])
        #expect(HelperBarState(teams: [team], seenFailureKeys: ["kid"]).failures.isEmpty)
        #expect(HelperBarState(teams: [], seenFailureKeys: []).isEmpty)
    }

    @Test func snapshotAndEventOrdersKeepKnownResult() {
        let start = payload(#"{"subagent_id":"sa-0-x","goal":"A","task_index":0,"delegation_id":"deleg_r"}"#)
        let complete = payload(#"{"subagent_id":"sa-0-x","status":"failed"}"#)
        let unknown = payload(#"{"subagents":[],"delegations":[],"outcomes":[]}"#)
        let known = payload(#"{"subagents":[],"delegations":[],"outcomes":[{"delegation_id":"deleg_r","task_index":0,"status":"failed"}]}"#)
        for order in [[0, 1, 2], [0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0]] {
            var tracker = HelperTracker()
            tracker.apply(type: "subagent.start", payload: start, sessionID: "rt")
            for step in order {
                switch step {
                case 0: tracker.reconcile(list: unknown, sessionID: "rt")
                case 1: tracker.reconcile(list: known, sessionID: "rt")
                default: tracker.apply(type: "subagent.complete", payload: complete, sessionID: "rt")
                }
            }
            tracker.apply(type: "subagent.start", payload: start, sessionID: "rt")
            tracker.apply(type: "subagent.complete", payload: complete, sessionID: "rt")
            #expect(tracker.helper("sa-0-x")?.status == .failed)
            #expect(tracker.helper("sa-0-x")?.endedUnseen == false)
            #expect(HelperBarState(teams: tracker.orderedTeams, seenFailureKeys: ["delegation:deleg_r:0"]).isEmpty)
        }
    }

    @Test func failureIdentitySurvivesSyntheticAndRealIDs() throws {
        let snapshot = payload(#"{"subagents":[],"delegations":[{"delegation_id":"deleg_r-1","task_index":0,"status":"failed","goal":"A","error":"bad"},{"delegation_id":"deleg_r-2","task_index":1,"status":"failed","goal":"B"}]}"#)
        let start = payload(#"{"subagent_id":"sa-0-real","goal":"A","task_index":0,"delegation_id":"deleg_r"}"#)
        var first = HelperTracker()
        first.apply(type: "subagent.start", payload: start, sessionID: "rt")
        first.apply(type: "subagent.complete", payload: payload(#"{"subagent_id":"sa-0-real","status":"failed"}"#), sessionID: "rt")
        let realKey = try #require(first.helper("sa-0-real")?.failureKey)
        var reopened = HelperTracker()
        reopened.reconcile(list: snapshot, sessionID: "rt")
        let synthetic = try #require(reopened.orderedTeams.first?.helpers.values.first(where: { $0.taskIndex == 0 }))
        #expect(synthetic.isSynthetic && synthetic.childSessionID == nil)
        #expect(synthetic.failureKey == realKey)
        #expect(HelperBarState(teams: reopened.orderedTeams, seenFailureKeys: [realKey]).failures.count == 1)
        let other = try #require(reopened.orderedTeams.first?.helpers.values.first(where: { $0.taskIndex == 1 }))
        #expect(other.failureKey != realKey)
        let before = reopened.orderedTeams[0].order
        reopened.apply(type: "subagent.start", payload: start, sessionID: "rt")
        let real = try #require(reopened.helper("sa-0-real"))
        #expect(real.status == .failed && !real.isSynthetic && real.failureKey == synthetic.failureKey)
        #expect(reopened.orderedTeams[0].helpers.count == 2)
        #expect(reopened.orderedTeams[0].order == before.map { $0 == synthetic.id ? real.id : $0 })
        #expect(HelperBarState(teams: reopened.orderedTeams, seenFailureKeys: [synthetic.failureKey]).failures.count == 1)
        let nested = Helper(id: "kid", parentID: "sa-0-real", depth: 1, goal: "Nested", delegationID: "deleg_r")
        #expect(nested.failureKey == "kid")
    }

    @Test func readsAMissedSteerFromTheSummary() {
        var helper = Helper(id: "sa-0-q", goal: "Q")
        helper.summary = "Done the audit.\n\n[steer did not land — the subagent finished before it could be delivered: Skip the Widgets target]"
        #expect(helper.missedSteerText == "Skip the Widgets target")
        #expect(helper.cleanSummary == "Done the audit.")
        helper.summary = "Plain summary"
        #expect(helper.missedSteerText == nil)
    }

    @Test func savedTreesRoundTrip() throws {
        var tracker = HelperTracker()
        tracker.apply(type: "subagent.start", payload: payload("""
        {"subagent_id": "sa-0-a", "goal": "Lead", "task_index": 0, "task_count": 1, "delegation_id": "deleg_s", "model": "opus"}
        """))
        tracker.apply(type: "subagent.start", payload: payload("""
        {"subagent_id": "sa-0-b", "goal": "Kid", "task_index": 0, "task_count": 1, "depth": 1, "parent_id": "sa-0-a"}
        """))
        tracker.apply(type: "subagent.complete", payload: payload("""
        {"subagent_id": "sa-0-b", "goal": "Kid", "task_index": 0, "status": "failed", "text": "Boom", "duration_seconds": 3}
        """))
        tracker.apply(type: "subagent.complete", payload: payload("""
        {"subagent_id": "sa-0-a", "goal": "Lead", "task_index": 0, "status": "completed", "summary": "All good", "duration_seconds": 9,
         "files_written": ["a.swift"]}
        """))
        let team = try #require(tracker.team(id: "deleg_s"))
        let rows = team.helpers.values.map(SpawnTree.row(for:))
        let file = JSONValue.object(["session_id": .string("s1"), "started_at": .number(1000), "finished_at": .number(1009), "subagents": .array(rows)])
        let loaded = SpawnTree.team(from: file, id: "deleg_s", path: "/x.json")
        #expect(loaded.topLevel.map(\.goal) == ["Lead"])
        #expect(loaded.children(of: "sa-0-a").first?.status == .failed)
        #expect(loaded.children(of: "sa-0-a").first?.failureText == "Boom")
        #expect(loaded.helpers["sa-0-a"]?.summary == "All good")
        #expect(loaded.helpers["sa-0-a"]?.filesWritten == ["a.swift"])
        #expect(loaded.isFinished)
        #expect(loaded.savedPath == "/x.json")
        // The TUI's field names.
        if case .object(let row) = SpawnTree.row(for: try #require(team.helpers["sa-0-b"])) {
            #expect(Set(["id", "goal", "status", "depth", "parentId", "index", "taskCount", "toolCount", "tools", "notes", "thinking"]).isSubset(of: row.keys))
        } else {
            Issue.record("row isn't an object")
        }
    }

    @Test func savedTreePreservesUnknownSyntheticAndChildSession() throws {
        var helper = Helper(id: "synthetic", goal: "Investigate", status: .completed)
        helper.endedUnseen = true
        helper.isSynthetic = true
        helper.childSessionID = "child-session"
        let file = JSONValue.object(["subagents": .array([SpawnTree.row(for: helper)])])
        let restored = try #require(SpawnTree.team(from: file, id: "team").helpers["synthetic"])
        #expect(restored.endedUnseen)
        #expect(restored.isSynthetic)
        #expect(restored.childSessionID == "child-session")
    }

    @Test func oldSavedRowsKeepTheirDefaults() throws {
        let file = JSONValue.object(["subagents": .array([
            .object(["id": .string("old"), "status": .string("running")]),
            .object(["id": .string("done"), "status": .string("completed")]),
        ])])
        let team = SpawnTree.team(from: file, id: "team")
        let live = try #require(team.helpers["old"])
        let done = try #require(team.helpers["done"])
        #expect(live.status == .interrupted && !live.endedUnseen && !live.isSynthetic)
        #expect(done.status == .completed && !done.endedUnseen && !done.isSynthetic)
    }

    @Test func clientSendsTheSessionAndNoProfile() async throws {
        actor Calls { var list: [(String, [String: JSONValue])] = []; func add(_ m: String, _ p: [String: JSONValue]) { list.append((m, p)) } }
        let calls = Calls()
        let client = HelpersClient { method, params in
            await calls.add(method, params)
            switch method {
            case "subagent.steer": return .object(["status": .string("rejected")])
            case "subagent.interrupt": return .object(["found": .bool(false)])
            case "delegation.status": return payload(#"{"active": [{}, {}], "paused": true, "max_spawn_depth": 2, "max_concurrent_children": 10}"#)
            default: return .object([:])
            }
        }
        #expect(try await client.steer(sessionID: "rt", helperID: "sa-0-a", text: "Skip it") == .rejected)
        #expect(try await client.interrupt(sessionID: "rt", helperID: "sa-0-a") == false)
        let status = try await client.status()
        #expect(status.paused && status.maxSpawnDepth == 2 && status.activeCount == 2)
        _ = try await client.setPaused(true)
        let list = await calls.list
        #expect(list[0].1["session_id"] == .string("rt"))
        #expect(list[0].1["subagent_id"] == .string("sa-0-a"))
        #expect(list.allSatisfy { $0.1["profile"] == nil })
        #expect(list[3].0 == "delegation.pause" && list[3].1["paused"] == .bool(true))
    }

    /// A helper waits on a running sibling: with none of its team listed it isn't waiting any more.
    @Test func waitingHelperWithNoListedSiblingFinished() throws {
        var tracker = HelperTracker()
        tracker.delegationReturned(callID: "call_w", result: .string("""
        {"status": "dispatched", "delegation_id": "deleg_w", "goals": ["A", "B"], "subagent_ids": ["sa-0-a", "sa-1-b"]}
        """), sessionID: "rt")
        tracker.apply(type: "subagent.start", payload: payload("""
        {"subagent_id": "sa-0-a", "goal": "A", "task_index": 0, "task_count": 2, "delegation_id": "deleg_w"}
        """), sessionID: "rt")
        // A runs, so B still waits for its slot.
        tracker.reconcile(list: payload(#"{"subagents": [{"subagent_id": "sa-0-a", "goal": "A", "status": "running", "depth": 0}], "delegations": []}"#), sessionID: "rt")
        #expect(tracker.helper("sa-1-b")?.status == .queued)
        // Later nothing is listed: both ran out of sight.
        tracker.reconcile(list: payload(#"{"subagents": [], "delegations": []}"#), sessionID: "rt")
        #expect(tracker.helper("sa-0-a")?.endedUnseen == true)
        #expect(tracker.helper("sa-1-b")?.status == .completed)
        #expect(tracker.team(id: "deleg_w")?.isFinished == true)
    }

    /// `subagent.tail` text as tools/delegation_live_log.py writes it.
    @Test func parsesTheLiveTranscript() {
        let text = """
        === Hermes subagent live transcript ===
        delegation: deleg_1   task: 0
        goal: Audit the app targets
        started: 2026-10-15 09:41:00
        (append-only; streams while the subagent runs — tail -f me)
        ========================================
        09:41:00 user     | kickoff: Audit the app targets
        09:41:00 start    | Audit the app targets
        09:41:02 assistant| I'll find every target's concurrency setting first.
        09:41:03 tool     | -> read_file(Hermes.xcodeproj/project.pbxproj)
        09:41:03 result   | read_file ok 0.2s: 2,410 lines
        09:41:05 think    | Three targets look minimal.
        09:41:09 result   | terminal ERROR 600.0s: child exceeded 600 s
        09:41:10 final    | status=timeout duration=600s
        """
        let lines = HelperTranscript.parse(text)
        #expect(lines == [
            .text("I'll find every target's concurrency setting first."),
            .tool(name: "read_file", arguments: "Hermes.xcodeproj/project.pbxproj"),
            .result(name: "read_file", text: "2,410 lines", isError: false),
            .thinking("Three targets look minimal."),
            .result(name: "terminal", text: "child exceeded 600 s", isError: true),
        ])
        // Cut to its last 16 KB, the first line may be partial: it goes.
        #expect(HelperTranscript.parse("ead_file ok\n09:41:02 assistant| Hi", truncated: true) == [.text("Hi")])
    }

    /// A chat reopened after its run: `subagent.list` may name a failure before the saved tree loads;
    /// the tree then fills in the team instead of being skipped.
    @Test func savedTreeReplacesATeamKnownFromItsFailures() throws {
        var tracker = HelperTracker()
        tracker.reconcile(list: payload("""
        {"subagents": [], "delegations": [{"delegation_id": "deleg_p", "task_index": 2, "status": "timeout", "goal": "Run tests", "error": "Timed out after 600s"}]}
        """), sessionID: "rt")
        #expect(tracker.team(id: "deleg_p")?.isPartial == true)
        #expect(tracker.team(id: "deleg_p")?.helpers.count == 1)
        var tree = HelperTeam(id: "deleg_p")
        for index in 0..<4 {
            tree.upsert(Helper(id: "sa-\(index)-x", goal: "Goal \(index)", taskIndex: index, status: index == 2 ? .timeout : .completed))
        }
        tracker.load(tree: tree)
        let team = try #require(tracker.team(id: "deleg_p"))
        #expect(!team.isPartial)
        #expect(team.helpers.count == 4)
        #expect(team.failedCount == 1)
        #expect(tracker.helper("sa-2-x")?.status == .timeout)
    }
}

/// A failed helper's row gives Hermes's first line, never just "Failed".
@Suite("Helpers: failure line")
struct HelperFailureLineTests {
    private func helper(_ text: String?) -> Helper {
        var helper = Helper(id: "sa-0-a", goal: "Check", status: .failed)
        helper.failureText = text
        return helper
    }

    @Test func theFirstLineOfHermessWords() {
        #expect(helper("Rate limited by the provider\nTraceback …").failureFirstLine == "Rate limited by the provider")
    }

    @Test func aLeadingFailedIsntSaidTwice() {
        #expect(helper("Failed: tool error").failureFirstLine == "tool error")
        #expect(helper("Failed").failureFirstLine == nil)
    }

    @Test func noWordsLeaveNoLine() {
        #expect(helper(nil).failureFirstLine == nil)
        #expect(helper("\n  \n").failureFirstLine == nil)
    }

    @Test func hiddenCharactersShow() {
        #expect(helper("Denied \u{202E}txt").failureFirstLine?.contains("⟨U+202E⟩") == true)
    }
}
