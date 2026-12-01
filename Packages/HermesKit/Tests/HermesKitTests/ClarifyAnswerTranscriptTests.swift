import Foundation
import Testing
@testable import HermesKit

/// The person's answers to Hermes's questions stay next to them (`docs/quick-actions.md` §1): the
/// stored clarify call and its result become the settled item after a reload, a relaunch and on
/// other devices, and the item made here when they answered gives way to it, so it shows once.
@Suite("Answers to Hermes's questions")
struct ClarifyAnswerTranscriptTests {
    // MARK: - Stored rows

    /// A turn as Hermes stores it: the person's message, the clarify call, its result, the reply.
    /// `result` is what hermes-agent `tools/clarify_tool.py` `_result` wrote, nil when the turn
    /// ended without one.
    private static func turn(
        firstID: Int = 1, ask: String = "Set it up", arguments: String, result: String?, reply: String? = "Done.",
        call: String = "call_1"
    ) -> [SessionMessage] {
        var rows = [
            SessionMessage(id: firstID, role: "user", content: .text(ask), timestamp: Date(timeIntervalSince1970: 1_760_200_000)),
            SessionMessage(id: firstID + 1, role: "assistant", content: .text(""),
                           toolCalls: [ToolCall(id: call, name: "clarify", arguments: arguments)],
                           timestamp: Date(timeIntervalSince1970: 1_760_200_001)),
        ]
        if let result {
            rows.append(SessionMessage(id: firstID + 2, role: "tool", content: .text(result), toolCallID: call, toolName: "clarify",
                                       timestamp: Date(timeIntervalSince1970: 1_760_200_031)))
        }
        if let reply {
            rows.append(SessionMessage(id: firstID + 3, role: "assistant", content: .text(reply),
                                       timestamp: Date(timeIntervalSince1970: 1_760_200_032)))
        }
        return rows
    }

    /// A turn without a question: the person's message and the reply.
    private static func plain(firstID: Int, ask: String, reply: String) -> [SessionMessage] {
        [
            SessionMessage(id: firstID, role: "user", content: .text(ask), timestamp: Date(timeIntervalSince1970: 1_760_300_000 + Double(firstID))),
            SessionMessage(id: firstID + 1, role: "assistant", content: .text(reply), timestamp: Date(timeIntervalSince1970: 1_760_300_001 + Double(firstID))),
        ]
    }

    private static let environment = #"{"questions": [{"question": "Which environment?", "choices": ["Staging", "Production"]}]}"#

    private static func answered(_ response: String) -> String {
        #"{"responses": [{"question": "Which environment?", "choices_offered": ["Staging", "Production"], "status": "answered", "user_response": \#(response)}], "outcome": "submitted"}"#
    }

    private func questions(_ rows: [SessionMessage]) -> [SettledQuestion] {
        TranscriptBuilder.build(rows).flatMap { item -> [SettledQuestion] in
            if case .assistant(let turn) = item { turn.questions } else { [] }
        }
    }

