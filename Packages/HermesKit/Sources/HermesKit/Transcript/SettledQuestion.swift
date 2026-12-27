import Foundation

/// A question Hermes asked the person (`clarify`, or a choice on the gateway socket) once it is
/// settled: the questions with what the person answered, and how the wait ended
/// (`docs/quick-actions.md` §1, the design's `settledQuestion`). The stored chat rebuilds it from
/// the clarify call and its result, so the answer stays next to the question after the turn, a
/// reload, a relaunch and on other devices. A local one stands in for it until the stored one
/// arrives, then gives way (`givesWay`).
public struct SettledQuestion: Identifiable, Hashable, Sendable {
    /// What the person gave for one question.
    public enum Answer: Hashable, Sendable {
        /// Choices they picked, in order, and words they wrote (Other, or typed in the composer).
        case given(picks: [String], words: String?)
        case skipped
        /// Nothing came back for it: the wait ended another way (`Outcome`).
        case none

        public var picks: [String] {
            if case .given(let picks, _) = self { picks } else { [] }
        }

        public var words: String? {
            if case .given(_, let words) = self { words } else { nil }
        }
    }

    public struct Part: Hashable, Sendable {
        public var question: String
        public var choices: [String]
        public var answer: Answer

        public init(question: String, choices: [String] = [], answer: Answer) {
            self.question = question
            self.choices = choices
            self.answer = answer
        }
    }

    public enum NotSentReason: Hashable, Sendable {
        case stoppedWaiting
        case answeredElsewhere
        /// The send failed; the cause in short (`docs/errors.md` §8.4 `approve.settledQuestion`).
        case failed(String)
    }

    /// How the wait ended.
    public enum Outcome: Hashable, Sendable {
        /// The person answered or skipped each question.
        case answered
        /// Hermes stopped waiting; `after` is how long it waited, when known.
        case timedOut(after: TimeInterval?)
        /// The person stopped the reply while it waited.
        case interrupted
        /// Answered on another device: this one doesn't know the answer.
        case elsewhere
        /// The person answered, but Hermes had stopped waiting before it got there.
        case notSent(NotSentReason)
        /// Hermes never heard back, for no reason it gave.
        case unanswered
    }

    /// `q:` and the clarify step's id when it is stored, or the request's id while it's local.
    public var id: String
    public var callID: String?
    /// The request it answered (`srq-…`, or the run's prompt id), while it's local.
    public var requestID: String?
    public var askedAt: Date?
    public var settledAt: Date?
    public var parts: [Part]
    public var outcome: Outcome

    public init(id: String, callID: String? = nil, requestID: String? = nil, askedAt: Date? = nil, settledAt: Date? = nil, parts: [Part], outcome: Outcome) {
        self.id = id
        self.callID = callID
        self.requestID = requestID
        self.askedAt = askedAt
        self.settledAt = settledAt
        self.parts = parts
        self.outcome = outcome
    }

    /// The person's own answer, which they can copy and VoiceOver reads as "You picked" or "You
    /// answered" (a skipped or missing one isn't drawn as a bubble).
    public var hasAnswerBubble: Bool {
        parts.contains { if case .given = $0.answer { true } else { false } }
    }

    // MARK: - Stored

