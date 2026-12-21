import Foundation
import HermesPush

/// When a waiting request steps aside for the compact dock above the composer (`needsYouDock`),
/// and what the dock can offer for it without opening the card (`docs/quick-actions.md` §1).
public enum RequestDock {
    /// The card steps aside for the dock while the person types on a phone-width screen.
    public static func docks(composerFocused: Bool, isWide: Bool) -> Bool {
        composerFocused && !isWide
    }

    /// A request that arrives while the keyboard is up over an empty composer gets the full card:
    /// the keyboard steps aside. Mid-typing, it docks and the typing carries on.
    public static func keyboardStepsAside(forArrivalWith composerFocused: Bool, draftIsEmpty: Bool, isWide: Bool) -> Bool {
        docks(composerFocused: composerFocused, isWide: isWide) && draftIsEmpty
    }

    /// The least room the card gets, even on a turned phone: past it the card scrolls.
    public static let minimumRoom: CGFloat = 160

    /// The card's room above the rest of the bar, up to the top bar: from where the top bar ends
    /// (`ceiling`) to the card's bottom edge, both in the window, less 12 pt and never under
    /// `minimumRoom`. Past it the card scrolls (`docs/quick-actions.md` §1). Before both edges
    /// are measured the card takes the height the bar offers it.
    public static func room(ceiling: CGFloat?, dockBottom: CGFloat?) -> CGFloat {
        guard let ceiling, let dockBottom, dockBottom > ceiling else { return .infinity }
        return max(minimumRoom, dockBottom - ceiling - 12)
    }

    /// The card's height in the bar: its own, up to its `room` and to the height the bar offers
    /// it, but never under `minimumRoom` for the offer. The room is measured from the last layout;
    /// a card first laid out taller than the screen moved the whole screen, and the room with it,
    /// so it shrank only 12 pt a pass and at the largest text sizes took about 80 redraws of the
    /// chat to settle. Kept within the offer, it fits in its first layout.
    public static func height(ideal: CGFloat, room: CGFloat, offered: CGFloat?) -> CGFloat {
        min(ideal, room, max(minimumRoom, offered ?? .infinity))
    }

    /// The question's lines before the rest is one tap away, in the card.
    public static let questionLines = 4

    /// Hermes caps a question at four choices (`tools/clarify_tool.py` `MAX_CHOICES`).
    static let maxChips = 4
    /// A pick longer than this is read in the card, not answered from a chip.
    static let chipLength = 40

    /// One pick the dock offers as a chip: its label, and what's sent when it's tapped.
    public struct Chip: Sendable, Hashable, Identifiable {
        public var label: String
        public var answer: String
        public var id: String { answer }
    }

    /// The question one tap on a chip answers: a single question with a single pick. A form of
    /// several questions or picks opens the card.
    public static func chips(for request: HermesRequest) -> [Chip] {
        guard let question = singleQuestion(request), !question.multiSelect, !question.choices.isEmpty,
              question.choices.count <= maxChips else { return [] }
        let chips = question.choices.map { Chip(label: choiceParts($0).label, answer: $0) }
        guard chips.allSatisfy({ !$0.label.isEmpty && $0.label.count <= chipLength && !$0.label.contains(where: \.isNewline) }) else { return [] }
        return chips
    }

    /// The question a message from the composer answers: one question that takes words. Hermes
    /// offers "Other" under every single pick and asks open questions in words; picks of several
    /// are a list, so they're answered in the card.
    public static func typedQuestion(for request: HermesRequest) -> HermesRequest.Question? {
        guard let question = singleQuestion(request), !question.multiSelect else { return nil }
        return question
    }

    /// The answer to `request` (by its id) from `text` typed in the composer, the shape the card
    /// sends: `{answers: {qid: text}}`. `nil` when it doesn't take words or nothing was typed.
    public static func typedAnswer(_ text: String, to request: HermesRequest) -> JSONValue? {
        let said = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !said.isEmpty, let question = typedQuestion(for: request) else { return nil }
        return .object(["answers": .object([question.id: .string(said)])])
    }

