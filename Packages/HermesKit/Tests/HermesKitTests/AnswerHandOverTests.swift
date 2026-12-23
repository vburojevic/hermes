import Foundation
import Testing
@testable import HermesKit

/// The turn ended before Hermes stored its reply, so it stays on screen (`TurnPlacement`) while
/// the chat reads the stored rows again. The person answered its question meanwhile, here or on
/// another device: that answer stays under the question at every read, and gives way only to the
/// stored item for the same question in the same turn (`docs/quick-actions.md` §1, `docs/chat.md` §2).
@Suite("An answer while the turn is held")
struct AnswerHandOverTests {
    private static let start = Date(timeIntervalSince1970: 1_792_100_000)

    private static let questions = [
        "Which Google Workspace services may I use, and how?",
        "Is the Google account enrolled in Advanced Protection?",
    ]

    static let arguments = #"{"questions": [{"question": "\#(questions[0])", "choices": ["Read-only for now", "Not yet"]}, {"question": "\#(questions[1])", "choices": ["No or not sure", "Yes"]}]}"#

    static let result = #"{"responses": [{"question": "\#(questions[0])", "choices_offered": ["Read-only for now", "Not yet"], "status": "answered", "user_response": "Read-only for now"}, {"question": "\#(questions[1])", "choices_offered": ["No or not sure", "Yes"], "status": "answered", "user_response": "No or not sure"}], "outcome": "submitted"}"#

    static let reply = "Set up with: read-only, no Advanced Protection."

    /// The chat as a read finds it: an earlier turn, then the person's message and the clarify
    /// call, then (as Hermes gets to them) the call's result and the reply.
    private static func stored(result withResult: Bool, reply withReply: Bool) -> [SessionMessage] {
        var rows = [
            SessionMessage(id: 8, role: "user", content: .text("Hi"), timestamp: start),
            SessionMessage(id: 9, role: "assistant", content: .text("Hello."), timestamp: start.addingTimeInterval(1)),
            SessionMessage(id: 10, role: "user", content: .text("clarify pair"), timestamp: start.addingTimeInterval(10)),
            SessionMessage(id: 11, role: "assistant", content: .text("Before I connect it, two questions."),
                           toolCalls: [ToolCall(id: "call_9", name: "clarify", arguments: arguments)],
                           timestamp: start.addingTimeInterval(11)),
        ]
        if withResult {
            rows.append(SessionMessage(id: 12, role: "tool", content: .text(result), toolCallID: "call_9", toolName: "clarify",
                                       timestamp: start.addingTimeInterval(20)))
        }
        if withReply {
            rows.append(SessionMessage(id: 13, role: "assistant", content: .text(reply), timestamp: start.addingTimeInterval(21)))
        }
        return rows
    }

    /// The turn as this device saw it, to its end: the question, then the reply.
    static func heldTurn() -> AssistantTurn {
        var live = LiveTurn(id: "live-9", sessionID: "s", startedAt: start.addingTimeInterval(10))
        live.apply(SequencedTurnEvent(seq: 1, event: .commentary("Before I connect it, two questions.", alreadyStreamed: false)), now: start.addingTimeInterval(11))
        live.apply(SequencedTurnEvent(seq: 2, event: .toolStarted(id: "call_9", name: "clarify", preview: nil, at: nil)), now: start.addingTimeInterval(11))
        live.apply(SequencedTurnEvent(seq: 3, event: .toolFinished(id: "call_9", name: "clarify", failed: false, duration: 9, resultPreview: nil, at: nil)), now: start.addingTimeInterval(20))
        live.apply(SequencedTurnEvent(seq: 4, event: .completed(output: reply, usage: nil, runtime: nil)), now: start.addingTimeInterval(21))
        return live.heldTurn
    }

    /// The item made here when the card was answered on another device: the questions, no callID.
    static func receipt() throws -> Notice {
        let request = HermesRequest(id: "srq-9", method: "clarify", kind: .clarify([
            .init(id: "scope", question: questions[0], choices: ["Read-only for now (Recommended)", "Not yet"]),
            .init(id: "protection", question: questions[1], choices: ["No or not sure (Recommended)", "Yes"]),
        ]), receivedAt: start.addingTimeInterval(11))
        var notice = Notice(id: "receipt-9", kind: "receipt:checkmark.circle", text: "Answered on another device")
        let settled = try #require(SettledQuestion.withdrawn(request: request, outcome: .elsewhere))
        notice.question = settled
        return notice
    }

    /// One read of the chat while the turn is held, as the chat rebuilds it: the answer after the
    /// turn's message (the last one from the person), then the held turn in its stored copy's place.
    private static func read(_ messages: [SessionMessage], receipt: Notice) -> [TranscriptItem] {
        let built = TranscriptBuilder.build(messages)
        let ask = built.last { if case .user = $0 { true } else { false } }?.id
        let merged = QuestionPlacement.place([(ask, receipt)], in: built)
        return TurnPlacement.place([.assistant(heldTurn())], userRowID: 10, after: 9, in: merged, messages: messages)
    }

    /// The questions on screen in the turn after "clarify pair", item ids and notices both.
    private static func newestTurnQuestions(_ items: [TranscriptItem]) -> [String] {
        guard let ask = items.lastIndex(where: { if case .user(let user) = $0 { user.text == "clarify pair" } else { false } }) else { return [] }
        return items[(ask + 1)...].flatMap { item -> [String] in
            switch item {
            case .assistant(let turn): turn.questions.map(\.id)
            case .notice(let notice): notice.question.map { [$0.id] } ?? []
            default: []
            }
        }
    }

