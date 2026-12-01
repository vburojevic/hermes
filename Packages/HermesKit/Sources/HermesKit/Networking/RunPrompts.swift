import Foundation
import HermesPush

/// A prompt a `/v1/runs` turn waits on, as the run's status lists it (`pending_controls`) and its
/// `clarify.request` event carries it: an approval or a question, named by its id and the
/// execution generation it was asked in (`gateway/session_pending_controls.py`).
public struct RunPrompt: Decodable, Sendable, Hashable {
    public var kind: String
    public var promptID: String
    public var executionGeneration: Int?
    /// The approval card's content, for an approval.
    public var approval: ApprovalRequest?
    /// A question's words and picks. Hermes asks one question per prompt; the first pick may end
    /// in "(Recommended)", as on the socket.
    public var question: String?
    public var choices: [String] = []
    public var multiSelect = false
    /// How long Hermes waits for the answer, when it says (a local viewer's turn).
    public var timeout: TimeInterval?
    /// When Hermes asked, by the gateway's clock: a run's event carries it (`timestamp`); its
    /// status doesn't.
    public var askedAt: Date?

    enum CodingKeys: String, CodingKey {
        case kind, question, choices
        case promptID = "prompt_id"
        case executionGeneration = "execution_generation"
        case multiSelect = "multi_select"
        case timeout = "timeout_s"
        case askedAt = "timestamp"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = (try? c.decodeIfPresent(String.self, forKey: .kind)) ?? ""
        promptID = (try? c.decodeIfPresent(String.self, forKey: .promptID)) ?? ""
        executionGeneration = try? c.decodeIfPresent(Int.self, forKey: .executionGeneration)
        approval = kind == RunPromptAnswer.Kind.approval.rawValue ? try? ApprovalRequest(from: decoder) : nil
        guard kind == RunPromptAnswer.Kind.clarify.rawValue else { return }
        // Nothing invisible or reordering hides in the question. The picks go back as they came:
        // the answer is the pick's own text.
        question = VisibleText.of((try? c.decodeIfPresent(String.self, forKey: .question)).map(Self.withoutSkipHint))
        choices = (try? c.decodeIfPresent([String].self, forKey: .choices)) ?? []
        multiSelect = (try? c.decodeIfPresent(Bool.self, forKey: .multiSelect)) == true && !choices.isEmpty
        timeout = (try? c.decodeIfPresent(Double.self, forKey: .timeout)).flatMap { $0 > 0 ? $0 : nil }
        askedAt = HermesDate.fromEpoch(try? c.decodeIfPresent(Double.self, forKey: .askedAt))
    }

    /// The question's card, as a socket chat shows a `clarify` of one question: its id is the
    /// prompt's, and so is the question's, which its answer names (`RunPromptAnswer.clarify`).
    /// Its deadline counts from when Hermes asked, so an event that arrived late (a stream attached
    /// after the asking) doesn't move it past Hermes's own; a question only a status read lists was
    /// asked by `listedAt`, when that read began. A clock ahead of this device's counts from now.
    public func questionRequest(receivedAt: Date = .now, listedAt: Date? = nil) -> HermesRequest? {
        guard kind == RunPromptAnswer.Kind.clarify.rawValue, !promptID.isEmpty, let question, !question.isEmpty else { return nil }
        let asked = min(askedAt ?? listedAt ?? receivedAt, receivedAt)
        return HermesRequest(
            id: promptID,
            method: "clarify",
            kind: .clarify([HermesRequest.Question(id: promptID, question: question, choices: choices, multiSelect: multiSelect)]),
            receivedAt: receivedAt,
            deadline: timeout.map { asked.addingTimeInterval($0) }
        )
    }

    /// Hermes adds a line for chat apps, where a typed "skip" answers the card
    /// (`gateway/run_turn_runner.py` `_clarify_callback_sync`, `gateway.clarify.skip_hint`). The
    /// card has its own Skip, and a typed "skip" over the API server would be taken as the answer.
    /// Every language Hermes ships says it as one last line with the word `skip` in its own quotes
    /// ("skip", „skip“, « skip », 「skip」…), so that line goes, whatever the language.
    static func withoutSkipHint(_ question: String) -> String {
        guard let newline = question.lastIndex(of: "\n") else { return question }
        let line = question[question.index(after: newline)...]
        guard line.contains(/[\u{22}\u{201E}\u{201C}\u{AB}\u{300C}]\s?skip\s?[\u{22}\u{201C}\u{201D}\u{BB}\u{300D}]/) else { return question }
        return String(question[..<newline])
    }
}

