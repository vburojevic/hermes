import Foundation
import Testing
@testable import HermesKit

/// A Bot Chat's approvals and questions on both gateway shapes: Hermes Agent 0.23's session events
/// (`approval.request`, answered with `approval.respond`) and the older server request (`srq-…`,
/// answered with a JSON-RPC response).
struct BotChatApprovalTests {
    private func event(_ type: String, _ payload: String) throws -> GatewayEvent {
        GatewayEvent(type: type, sessionID: "a1b2c3d4", seq: 7, payload: try #require(JSONValue.parse(payload)))
    }

    private func askedApproval(_ id: String = "ap-1", generation: Int = 3, timeout: String = "") throws -> RunPrompt {
        let frame = try event("approval.request", #"{"kind":"approval","prompt_id":"\#(id)","execution_generation":\#(generation),"command":"rm -rf build","description":"Delete build","choices":["once","deny","session","always"]\#(timeout)}"#)
        guard case .asked(let prompt)? = SessionPromptEvent(frame) else {
            Issue.record("approval.request didn't decode")
            throw CancellationError()
        }
        return prompt
    }

    private func askedQuestion() throws -> RunPrompt {
        let frame = try event("clarify.request", #"{"kind":"clarify","prompt_id":"cl-1","execution_generation":3,"question":"Which region?","choices":["Europe","US East"],"multi_select":false}"#)
        guard case .asked(let prompt)? = SessionPromptEvent(frame) else {
            Issue.record("clarify.request didn't decode")
            throw CancellationError()
        }
        return prompt
    }

    // MARK: Decoding

    @Test func aSessionApprovalDecodesToItsCard() throws {
        var book = SessionPrompts()
        let prompt = try askedApproval()
        #expect(prompt.promptID == "ap-1")
        #expect(prompt.executionGeneration == 3)
        guard case .approval(let approval)? = book.ask(prompt) else {
            Issue.record("no approval card")
            return
        }
        #expect(approval.command == "rm -rf build")
        // Hermes lists deny second; the card keeps its own order, with Deny last.
        #expect(approval.choices == [.once, .session, .always, .deny])
        // The card is answered by the prompt's id, which is also what its socket answer names.
        #expect(approval.gatewayRequestID == "ap-1")
        #expect(approval.executionGeneration == 3)
        #expect(book.owns("ap-1"))
    }

    @Test func aSessionQuestionDecodesToItsCard() throws {
        var book = SessionPrompts()
        guard case .question(let request)? = book.ask(try askedQuestion()) else {
            Issue.record("no question card")
            return
        }
        #expect(request.id == "cl-1")
        guard case .clarify(let questions) = request.kind else {
            Issue.record("not a clarify card")
            return
        }
        #expect(questions.first?.question == "Which region?")
        #expect(questions.first?.choices == ["Europe", "US East"])
    }

    @Test func promptsWithoutTheirIDOrGenerationAreNotSessionPrompts() throws {
        // Without them the answer couldn't name the prompt: Hermes would refuse it.
        #expect(SessionPromptEvent(try event("approval.request", #"{"kind":"approval","execution_generation":3,"command":"ls"}"#)) == nil)
        #expect(SessionPromptEvent(try event("approval.request", #"{"kind":"approval","prompt_id":"ap-1","command":"ls"}"#)) == nil)
        // A kind that doesn't match the event's name.
        #expect(SessionPromptEvent(try event("approval.request", #"{"kind":"clarify","prompt_id":"ap-1","execution_generation":3,"question":"?"}"#)) == nil)
        #expect(SessionPromptEvent(try event("message.delta", #"{"text":"hi"}"#)) == nil)
    }

    @Test func settledEventsNameTheirPrompt() throws {
        #expect(SessionPromptEvent(try event("approval.settled", #"{"prompt_id":"ap-1","execution_generation":3}"#)) == .settled(promptID: "ap-1", generation: 3))
        #expect(SessionPromptEvent(try event("clarify.settled", #"{"prompt_id":"cl-1","execution_generation":4}"#)) == .settled(promptID: "cl-1", generation: 4))
        #expect(SessionPromptEvent(try event("approval.settled", #"{"execution_generation":3}"#)) == nil)
    }

    @Test func theOlderServerRequestStillDecodes() throws {
        let request = GatewayServerRequest(id: "srq-9", method: "approval", params: try #require(JSONValue.parse(
            #"{"session_id":"a1b2c3d4","request_id":"ap-1","command":"rm -rf build","description":"Delete build","choices":["once","session","deny"]}"#
        )))
        let approval = try #require(GatewayTurnDecoder.approval(from: request))
        #expect(approval.gatewayRequestID == "srq-9")
        #expect(approval.choices == [.once, .session, .deny])
    }

    // MARK: Answers

    @Test func aSessionApprovalIsAnsweredWithExactlyFourKeys() throws {
        var book = SessionPrompts()
        _ = book.ask(try askedApproval())
        let answered = book.answer("ap-1", result: .object(["choice": .string("once"), "all": .bool(false)]), sessionID: "a1b2c3d4")
        let call = try #require(answered)
        #expect(call.method == "approval.respond")
        #expect(Set(call.params.keys) == ["session_id", "execution_generation", "prompt_id", "choice"])
        #expect(call.params["session_id"] == .string("a1b2c3d4"))
        #expect(call.params["execution_generation"] == .number(3))
        #expect(call.params["prompt_id"] == .string("ap-1"))
        #expect(call.params["choice"] == .string("once"))
        // Answered once: a second tap has nothing to answer.
        #expect(!book.owns("ap-1"))
        #expect(book.answer("ap-1", result: .object(["choice": .string("deny")]), sessionID: "a1b2c3d4") == nil)
    }

    @Test func aSessionQuestionIsAnsweredWithExactlyFourKeys() throws {
        var book = SessionPrompts()
        _ = book.ask(try askedQuestion())
        let answered = book.answer("cl-1", result: .object(["answers": .object(["cl-1": .string("Europe")])]), sessionID: "a1b2c3d4")
        let call = try #require(answered)
        #expect(call.method == "clarify.respond")
        #expect(Set(call.params.keys) == ["session_id", "execution_generation", "prompt_id", "answer"])
        #expect(call.params["answer"] == .string("Europe"))
    }

    @Test func aSecondaryBotPromptCarriesItsProfile() throws {
        var approvals = SessionPrompts()
        _ = approvals.ask(try askedApproval())
        let answeredApproval = approvals.answer("ap-1", result: .object(["choice": .string("once")]),
                                                sessionID: "a1b2c3d4", profile: "writer")
        let approvalCall = try #require(answeredApproval)
        #expect(approvalCall.method == "approval.respond")
        #expect(Set(approvalCall.params.keys) == ["session_id", "execution_generation", "prompt_id", "choice", "profile"])
        #expect(approvalCall.params["profile"] == .string("writer"))

        var questions = SessionPrompts()
        _ = questions.ask(try askedQuestion())
        let answeredQuestion = questions.answer("cl-1", result: .object(["answers": .object(["cl-1": .string("Europe")])]),
                                                sessionID: "a1b2c3d4", profile: "writer")
        let questionCall = try #require(answeredQuestion)
        #expect(questionCall.method == "clarify.respond")
        #expect(Set(questionCall.params.keys) == ["session_id", "execution_generation", "prompt_id", "answer", "profile"])
        #expect(questionCall.params["profile"] == .string("writer"))

        var emptyProfile = SessionPrompts()
        _ = emptyProfile.ask(try askedQuestion())
        let answeredPlain = emptyProfile.answer("cl-1", result: .object(["answers": .object(["cl-1": .string("Europe")])]),
                                                sessionID: "a1b2c3d4", profile: "")
        let plainCall = try #require(answeredPlain)
        #expect(plainCall.params["profile"] == nil)
    }

    @Test func anOlderServerRequestIsNotAnsweredAsASessionPrompt() throws {
        // Its id isn't in the book, so its answer goes as the JSON-RPC response it always was.
        var book = SessionPrompts()
        _ = book.ask(try askedApproval())
        #expect(!book.owns("srq-9"))
        #expect(book.answer("srq-9", result: .object(["choice": .string("once"), "all": .bool(false)]), sessionID: "a1b2c3d4") == nil)
    }

    // MARK: How an answer went

    @Test func aStaleGenerationOrAnAnsweredPromptSettlesQuietly() throws {
        // A stale generation means the turn ended or moved on, not that someone else answered.
        let stale = GatewayRPCError(code: 4001, message: "stale_generation", data: .object(["reason": .string("stale_generation")]))
        #expect(SessionPrompts.outcome(error: stale) == .stoppedWaiting)
        #expect(SessionPrompts.outcome(result: .object(["status": .string("already_resolved"), "prompt_id": .string("ap-1")])) == .answeredElsewhere)
        #expect(SessionPrompts.outcome(result: .object(["status": .string("resolved"), "prompt_id": .string("ap-1")])) == .resolved)
        // None of them raises the card again.
        for outcome in [SessionPromptOutcome.stoppedWaiting, .answeredElsewhere, .resolved] {
            var book = SessionPrompts()
            _ = book.ask(try askedApproval())
            let callAnswered = book.answer("ap-1", result: .object(["choice": .string("once")]), sessionID: "a1b2c3d4")
            let call = try #require(callAnswered)
            #expect(book.finish(call, outcome: outcome) == nil)
            #expect(!book.owns("ap-1"))
        }
    }

    @Test func aRefusedAnswerLeavesThePromptAnswerable() throws {
        // Hermes still waits on a prompt whose answer it refused, so the card comes back.
        var book = SessionPrompts()
        _ = book.ask(try askedApproval())
        let callAnswered = book.answer("ap-1", result: .object(["choice": .string("once")]), sessionID: "a1b2c3d4")
        let call = try #require(callAnswered)
        let invalid = GatewayRPCError(code: 4001, message: "invalid_params", data: .object(["reason": .string("invalid_params")]))
        guard case .approval(let approval)? = book.finish(call, outcome: SessionPrompts.outcome(error: invalid)) else {
            Issue.record("the card didn't come back")
            return
        }
        #expect(approval.gatewayRequestID == "ap-1")
        #expect(book.owns("ap-1"))
        // It can be answered again, with the same prompt and generation.
        let againAnswered = book.answer("ap-1", result: .object(["choice": .string("deny")]), sessionID: "a1b2c3d4")
        let again = try #require(againAnswered)
        #expect(again.params["prompt_id"] == .string("ap-1"))
        #expect(again.params["execution_generation"] == .number(3))
        #expect(again.params["choice"] == .string("deny"))
    }

    @Test func aRefusedAnswerIsListedAgainOnResume() throws {
        // Without its card back, a resume that still lists the prompt raises it.
        var book = SessionPrompts()
        _ = book.ask(try askedApproval())
        let callAnswered = book.answer("ap-1", result: .object(["choice": .string("once")]), sessionID: "a1b2c3d4")
        let call = try #require(callAnswered)
        _ = book.finish(call, outcome: .refused("no"))
        let listed = try #require(JSONValue.parse(
            #"[{"kind":"approval","prompt_id":"ap-1","execution_generation":3,"command":"rm -rf build","description":"Delete build","choices":["once","deny"]}]"#
        ))
        let resumed = book.list(listed)
        #expect(resumed.ended.isEmpty)
        #expect(book.owns("ap-1"))
    }

    @Test func otherRefusalsSayWhy() {
        let invalid = GatewayRPCError(code: 4001, message: "invalid_params", data: .object(["reason": .string("invalid_params")]))
        #expect(SessionPrompts.outcome(error: invalid) == .refused("Hermes couldn't take that answer. Try again."))
        let denied = GatewayRPCError(code: 4001, message: "permission_denied", data: .object(["reason": .string("permission_denied")]))
        guard case .refused = SessionPrompts.outcome(error: denied) else {
            Issue.record("permission_denied should be refused")
            return
        }
        #expect(SessionPrompts.outcome(error: URLError(.notConnectedToInternet)) == .notSent)
    }

    @Test func anAnswerThatDidntGoRaisesItsCardAgain() throws {
        var book = SessionPrompts()
        _ = book.ask(try askedApproval())
        let answered = book.answer("ap-1", result: .object(["choice": .string("once")]), sessionID: "a1b2c3d4")
        let call = try #require(answered)
        guard case .approval(let approval)? = book.finish(call, outcome: .notSent) else {
            Issue.record("the card didn't come back")
            return
        }
        #expect(approval.gatewayRequestID == "ap-1")
        #expect(book.owns("ap-1"))
    }

    // MARK: Settling and replays

    @Test func aReplayedRequestNeverRaisesItsCardAgain() throws {
        var book = SessionPrompts()
        let prompt = try askedApproval()
        #expect(book.ask(prompt) != nil)
        #expect(book.ask(prompt) == nil)
        _ = book.answer("ap-1", result: .object(["choice": .string("deny")]), sessionID: "a1b2c3d4")
        #expect(book.ask(prompt) == nil)
        // Its own `approval.settled` after the answer has no card to take down.
        #expect(book.settle("ap-1") == nil)
    }

    @Test func settlingSaysHowTheWaitEnded() throws {
        var book = SessionPrompts()
        let asked = Date(timeIntervalSince1970: 1_000)
        _ = book.ask(try askedApproval("ap-1", timeout: #","timeout_s":60"#), receivedAt: asked)
        _ = book.ask(try askedApproval("ap-2", timeout: #","timeout_s":60"#), receivedAt: asked)
        _ = book.ask(try askedApproval("ap-3"), receivedAt: asked)
        #expect(book.settle("ap-1", at: asked.addingTimeInterval(10)) == .answeredElsewhere)
        #expect(book.settle("ap-2", at: asked.addingTimeInterval(60)) == .timedOut)
        #expect(book.settle("ap-3", at: asked.addingTimeInterval(600)) == .answeredElsewhere)
    }

    @Test func resumeRaisesListedPromptsAndEndsTheRest() throws {
        var book = SessionPrompts()
        _ = book.ask(try askedApproval("ap-1"))
        let listed = try #require(JSONValue.parse(
            #"[{"kind":"approval","prompt_id":"ap-2","execution_generation":4,"command":"make","description":"Build","choices":["once","deny"]}]"#
        ))
        let resumed = book.list(listed)
        #expect(resumed.ended == ["ap-1"])
        #expect(resumed.cards.count == 1)
        #expect(!book.owns("ap-1"))
        #expect(book.owns("ap-2"))
    }
}
