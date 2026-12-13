import Foundation
import Testing
@testable import HermesKit

@Suite("Inline Needs You answers")
struct InboxRequestActionsTests {
    @Test func approvalKeepsOnlyOneTimeChoices() {
        var approval = ApprovalRequest(requestID: "shown", command: "swift test", description: nil,
                                       choices: [.deny, .once, .session, .always])
        #expect(InboxRequestActions.approvalChoices(approval) == [.deny, .once])
        approval.smartDenied = true
        #expect(InboxRequestActions.approvalChoices(approval).isEmpty)
        approval.smartDenied = false
        approval.command = " "
        #expect(InboxRequestActions.approvalChoices(approval).isEmpty)
    }

    @Test func expiredApprovalCannotBeAnswered() {
        let now = Date(timeIntervalSince1970: 100)
        var approval = ApprovalRequest(requestID: "old", command: "pwd", description: nil, choices: [.once])
        approval.askedAt = now.addingTimeInterval(-20)
        approval.timeout = 10
        #expect(InboxRequestActions.approvalChoices(approval, now: now).isEmpty)
    }

    @Test func onlyOneUnexpiredSingleSelectQuestionIsInline() {
        let now = Date(timeIntervalSince1970: 100)
        var question = HermesRequest.Question(id: "q", question: "When?", choices: ["Now", "Later"], multiSelect: false)
        var request = HermesRequest(id: "shown", method: "clarify", kind: .clarify([question]))
        #expect(InboxRequestActions.question(request, now: now) == question)
        request.deadline = now
        #expect(InboxRequestActions.question(request, now: now) == nil)
        request.deadline = nil
        request.kind = .clarify([question, question])
        #expect(InboxRequestActions.question(request, now: now) == nil)
        question.multiSelect = true
        request.kind = .clarify([question])
        #expect(InboxRequestActions.question(request, now: now) == nil)
        request.kind = .secret(envVar: "TOKEN", prompt: nil)
        #expect(InboxRequestActions.question(request, now: now) == nil)
    }

    @Test func simpleApprovalAndQuestionAnswerInline() {
        let approval = ApprovalRequest(requestID: "a1", command: "swift test", description: nil,
                                       choices: [.once, .session, .always, .deny])
        #expect(InboxRequestActions.panel(for: .approval(approval), loaded: true)
            == .approval(approval, choices: [.deny, .once]))
        let request = HermesRequest(id: "q1", method: "clarify", kind: .clarify([
            .init(id: "q", question: "Which branch?", choices: ["main", "release"])]))
        guard case .question(let shown, let chips)? = InboxRequestActions.panel(for: .request(request), loaded: true) else {
            Issue.record("expected inline picks"); return
        }
        #expect(shown == request && chips.map(\.answer) == ["main", "release"])
    }

    @Test func riskyOrComplexRequestsStayInTheChat() {
        func reason(_ item: WaitingItem, loaded: Bool = true, now: Date = .now) -> InboxRequestActions.ChatOnly? {
            if case .chatOnly(let reason)? = InboxRequestActions.panel(for: item, loaded: loaded, now: now) { return reason }
            return nil
        }
        var flagged = ApprovalRequest(requestID: "f", command: "rm -rf build", description: nil, choices: [.once, .deny])
        flagged.smartDenied = true
        #expect(reason(.approval(flagged)) == .flagged)
        let long = ApprovalRequest(requestID: "l", command: String(repeating: "x", count: 241), description: nil, choices: [.once, .deny])
        #expect(reason(.approval(long)) == .long)
        let lines = ApprovalRequest(requestID: "n", command: "a\nb\nc\nd\ne", description: nil, choices: [.once, .deny])
        #expect(reason(.approval(lines)) == .long)
        var memory = ApprovalRequest(requestID: "m", command: "memory", description: nil, choices: [.once, .deny])
        memory.title = "Save to memory?"
        #expect(reason(.approval(memory)) == .memory)
        let three = HermesRequest(id: "3", method: "clarify", kind: .clarify([
            .init(id: "a", question: "A?", choices: ["1"]), .init(id: "b", question: "B?", choices: ["1"]),
            .init(id: "c", question: "C?", choices: ["1"])]))
        #expect(reason(.request(three)) == .questions(3))
        let words = HermesRequest(id: "w", method: "clarify", kind: .clarify([.init(id: "a", question: "Why?")]))
        #expect(reason(.request(words)) == .questions(1))
        let picks = HermesRequest(id: "p", method: "clarify", kind: .clarify([
            .init(id: "a", question: "Which?", choices: ["1", "2"], multiSelect: true)]))
        #expect(reason(.request(picks)) == .multiPick)
        let key = HermesRequest(id: "k", method: "secret", kind: .secret(envVar: "TOKEN", prompt: nil))
        #expect(reason(.request(key)) == .secret)
        #expect(reason(.request(key), loaded: false) == .unloaded)
        let now = Date(timeIntervalSince1970: 1_000)
        var late = ApprovalRequest(requestID: "t", command: "pwd", description: nil, choices: [.once, .deny])
        late.askedAt = now.addingTimeInterval(-400)
        late.timeout = 300
        #expect(reason(.approval(late), now: now) == .expired(minutes: 5))
        #expect(InboxRequestActions.panel(for: nil, loaded: true) == nil)
    }

    @Test func aChangedRequestRefusesTheTapItWasShownFor() {
        let seen = ApprovalRequest(requestID: "a1", command: "swift test", description: nil, choices: [.once, .deny])
        let panel = InboxRequestActions.panel(for: .approval(seen), loaded: true)!
        #expect(InboxRequestActions.stillAnswerable(panel, current: .approval(seen)))
        var changed = seen
        changed.command = "swift test && rm -rf ~"
        #expect(!InboxRequestActions.stillAnswerable(panel, current: .approval(changed)))
        let other = ApprovalRequest(requestID: "a2", command: "swift test", description: nil, choices: [.once, .deny])
        #expect(!InboxRequestActions.stillAnswerable(panel, current: .approval(other)))
        #expect(!InboxRequestActions.stillAnswerable(panel, current: nil))
    }

    @Test func theRowSaysSentOnlyOnceHermesHasTheAnswer() {
        #expect(InlineAnswerPhase.sending.after(.landed) == .answered)
        // Waiting on this device for the socket is still on its way, not sent.
        #expect(InlineAnswerPhase.sending.after(.queued) == .sending)
        #expect(InlineAnswerPhase.sending.after(.failed) == .failed)
        #expect(InlineAnswerPhase.sending.after(.answeredElsewhere) == .answeredElsewhere)
        #expect(InlineAnswerPhase.sending.after(.stoppedWaiting) == .stoppedWaiting)
    }

    @Test func aLateReportLeavesASettledAnswerAlone() {
        for settled in [InlineAnswerPhase.answered, .failed, .changed, .answeredElsewhere, .stoppedWaiting] {
            for outcome in [AnswerOutcome.landed, .queued, .failed, .answeredElsewhere, .stoppedWaiting] {
                #expect(settled.after(outcome) == settled)
            }
        }
    }

    @Test func onlyAFailedOrChangedAnswerOffersItsButtonsAgain() {
        #expect(!InlineAnswerPhase.failed.settlesRequest)
        #expect(!InlineAnswerPhase.changed.settlesRequest)
        #expect(InlineAnswerPhase.sending.settlesRequest)
        #expect(InlineAnswerPhase.answered.settlesRequest)
        #expect(InlineAnswerPhase.answeredElsewhere.settlesRequest)
        #expect(InlineAnswerPhase.stoppedWaiting.settlesRequest)
    }
}