/// The person's answer to a prompt a `/v1/runs` turn waits on: `POST /v1/runs/{id}/approval` or
/// `/clarify` (`docs/quick-actions.md` §3). Hermes takes exactly `{request_id,
/// execution_generation, choice}` (`answer` for a question) and refuses any other body with 400
/// `invalid_params`; a generation that moved is `stale_generation`, and a prompt it no longer
/// waits on is `approval_not_pending`, both 409.
public struct RunPromptAnswer: Sendable, Hashable {
    public enum Kind: String, Sendable, Hashable {
        case approval, clarify
    }

    public var kind: Kind
    public var requestID: String?
    /// The choice, or the question's answer.
    public var value: String
    /// The generation the prompt was asked in, when its event said.
    public var generation: Int?

    public init(kind: Kind, requestID: String?, value: String, generation: Int?) {
        self.kind = kind
        self.requestID = requestID
        self.value = value
        self.generation = generation
    }

    public static func approval(_ approval: ApprovalRequest, choice: ApprovalChoice) -> RunPromptAnswer {
        RunPromptAnswer(kind: .approval, requestID: approval.requestID, value: choice.rawValue, generation: approval.executionGeneration)
    }

    public static func clarify(requestID: String, answer: String, generation: Int?) -> RunPromptAnswer {
        RunPromptAnswer(kind: .clarify, requestID: requestID, value: answer, generation: generation)
    }

    /// The answer to a run's question from its card's result, `{answers: {qid: …}}` as a socket
    /// chat's card sends it. Hermes takes one string (`resolve_gateway_clarify`): the words or
    /// pick; for several picks, the labels as a JSON array, which its clarify tool reads as a
    /// list; and for a skip, nothing, which it records as skipped.
    public static func clarify(_ request: HermesRequest, result: JSONValue, generation: Int?) -> RunPromptAnswer {
        let value: String = switch result["answers"]?[request.id] {
        case .string(let text)?: text
        case .array(let picks)?:
            (try? JSONEncoder().encode(picks.compactMap(\.stringValue))).map { String(decoding: $0, as: UTF8.self) } ?? ""
        default: ""
        }
        return .clarify(requestID: request.id, answer: value, generation: generation)
    }

    /// The body to send with `generation`. Without one, from a gateway whose runs carry none, it's
    /// the `{choice, request_id}` those gateways take.
    public func body(generation: Int?) -> [String: JSONValue] {
        var body: [String: JSONValue] = [kind == .approval ? "choice" : "answer": .string(value)]
        if let requestID {
            body["request_id"] = .string(requestID)
            if let generation { body["execution_generation"] = .number(Double(generation)) }
        }
        return body
    }

    /// Whether the run still waits on this prompt.
    public func isPending(in status: RunStatus) -> Bool {
        !status.isTerminal && status.pendingControls.contains { $0.promptID == requestID && $0.kind == kind.rawValue }
    }

    /// What to do after Hermes refused this answer. `status` is the run's, read after a
    /// `stale_generation` (nil when it couldn't be read); `retried` says the fresh generation was
    /// already tried once.
    public func next(after error: HermesError, status: RunStatus?, retried: Bool) -> RunPromptStep {
        guard case .server(409, let code, _) = error else { return .fail }
        guard code == "stale_generation" else {
            // `approval_not_pending`, or `approval_not_active` from older gateways: answered on
            // another device, timed out, or the turn is over.
            return .settled(.notPending)
        }
        guard let status else { return .fail }
        guard isPending(in: status) else { return .settled(.notPending) }
        guard !retried, let fresh = status.executionGeneration else { return .fail }
        return .retry(generation: fresh)
    }

    /// The refusal in words for the banner: Hermes's message for these is the bare reason.
    public static func describing(_ error: HermesError) -> HermesError {
        guard case .server(let status, let code?, _) = error else { return error }
        switch code {
        case "stale_generation":
            return .server(status: status, code: code, message: "This turn restarted on the gateway before your answer got there. Try again.")
        case "invalid_params":
            return .server(status: status, code: code, message: "Hermes couldn't take that answer. Try again.")
        default:
            return error
        }
    }
}

/// How an answer to a run's prompt went.
public enum RunPromptOutcome: Sendable, Hashable {
    case answered
    /// Hermes stopped waiting for it before the answer got there: answered on another device,
    /// timed out, or the turn ended.
    case notPending
}

