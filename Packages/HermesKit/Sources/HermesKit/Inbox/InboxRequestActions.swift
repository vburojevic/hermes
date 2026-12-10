import Foundation

/// The small, unambiguous answers offered by an expanded inbox row (`docs/inbox.md` §5).
public enum InboxRequestActions {
    public static func approvalChoices(_ approval: ApprovalRequest, now: Date = .now) -> [ApprovalChoice] {
        guard !approval.smartDenied, !approval.isMemorySave, !approval.isPaymentFill,
              let command = approval.command, !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              approval.askedAt.flatMap({ asked in approval.timeout.map { asked.addingTimeInterval($0) > now } }) ?? true
        else { return [] }
        return [.deny, .once].filter { approval.choices.contains($0) }
    }

    public static func question(_ request: HermesRequest, now: Date = .now) -> HermesRequest.Question? {
        guard request.deadline.map({ $0 > now }) ?? true,
              case .clarify(let questions) = request.kind, questions.count == 1,
              let question = questions.first, !question.multiSelect else { return nil }
        return question
    }
}
