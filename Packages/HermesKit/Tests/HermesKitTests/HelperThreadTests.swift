import Foundation
import Testing
@testable import HermesKit

private func payload(_ text: String) -> JSONValue {
    JSONValue.parse(text) ?? .null
}

@Suite("Helper thread and cards")
struct HelperThreadTests {
    /// The thread's own draft is per helper and never touches another helper or the main chat.
    @Test func eachHelperThreadKeepsItsOwnDraft() {
        var drafts = HelperDrafts()
        drafts.setDraft("Check the tests too", for: "sa-1-a")
        drafts.setDraft("Also the docs", for: "sa-2-b")
        #expect(drafts.draft(for: "sa-1-a") == "Check the tests too")
        #expect(drafts.draft(for: "sa-2-b") == "Also the docs")
        #expect(drafts.draft(for: "sa-3-c") == "")
        #expect(drafts.takeDraft(for: "sa-1-a") == "Check the tests too")
        #expect(drafts.draft(for: "sa-1-a") == "")
        #expect(drafts.draft(for: "sa-2-b") == "Also the docs")
    }

    /// One card per subagent, the same card from running through done, failed and stopped.
    @Test func oneCardPerSubagentFromRunningToEnded() throws {
        var tracker = HelperTracker()
        let t0 = Date(timeIntervalSince1970: 1_000)
        tracker.delegationStarted(callID: "call_1")
        tracker.delegationReturned(callID: "call_1", result: .string("""
        {"status": "dispatched", "delegation_id": "deleg_1",
         "goals": ["Audit targets", "Summarise notes", "Run tests"],
         "subagent_ids": ["sa-0-aaa", "sa-1-bbb", "sa-2-ccc"], "count": 3}
        """), sessionID: "rt1", now: t0)
        tracker.apply(type: "subagent.start", payload: payload("""
        {"subagent_id": "sa-0-aaa", "goal": "Audit targets", "task_index": 0, "task_count": 3, "delegation_id": "deleg_1"}
        """), now: t0.addingTimeInterval(1))
        tracker.apply(type: "subagent.tool", payload: payload("""
        {"subagent_id": "sa-0-aaa", "task_index": 0, "task_count": 3, "tool_name": "read_file", "tool_preview": "A.swift", "tool_count": 1}
        """), now: t0.addingTimeInterval(2))
        let liveTeam = try #require(tracker.team(id: "deleg_1"))
        let live = HelperCards.states(for: liveTeam)
        #expect(live.map(\.id) == ["sa-0-aaa", "sa-1-bbb", "sa-2-ccc"])
        #expect(Set(live.map(\.id)).count == live.count)
        #expect(live[0].phase == .running)
        #expect(live[0].activity == "read_file A.swift")
        #expect(live[1].phase == .queued)
        #expect(live[2].phase == .queued)

        tracker.apply(type: "subagent.complete", payload: payload("""
        {"subagent_id": "sa-0-aaa", "task_index": 0, "task_count": 3, "status": "completed", "summary": "Done.", "duration_seconds": 4}
        """), now: t0.addingTimeInterval(5))
        tracker.apply(type: "subagent.complete", payload: payload("""
        {"subagent_id": "sa-1-bbb", "task_index": 1, "task_count": 3, "status": "failed", "text": "No", "duration_seconds": 2}
        """), now: t0.addingTimeInterval(6))
        tracker.apply(type: "subagent.complete", payload: payload("""
        {"subagent_id": "sa-2-ccc", "task_index": 2, "task_count": 3, "status": "interrupted", "text": "Stopped"}
        """), now: t0.addingTimeInterval(7))
        let endedTeam = try #require(tracker.team(id: "deleg_1"))
        let ended = HelperCards.states(for: endedTeam)
        #expect(ended.map(\.id) == live.map(\.id))
        #expect(ended.map(\.phase) == [.done, .failed, .stopped])
        #expect(ended[0].activity == "Done")
        #expect(HelperCards.canShow(endedTeam))

        let page = HelperCards.shown(ended, expanded: false)
        #expect(page.shown.count == 3)
        #expect(page.more == 0)
    }

