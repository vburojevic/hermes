import Foundation
import HermesPush
import Testing
import UserNotifications
@testable import HermesKit

/// Answers from a notification (`docs/notifications.md` §3): Allow Once and Deny, Save and Don't
/// Save, and a question's pick or typed answer. Hermes Agent 0.23's session authority takes each
/// prompt's own call with exactly four keys and refuses anything else; older gateways keep the
/// calls they always took.
struct NotificationAnswerTests {
    private static let stored = "20260101_120000_ab12cd"
    private static let runtime = "rt-7f3a"

    /// A 0.23 `session.resume` snapshot: the live session id, its generation and the prompts it waits on.
    private static func snapshot(prompts: [JSONValue], openRequests: [JSONValue] = []) -> JSONValue {
        .object([
            "session_id": .string(runtime), "execution_generation": .number(3),
            "prompts": .array(prompts), "open_requests": .array(openRequests),
        ])
    }

    private static func approvalPrompt(_ id: String, command: String = "rm -rf build", choices: [String] = ["once", "deny", "session", "always"]) -> JSONValue {
        .object([
            "kind": .string("approval"), "prompt_id": .string(id), "execution_generation": .number(3),
            "command": .string(command), "description": .string("recursive delete"),
            "choices": .array(choices.map(JSONValue.string)),
        ])
    }

    private static func clarifyPrompt(_ id: String, question: String, choices: [String] = []) -> JSONValue {
        .object([
            "kind": .string("clarify"), "prompt_id": .string(id), "execution_generation": .number(3),
            "question": .string(question), "choices": .array(choices.map(JSONValue.string)), "multi_select": .bool(false),
        ])
    }

    /// An older gateway's `open_requests` row: a server request, by its JSON-RPC id.
    private static func olderApproval(_ id: String, smartDenied: Bool = false) -> JSONValue {
        .object(["id": .string(id), "method": .string("approval"), "params": .object([
            "request_id": .string(id), "command": .string("rm -rf build"), "description": .string("recursive delete"),
            "smart_denied": .bool(smartDenied),
        ])])
    }

    private static func olderQuestion(_ id: String, question: String) -> JSONValue {
        .object(["id": .string(id), "method": .string("clarify"), "params": .object([
            "questions": .array([.object(["qid": .string("q1"), "question": .string(question), "choices": .array([.string("Yes"), .string("No")])])]),
        ])])
    }

    private func call(_ answer: NotificationAnswer) throws -> SessionPromptCall {
        guard case .prompt(let call) = answer else {
            Issue.record("expected the prompt's own call, got \(answer)")
            throw CancellationError()
        }
        return call
    }

    // MARK: - Approvals, Save and Don't Save

    @Test func allowOnceOn023IsTheFourKeyRespond() throws {
        let answer = NotificationAnswer.approval(requestID: "apr_1", choice: .once, sessionID: Self.stored,
                                                 snapshot: Self.snapshot(prompts: [Self.approvalPrompt("apr_1")]))
        let call = try call(answer)
        #expect(call.method == "approval.respond")
        #expect(Set(call.params.keys) == ["session_id", "execution_generation", "prompt_id", "choice"])
        #expect(call.params["session_id"] == .string(Self.runtime))
        #expect(call.params["execution_generation"] == .number(3))
        #expect(call.params["prompt_id"] == .string("apr_1"))
        #expect(call.params["choice"] == .string("once"))
    }

    @Test func denyOn023IsTheFourKeyRespond() throws {
        let answer = NotificationAnswer.approval(requestID: "apr_1", choice: .deny, sessionID: Self.stored,
                                                 snapshot: Self.snapshot(prompts: [Self.approvalPrompt("apr_1")]))
        let call = try call(answer)
        #expect(Set(call.params.keys) == ["session_id", "execution_generation", "prompt_id", "choice"])
        #expect(call.params["choice"] == .string("deny"))
    }