    @Test func aStoredPickStaysWithItsQuestion() throws {
        let found = questions(Self.turn(arguments: Self.environment, result: Self.answered(#""Staging""#)))
        let question = try #require(found.first)
        #expect(found.count == 1)
        #expect(question.id == "q:c:call_1")
        #expect(question.callID == "call_1")
        #expect(question.parts == [.init(question: "Which environment?", choices: ["Staging", "Production"], answer: .given(picks: ["Staging"], words: nil))])
        #expect(question.outcome == .answered)
        #expect(question.hasAnswerBubble)
    }

    /// Words written in Other, or typed in the composer, come back as the response itself.
    @Test func storedWordsAreTheAnswerNotAPick() throws {
        let question = try #require(questions(Self.turn(arguments: Self.environment, result: Self.answered(#""Staging, but only on weekdays""#))).first)
        #expect(question.parts.first?.answer == .given(picks: [], words: "Staging, but only on weekdays"))
    }

    /// An open question (no choices) answered in words: `choices_offered` is null.
    @Test func anOpenQuestionKeepsItsWords() throws {
        let arguments = #"{"questions": [{"question": "Which topics should the digest skip?"}]}"#
        let result = #"{"responses": [{"question": "Which topics should the digest skip?", "choices_offered": null, "status": "answered", "user_response": "Sports and celebrity news"}], "outcome": "submitted"}"#
        let question = try #require(questions(Self.turn(arguments: arguments, result: result)).first)
        #expect(question.parts == [.init(question: "Which topics should the digest skip?", answer: .given(picks: [], words: "Sports and celebrity news"))])
    }

    /// Several questions in one call: each keeps its own answer, a multi-select its picks and
    /// words together, one sent as null is skipped and one left out is unanswered.
    @Test func eachOfSeveralQuestionsKeepsItsAnswer() throws {
        let arguments = #"{"questions": [{"question": "Which services?", "choices": ["Gmail", "Calendar", "Drive"], "multi_select": true}, {"question": "Advanced Protection?", "choices": ["No", "Yes"]}, {"question": "Anything else?"}]}"#
        let result = #"{"responses": [{"question": "Which services?", "choices_offered": ["Gmail", "Calendar", "Drive"], "status": "answered", "user_response": ["Gmail", "Calendar", "Docs too"]}, {"question": "Advanced Protection?", "choices_offered": ["No", "Yes"], "status": "skipped", "user_response": null}, {"question": "Anything else?", "choices_offered": null, "status": "unanswered", "user_response": null}], "outcome": "submitted"}"#
        let question = try #require(questions(Self.turn(arguments: arguments, result: result)).first)
        #expect(question.parts.map(\.answer) == [.given(picks: ["Gmail", "Calendar"], words: "Docs too"), .skipped, .none])
        #expect(question.heading(asker: "Hermes") == "Hermes asked 3 questions")
    }

    /// The person submitted without answering anything: every question was skipped.
    @Test func anEmptySubmitSkipsEveryQuestion() throws {
        let result = #"{"responses": [{"question": "Which environment?", "choices_offered": ["Staging", "Production"], "status": "unanswered", "user_response": null}], "outcome": "submitted"}"#
        let question = try #require(questions(Self.turn(arguments: Self.environment, result: result)).first)
        #expect(question.parts.first?.answer == .skipped)
        #expect(!question.hasAnswerBubble)
    }

    /// How the wait ended when it didn't end with an answer: the item says so in one line.
    @Test func aWaitThatEndedAnotherWaySaysHow() throws {
        func outcome(_ value: String) throws -> SettledQuestion {
            let result = #"{"responses": [{"question": "Which environment?", "choices_offered": ["Staging", "Production"], "status": "unanswered", "user_response": null}], "outcome": "\#(value)", "notice": "No answer."}"#
            return try #require(questions(Self.turn(arguments: Self.environment, result: result)).first)
        }
        let timedOut = try outcome("timed_out")
        #expect(timedOut.outcome == .timedOut(after: 30))
        #expect(timedOut.parts.first?.answer == SettledQuestion.Answer.none)
        #expect(timedOut.outcomeSummary(asker: "Hermes")?.hasPrefix("Hermes stopped waiting · no answer after") == true)
        #expect(try outcome("cancelled").outcome == .interrupted)
        #expect(try outcome("undelivered").outcome == .unanswered)
    }

    /// Hermes before the questions array stored one question's response at the top level.
    @Test func olderHermesSingleQuestionShapeStillReads() throws {
        let arguments = #"{"question": "Which environment?", "choices": ["Staging (Recommended)", "Production"]}"#
        let result = #"{"question": "Which environment?", "choices_offered": ["Staging", "Production"], "user_response": "Production"}"#
        let question = try #require(questions(Self.turn(arguments: arguments, result: result)).first)
        #expect(question.parts == [.init(question: "Which environment?", choices: ["Staging", "Production"], answer: .given(picks: ["Production"], words: nil))])
        #expect(question.outcome == .answered)
    }

    /// A call an earlier turn ended without a result: Hermes never heard back. The chat's last
    /// turn may still be waiting, and its card shows the question instead.
    @Test func aCallWithoutAResultIsUnansweredOnlyOnceItsTurnIsOver() {
        let earlier = Self.turn(arguments: Self.environment, result: nil, reply: nil)
        let later = Self.turn(firstID: 10, ask: "Never mind", arguments: Self.environment, result: Self.answered(#""Staging""#), call: "call_2")
        let both = questions(earlier + later)
        #expect(both.map(\.id) == ["q:c:call_1", "q:c:call_2"])
        #expect(both.first?.outcome == .unanswered)
        #expect(both.first?.parts.first?.answer == SettledQuestion.Answer.none)
        #expect(questions(earlier).isEmpty)
    }

    @Test func anUnreadableCallIsNoQuestion() {
        #expect(questions(Self.turn(arguments: "{}", result: "not json")).isEmpty)
    }

    // MARK: - Made here

    private static let clarify = HermesRequest(id: "srq-1", method: "clarify", kind: .clarify([
        .init(id: "env", question: "Which environment?", choices: ["Staging (Recommended)", "Production"]),
        .init(id: "when", question: "When should it run?", choices: ["Now", "Tonight"]),
        .init(id: "note", question: "Anything else?"),
    ]), receivedAt: Date(timeIntervalSince1970: 1_760_200_001))

    /// As Hermes reads the answer (`_response_status`): sent is answered, null is skipped, left
    /// out is unanswered, and the recommendation label never shows in the answer.
    @Test func anAnswerMadeHereReadsAsHermesWillStoreIt() throws {
        let result: JSONValue = .object(["answers": .object(["env": .string("Staging (Recommended)"), "when": .null])])
        let question = try #require(SettledQuestion.local(request: Self.clarify, result: result))
        #expect(question.id == "q:srq-1")
        #expect(question.requestID == "srq-1")
        #expect(question.parts.map(\.answer) == [.given(picks: ["Staging"], words: nil), .skipped, .none])
        #expect(question.parts.first?.choices == ["Staging", "Production"])
    }

    @Test func anEmptyAnswerMadeHereSkipsThemAll() throws {
        let question = try #require(SettledQuestion.local(request: Self.clarify, result: .object(["answers": .object([:])])))
        #expect(question.parts.map(\.answer) == [.skipped, .skipped, .skipped])
    }

    @Test func aChoiceMadeHereShowsItsLabel() throws {
        let request = HermesRequest(id: "srq-2", method: "setup_choose", kind: .choose(.init(
            kind: "question", question: "Which theme?",
            options: [.init(id: "dark", label: "Dark"), .init(id: "light", label: "Light")],
            multiSelect: false, preselected: [])))
        let picked = try #require(SettledQuestion.local(request: request, result: .object(["picked": .string("dark")])))
        #expect(picked.parts.first?.answer == .given(picks: ["Dark"], words: nil))
        let said = try #require(SettledQuestion.local(request: request, result: .object(["picked": .null, "said": .string("Match the system")])))
        #expect(said.parts.first?.answer == .given(picks: [], words: "Match the system"))
    }

    @Test func aQuestionHermesStoppedWaitingOnKeepsItsPlace() throws {
        let question = try #require(SettledQuestion.withdrawn(request: Self.clarify, outcome: .timedOut(after: 300)))
        #expect(question.parts.allSatisfy { $0.answer == .none })
        #expect(question.outcomeSummary(asker: "Ada") == "Ada stopped waiting · no answer after 5 min")
        #expect(try #require(SettledQuestion.withdrawn(request: Self.clarify, outcome: .elsewhere)).outcomeSummary(asker: "Hermes") == "Answered on another device")
    }

    /// A password, key or login never becomes an item: what was typed can't show in the chat.
    @Test func secretsNeverShow() {
        let kinds: [HermesRequest.Kind] = [
            .secret(envVar: "OPENAI_API_KEY", prompt: "Paste your key"),
            .sudo(command: "apt install ffmpeg"),
            .vaultUnlock(backend: "bitwarden", displayName: "Bitwarden"),
            .vaultSaveLogin(origin: "https://example.com", site: "Example"),
            .vaultCode(site: "Example", hint: "Six digits"),
        ]
        for kind in kinds {
            let request = HermesRequest(id: "srq-secret", method: "secret", kind: kind)
            let result: JSONValue = .object(["value": .string("sk-test-not-a-real-key"), "password": .string("hunter2")])
            #expect(SettledQuestion.local(request: request, result: result) == nil, "\(kind)")
            #expect(SettledQuestion.withdrawn(request: request, outcome: .timedOut(after: 60)) == nil, "\(kind)")
        }
    }

    // MARK: - Placement

    private func receipt(_ question: SettledQuestion?, id: String = "receipt-1") -> Notice {
        var notice = Notice(id: id, kind: "receipt:checkmark.circle", text: "Answered · Staging")
        notice.question = question
        return notice
    }

    private func local(_ answer: String) -> SettledQuestion? {
        let request = HermesRequest(id: "srq-9", method: "clarify", kind: .clarify([
            .init(id: "env", question: "Which environment?", choices: ["Staging", "Production"]),
        ]))
        return SettledQuestion.local(request: request, result: .object(["answers": .object(["env": .string(answer)])]))
    }

    private func userID(_ items: [TranscriptItem], text: String) -> String? {
        items.first { if case .user(let user) = $0 { user.text == text } else { false } }?.id
    }

    /// The reload brought the stored question: the one made here goes, so it shows once.
    @Test func theItemMadeHereGivesWayToTheStoredOne() throws {
        let items = TranscriptBuilder.build(Self.turn(arguments: Self.environment, result: Self.answered(#""Staging""#)))
        let placed = QuestionPlacement.place([(userID(items, text: "Set it up"), receipt(local("Staging")))], in: items)
        #expect(placed.count == items.count)
        #expect(!placed.contains { if case .notice = $0 { true } else { false } })
        let found = placed.flatMap { item -> [SettledQuestion] in if case .assistant(let turn) = item { turn.questions } else { [] } }
        #expect(found.map(\.id) == ["q:c:call_1"])
    }

    /// Before the stored one arrives, the answer shows in its turn's reply.
    @Test func theItemMadeHereJoinsItsReplyUntilThen() throws {
        let rows = Self.plain(firstID: 1, ask: "Set it up", reply: "Saved.")
        let items = TranscriptBuilder.build(rows)
        let placed = QuestionPlacement.place([(userID(items, text: "Set it up"), receipt(local("Production")))], in: items)
        let found = placed.flatMap { item -> [SettledQuestion] in if case .assistant(let turn) = item { turn.questions } else { [] } }
        #expect(found.map(\.id) == ["q:srq-9"])
        #expect(found.first?.parts.first?.answer == .given(picks: ["Production"], words: nil))
        // Placed again on the next reload: still once.
        #expect(QuestionPlacement.place([(userID(items, text: "Set it up"), receipt(local("Production")))], in: placed) == placed)
    }

    /// A turn that kept no reply: the item stands on its own after the person's message.
    @Test func withNoReplyTheItemStandsAfterItsMessage() {
        let items: [TranscriptItem] = [.user(UserEntry(id: "u1", text: "Set it up")), .user(UserEntry(id: "u2", text: "Next"))]
        let placed = QuestionPlacement.place([("u1", receipt(local("Staging")))], in: items)
        #expect(placed.map(\.id) == ["u1", "receipt-1", "u2"])
    }

    /// Older pages loaded above: the answer stays with its own turn, found by its message's id,
    /// not by counting messages from the top.
    @Test func theAnswerKeepsItsTurnAfterOlderPagesLoad() throws {
        let newest = Self.plain(firstID: 20, ask: "Deploy it", reply: "Deployed.")
        let older = Self.turn(firstID: 1, ask: "Set it up", arguments: Self.environment, result: Self.answered(#""Production""#), call: "call_old")
            + Self.plain(firstID: 10, ask: "Check it", reply: "Checked.")
        let before = TranscriptBuilder.build(newest)
        let anchor = try #require(userID(before, text: "Deploy it"))
        let after = TranscriptBuilder.build(SessionTranscript.merge(earlier: older, before: newest))
        #expect(userID(after, text: "Deploy it") == anchor)
        let placed = QuestionPlacement.place([(anchor, receipt(local("Staging")))], in: after)
        let byAsk = Dictionary(uniqueKeysWithValues: zip(
            placed.compactMap { if case .user(let user) = $0 { user.text } else { nil } },
            placed.compactMap { item -> [String]? in if case .assistant(let turn) = item { turn.questions.map(\.id) } else { nil } }
        ))
        #expect(byAsk["Deploy it"] == ["q:srq-9"])
        #expect(byAsk["Set it up"] == ["q:c:call_old"])
        #expect(byAsk["Check it"] == [])
    }

    // MARK: - Words

    @Test func voiceOverReadsTheQuestionAndTheAnswer() throws {
        let one = try #require(questions(Self.turn(arguments: Self.environment, result: Self.answered(#""Staging""#))).first)
        #expect(one.accessibilityLabel(asker: "Hermes") == "Hermes asked: Which environment? You picked Staging.")
        #expect(one.copyText(asker: "Hermes") == "Which environment?\nStaging")
        var notSent = try #require(local("Staging"))
        notSent.outcome = .notSent(.stoppedWaiting)
        #expect(notSent.accessibilityLabel(asker: "Ada") == "Ada asked: Which environment? Not sent: Staging. Ada stopped waiting before your answer got there.")
    }
}