    /// The item a stored `clarify` call and its result stand for (hermes-agent
    /// `tools/clarify_tool.py` `_result`): `{"responses": [{question, choices_offered, status,
    /// user_response}], "outcome", "notice"?}`, the same from 0.21.6 to 0.23.4. Older Hermes
    /// stored one `user_response` for one question. A result it can't read is a question Hermes
    /// never heard back on, drawn from the call's arguments; nil when neither says what was asked.
    public static func stored(stepID: String, callID: String?, arguments: JSONValue?, result: String?, askedAt: Date?, settledAt: Date?) -> SettledQuestion? {
        let asked = askedQuestions(arguments)
        let payload = result.flatMap(JSONValue.parse)
        var parts: [Part] = []
        var outcome = Outcome.unanswered
        if case .array(let rows)? = payload?["responses"] {
            parts = rows.enumerated().compactMap { index, row in
                let fallback = asked.indices.contains(index) ? asked[index] : nil
                guard let question = nonEmpty(row["question"]?.stringValue) ?? fallback?.question else { return nil }
                let choices = strings(row["choices_offered"]) ?? fallback?.choices ?? []
                let answer: Answer = switch row["status"]?.stringValue {
                case "answered": given(row["user_response"] ?? .null, choices: choices)
                case "skipped": .skipped
                case "unanswered": .none
                // A row without a status (none so far) is read from its answer.
                default: row["user_response"].map { given($0, choices: choices) } ?? .none
                }
                return Part(question: question, choices: choices, answer: answer)
            }
            outcome = switch payload?["outcome"]?.stringValue {
            case "submitted": .answered
            case "timed_out": .timedOut(after: waited(from: askedAt, to: settledAt))
            case "cancelled": .interrupted
            default: .unanswered
            }
        } else if let payload, let question = nonEmpty(payload["question"]?.stringValue) ?? asked.first?.question {
            let choices = strings(payload["choices_offered"]) ?? asked.first?.choices ?? []
            let answer = payload["user_response"].map { given($0, choices: choices) } ?? .none
            parts = [Part(question: question, choices: choices, answer: answer)]
            outcome = answer == .none ? .unanswered : .answered
        }
        if parts.isEmpty {
            guard !asked.isEmpty else { return nil }
            parts = asked.map { Part(question: $0.question, choices: $0.choices, answer: .none) }
            outcome = .unanswered
        }
        // A submitted answer with nothing in it is the person skipping every question.
        if outcome == .answered, parts.allSatisfy({ $0.answer == .none }) {
            parts = parts.map { Part(question: $0.question, choices: $0.choices, answer: .skipped) }
        }
        return SettledQuestion(id: "q:\(stepID)", callID: callID, askedAt: askedAt, settledAt: settledAt, parts: parts, outcome: outcome)
    }

    /// What a clarify call asked (`questions: [{question, choices?}]`, or older Hermes's one
    /// `question` with `choices`), the recommendation label taken off.
    static func askedQuestions(_ arguments: JSONValue?) -> [(question: String, choices: [String])] {
        guard let arguments else { return [] }
        if case .array(let rows)? = arguments["questions"] {
            return rows.compactMap { row in
                nonEmpty(row["question"]?.stringValue).map { ($0, (strings(row["choices"]) ?? []).map(stripRecommended)) }
            }
        }
        return nonEmpty(arguments["question"]?.stringValue).map { [($0, (strings(arguments["choices"]) ?? []).map(stripRecommended))] } ?? []
    }

    // MARK: - Local

    /// The item for an answer the person just sent here, from the request and the result the app
    /// sends Hermes: clarify's `{"answers": {qid: text | [text] | null}}` (`{}` skips them all), a
    /// choice's `{"picked": id | [id], "label"}` or `{"picked": null, "said"?}`. Nil for requests
    /// that aren't questions: a secret, a password or a login never shows here.
    public static func local(request: HermesRequest, result: JSONValue, outcome: Outcome = .answered, at: Date = .now) -> SettledQuestion? {
        let parts: [Part]
        switch request.kind {
        case .clarify(let questions):
            // As Hermes reads it (`_response_status`): a question left out wasn't answered, one
            // sent as null was skipped, and an empty answer skips them all.
            let answers = result["answers"]
            let read = questions.map { question in
                let choices = question.choices.map(stripRecommended)
                let answer: Answer = switch answers?[question.id] {
                case nil: .none
                case .null?: .skipped
                case let value?: given(value, choices: choices)
                }
                return Part(question: question.question, choices: choices, answer: answer)
            }
            parts = read.allSatisfy { $0.answer == .none } ? read.map { Part(question: $0.question, choices: $0.choices, answer: .skipped) } : read
        case .choose(let choice):
            let labels = Dictionary(choice.options.map { ($0.id, $0.label) }, uniquingKeysWith: { first, _ in first })
            let answer: Answer
            switch result["picked"] {
            case .string(let id)?:
                answer = .given(picks: [labels[id] ?? result["label"]?.stringValue ?? id], words: nil)
            case .array(let ids)?:
                let picks = ids.compactMap(\.stringValue).map { labels[$0] ?? $0 }
                answer = picks.isEmpty ? .skipped : .given(picks: picks, words: nil)
            default:
                answer = nonEmpty(result["said"]?.stringValue).map { .given(picks: [], words: $0) } ?? .skipped
            }
            parts = [Part(question: choice.question, choices: choice.options.map(\.label), answer: answer)]
        default:
            return nil
        }
        guard !parts.isEmpty else { return nil }
        return SettledQuestion(id: "q:\(request.id)", requestID: request.id, askedAt: request.receivedAt, settledAt: at, parts: parts, outcome: outcome)
    }