/// The step after Hermes refused an answer (`RunPromptAnswer.next`).
public enum RunPromptStep: Sendable, Hashable {
    /// The prompt is still waiting under a newer generation: send it again with that one.
    case retry(generation: Int)
    case settled(RunPromptOutcome)
    /// Say what went wrong; the card comes back.
    case fail
}

/// How a `/v1/runs` turn's approval cards end (`docs/quick-actions.md` §3). Hermes says
/// `approval.settled` on the run's events when it stops waiting on one, however that came about:
/// answered here or on another device, timed out, or its generation ended. It doesn't say which,
/// so the card's own story decides, as for a question's `clarify.settled` (`RunQuestions`).
public struct RunApprovals: Sendable {
    private struct Shown: Sendable {
        var generation: Int?
        var deadline: Date?
    }

    /// Cards up here, by prompt id.
    private var shown: [String: Shown] = [:]
    /// Answered here, and possibly not with Hermes yet: a settle says nothing.
    private var answered: [String: Shown] = [:]
    /// Prompts Hermes stopped waiting on: an answer to one isn't sent.
    private var settled: Set<String> = []

    public init() {}

    /// The approval's card is up. Its deadline, when Hermes gave one, counts from when Hermes
    /// asked: an event that arrived late (a stream attached after the asking) doesn't move it past
    /// Hermes's own, and one after a status read raised the card brings it forward. A clock ahead
    /// of this device's counts from now.
    public mutating func show(_ approval: ApprovalRequest, now: Date = .now) {
        guard let id = approval.requestID, !settled.contains(id) else { return }
        let asked = min(approval.askedAt ?? now, now)
        let deadline = approval.timeout.map { asked.addingTimeInterval($0) }
        guard shown[id] == nil, answered[id] == nil else {
            guard let deadline else { return }
            if let up = shown[id]?.deadline, deadline < up { shown[id]?.deadline = deadline }
            if let sent = answered[id]?.deadline, deadline < sent { answered[id]?.deadline = deadline }
            return
        }
        shown[id] = Shown(generation: approval.executionGeneration, deadline: deadline)
    }

    /// Hermes stopped waiting on `id` (`approval.settled`): how its card ends, or nil when none is
    /// up here (answered here, never shown, or asked in another generation).
    public mutating func settle(_ id: String, generation: Int?, now: Date = .now) -> RequestSync.Ending? {
        if let card = shown[id] ?? answered[id], let generation, let asked = card.generation, asked != generation { return nil }
        settled.insert(id)
        answered[id] = nil
        guard let card = shown.removeValue(forKey: id) else { return nil }
        return RequestSync.ended(shown: [RequestSync.Card(id: id, deadline: card.deadline)], open: [], now: now).first?.ending
    }

    /// Whether Hermes already stopped waiting on `id`: an answer tapped now goes nowhere.
    public func isSettled(_ id: String) -> Bool {
        settled.contains(id)
    }

    /// The person answered `id` here: false when Hermes already stopped waiting on it, and the
    /// answer isn't sent.
    @discardableResult
    public mutating func answer(_ id: String) -> Bool {
        guard !settled.contains(id) else { return false }
        answered[id] = shown.removeValue(forKey: id) ?? answered[id] ?? Shown()
        return true
    }

    /// The answer didn't go: the card comes back. False when Hermes stopped waiting meanwhile.
    public mutating func unanswer(_ id: String) -> Bool {
        guard !settled.contains(id), let card = answered.removeValue(forKey: id) else { return false }
        shown[id] = card
        return true
    }

    /// The turn is over: its approvals go with it.
    public mutating func endAll() {
        shown = [:]
        answered = [:]
        settled = []
    }
}

/// What a Bot Chat's socket says about a prompt on a gateway with the session authority (Hermes
/// Agent 0.23): `approval.request` or `clarify.request` publishes one, and `approval.settled` or
/// `clarify.settled` says Hermes stopped waiting on it (`gateway/session_pending_controls.py`).
/// Older gateways ask the same over a server request (`GatewayTurnDecoder.approval(from:)`,
/// `HermesRequest.parse`) and never send these (`docs/chat.md` §2).
public enum SessionPromptEvent: Sendable, Hashable {
    case asked(RunPrompt)
    case settled(promptID: String, generation: Int?)