    /// Cards read in `task_index` order (1, 2, 3), even when the start events arrive as 1, 3, 2.
    @Test func cardsFollowTaskIndexOrderNotArrivalOrder() throws {
        var tracker = HelperTracker()
        let t0 = Date(timeIntervalSince1970: 1_000)
        tracker.apply(type: "subagent.start", payload: payload("""
        {"subagent_id": "sa-0-aaa", "goal": "Audit targets", "task_index": 0, "task_count": 3, "delegation_id": "deleg_1"}
        """), now: t0.addingTimeInterval(1))
        tracker.apply(type: "subagent.start", payload: payload("""
        {"subagent_id": "sa-2-ccc", "goal": "Run tests", "task_index": 2, "task_count": 3, "delegation_id": "deleg_1"}
        """), now: t0.addingTimeInterval(2))
        tracker.apply(type: "subagent.start", payload: payload("""
        {"subagent_id": "sa-1-bbb", "goal": "Summarise notes", "task_index": 1, "task_count": 3, "delegation_id": "deleg_1"}
        """), now: t0.addingTimeInterval(3))
        let team = try #require(tracker.team(id: "deleg_1"))
        #expect(team.order == ["sa-0-aaa", "sa-2-ccc", "sa-1-bbb"])
        let states = HelperCards.states(for: team)
        #expect(states.map(\.id) == ["sa-0-aaa", "sa-1-bbb", "sa-2-ccc"])
        #expect(states.map(\.name) == ["Audit targets", "Summarise notes", "Run tests"])
    }

    /// Five cards, then Show more in place.
    @Test func fiveCardsThenShowMore() {
        var team = HelperTeam(id: "deleg_many")
        for index in 0..<7 {
            team.upsert(Helper(id: "sa-\(index)-h", goal: "Check \(index)", taskIndex: index, status: .running))
        }
        let states = HelperCards.states(for: team)
        let first = HelperCards.shown(states, expanded: false)
        #expect(first.shown.count == 5)
        #expect(first.more == 2)
        let all = HelperCards.shown(states, expanded: true)
        #expect(all.shown.count == 7)
        #expect(all.more == 0)
    }

    /// "Follow up in main chat": names the helper, keeps an existing draft as it is and adds the
    /// started text on a new line; the same text merged twice is added once.
    @Test func followUpTextKeepsExistingDraftAndMergesOnce() {
        let helper = Helper(id: "sa-1-a", goal: "Audit targets", taskIndex: 0, status: .completed)
        let name = HelperFollowUp.name(of: helper, number: "1")
        #expect(name == "Audit targets")
        let started = HelperFollowUp.startedText(helperName: name, typed: "And check the tests")
        #expect(started.contains("Audit targets"))
        #expect(started.contains("And check the tests"))

        var draft = "My own note\nwith a second line"
        let merged = HelperFollowUp.merged(into: draft, started: started)
        #expect(merged == draft + "\n" + started)
        #expect(merged.hasPrefix(draft))
        draft = merged
        #expect(HelperFollowUp.merged(into: draft, started: started) == draft)
        #expect(HelperFollowUp.merged(into: "", started: started) == started)

        // An empty goal still names the subagent.
        let unnamed = Helper(id: "sa-2-b", goal: "", taskIndex: 1)
        #expect(HelperFollowUp.name(of: unnamed, number: "2") == "Helper 2")
    }

    /// A note refused at the end is kept as the started text in the main chat, never doubled.
    @Test func refusedNoteIsKeptAndNotDoubled() {
        var helper = Helper(id: "sa-1-a", goal: "Audit targets", taskIndex: 0, status: .running)
        helper.status = .completed
        #expect(HelperThreadBox(helper: helper) == .ended)
        let started = HelperFollowUp.startedText(helperName: "Audit targets", typed: "Please also check the tests")
        #expect(started.contains("Please also check the tests"))
        let once = HelperFollowUp.merged(into: "Existing draft", started: started)
        let twice = HelperFollowUp.merged(into: once, started: started)
        #expect(once == twice)
        #expect(twice.components(separatedBy: "Please also check the tests").count == 2)
    }

