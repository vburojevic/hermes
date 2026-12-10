import Foundation
import Testing
@testable import HermesKit

/// Answering a Bot's question or approval on Hermes Agent 1.0 (`docs/chat.md` §2).
///
/// Two things sent those answers back with `not_found`. The authority finds a Bot's session only by
/// its `profile`, which the answer and the events read didn't carry. And Hermes Agent 1.0's socket
/// relay rewrites the app's older call shapes and then treats the socket as an old client, whose
/// answers it sends on without the profile. These tests hold the shapes the app sends, and what an
/// answer Hermes no longer waits on does to its card.
struct SessionPromptsV1RelayTests {
    private func event(_ type: String, _ payload: String) throws -> GatewayEvent {
        GatewayEvent(type: type, sessionID: "rt-7f3a", seq: 7, payload: try #require(JSONValue.parse(payload)))
    }

    private func asked(_ type: String, _ payload: String) throws -> RunPrompt {
        guard case .asked(let prompt)? = SessionPromptEvent(try event(type, payload)) else {
            Issue.record("\(type) didn't decode")
            throw CancellationError()
        }
        return prompt
    }

    private func approval() throws -> RunPrompt {
        try asked("approval.request", #"{"kind":"approval","prompt_id":"ap-1","execution_generation":3,"command":"rm -rf build","description":"Delete build","choices":["once","deny","session","always"]}"#)
    }

    private func question(timeout: Int? = nil) throws -> RunPrompt {
        let wait = timeout.map { #","timeout_s":\#($0)"# } ?? ""
        return try asked("clarify.request", #"{"kind":"clarify","prompt_id":"cl-1","execution_generation":3,"question":"Which region?","choices":["Europe","US East"],"multi_select":false\#(wait)}"#)
    }

    private static let notFound = GatewayRPCError(code: 4001, message: "not_found", data: .object(["reason": .string("not_found")]))
    private static let stale = GatewayRPCError(code: 4001, message: "stale_generation", data: .object(["reason": .string("stale_generation")]))

    // MARK: - The answer names the Bot

    @Test func aBotsAnswerNamesItsProfile() throws {
        var book = SessionPrompts()
        _ = book.ask(try approval())
        let answered = book.answer("ap-1", result: .object(["choice": .string("once")]), sessionID: "rt-7f3a", profile: "researcher")
        let call = try #require(answered)
        #expect(call.method == "approval.respond")
        // The authority routes by `profile` and takes it off before checking the four keys.
        #expect(Set(call.params.keys) == ["session_id", "execution_generation", "prompt_id", "choice", "profile"])
        #expect(call.params["profile"] == .string("researcher"))
    }

    @Test func aTypedAnswerToABotsQuestionNamesItsProfile() throws {
        var book = SessionPrompts()
        _ = book.ask(try question())
        let answered = book.answer("cl-1", result: .object(["answers": .object(["cl-1": .string("Asia")])]), sessionID: "rt-7f3a", profile: "researcher")
        let call = try #require(answered)
        #expect(call.method == "clarify.respond")
        #expect(call.params["answer"] == .string("Asia"))
        #expect(call.params["profile"] == .string("researcher"))
    }

    @Test func theMainProfilesAnswerKeepsExactlyFourKeys() throws {
        var book = SessionPrompts()
        _ = book.ask(try question())
        let answered = book.answer("cl-1", result: .object(["answers": .object(["cl-1": .string("Europe")])]), sessionID: "rt-7f3a")
        let call = try #require(answered)
        #expect(Set(call.params.keys) == ["session_id", "execution_generation", "prompt_id", "answer"])
    }

    @Test func aNotificationAnswerNamesTheNoticesBot() throws {
        let snapshot: JSONValue = .object([
            "session_id": .string("rt-7f3a"), "execution_generation": .number(3),
            "prompts": .array([.object([
                "kind": .string("approval"), "prompt_id": .string("ap-1"), "execution_generation": .number(3),
                "command": .string("ls"), "choices": .array([.string("once"), .string("deny")]),
            ])]),
        ])
        guard case .prompt(let call) = NotificationAnswer.approval(requestID: "ap-1", choice: .once, sessionID: "stored", snapshot: snapshot, profile: "researcher") else {
            Issue.record("expected the prompt's own call")
            return
        }
        #expect(call.params["profile"] == .string("researcher"))
    }

    @Test func theEventsReadNamesTheBot() {
        let cursor = ReplayCursor()
        #expect(cursor.sinceParams(sessionID: "rt-7f3a", profile: "researcher")["profile"] == .string("researcher"))
        #expect(cursor.sinceParams(sessionID: "rt-7f3a")["profile"] == nil)
    }

    // MARK: - An answer Hermes no longer waits on

    @Test func notFoundClearsTheCardWithoutRaisingItAgain() throws {
        var book = SessionPrompts()
        _ = book.ask(try question())
        let answered = book.answer("cl-1", result: .object(["answers": .object(["cl-1": .string("Europe")])]), sessionID: "rt-7f3a")
        let call = try #require(answered)
        let outcome = SessionPrompts.outcome(error: Self.notFound)
        #expect(outcome == .notWaiting)
        // Raising the card again would only send the same answer into the same refusal.
        #expect(book.finish(call, outcome: outcome) == nil)
        #expect(!book.owns("cl-1"))
        // A replayed ask for it doesn't bring it back either.
        #expect(book.ask(try question()) == nil)
    }

    @Test func theOlderSessionNotFoundIsNotWaitingToo() {
        #expect(SessionPrompts.outcome(error: GatewayRPCError(code: 4001, message: "session not found")) == .notWaiting)
    }

    @Test func staleGenerationClearsTheCardAsStoppedWaiting() throws {
        var book = SessionPrompts()
        _ = book.ask(try approval())
        let answered = book.answer("ap-1", result: .object(["choice": .string("deny")]), sessionID: "rt-7f3a")
        let call = try #require(answered)
        let outcome = SessionPrompts.outcome(error: Self.stale)
        #expect(outcome == .stoppedWaiting)
        #expect(book.finish(call, outcome: outcome) == nil)
        #expect(!book.owns("ap-1"))
    }

    @Test func otherRefusalsStillRaiseTheCardAgain() throws {
        var book = SessionPrompts()
        _ = book.ask(try approval())
        let answered = book.answer("ap-1", result: .object(["choice": .string("once")]), sessionID: "rt-7f3a")
        let call = try #require(answered)
        let invalid = GatewayRPCError(code: 4001, message: "invalid_params", data: .object(["reason": .string("invalid_params")]))
        #expect(book.finish(call, outcome: SessionPrompts.outcome(error: invalid)) != nil)
    }

    /// Hermes stops waiting on a question after 90 seconds and settles it: a card still up then
    /// timed out; one settled sooner was answered somewhere else.
    @Test func aQuestionSettledAfterItsNinetySecondsTimedOut() throws {
        let raised = Date(timeIntervalSince1970: 1_000)
        var book = SessionPrompts()
        _ = book.ask(try question(timeout: 90), receivedAt: raised)
        #expect(book.settle("cl-1", at: raised.addingTimeInterval(90)) == .timedOut)

        var early = SessionPrompts()
        _ = early.ask(try question(timeout: 90), receivedAt: raised)
        #expect(early.settle("cl-1", at: raised.addingTimeInterval(30)) == .answeredElsewhere)
    }

    @Test func anAnswerAfterTheQuestionSettledIsNotSent() throws {
        var book = SessionPrompts()
        _ = book.ask(try question(timeout: 90))
        book.settle("cl-1")
        #expect(book.answer("cl-1", result: .object(["answers": .object(["cl-1": .string("Europe")])]), sessionID: "rt-7f3a") == nil)
    }

    // MARK: - The relay's own requests

    @Test func aRelayQuestionIsACard() throws {
        let request = GatewayServerRequest(id: "relay-prompt-cl-1", method: "clarify", params: try #require(JSONValue.parse(
            #"{"session_id":"rt-7f3a","questions":[{"qid":"cl-1","question":"Which region?","choices":["Europe","US East"],"multi_select":false}]}"#
        )))
        let card = try #require(HermesRequest.parse(request))
        #expect(card.id == "relay-prompt-cl-1")
        guard case .clarify(let questions) = card.kind else {
            Issue.record("not a question card")
            return
        }
        // The answer goes back keyed by the question's id, which the relay reads.
        #expect(questions.first?.id == "cl-1")
    }

    /// `open_requests` never lists the relay's requests: their absence from it ends nothing, and
    /// an answer to one still goes.
    @Test func relayRequestsAreNotJudgedByOpenRequests() {
        #expect(!RequestSync.isListed("relay-prompt-cl-1"))
        #expect(RequestSync.isListed("srq-1"))
        let shown = [RequestSync.Card(id: "relay-prompt-cl-1"), RequestSync.Card(id: "srq-1")]
        let ended = RequestSync.ended(shown: shown, open: [])
        #expect(ended.map(\.id) == ["srq-1"])
    }

    // MARK: - Shapes the relay passes unchanged

    @Test func underTheAuthorityANewChatIsTheCanonicalCreate() {
        let chat = SessionWire.NewChat(requestKey: "k-1", profile: "researcher", model: "m", provider: "p", reasoningEffort: "high", cwd: "/work")
        let params = SessionWire.create(chat, sessionAuthority: true)
        #expect(params["source"] == .string("gui"))
        #expect(params["request_id"] == .string("k-1"))
        #expect(params["reasoning"] == .string("high"))
        #expect(params["idempotency_key"] == nil)
        #expect(params["reasoning_effort"] == nil)
        #expect(!RelayMirror.rewritesCreate(params))
    }

    @Test func olderGatewaysKeepTheirCreate() {
        let chat = SessionWire.NewChat(requestKey: "k-1", reasoningEffort: "high")
        let params = SessionWire.create(chat, sessionAuthority: false)
        #expect(params["source"] == .string("desktop"))
        #expect(params["idempotency_key"] == .string("k-1"))
        #expect(params["reasoning_effort"] == .string("high"))
        // The shape the relay rewrites: never sent where the relay runs.
        #expect(RelayMirror.rewritesCreate(params))
    }

    @Test func aNamedNewChatIsCreatedWithItsTitleInBothShapes() {
        let chat = SessionWire.NewChat(requestKey: "k-1", title: "  Trip plans ")
        for authority in [true, false] {
            #expect(SessionWire.create(chat, sessionAuthority: authority)["title"] == .string("Trip plans"))
        }
        // A blank name is no name: Hermes titles the chat itself.
        let blank = SessionWire.NewChat(requestKey: "k-2", title: "   ")
        #expect(SessionWire.create(blank, sessionAuthority: true)["title"] == nil)
        #expect(!RelayMirror.rewritesCreate(SessionWire.create(chat, sessionAuthority: true)))
    }

    @Test func underTheAuthorityALiveTurnIsReadWithResume() {
        let call = SessionWire.readLiveTurn(sessionID: "rt-7f3a", profile: "researcher", sessionAuthority: true)
        #expect(call.method == "session.resume")
        #expect(call.params["omit_messages"] == .bool(true))
        #expect(call.params["profile"] == .string("researcher"))
        #expect(!RelayMirror.rewrites(call))
    }

    @Test func olderGatewaysReadALiveTurnWithActivate() {
        let call = SessionWire.readLiveTurn(sessionID: "rt-7f3a", profile: "researcher", sessionAuthority: false)
        #expect(call.method == "session.activate")
        #expect(call.params["omit_messages"] == .bool(true))
        #expect(call.params["profile"] == nil)
        #expect(RelayMirror.rewrites(call))
    }
}

/// What Hermes Agent 1.0's socket relay rewrites (`hermes_cli/web_server_session_relay.py`
/// `fix_up_old_shape`, `_create_params`): a frame it rewrites marks the socket old.
private enum RelayMirror {
    /// The keys `_create_params` drops or renames, and the sources it maps.
    static func rewritesCreate(_ params: [String: JSONValue]) -> Bool {
        let renamed: Set<String> = ["close_on_disconnect", "cols", "reasoning_effort", "fast", "room_plumbing", "idempotency_key"]
        if !renamed.isDisjoint(with: params.keys) { return true }
        return params["source"] == .string("desktop")
    }

    static func rewrites(_ call: SessionCall) -> Bool {
        switch call.method {
        case "session.activate": true
        case "session.resume": call.params["lazy"] != nil
        case "session.create": rewritesCreate(call.params)
        case "prompt.submit": call.params["submission_id"] == nil && call.params["input_id"] == nil
        default: false
        }
    }
}