    /// The answer a chip sends.
    public static func pickedAnswer(_ chip: Chip, to request: HermesRequest) -> JSONValue? {
        guard let question = singleQuestion(request), question.choices.contains(chip.answer) else { return nil }
        return .object(["answers": .object([question.id: .string(chip.answer)])])
    }

    /// Deny and Allow in the dock only for a command shown whole there: short, not flagged and
    /// not a card fill. Anything else is read on its card first.
    public static func answersHere(_ approval: ApprovalRequest) -> Bool {
        guard !approval.smartDenied, !approval.isPaymentFill else { return false }
        return VisibleText.fitsAtAGlance(approval.isMemorySave ? approval.memoryText : approval.summary, limit: 44)
    }

    /// "Staging — Safe to reset" → label and detail, as the card shows a pick.
    public static func choiceParts(_ choice: String) -> (label: String, detail: String?) {
        for separator in [" — ", " – ", ": ", "\n"] {
            if let range = choice.range(of: separator) {
                return (String(choice[..<range.lowerBound]), String(choice[range.upperBound...]))
            }
        }
        return (choice, nil)
    }

    private static func singleQuestion(_ request: HermesRequest) -> HermesRequest.Question? {
        guard case .clarify(let questions) = request.kind, questions.count == 1 else { return nil }
        return questions[0]
    }
}

/// Everything waiting on the person in one chat, approvals first, the way the dock steps through
/// them ("1 of 3").
public enum WaitingItem: Sendable, Hashable, Identifiable {
    case approval(ApprovalRequest)
    case request(HermesRequest)

    public var id: String {
        switch self {
        case .approval(let approval): "a:" + approval.id
        case .request(let request): "r:" + request.id
        }
    }

    public static func all(approvals: [ApprovalRequest], requests: [HermesRequest]) -> [WaitingItem] {
        approvals.map(WaitingItem.approval) + requests.map(WaitingItem.request)
    }

    /// The item the dock shows: the one the person stepped to while it still waits, else the first.
    public static func shown(_ items: [WaitingItem], selected: String?) -> (item: WaitingItem, index: Int)? {
        if let selected, let index = items.firstIndex(where: { $0.id == selected }) { return (items[index], index) }
        return items.first.map { ($0, 0) }
    }
}

/// Where a card of several questions is (`clarifySteps`): the step on show, and the answers so
/// far. The card and the composer share it, so Send in the composer answers the step the card
/// shows and the card moves on with it (`composerAnswerStep`, `docs/quick-actions.md` §1).
public struct ClarifySteps: Sendable, Equatable {
    public let questions: [HermesRequest.Question]
    public var step = 0
    /// One answer per question: a pick, a list of picks joined, or the person's own words.
    public var answers: [String: String] = [:]
    /// The picks of a question that takes several, before they're confirmed.
    public var picked: [String: Set<String>] = [:]
    /// The step moved on from the composer's words: the dock starts "Answer saved." until the
    /// person types again (`needsYouDockStepSaved`).
    public var savedFromComposer = false

    public init(questions: [HermesRequest.Question]) {
        self.questions = questions
    }

    public var question: HermesRequest.Question { questions[min(step, questions.count - 1)] }
    public var isSteps: Bool { questions.count > 1 }
    public var isLast: Bool { step >= questions.count - 1 }

    /// Saves `answer` for the question on show and moves to the next one. `true` when that was
    /// the last question, so everything goes now.
    public mutating func record(_ answer: String) -> Bool {
        answers[question.id] = answer
        return advance()
    }

    /// Moves on with the answer the question has, or sends on the last one. The composer marks
    /// `savedFromComposer` after it; a step taken on the card clears it.
    public mutating func advance() -> Bool {
        savedFromComposer = false
        if isLast { return true }
        step += 1
        return false
    }

    /// Leaves the question on show unanswered. `true` when that was the last one.
    public mutating func skip() -> Bool {
        answers[question.id] = nil
        return advance()
    }