    /// The item for a question Hermes stopped waiting on before the person answered it here:
    /// timed out, answered on another device, or the reply stopped.
    public static func withdrawn(request: HermesRequest, outcome: Outcome, at: Date = .now) -> SettledQuestion? {
        let parts: [Part]
        switch request.kind {
        case .clarify(let questions):
            parts = questions.map { Part(question: $0.question, choices: $0.choices.map(stripRecommended), answer: .none) }
        case .choose(let choice):
            parts = [Part(question: choice.question, choices: choice.options.map(\.label), answer: .none)]
        default:
            return nil
        }
        guard !parts.isEmpty else { return nil }
        return SettledQuestion(id: "q:\(request.id)", requestID: request.id, askedAt: request.receivedAt, settledAt: at, parts: parts, outcome: outcome)
    }

    // MARK: - Giving way

    /// The stored question this local one stands in for: the same call when both know it, else
    /// the same questions in the same order. The local item then goes, so it shows once.
    public func givesWay(to stored: SettledQuestion) -> Bool {
        if let callID, let other = stored.callID { return callID == other }
        let mine = parts.map { Self.comparable($0.question) }
        return !mine.isEmpty && mine == stored.parts.map { Self.comparable($0.question) }
    }

    /// Indices of the local questions in `local` that a stored one in `stored` stands for, each
    /// stored question claimed once, in order.
    public static func givingWay(_ local: [SettledQuestion], to stored: [SettledQuestion]) -> Set<Int> {
        var claimed: Set<Int> = []
        var gone: Set<Int> = []
        for (index, question) in local.enumerated() {
            if let match = stored.indices.first(where: { !claimed.contains($0) && question.givesWay(to: stored[$0]) }) {
                claimed.insert(match)
                gone.insert(index)
            }
        }
        return gone
    }