    /// The thread shows a box only while it can take a note; otherwise one short line why.
    @Test func threadBoxState() {
        var helper = Helper(id: "sa-1-a", goal: "Task", taskIndex: 0, status: .queued)
        #expect(HelperThreadBox(helper: helper) == .waitingForSlot)
        #expect(HelperThreadBox(helper: helper).note?.isEmpty == false)
        helper.status = .running
        helper.acceptingSteer = true
        #expect(HelperThreadBox(helper: helper) == .compose)
        #expect(HelperThreadBox(helper: helper).note == nil)
        helper.acceptingSteer = false
        #expect(HelperThreadBox(helper: helper) == .notTakingNotes)
        #expect(HelperThreadBox(helper: helper).note?.isEmpty == false)
        helper.status = .failed
        #expect(HelperThreadBox(helper: helper) == .ended)
        #expect(HelperThreadBox(helper: helper).note == nil)
    }

    /// An approval that waits closes a thread that would cover it (pushed page, call sheet,
    /// Inspector sheet) and stops taps from opening one; the side panel stays, and its tap opens.
    @Test func approvalVisibilityPerSurface() {
        for surface in [HelperThreadSurface.pushedPage, .callSheet, .inspectorSheet] {
            let waiting = HelperThreadVisibility(surface: surface, approvalWaits: true)
            #expect(waiting.closes)
            #expect(!waiting.opens)
            let clear = HelperThreadVisibility(surface: surface, approvalWaits: false)
            #expect(!clear.closes)
            #expect(clear.opens)
        }
        let panelWaiting = HelperThreadVisibility(surface: .sidePanel, approvalWaits: true)
        #expect(!panelWaiting.closes)
        #expect(panelWaiting.opens)
        let panelClear = HelperThreadVisibility(surface: .sidePanel, approvalWaits: false)
        #expect(!panelClear.closes)
        #expect(panelClear.opens)
    }

    /// A helper whose result is unknown shows Ended, stays on a card (also in Bot chats) and
    /// turns to the real result once Hermes reports it; a partial run keeps today's row.
    @Test func unknownResultCardIsNeutralUntilResultArrives() throws {
        var tracker = HelperTracker()
        tracker.delegationReturned(callID: "call_1", result: .string("""
        {"status": "dispatched", "delegation_id": "deleg_1", "goals": ["Audit targets"],
         "subagent_ids": ["sa-0-aaa"], "count": 1}
        """), sessionID: "rt1")
        tracker.reconcile(list: payload("""
        {"subagents": [], "delegations": [], "outcomes": []}
        """), sessionID: "rt1")
        let unknownTeam = try #require(tracker.team(id: "deleg_1"))
        #expect(unknownTeam.all.allSatisfy { $0.endedUnseen })
        #expect(HelperCards.canShow(unknownTeam))
        let neutral = try #require(HelperCards.states(for: unknownTeam).first)
        #expect(neutral.phase == .ended)
        #expect(neutral.activity == "Ended")
        #expect(!neutral.isFailure)
        #expect(!neutral.isLive)

        tracker.reconcile(list: payload("""
        {"subagents": [], "delegations": [], "outcomes": [{"delegation_id": "deleg_1", "task_index": 0, "status": "failed"}]}
        """), sessionID: "rt1")
        let resolvedTeam = try #require(tracker.team(id: "deleg_1"))
        #expect(resolvedTeam.all.allSatisfy { !$0.endedUnseen })
        let resolved = try #require(HelperCards.states(for: resolvedTeam).first)
        #expect(resolved.phase == .failed)
        #expect(resolved.isFailure)

        var partial = HelperTeam(id: "deleg_partial")
        partial.isPartial = true
        partial.upsert(Helper(id: "sa-0-a", goal: "Audit", taskIndex: 0, status: .completed))
        #expect(!HelperCards.canShow(partial))
        var missing = HelperTeam(id: "deleg_missing")
        missing.upsert(Helper(id: "sa-0-a", goal: "Audit", taskIndex: 0, taskCount: 2, status: .completed))
        #expect(!HelperCards.canShow(missing))
    }

