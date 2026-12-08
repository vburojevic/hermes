import Foundation
import Testing
@testable import HermesKit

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
}