    private static func comparable(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    // MARK: - Words

    /// "Hermes asked", "Ada asked" or "Hermes asked 3 questions".
    public func heading(asker: String) -> String {
        parts.count > 1
            ? String(localized: "\(asker) asked \(parts.count) questions")
            : String(localized: "\(asker) asked")
    }

    /// The line under the item when the wait didn't end with an answer, or nil.
    public func outcomeSummary(asker: String) -> String? {
        switch outcome {
        case .answered:
            return nil
        case .timedOut(let after):
            if let after, after >= 1 {
                return String(localized: "\(asker) stopped waiting · no answer after \(Self.duration(after, width: .abbreviated))")
            }
            return String(localized: "\(asker) stopped waiting · no answer in time")
        case .interrupted:
            return String(localized: "Cancelled · you stopped this reply")
        case .elsewhere:
            return String(localized: "Answered on another device")
        case .notSent(.stoppedWaiting):
            return String(localized: "\(asker) stopped waiting before your answer got there")
        case .notSent(.answeredElsewhere):
            return String(localized: "Already answered on another device")
        case .notSent(.failed(let cause)):
            return String(localized: "Not sent · \(cause)")
        case .unanswered:
            return String(localized: "Not answered · \(asker) stopped waiting")
        }
    }

    /// What Copy puts on the clipboard: each question, then its answer, one per line.
    public func copyText(asker: String) -> String {
        var lines: [String] = []
        for part in parts {
            lines.append(part.question)
            switch part.answer {
            case .given(let picks, let words):
                lines += picks
                if let words { lines.append(words) }
            case .skipped:
                lines.append(String(localized: "You skipped this"))
            case .none:
                lines.append(outcomeSummary(asker: asker) ?? String(localized: "Not answered"))
            }
        }
        return lines.joined(separator: "\n")
    }

    /// The one VoiceOver element's label, from the design's captions: "Hermes asked: Which
    /// environment? You picked Staging."
    public func accessibilityLabel(asker: String) -> String {
        var sentences: [String] = []
        if parts.count > 1 {
            sentences.append(String(localized: "\(asker) asked \(parts.count) questions."))
        }
        for part in parts {
            let question = parts.count > 1 ? part.question : String(localized: "\(asker) asked: \(part.question)")
            sentences.append(Self.sentence(question))
            if let answer = answerSentence(part.answer) { sentences.append(answer) }
        }
        if let spoken = spokenOutcome(asker: asker) { sentences.append(spoken) }
        return sentences.joined(separator: " ")
    }

    private func answerSentence(_ answer: Answer) -> String? {
        switch answer {
        case .given(let picks, let words):
            if case .notSent = outcome {
                let said = (picks + (words.map { [$0] } ?? [])).formatted(.list(type: .and))
                return Self.sentence(String(localized: "Not sent: \(said)"))
            }
            let picked = picks.formatted(.list(type: .and))
            switch (picks.isEmpty, words) {
            case (false, let words?): return Self.sentence(String(localized: "You picked \(picked) and answered: \(words)"))
            case (false, nil): return Self.sentence(String(localized: "You picked \(picked)"))
            case (true, let words?): return Self.sentence(String(localized: "You answered: \(words)"))
            case (true, nil): return nil
            }
        case .skipped:
            return String(localized: "You skipped this.")
        case .none:
            // Left out of an answer to the others; otherwise the outcome says why.
            return outcome == .answered ? String(localized: "Not answered.") : nil
        }
    }

    private func spokenOutcome(asker: String) -> String? {
        switch outcome {
        case .answered:
            return nil
        case .timedOut(let after):
            if let after, after >= 1 {
                return String(localized: "\(asker) stopped waiting, no answer after \(Self.duration(after, width: .wide)).")
            }
            return String(localized: "\(asker) stopped waiting, no answer in time.")
        case .interrupted:
            return String(localized: "Cancelled, you stopped this reply.")
        case .elsewhere:
            return String(localized: "Answered on another device.")
        case .notSent(.stoppedWaiting):
            return String(localized: "\(asker) stopped waiting before your answer got there.")
        case .notSent(.answeredElsewhere):
            return String(localized: "Already answered on another device.")
        case .notSent(.failed(let cause)):
            return Self.sentence(String(localized: "Not sent, \(cause)"))
        case .unanswered:
            return String(localized: "Not answered, \(asker) stopped waiting.")
        }
    }

    // MARK: - Reading answers

    /// An answer as Hermes stored or the app sent it: text, or a list for a multi-select. A text
    /// that is one of the choices is a pick; anything else is the person's own words.
    static func given(_ value: JSONValue, choices: [String]) -> Answer {
        let items: [String] = switch value {
        case .string(let text): [text]
        case .array(let values): values.compactMap(\.stringValue)
        default: []
        }
        let cleaned = items.map(stripRecommended).filter { !$0.isEmpty }
        guard !cleaned.isEmpty else { return .skipped }
        let offered = Set(choices.map(comparable))
        let picks = cleaned.filter { offered.contains(comparable($0)) }
        let words = cleaned.filter { !offered.contains(comparable($0)) }
        return .given(picks: picks, words: words.isEmpty ? nil : words.joined(separator: "\n"))
    }

    /// Hermes's `strip_recommended`: the label the first choice carries is presentation.
    static func stripRecommended(_ text: String) -> String {
        let label = "(Recommended)"
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasSuffix(label.lowercased()) else { return trimmed }
        return String(trimmed.dropLast(label.count)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func strings(_ value: JSONValue?) -> [String]? {
        guard case .array(let values)? = value else { return nil }
        return values.compactMap(\.stringValue)
    }

    private static func waited(from start: Date?, to end: Date?) -> TimeInterval? {
        guard let start, let end, end > start else { return nil }
        return end.timeIntervalSince(start)
    }

    /// "5 min" or "5 minutes", whole minutes once it's a minute or more.
    static func duration(_ seconds: TimeInterval, width: Duration.UnitsFormatStyle.UnitWidth) -> String {
        let rounded = seconds >= 60 ? (seconds / 60).rounded() * 60 : seconds.rounded()
        return Duration.seconds(rounded).formatted(.units(allowed: [.hours, .minutes, .seconds], width: width))
    }

    /// Ends a caption with a full stop unless it already ends a sentence.
    private static func sentence(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = trimmed.last, !".?!…".contains(last) else { return trimmed }
        return trimmed + "."
    }
}

/// Where the person's answers made here go in the transcript (`docs/quick-actions.md` §1): into
/// the reply of the turn the question was asked in, next to the questions Hermes stored.
public enum QuestionPlacement {
    private static func storedID(_ id: String?) -> (prefix: String, row: Int)? {
        guard let id else { return nil }
        let prefix = id.hasPrefix("tm") ? "tm" : "m"
        guard id.hasPrefix(prefix) else { return nil }
        let digits = id.dropFirst(prefix.count)
        guard !digits.isEmpty, digits.utf8.allSatisfy({ (48...57).contains($0) }),
              let row = Int(digits) else { return nil }
        return (prefix, row)
    }

    /// Follows a stored message through compaction, retaining it while its page is absent.
    public static func follow(_ after: String?, uid: String?, held: SessionMessage? = nil,
                              from old: [SessionMessage], to new: [SessionMessage])
        -> (after: String?, uid: String?, held: SessionMessage?, visible: Bool) {
        guard let stored = storedID(after) else { return (after, uid, held, true) }
        let held = held ?? old.last { $0.id == stored.row }
        let uid = uid ?? held?.messageUID
        guard let message = new.last(where: { message in
            if let uid, message.messageUID != nil { return message.messageUID == uid }
            return held.map { message.isSameMessage(as: $0) } ?? false
        }), let row = message.id else { return (after, uid, held, uid == nil && held == nil) }
        return ("\(stored.prefix)\(row)", uid, message, true)
    }

    /// Anchors a local answer to its last stored message, not a transient row.
    public static func anchor(in items: [TranscriptItem]) -> String? {
        items.last {
            switch $0 {
            case .user, .assistant: storedID($0.id) != nil
            default: false
            }
        }?.id
    }

    /// Puts each receipt's question into its turn's reply: the reply nearest `after` (the person's
    /// message or the reply itself), up to the next message from the person. One the reply
    /// already has, by id or as a stored question it stands in for (`SettledQuestion.givesWay`),
    /// is left out, so it shows once. One with no reply to join stays a row of its own after its
    /// anchor. A named anchor not loaded hides its question. Receipts without a question are
    /// left to the caller.
    public static func place(_ receipts: [(after: String?, notice: Notice)], in items: [TranscriptItem]) -> [TranscriptItem] {
        var items = items
        // Each stored question stands for one local one, in order.
        var claimed: [String: Set<Int>] = [:]
        for (after, notice) in receipts {
            guard let question = notice.question, !items.contains(where: { $0.id == notice.id }) else { continue }
            let anchor = after.flatMap { id in items.firstIndex { $0.id == id } }
            if after != nil, anchor == nil { continue }
            let replies = replies(around: anchor, in: items)
            var shown = false
            for index in replies {
                guard case .assistant(let turn) = items[index] else { continue }
                if turn.questions.contains(where: { $0.id == question.id }) {
                    shown = true
                    break
                }
                let open = turn.questions.indices.filter { turn.questions[$0].requestID == nil && !(claimed[turn.id]?.contains($0) ?? false) }
                if let match = open.first(where: { question.givesWay(to: turn.questions[$0]) }) {
                    claimed[turn.id, default: []].insert(match)
                    shown = true
                    break
                }
            }
            if shown { continue }
            if let target = replies.first, case .assistant(var turn) = items[target] {
                turn.questions.append(question)
                items[target] = .assistant(turn)
            } else if let anchor {
                items.insert(.notice(notice), at: anchor + 1)
            } else {
                items.append(.notice(notice))
            }
        }
        return items
    }

    /// The replies of the turn around `anchor`, nearest first: the anchor itself when it is a
    /// reply, then those after it, then those before it, never past a message from the person.
    /// No anchor means the end of the chat.
    static func replies(around anchor: Int?, in items: [TranscriptItem]) -> [Int] {
        guard !items.isEmpty else { return [] }
        let at = min(anchor ?? items.count - 1, items.count - 1)
        func isUser(_ index: Int) -> Bool { if case .user = items[index] { true } else { false } }
        func isReply(_ index: Int) -> Bool { if case .assistant = items[index] { true } else { false } }
        var found: [Int] = isReply(at) ? [at] : []
        var index = at + 1
        while index < items.count, !isUser(index) {
            if isReply(index) { found.append(index) }
            index += 1
        }
        if !isUser(at) {
            index = at - 1
            while index >= 0, !isUser(index) {
                if isReply(index) { found.append(index) }
                index -= 1
            }
        }
        return found
    }
}