    /// The first read comes before Hermes stored the call's result: the answer made here stays.
    @Test func aReadWithoutTheResultKeepsTheAnswer() throws {
        let items = Self.read(Self.stored(result: false, reply: false), receipt: try Self.receipt())
        #expect(Self.newestTurnQuestions(items) == ["q:srq-9"])
    }

    /// The next read has the result but not yet the reply: the stored item shows, once.
    @Test func aReadWithTheResultShowsTheStoredItem() throws {
        let items = Self.read(Self.stored(result: true, reply: false), receipt: try Self.receipt())
        #expect(Self.newestTurnQuestions(items) == ["q:c:call_9"])
    }

    /// Read after read, as the stored rows fill in: one answer on screen each time.
    @Test func everyReadShowsOneAnswer() throws {
        let receipt = try Self.receipt()
        for (result, reply) in [(false, false), (true, false), (false, false), (true, false)] {
            let found = Self.newestTurnQuestions(Self.read(Self.stored(result: result, reply: reply), receipt: receipt))
            #expect(found.count == 1, "result \(result): \(found)")
        }
        // Whole: the held turn hands over, and the stored item is the one answer.
        let whole = QuestionPlacement.place([("m10", receipt)], in: TranscriptBuilder.build(Self.stored(result: true, reply: true)))
        #expect(Self.newestTurnQuestions(whole) == ["q:c:call_9"])
    }
}

/// The same questions asked twice, and Hermes saves the second turn only after it ended (the
/// mock's "held save"): the chat's newest stored message from the person is the first turn's, and
/// its stored answer stands for the same questions. The answer made in the second turn stays in
/// the second turn at every read, by that turn's ids (`TurnPlacement.answersAnchor`), and the first
/// turn keeps just its own.
@Suite("An answer while a turn asking the same questions again is held")
struct RepeatedQuestionHandOverTests {
    private typealias Earlier = AnswerHandOverTests

    private static let start = Date(timeIntervalSince1970: 1_792_100_000)

    /// The first turn, whole, then (once Hermes saved it) the second: rows 12 to 15.
    private static func stored(second: Bool) -> [SessionMessage] {
        var rows = [
            SessionMessage(id: 8, role: "user", content: .text("clarify pair"), timestamp: start),
            SessionMessage(id: 9, role: "assistant", content: .text("Before I connect it, two questions."),
                           toolCalls: [ToolCall(id: "call_8", name: "clarify", arguments: Earlier.arguments)], timestamp: start.addingTimeInterval(1)),
            SessionMessage(id: 10, role: "tool", content: .text(Earlier.result), toolCallID: "call_8", toolName: "clarify",
                           timestamp: start.addingTimeInterval(5)),
            SessionMessage(id: 11, role: "assistant", content: .text(Earlier.reply), timestamp: start.addingTimeInterval(6)),
        ]
        if second {
            rows += [
                SessionMessage(id: 12, role: "user", content: .text("clarify pair"), timestamp: start.addingTimeInterval(60)),
                SessionMessage(id: 13, role: "assistant", content: .text("Before I connect it, two questions."),
                               toolCalls: [ToolCall(id: "call_9", name: "clarify", arguments: Earlier.arguments)], timestamp: start.addingTimeInterval(61)),
                SessionMessage(id: 14, role: "tool", content: .text(Earlier.result), toolCallID: "call_9", toolName: "clarify",
                               timestamp: start.addingTimeInterval(70)),
                SessionMessage(id: 15, role: "assistant", content: .text(Earlier.reply), timestamp: start.addingTimeInterval(71)),
            ]
        }
        return rows
    }

    /// The second turn as this device showed it, its message not stored yet.
    private static func shown() -> [TranscriptItem] {
        [.user(UserEntry(id: "local-12", text: "clarify pair")), .assistant(Earlier.heldTurn())]
    }

    /// One read, as the chat rebuilds it: the answer goes after the turn's own message once that
    /// is stored, and waits with the turn on screen (after it) until then. Hermes didn't say
    /// where it stored the turn (no `persisted_turn`), and row 11 was the newest before it.
    private static func read(_ messages: [SessionMessage], receipt: Notice) -> [TranscriptItem] {
        let built = TranscriptBuilder.build(messages)
        guard let anchor = TurnPlacement.answersAnchor(userRowID: nil, after: 11, in: messages) else {
            return TurnPlacement.place(shown(), userRowID: nil, after: 11, in: built, messages: messages) + [.notice(receipt)]
        }
        let merged = QuestionPlacement.place([(anchor, receipt)], in: built)
        return TranscriptBuilder.holdsTurn(messages, after: 11)
            ? merged
            : TurnPlacement.place(shown(), userRowID: nil, after: 11, in: merged, messages: messages)
    }

    /// The questions on screen in each turn, oldest first.
    private static func questionsByTurn(_ items: [TranscriptItem]) -> [[String]] {
        var turns: [[String]] = []
        for item in items {
            switch item {
            case .user: turns.append([])
            case .assistant(let turn): turns[turns.count - 1] += turn.questions.map(\.id)
            case .notice(let notice): if let question = notice.question { turns[turns.count - 1].append(question.id) }
            default: break
            }
        }
        return turns
    }

    /// Before Hermes saved the second turn: its answer is the one made here, after it.
    @Test func aReadBeforeTheSaveKeepsTheAnswerInItsTurn() throws {
        let items = Self.read(Self.stored(second: false), receipt: try Earlier.receipt())
        #expect(Self.questionsByTurn(items) == [["q:c:call_8"], ["q:srq-9"]])
    }

    /// Saved: the second turn's own stored item is its one answer.
    @Test func aReadAfterTheSaveShowsTheTurnsOwnStoredItem() throws {
        let items = Self.read(Self.stored(second: true), receipt: try Earlier.receipt())
        #expect(Self.questionsByTurn(items) == [["q:c:call_8"], ["q:c:call_9"]])
    }
}