    /// Nil for any other event, and for a prompt without the id and generation its answer names.
    public init?(_ event: GatewayEvent) {
        switch event.type {
        case "approval.request", "clarify.request":
            guard let data = try? JSONEncoder().encode(event.payload),
                  let prompt = try? JSONDecoder().decode(RunPrompt.self, from: data),
                  "\(prompt.kind).request" == event.type, !prompt.promptID.isEmpty,
                  prompt.executionGeneration != nil else { return nil }
            self = .asked(prompt)
        case "approval.settled", "clarify.settled":
            guard let id = event.payload["prompt_id"]?.stringValue, !id.isEmpty else { return nil }
            self = .settled(promptID: id, generation: event.payload["execution_generation"]?.truncatedIntValue)
        default:
            return nil
        }
    }
}

/// A prompt's card, as the chat shows a server request's: an approval card or a question card,
/// both under the prompt's id.
public enum SessionPromptCard: Sendable, Hashable {
    case approval(ApprovalRequest)
    case question(HermesRequest)
}

/// The call that answers a session prompt: `approval.respond` or `clarify.respond` with exactly
/// `{session_id, execution_generation, prompt_id, choice}` (`answer` for a question). Hermes
/// refuses any other key set with 4001 `invalid_params` (`gateway/session_controls.py`).
public struct SessionPromptCall: Sendable, Hashable {
    public var method: String
    public var params: [String: JSONValue]
    /// The prompt it answers, to raise its card again when the answer didn't go.
    public var prompt: RunPrompt

    public var promptID: String { prompt.promptID }
}

/// How an answer to a session prompt went.
public enum SessionPromptOutcome: Sendable, Hashable {
    case resolved
    /// Hermes no longer waits on it (`already_resolved`): answered on another device or timed out.
    /// The card goes quietly.
    case answeredElsewhere
    /// The turn that asked is over or has moved on (`stale_generation`), so Hermes stopped waiting
    /// before the answer got there. The card goes quietly.
    case stoppedWaiting
    /// Hermes refused the answer for another reason, in words for the banner. The prompt still
    /// waits, so its card comes back.
    case refused(String)
    /// There was no socket to send it on, or no reply came: the card comes back.
    case notSent
}

/// The prompts a Bot Chat's turn waits on, on a gateway with the session authority, by prompt id.
/// They are answered in the shape they arrived in: a prompt this book holds goes back as
/// `approval.respond` or `clarify.respond`, never as a JSON-RPC response, and `session.events.since`
/// never lists it in `open_requests` (`docs/chat.md` §2).
public struct SessionPrompts: Sendable {
    private var prompts: [String: RunPrompt] = [:]
    /// Prompts answered here or settled: a replayed `approval.request` (an attach that reads the
    /// events again) never raises their card a second time.
    private var closed: Set<String> = []
    /// When each card went up, by this device's clock: a prompt settled once its wait ran out
    /// timed out rather than being answered elsewhere.
    private var raisedAt: [String: Date] = [:]

    /// Why Hermes stopped waiting on a prompt whose card is still up here.
    public enum Ending: Sendable, Hashable {
        case answeredElsewhere, timedOut
    }

    public init() {}

    /// Whether `id` is a session prompt waiting here.
    public func owns(_ id: String) -> Bool {
        prompts[id] != nil
    }

    /// Hermes asked: the card to raise, or nil for one already up or one no card shows.
    public mutating func ask(_ prompt: RunPrompt, receivedAt: Date = .now) -> SessionPromptCard? {
        guard prompts[prompt.promptID] == nil, !closed.contains(prompt.promptID),
              let card = Self.card(for: prompt, receivedAt: receivedAt) else { return nil }
        prompts[prompt.promptID] = prompt
        raisedAt[prompt.promptID] = receivedAt
        return card
    }

    /// Hermes stopped waiting on `id`: how, when its card is still up here (not answered here).
    /// Hermes says only that it settled; a wait that ran its whole timeout (less a second for the
    /// trip) timed out.
    @discardableResult
    public mutating func settle(_ id: String, at now: Date = .now) -> Ending? {
        closed.insert(id)
        let raised = raisedAt.removeValue(forKey: id) ?? now
        guard let prompt = prompts.removeValue(forKey: id) else { return nil }
        guard let timeout = prompt.timeout ?? prompt.approval?.timeout else { return .answeredElsewhere }
        return now.timeIntervalSince(raised) >= timeout - 1 ? .timedOut : .answeredElsewhere
    }

