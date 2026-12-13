import Foundation
import HermesPush

/// What an expanded Needs You row offers (`docs/inbox.md` §5a): Deny and Allow Once beside a
/// one-time approval shown whole, the picks of one simple question, or only Open Chat, with why.
public enum InboxRequestActions {
    /// Why a request is answered only in its chat.
    public enum ChatOnly: Sendable, Hashable {
        /// Hermes flagged the command (`smart_denied`): it's answered on its card.
        case flagged
        /// The command is too long to show whole in the row.
        case long
        case memory
        case payment
        /// A form of several questions, or one that takes words.
        case questions(Int)
        /// One question that takes several picks.
        case multiPick
        /// A key, a password or a vault step.
        case secret
        /// Hermes stopped waiting; `minutes` is how long it waited, when known.
        case expired(minutes: Int?)
        /// The chat isn't open in this launch, so its card isn't here to check.
        case unloaded
    }

    public enum Panel: Sendable, Hashable {
        case approval(ApprovalRequest, choices: [ApprovalChoice])
        case question(HermesRequest, chips: [RequestDock.Chip])
        case chatOnly(ChatOnly)
    }

    /// The panel for the first thing a chat waits on, as of `now`. `nil` means nothing waits:
    /// the request was answered or withdrawn.
    public static func panel(for item: WaitingItem?, loaded: Bool, now: Date = .now) -> Panel? {
        guard loaded else { return .chatOnly(.unloaded) }
        switch item {
        case nil:
            return nil
        case .approval(let approval)?:
            if let expired = expiry(approval, now: now) { return .chatOnly(expired) }
            if approval.smartDenied { return .chatOnly(.flagged) }
            if approval.isMemorySave { return .chatOnly(.memory) }
            if approval.isPaymentFill { return .chatOnly(.payment) }
            let choices = approvalChoices(approval, now: now)
            guard choices.contains(.once) else { return .chatOnly(.flagged) }
            guard showsWhole(approval.command ?? "") else { return .chatOnly(.long) }
            return .approval(approval, choices: choices)
        case .request(let request)?:
            if let deadline = request.deadline, deadline <= now {
                return .chatOnly(.expired(minutes: minutes(deadline.timeIntervalSince(request.receivedAt))))
            }
            switch request.kind {
            case .clarify(let questions):
                if questions.count == 1, questions[0].multiSelect { return .chatOnly(.multiPick) }
                let chips = RequestDock.chips(for: request)
                return chips.isEmpty ? .chatOnly(.questions(questions.count)) : .question(request, chips: chips)
            default:
                // Keys, passwords and logins are typed in the chat, never in a list; a pick of
                // files or a connection step needs its card.
                return .chatOnly(request.kind.carriesSecret ? .secret : .questions(1))
            }
        }
    }

    /// The one-time answers a row may offer: never for a flagged command, a memory save, a card
    /// fill, a command not shown or a request that ran out of time.
    public static func approvalChoices(_ approval: ApprovalRequest, now: Date = .now) -> [ApprovalChoice] {
        guard !approval.smartDenied, !approval.isMemorySave, !approval.isPaymentFill,
              let command = approval.command, !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              expiry(approval, now: now) == nil
        else { return [] }
        return [.deny, .once].filter { approval.choices.contains($0) }
    }

    /// The question a row answers with one tap: a single question with a single pick, still open.
    public static func question(_ request: HermesRequest, now: Date = .now) -> HermesRequest.Question? {
        guard request.deadline.map({ $0 > now }) ?? true,
              case .clarify(let questions) = request.kind, questions.count == 1,
              let question = questions.first, !question.multiSelect else { return nil }
        return question
    }

    /// Whether `item` is still exactly what the person saw when they tapped: the same request, the
    /// same command and choices, and not out of time. A stale tap sends nothing.
    public static func stillAnswerable(_ seen: Panel, current: WaitingItem?, now: Date = .now) -> Bool {
        guard let current, let panel = panel(for: current, loaded: true, now: now) else { return false }
        return panel == seen
    }

    /// The same rule as the approval card's batch: at most 240 characters on four lines.
    public static func showsWhole(_ command: String) -> Bool {
        command.count <= 240 && command.split(whereSeparator: \.isNewline).count <= 4
    }

    private static func expiry(_ approval: ApprovalRequest, now: Date) -> ChatOnly? {
        guard let asked = approval.askedAt, let timeout = approval.timeout,
              asked.addingTimeInterval(timeout) <= now else { return nil }
        return .expired(minutes: minutes(timeout))
    }

    private static func minutes(_ seconds: TimeInterval) -> Int? {
        seconds > 0 ? max(1, Int((seconds / 60).rounded())) : nil
    }
}

/// What became of an answer the app sent: Hermes took it, it waits on this device for the
/// socket, someone else answered first, Hermes stopped waiting, or it didn't go.
public enum AnswerOutcome: Sendable, Hashable {
    case landed, queued, answeredElsewhere, stoppedWaiting, failed
}

/// Where a Needs You row's own answer stands (`docs/inbox.md` §5a). It says Sent only once
/// Hermes has the answer, never on a timer.
public enum InlineAnswerPhase: Sendable, Hashable {
    /// On its way: from the tap until Hermes takes it, including while it waits for the socket.
    case sending
    case answered
    case failed
    /// The request changed before the tap: nothing was sent.
    case changed
    case answeredElsewhere
    case stoppedWaiting

    /// The phase once the chat reports what became of the answer. Only an answer still on its
    /// way moves; a late report for one already settled changes nothing.
    public func after(_ outcome: AnswerOutcome) -> InlineAnswerPhase {
        guard self == .sending else { return self }
        switch outcome {
        case .landed: return .answered
        case .queued: return .sending
        case .answeredElsewhere: return .answeredElsewhere
        case .stoppedWaiting: return .stoppedWaiting
        case .failed: return .failed
        }
    }

    /// The row offers no answer buttons in these: the answer is on its way, or there's nothing
    /// left to answer.
    public var settlesRequest: Bool {
        switch self {
        case .sending, .answered, .answeredElsewhere, .stoppedWaiting: return true
        case .failed, .changed: return false
        }
    }
}