    /// What the card sends: `{answers: {qid: …}}`, a list for several picks, `null` for a
    /// question left unanswered.
    public var result: JSONValue {
        var result: [String: JSONValue] = [:]
        for question in questions {
            let chosen = question.choices.filter { picked[question.id, default: []].contains($0) }
            if question.multiSelect, answers[question.id] != nil, !chosen.isEmpty {
                // Hermes reads a multi-select answer as a list; a string is one typed answer.
                result[question.id] = .array(chosen.map(JSONValue.string))
            } else {
                result[question.id] = answers[question.id].map(JSONValue.string) ?? .null
            }
        }
        return .object(["answers": .object(result)])
    }

    /// The answers given, as their labels, in order: the receipt's words.
    public var given: [String] {
        questions.compactMap { answers[$0.id].map { RequestDock.choiceParts($0).label } }
    }

    /// A question cut to its first four words, for tags and receipts.
    public static func short(_ question: String) -> String {
        let words = question.split(separator: " ")
        return words.count <= 4 ? question : words.prefix(4).joined(separator: " ") + "…"
    }
}

/// Where Send takes the composer's words while something waits on the person
/// (`docs/quick-actions.md` §1 and §7): the answer to the question on show, by its id, or a
/// message (a steer or the next message, as the mode chip says) with the reason it doesn't
/// answer. A steer is read only after a step, and a question holds the turn until it's
/// answered, so a message sent as if it were the answer would look swallowed; the composer says
/// which way it goes before Send.
public enum ComposerRoute: Sendable, Equatable {
    /// Nothing waits that the words could answer: send, steer or queue as ever.
    case none
    /// Send answers the one question on show (`composerAnswerTyped`).
    case answer(questionID: String)
    /// Send saves the step on show of a card of several questions, 1-based; the last sends them all.
    case answerStep(number: Int, of: Int, questionID: String)
    /// Send sends a message, and the request still waits (`composerNotAnswer`).
    case message(NotAnswer)
    /// Send runs a /command, and the request still waits (`composerNotAnswerCommand`).
    case command

    /// Why the words don't answer.
    public enum NotAnswer: Sendable, Equatable {
        /// The request takes no typed answer: several picks, a pick with no words, a password,
        /// a key or a code. It's answered on its card.
        case onCard
        /// An approval is on show: Hermes takes nothing else until it's answered.
        case approvalFirst
        /// The draft replies to a passage; an answer is words only.
        case quote
        /// The draft carries a picture or a file; an answer is words only.
        case attachment
    }

    /// What's in the composer, as far as the route cares.
    public struct Draft: Sendable, Equatable {
        public var hasAttachments: Bool
        public var hasQuote: Bool
        /// A /command: chosen from the menu, or typed with a leading "/".
        public var isCommand: Bool

        public init(hasAttachments: Bool = false, hasQuote: Bool = false, isCommand: Bool = false) {
            self.hasAttachments = hasAttachments
            self.hasQuote = hasQuote
            self.isCommand = isCommand
        }
    }

    /// The route for the item on show (`WaitingItem.shown`) and its card's steps, if it has
    /// several questions.
    public static func decide(shown: WaitingItem?, steps: ClarifySteps? = nil, draft: Draft) -> ComposerRoute {
        guard let shown else { return .none }
        let request: HermesRequest
        switch shown {
        case .approval:
            // A command runs as it always does; anything else waits behind the approval.
            return draft.isCommand ? .none : .message(.approvalFirst)
        case .request(let waiting):
            request = waiting
        }
        if draft.isCommand { return .command }
        guard case .clarify(let questions) = request.kind, !questions.isEmpty else { return .message(.onCard) }
        // The step the card shows; a card not drawn yet shows its first.
        let at = steps.map { $0.questions == questions ? $0.step : 0 } ?? 0
        let index = min(max(at, 0), questions.count - 1)
        let question = questions[index]
        if question.multiSelect { return .message(.onCard) }
        if draft.hasAttachments { return .message(.attachment) }
        if draft.hasQuote { return .message(.quote) }
        if questions.count == 1 { return .answer(questionID: question.id) }
        return .answerStep(number: index + 1, of: questions.count, questionID: question.id)
    }

    /// Send answers the request on show.
    public var answers: Bool {
        switch self {
        case .answer, .answerStep: true
        case .none, .message, .command: false
        }
    }

    /// The mode chip reads Send Next unless the person picks another: Hermes takes nothing
    /// before the approval, and holds pictures and files for its next turn.
    public var sendsNext: Bool {
        self == .message(.approvalFirst) || self == .message(.attachment)
    }