    /// `session.resume` listed the prompts still waiting (`prompts`): the cards to raise for ones
    /// not up yet, and the ids of cards up here that Hermes no longer lists.
    public mutating func list(_ listed: JSONValue?, receivedAt: Date = .now) -> (cards: [SessionPromptCard], ended: [String]) {
        guard case .array(let rows)? = listed else { return ([], []) }
        let open = rows.compactMap { row -> RunPrompt? in
            guard let prompt = (try? JSONEncoder().encode(row)).flatMap({ try? JSONDecoder().decode(RunPrompt.self, from: $0) }),
                  !prompt.promptID.isEmpty, prompt.executionGeneration != nil else { return nil }
            return prompt
        }
        let ids = Set(open.map(\.promptID))
        let ended = prompts.keys.filter { !ids.contains($0) }.sorted()
        for id in ended { settle(id) }
        return (open.compactMap { ask($0, receivedAt: receivedAt) }, ended)
    }

    /// The call answering `id` with a card's result (`{choice}` from an approval card, `{answers:
    /// {id: …}}` from a question card), taking the prompt out of the book; nil when `id` isn't a
    /// session prompt, which then goes back as a server request's response.
    public mutating func answer(_ id: String, result: JSONValue, sessionID: String) -> SessionPromptCall? {
        guard let prompt = prompts[id], let generation = prompt.executionGeneration else { return nil }
        let value: String
        if prompt.kind == RunPromptAnswer.Kind.approval.rawValue {
            guard let choice = result["choice"]?.stringValue else { return nil }
            value = choice
        } else {
            guard let card = Self.card(for: prompt), case .question(let request) = card else { return nil }
            value = RunPromptAnswer.clarify(request, result: result, generation: generation).value
        }
        settle(id)
        return SessionPromptCall(method: "\(prompt.kind).respond", params: [
            "session_id": .string(sessionID),
            "execution_generation": .number(Double(generation)),
            "prompt_id": .string(id),
            prompt.kind == RunPromptAnswer.Kind.approval.rawValue ? "choice" : "answer": .string(value),
        ], prompt: prompt)
    }

    /// The answer didn't go: the prompt waits here again, with its card.
    public mutating func restore(_ call: SessionPromptCall) -> SessionPromptCard? {
        closed.remove(call.promptID)
        return ask(call.prompt)
    }

    /// The answer has gone and Hermes said how it went: the card to raise again when the prompt
    /// still waits for an answer (refused, or never sent), nil when the card stays down.
    public mutating func finish(_ call: SessionPromptCall, outcome: SessionPromptOutcome) -> SessionPromptCard? {
        switch outcome {
        case .resolved, .answeredElsewhere, .stoppedWaiting: nil
        case .refused, .notSent: restore(call)
        }
    }

    /// How Hermes took the answer: `{status: "resolved"}`, or `already_resolved` for a prompt it
    /// no longer waits on (`PendingControls.respond`).
    public static func outcome(result: JSONValue) -> SessionPromptOutcome {
        result["status"]?.stringValue == "already_resolved" ? .answeredElsewhere : .resolved
    }

    /// How Hermes refused the answer: 4001 with the reason in `data.reason`. A generation that
    /// moved (`stale_generation`) means the turn that asked is over or moved on, so the card just
    /// goes; Hermes checks the generation before the prompt, so this also covers a prompt that
    /// settled when its turn ended.
    public static func outcome(error: any Error) -> SessionPromptOutcome {
        guard let refusal = error as? GatewayRPCError else { return .notSent }
        switch refusal.refusalReason ?? refusal.message {
        case "stale_generation": return .stoppedWaiting
        case "already_resolved": return .answeredElsewhere
        case "invalid_params": return .refused("Hermes couldn't take that answer. Try again.")
        case "permission_denied": return .refused("Hermes didn't take that answer from this device. Open the chat again and answer it there.")
        default: return .refused(refusal.errorDescription ?? refusal.message)
        }
    }

    private static func card(for prompt: RunPrompt, receivedAt: Date = .now) -> SessionPromptCard? {
        if prompt.kind == RunPromptAnswer.Kind.approval.rawValue, var approval = prompt.approval {
            approval.requestID = prompt.promptID
            approval.gatewayRequestID = prompt.promptID
            approval.executionGeneration = prompt.executionGeneration
            return .approval(approval)
        }
        return prompt.questionRequest(receivedAt: receivedAt).map(SessionPromptCard.question)
    }
}