    /// Pressing Follow up again for the same helper never adds the header or the same text twice,
    /// even after typed text went along on the first press; new text typed since is kept.
    @Test func followUpSecondPressAddsNoHeaderOrDuplicateButKeepsNewText() {
        let startedWithTyped = HelperFollowUp.startedText(helperName: "Audit targets", typed: "And check the tests")
        let startedHeader = HelperFollowUp.startedText(helperName: "Audit targets", typed: "")
        let once = HelperFollowUp.merged(into: "Existing draft", started: startedWithTyped)
        #expect(once == "Existing draft\n" + startedWithTyped)
        #expect(HelperFollowUp.merged(into: once, started: startedHeader) == once)
        #expect(HelperFollowUp.merged(into: once, started: startedWithTyped) == once)

        let withNewText = HelperFollowUp.merged(into: once, started: HelperFollowUp.startedText(helperName: "Audit targets", typed: "Also the docs"))
        #expect(withNewText == once + "\nAlso the docs")
        #expect(withNewText.components(separatedBy: "Follow up with helper: Audit targets").count == 2)
        #expect(withNewText.contains("And check the tests"))
        #expect(withNewText.hasSuffix("Also the docs"))

        let fresh = HelperFollowUp.merged(into: "Existing draft", started: startedHeader)
        #expect(fresh == "Existing draft\n" + startedHeader)
        #expect(HelperFollowUp.merged(into: fresh, started: startedHeader) == fresh)
    }

    private func note(_ text: String, at time: TimeInterval, state: HelperThreadNote.State = .waiting) -> HelperThreadNote {
        HelperThreadNote(text: text, state: state, sentAt: Date(timeIntervalSince1970: time))
    }

    private func steerRow(_ id: Int, _ text: String, at time: TimeInterval?) -> SessionMessage {
        var row = SessionMessage(id: id, role: "user", content: .text(text),
                                 timestamp: time.map { Date(timeIntervalSince1970: $0) }, displayKind: "steer")
        row.displayContent = text
        return row
    }

    /// Every note the person sees in the thread, as text and whether it still waits to be read.
    private func visibleNotes(in items: [TranscriptItem]) -> [(text: String, waiting: Bool)] {
        items.flatMap { item -> [(text: String, waiting: Bool)] in
            switch item {
            case .user(let entry) where entry.isSteer: return [(entry.text, entry.isWaiting)]
            case .assistant(let turn): return turn.steers.map { ($0.text, $0.isWaiting) }
            default: return []
            }
        }
    }

    private func visibleIDs(in items: [TranscriptItem]) -> [String] {
        items.flatMap { item -> [String] in
            var ids = [item.id]
            if case .assistant(let turn) = item {
                ids += turn.steers.map(\.id)
                ids += turn.steps.map(\.id)
            }
            return ids
        }
    }

    /// A note whose words are part of the task text still shows in the thread, once, waiting.
    @Test func noteThatIsPartOfTheTaskStillShows() {
        let t0 = Date(timeIntervalSince1970: 1_000)
        let messages = [
            SessionMessage(id: 1, role: "user", content: .text("Audit targets"), timestamp: t0),
            SessionMessage(id: 2, role: "assistant", content: .text("Checking the sample."), timestamp: t0.addingTimeInterval(2)),
        ]
        let items = HelperThreadOrder.items(messages, notes: [note("Audit", at: 1_003)])
        let notes = visibleNotes(in: items)
        #expect(notes.count == 1)
        #expect(notes.first?.text == "Audit")
        #expect(notes.first?.waiting == true)

        // A plain user row with the note's exact words is not a steer row, so it stands for no note.
        let plain = messages + [SessionMessage(id: 3, role: "user", content: .text("Audit"),
                                               timestamp: t0.addingTimeInterval(4))]
        let afterPlain = visibleNotes(in: HelperThreadOrder.items(plain, notes: [note("Audit", at: 1_005)]))
        #expect(afterPlain.count == 1)
        #expect(afterPlain.first?.waiting == true)
    }