    /// The answer `text` gives the one question on show, the shape the card sends. `nil` when
    /// the route doesn't answer one question, or nothing was typed.
    public func answer(_ text: String) -> JSONValue? {
        let said = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !said.isEmpty, case .answer(let id) = self else { return nil }
        return .object(["answers": .object([id: .string(said)])])
    }
}

extension ComposerRoute {
    /// What the composer's strip says while Send won't answer (`composerNotAnswer` and its
    /// Approval, Quote, Attachment and Command forms). The app words it for the mode chip.
    public enum Strip: Sendable, Equatable {
        /// "… · answer on the card": the request takes no typed answer.
        case onCard
        /// "Sends next · the approval comes first".
        case approvalFirst
        /// "… · answers are words only": a quote, a picture or a file is in the draft.
        case wordsOnly
        /// "Runs as a command · the question still waits".
        case command
    }

    /// The strip for this route, or `nil` where Send answers or nothing waits. A request
    /// answered on its card, or an approval, shows it from the first character typed; a quote, an
    /// attachment or a "/" shows it as soon as it's in the draft. With an approval on show it
    /// shows only under Send Next: another mode's menu says what that mode does.
    public func strip(hasDraftText: Bool, sendNextPicked: Bool) -> Strip? {
        switch self {
        case .message(.onCard): hasDraftText ? .onCard : nil
        case .message(.approvalFirst): hasDraftText && sendNextPicked ? .approvalFirst : nil
        case .message(.quote), .message(.attachment): .wordsOnly
        case .command: .command
        case .none, .answer, .answerStep: nil
        }
    }
}

extension RequestDock {
    /// The line under a request in the dock (`needsYouDock` and its forms, `docs/quick-actions.md`
    /// §1): how it's answered from here, and what Send does with a draft that can't answer it.
    public enum Hint: Sendable, Equatable {
        /// `needsYouDockWords`: a picture, a file, a quote or a command sends without answering.
        case wordsOnly
        /// `needsYouDockStep` and `needsYouDockStepSaved`: one step of a card of several
        /// questions, 1-based, and how that step is answered.
        case step(number: Int, of: Int, saved: Bool, how: Answered)
        /// `needsYouDockPicks`: several picks, answered on the card; words go as a message.
        case picks
        /// The request takes no words (a password, a key, a code, a connection).
        case openToAnswer
        /// Chips answer it, or words typed below.
        case orTypeOwn
        /// Its choices are on the card, or words typed below.
        case pickOrType
        /// Words typed below answer it.
        case type

        /// How one question is answered.
        public enum Answered: Sendable, Equatable {
            case picks, pickOrType, type
        }
    }

    /// The hint for `request`, given the card's steps (when it has several questions), where Send
    /// takes the draft now, whether something was just sent past it and the draft has no words
    /// since, whether the draft has words, and whether chips answer it.
    public static func hint(
        for request: HermesRequest, steps: ClarifySteps?, route: ComposerRoute,
        sentPast: Bool, hasDraftText: Bool, hasChips: Bool
    ) -> Hint {
        // The question words answer, whatever the draft holds now.
        if ComposerRoute.decide(shown: .request(request), steps: steps, draft: .init()).answers {
            switch route {
            case .message(.quote), .message(.attachment), .command: return .wordsOnly
            case .answer, .answerStep:
                // What was just sent past it, until the draft is words alone.
                if sentPast, !hasDraftText { return .wordsOnly }
            case .none, .message: break
            }
        }
        if let steps {
            let how: Hint.Answered = steps.question.multiSelect ? .picks : steps.question.choices.isEmpty ? .type : .pickOrType
            return .step(number: steps.step + 1, of: steps.questions.count, saved: steps.savedFromComposer && !hasDraftText, how: how)
        }
        if case .clarify(let questions) = request.kind, questions.count == 1, questions[0].multiSelect { return .picks }
        guard let question = typedQuestion(for: request) else { return .openToAnswer }
        if hasChips { return .orTypeOwn }
        return question.choices.isEmpty ? .type : .pickOrType
    }
}