    /// Save and Don't Save on a memory save are the same approval: once and deny.
    @Test func saveAndDontSaveOn023AreTheFourKeyRespond() throws {
        let snapshot = Self.snapshot(prompts: [Self.approvalPrompt("apr_mem", command: "memory add: prefers tea")])
        for choice in [ApprovalChoice.once, .deny] {
            let call = try call(NotificationAnswer.approval(requestID: "apr_mem", choice: choice, sessionID: Self.stored, snapshot: snapshot))
            #expect(call.method == "approval.respond")
            #expect(call.params == [
                "session_id": .string(Self.runtime), "execution_generation": .number(3),
                "prompt_id": .string("apr_mem"), "choice": .string(choice.rawValue),
            ])
        }
    }

    /// Only the approval the notification named is answered: another one waiting doesn't stand in.
    @Test func anApprovalNo023PromptListsIsGone() {
        let snapshot = Self.snapshot(prompts: [Self.approvalPrompt("apr_other")])
        #expect(NotificationAnswer.approval(requestID: "apr_1", choice: .once, sessionID: Self.stored, snapshot: snapshot) == .gone)
        #expect(NotificationAnswer.approval(requestID: "apr_1", choice: .once, sessionID: Self.stored, snapshot: Self.snapshot(prompts: [])) == .gone)
    }

    @Test func anOlderGatewayGetsTheOlderApprovalRespond() {
        let older = NotificationAnswer.request(method: "approval.respond", params: [
            "session_id": .string(Self.stored), "choice": .string("once"), "request_id": .string("apr_1"),
        ])
        let snapshot: JSONValue = .object(["session_id": .string(Self.stored), "open_requests": .array([Self.olderApproval("apr_1")])])
        #expect(NotificationAnswer.approval(requestID: "apr_1", choice: .once, sessionID: Self.stored, snapshot: snapshot) == older)
        // No snapshot to read (the resume failed on an older gateway): the call it always took.
        #expect(NotificationAnswer.approval(requestID: "apr_1", choice: .once, sessionID: Self.stored, snapshot: nil) == older)
    }

    /// A chat on a 0.23 gateway that was asked the older way (a server request) is answered that way.
    @Test func anOlderShapedApprovalOn023KeepsItsShape() {
        let snapshot = Self.snapshot(prompts: [], openRequests: [Self.olderApproval("apr_1")])
        #expect(NotificationAnswer.approval(requestID: "apr_1", choice: .deny, sessionID: Self.stored, snapshot: snapshot)
            == .request(method: "approval.respond", params: [
                "session_id": .string(Self.stored), "choice": .string("deny"), "request_id": .string("apr_1"),
            ]))
    }

    // MARK: - The Mac's own notifications

    private static func memorySave(title: String? = "Save to memory?") -> ApprovalRequest {
        var approval = ApprovalRequest(requestID: "apr_mem", command: "Vegetarian.", description: "Save to memory: add to user profile", choices: [.once, .session, .deny])
        approval.title = title
        return approval
    }

    /// Save and Don't Save answer the memory save once or not at all, never for the whole chat. A
    /// gateway that sends no title is known by its description.
    @Test(arguments: ["Save to memory?", nil])
    func saveAndDontSaveAnswerAMemorySaveOnTheMac(title: String?) {
        let approval = Self.memorySave(title: title)
        #expect(NotificationAnswer.choice(for: NotificationCatalog.Action.memorySave, on: approval) == .once)
        #expect(NotificationAnswer.choice(for: NotificationCatalog.Action.memoryDontSave, on: approval) == .deny)
    }

    @Test func allowOnceAndDenyAnswerACommandOnTheMac() {
        let approval = ApprovalRequest(requestID: "apr_1", command: "git push", description: "push", choices: [.once, .deny])
        #expect(NotificationAnswer.choice(for: NotificationCatalog.Action.allowOnce, on: approval) == .once)
        #expect(NotificationAnswer.choice(for: NotificationCatalog.Action.deny, on: approval) == .deny)
    }

    /// A tap, Open, More Options… and a question's buttons answer no approval: they open the chat.
    @Test(arguments: [UNNotificationDefaultActionIdentifier, NotificationCatalog.Action.open, NotificationCatalog.Action.moreOptions,
                      NotificationCatalog.Action.reply, NotificationCatalog.Action.choice(0)])
    func otherButtonsAnswerNoApprovalOnTheMac(action: String) {
        #expect(NotificationAnswer.choice(for: action, on: Self.memorySave()) == nil)
    }

    /// A flagged command and a card fill are allowed only on their card; refusing them is always fine.
    @Test func aFlaggedCommandOrCardFillIsNeverAllowedFromTheMacsBanner() {
        var flagged = Self.memorySave()
        flagged.smartDenied = true
        let fill = ApprovalRequest(requestID: "apr_fill", command: "Fill payment card 'Visa 4242' on shop.example", description: nil, choices: [.once, .deny])
        for approval in [flagged, fill] {
            for action in [NotificationCatalog.Action.allowOnce, NotificationCatalog.Action.memorySave] {
                #expect(NotificationAnswer.choice(for: action, on: approval) == nil)
            }
            for action in [NotificationCatalog.Action.deny, NotificationCatalog.Action.memoryDontSave] {
                #expect(NotificationAnswer.choice(for: action, on: approval) == .deny)
            }
        }
    }

    /// A tool whose description starts like a memory save's brings its own title: Save doesn't allow it.
    @Test func saveNeverAllowsARequestThatOnlyLooksLikeAMemorySave() {
        let approval = Self.memorySave(title: "files is asking")
        #expect(NotificationAnswer.choice(for: NotificationCatalog.Action.memorySave, on: approval) == nil)
        #expect(NotificationAnswer.choice(for: NotificationCatalog.Action.memoryDontSave, on: approval) == .deny)
    }

    // MARK: - Questions

    @Test func aQuestionOn023IsTheFourKeyClarifyRespondFoundByItsWords() throws {
        let snapshot = Self.snapshot(prompts: [
            Self.clarifyPrompt("clr_a", question: "Which branch?", choices: ["main", "dev"]),
            Self.clarifyPrompt("clr_b", question: "Ship it?", choices: ["Yes", "No"]),
        ])
        let call = try call(NotificationAnswer.question(wanted: "Ship it?", answer: "Yes", sessionID: Self.stored, snapshot: snapshot))
        #expect(call.method == "clarify.respond")
        #expect(call.params == [
            "session_id": .string(Self.runtime), "execution_generation": .number(3),
            "prompt_id": .string("clr_b"), "answer": .string("Yes"),
        ])
    }

    /// A typed answer (Reply…) to a question whose words the notice didn't carry goes to the first
    /// one waiting.
    @Test func aTypedAnswerOn023GoesToTheFirstQuestion() throws {
        let snapshot = Self.snapshot(prompts: [Self.approvalPrompt("apr_1"), Self.clarifyPrompt("clr_a", question: "Which branch?")])
        let call = try call(NotificationAnswer.question(wanted: "Something else", answer: "the release one", sessionID: Self.stored, snapshot: snapshot))
        #expect(call.method == "clarify.respond")
        #expect(Set(call.params.keys) == ["session_id", "execution_generation", "prompt_id", "answer"])
        #expect(call.params["prompt_id"] == .string("clr_a"))
        #expect(call.params["answer"] == .string("the release one"))
    }

    @Test func anOlderGatewayGetsTheOlderRequestAnswer() {
        let snapshot: JSONValue = .object(["session_id": .string(Self.stored), "open_requests": .array([
            Self.olderQuestion("hi_1", question: "Which branch?"), Self.olderQuestion("hi_2", question: "Ship it?"),
        ])])
        #expect(NotificationAnswer.question(wanted: "Ship it?", answer: "Yes", sessionID: Self.stored, snapshot: snapshot)
            == .request(method: "request.answer", params: [
                "id": .string("hi_2"), "result": .object(["answers": .object(["q1": .string("Yes")])]),
            ]))
    }

    @Test func aQuestionNothingListsIsGone() {
        #expect(NotificationAnswer.question(wanted: "Ship it?", answer: "Yes", sessionID: Self.stored, snapshot: Self.snapshot(prompts: [])) == .gone)
        #expect(NotificationAnswer.question(wanted: "Ship it?", answer: "Yes", sessionID: Self.stored, snapshot: .object([:])) == .gone)
    }

    // MARK: - The Live Activity's Allow

    @Test func theActivitysAllowOn023() {
        let snapshot = Self.snapshot(prompts: [
            Self.approvalPrompt("apr_ok"),
            // A flagged command: Hermes offers Allow Once and Deny alone.
            Self.approvalPrompt("apr_flagged", choices: ["once", "deny"]),
            Self.approvalPrompt("apr_fill", command: "Fill payment card 'Visa 4242' on shop.example"),
            .object(["kind": .string("approval"), "prompt_id": .string("apr_edit"), "execution_generation": .number(3),
                     "command": .string("board edit"), "choices": .array([.string("once"), .string("deny")]),
                     "edit": .object(["card": .string("c1")])]),
        ])
        #expect(NotificationAnswer.check(requestID: "apr_ok", snapshot: snapshot) == .allowed)
        #expect(NotificationAnswer.check(requestID: "apr_flagged", snapshot: snapshot) == .answerInApp)
        #expect(NotificationAnswer.check(requestID: "apr_fill", snapshot: snapshot) == .answerInApp)
        #expect(NotificationAnswer.check(requestID: "apr_edit", snapshot: snapshot) == .answerInApp)
        #expect(NotificationAnswer.check(requestID: "apr_missing", snapshot: snapshot) == .gone)
    }

    @Test func theActivitysAllowOnAnOlderGateway() {
        let snapshot: JSONValue = .object(["open_requests": .array([Self.olderApproval("apr_ok"), Self.olderApproval("apr_flagged", smartDenied: true)])])
        #expect(NotificationAnswer.check(requestID: "apr_ok", snapshot: snapshot) == .allowed)
        #expect(NotificationAnswer.check(requestID: "apr_flagged", snapshot: snapshot) == .answerInApp)
        #expect(NotificationAnswer.check(requestID: "apr_missing", snapshot: snapshot) == .gone)
    }

    // MARK: - How Hermes took it

    @Test func refusalsOf023Answers() throws {
        func refusal(_ reason: String) -> GatewayRPCError {
            GatewayRPCError(code: 4001, message: reason, data: .object(["reason": .string(reason)]))
        }
        #expect(SessionPrompts.outcome(error: refusal("already_resolved")) == .answeredElsewhere)
        #expect(SessionPrompts.outcome(error: refusal("stale_generation")) == .stoppedWaiting)
        // The session is gone or isn't this profile's: the card clears rather than offering the answer again.
        #expect(SessionPrompts.outcome(error: refusal("not_found")) == .notWaiting)
        #expect(SessionPrompts.outcome(error: GatewayRPCError(code: 4001, message: "Session busy elsewhere")) == .refused("Session busy elsewhere"))
        let call = try call(NotificationAnswer.approval(requestID: "apr_1", choice: .once, sessionID: Self.stored,
                                                        snapshot: Self.snapshot(prompts: [Self.approvalPrompt("apr_1")])))
        let answer = NotificationAnswer.prompt(call)
        #expect(answer.outcome(result: .object(["status": .string("resolved")])) == .resolved)
        #expect(answer.outcome(result: .object(["status": .string("already_resolved")])) == .answeredElsewhere)
    }

    @Test func olderAnswersSayWhenTheyWereAlreadyAnswered() {
        let approval = NotificationAnswer.request(method: "approval.respond", params: [:])
        #expect(approval.outcome(result: .object(["resolved": .number(1)])) == .resolved)
        #expect(approval.outcome(result: .object(["resolved": .number(0)])) == .answeredElsewhere)
        let question = NotificationAnswer.request(method: "request.answer", params: [:])
        #expect(question.outcome(result: .object(["status": .string("ok")])) == .resolved)
        #expect(question.outcome(result: .object(["status": .string("expired")])) == .answeredElsewhere)
    }
}