    /// The same note sent twice shows twice: one saved steer row stands for one note only.
    @Test func sameNoteSentTwiceShowsOncePerSend() {
        let t0 = Date(timeIntervalSince1970: 2_000)
        let messages = [
            SessionMessage(id: 1, role: "user", content: .text("Audit targets"), timestamp: t0),
            SessionMessage(id: 2, role: "assistant", content: .text("Working."), timestamp: t0.addingTimeInterval(1)),
            steerRow(3, "Check tests", at: 2_004),
        ]
        let notes = [note("Check tests", at: 2_002), note("Check tests", at: 2_003)]
        let once = visibleNotes(in: HelperThreadOrder.items(messages, notes: notes))
        #expect(once.count == 2)
        #expect(once.filter(\.waiting).count == 1)
        #expect(once.filter { !$0.waiting }.count == 1)

        let twice = visibleNotes(in: HelperThreadOrder.items(messages + [steerRow(4, "Check tests", at: 2_005)], notes: notes))
        #expect(twice.count == 2)
        #expect(twice.allSatisfy { !$0.waiting })
    }

    /// A note sent while a tool runs keeps the tool's result and the reply in one turn, with
    /// unique row ids.
    @Test func noteSentWhileToolRunsKeepsResultAndOneTurn() throws {
        let t0 = Date(timeIntervalSince1970: 3_000)
        let call = ToolCall(id: "call_1", name: "read_file", arguments: "{}")
        let messages = [
            SessionMessage(id: 1, role: "user", content: .text("Audit targets"), timestamp: t0),
            SessionMessage(id: 2, role: "assistant", content: .text(""), toolCalls: [call], timestamp: t0.addingTimeInterval(1)),
            SessionMessage(id: 3, role: "tool", content: .text("Sample check complete."), toolCallID: "call_1",
                           toolName: "read_file", timestamp: t0.addingTimeInterval(4)),
            SessionMessage(id: 4, role: "assistant", content: .text("All done."), timestamp: t0.addingTimeInterval(5)),
        ]
        let items = HelperThreadOrder.items(messages, notes: [note("Check tests", at: 3_002)])
        let turns = items.compactMap { item -> AssistantTurn? in
            if case .assistant(let turn) = item { return turn }
            return nil
        }
        #expect(turns.count == 1)
        let turn = try #require(turns.first)
        let tool = try #require(turn.steps.compactMap { step -> ToolActivity? in
            if case .tool(let tool) = step { return tool }
            return nil
        }.first)
        #expect(tool.result == "Sample check complete.")
        #expect(tool.status == .succeeded)
        #expect(turn.answer == "All done.")
        #expect(turn.steers.count == 1)
        #expect(turn.steers.first?.text == "Check tests")
        #expect(turn.steers.first?.isWaiting == true)
        let ids = visibleIDs(in: items)
        #expect(ids.count == Set(ids).count)
    }

    /// Notes that wait before one step are joined with "\n" into one saved steer row, as Hermes
    /// saves them: every note shows once, not twice. A row that carries only the first note yet
    /// leaves the second waiting.
    @Test func joinedSteerRowStandsForEveryNoteItCarries() {
        let t0 = Date(timeIntervalSince1970: 2_500)
        let task = SessionMessage(id: 1, role: "user", content: .text("Audit targets"), timestamp: t0)
        let notes = [note("Check tests", at: 2_502), note("Read docs", at: 2_503)]

        let joined = HelperThreadOrder.items([task, steerRow(2, "Check tests\nRead docs", at: 2_506)], notes: notes)
        let shown = visibleNotes(in: joined)
        #expect(shown.count == 1)
        #expect(shown.first?.text == "Check tests\nRead docs")
        #expect(shown.first?.waiting == false)

        let partial = HelperThreadOrder.items([task, steerRow(2, "Check tests", at: 2_506)], notes: notes)
        let partly = visibleNotes(in: partial)
        #expect(partly.count == 2)
        #expect(partly.filter(\.waiting).map(\.text) == ["Read docs"])
        #expect(partly.filter { !$0.waiting }.count == 1)

        let older = HelperThreadOrder.items([task, steerRow(2, "Check tests\nRead docs", at: 2_503 - 60)], notes: notes)
        #expect(visibleNotes(in: older).count == 3)
    }

    /// A saved steer row replaces its note only when its words equal the note and its time is
    /// not before the send (small clock allowance); an older row with the same words does not.
    @Test func savedSteerRowReplacesItsNoteOnlyWhenEqualAndNotOlder() {
        let t0 = Date(timeIntervalSince1970: 4_000)
        let task = SessionMessage(id: 1, role: "user", content: .text("Audit targets"), timestamp: t0)
        let sentAt = 4_010.0

        let current = HelperThreadOrder.items([task, steerRow(2, "Check tests", at: sentAt - 2)], notes: [note("Check tests", at: sentAt)])
        #expect(visibleNotes(in: current).count == 1)
        #expect(visibleNotes(in: current).first?.waiting == false)

        let older = HelperThreadOrder.items([task, steerRow(2, "Check tests", at: sentAt - 60)], notes: [note("Check tests", at: sentAt)])
        let visible = visibleNotes(in: older)
        #expect(visible.count == 2)
        #expect(visible.filter(\.waiting).count == 1)

        let different = HelperThreadOrder.items([task, steerRow(2, "Check tests and docs", at: sentAt + 1)], notes: [note("Check tests", at: sentAt)])
        #expect(visibleNotes(in: different).count == 2)
    }

    /// Saved rows without a time never push a note above the task.
    @Test func rowsWithoutTimesDoNotPushTheNoteAboveTheTask() {
        let messages = [
            SessionMessage(id: 1, role: "user", content: .text("Audit targets")),
            SessionMessage(id: 2, role: "assistant", content: .text("Working."), timestamp: Date(timeIntervalSince1970: 1_010)),
        ]
        let items = HelperThreadOrder.items(messages, notes: [note("Check tests", at: 1_005)])
        #expect(items.count == 3)
        if case .user(let first) = items[0] {
            #expect(first.text == "Audit targets")
            #expect(!first.isSteer)
        } else {
            Issue.record("the task must stay the first row")
        }
        if case .user(let second) = items[1] {
            #expect(second.isSteer)
            #expect(second.isWaiting)
            #expect(second.text == "Check tests")
        } else {
            Issue.record("the note must sit after the task, not above it")
        }
    }

    /// Follow up keeps typed text that is only part of a draft line, even the end of the line;
    /// text the draft has as a whole line is not added again, and the header is added once.
    @Test func followUpKeepsShortTextThatIsOnlyPartOfTheDraft() {
        let header = HelperFollowUp.startedText(helperName: "Audit targets", typed: "")
        let draft = header + "\nExisting draft"

        let part = HelperFollowUp.merged(into: draft, started: HelperFollowUp.startedText(helperName: "Audit targets", typed: "Existing"))
        #expect(part == draft + "\nExisting")
        #expect(part.components(separatedBy: "Follow up with helper: Audit targets").count == 2)

        let ending = HelperFollowUp.merged(into: draft, started: HelperFollowUp.startedText(helperName: "Audit targets", typed: "draft"))
        #expect(ending == draft + "\ndraft")

        let wholeLine = HelperFollowUp.merged(into: draft, started: HelperFollowUp.startedText(helperName: "Audit targets", typed: "Existing draft"))
        #expect(wholeLine == draft)

        let running = header + "\nrun the tests"
        let suffix = HelperFollowUp.merged(into: running, started: HelperFollowUp.startedText(helperName: "Audit targets", typed: "tests"))
        #expect(suffix == running + "\ntests")
        #expect(suffix.contains("run the tests") && suffix.hasSuffix("\ntests"))
    }
}
