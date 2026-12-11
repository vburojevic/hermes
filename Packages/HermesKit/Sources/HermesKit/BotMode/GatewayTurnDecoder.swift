import Foundation

/// Maps backend gateway (`/api/ws`) turn events onto ``TurnEvent``s, so Bot Chats
/// share the transcript engine and UI with gateway API chats.
public enum GatewayTurnDecoder {
    public static func decode(_ event: GatewayEvent) -> [SequencedTurnEvent] {
        let payload = event.payload
        var events: [TurnEvent]
        switch event.type {
        case "message.delta":
            events = payload["text"]?.stringValue.map { [.textDelta($0)] } ?? []
        case "message.interim":
            let text = payload["text"]?.stringValue ?? ""
            events = text.isEmpty ? [] : [.commentary(text, alreadyStreamed: payload["already_streamed"]?.boolValue ?? false)]
        case "reasoning.delta", "reasoning.available":
            events = payload["text"]?.stringValue.map { [.reasoning($0, replacing: event.type == "reasoning.available")] } ?? []
        case "thinking.delta":
            // Mostly spinner rewrites; only explained provider waits are worth a status line.
            events = providerWait(payload["text"]?.stringValue).map { [.status($0)] } ?? []
        case "tool.start" where ToolDescriptor.isPlanTool(payload["name"]?.stringValue ?? ""):
            events = [] // the plan shows as a card (todo.updated)
        case "tool.complete" where ToolDescriptor.isPlanTool(payload["name"]?.stringValue ?? ""):
            events = PlanItem.list(from: payload["todos"]).map { [.plan($0)] } ?? []
        case "moa.reference":
            events = [.models(label: payload["label"]?.stringValue, done: true, total: payload["count"]?.truncatedIntValue, text: payload["text"]?.stringValue, aggregator: nil)]
        case "moa.progress":
            events = [.models(label: payload["label"]?.stringValue, done: false, total: payload["refs_total"]?.truncatedIntValue, text: nil, aggregator: nil)]
        case "moa.aggregating":
            events = [.models(label: nil, done: false, total: nil, text: nil, aggregator: payload["aggregator"]?.stringValue ?? "a model")]
        case "todo.updated":
            events = PlanItem.list(from: payload["todos"]).map { [.plan($0)] } ?? []
        case "tool.output_risk":
            let findings: [String]
            if case .array(let rows)? = payload["findings"] { findings = rows.compactMap(\.stringValue) } else { findings = [] }
            let name = payload["name"]?.stringValue ?? "tool"
            let risk = ToolRisk(risk: payload["risk"]?.stringValue, findings: findings,
                                redacted: payload["redacted"]?.boolValue ?? false, tool: name)
            // Characters ordinary pages carry (a zero-width space) earn no note: the step keeps none.
            events = risk.isQuiet ? [] : [.toolRisk(id: payload["tool_id"]?.stringValue, name: name, risk: risk)]
        case "tool.start":
            let name = payload["name"]?.stringValue ?? "tool"
            // Hermes's own preview of typing into a page carries the text: those steps use ours.
            let preview = WebStep.hidesArguments(name)
                ? ToolDescriptor.argumentPreview(name: name, arguments: payload["args"])
                : nonEmpty(payload["preview"]?.stringValue) ?? nonEmpty(payload["context"]?.stringValue)
                    ?? ToolDescriptor.argumentPreview(name: name, arguments: payload["args"])
            events = name.hasPrefix("_") ? [] : [.toolStarted(id: payload["tool_id"]?.stringValue, name: name, preview: preview, at: nil)]
                + arguments(payload, name: name)
        case "tool.complete":
            let name = payload["name"]?.stringValue ?? "tool"
            let resultText = nonEmpty(payload["result_text"]?.stringValue)
                ?? payload["result"].map { $0.stringValue ?? $0.displayText }
            let preview = nonEmpty(payload["summary"]?.stringValue) ?? resultText.map { String($0.prefix(4000)) }
            var finished: [TurnEvent] = name.hasPrefix("_") ? [] : [.toolFinished(
                id: payload["tool_id"]?.stringValue,
                name: name,
                failed: ToolDescriptor.looksLikeFailure(resultText ?? ""),
                duration: payload["duration_s"]?.doubleValue,
                resultPreview: preview,
                at: nil
            )]
            let diff = nonEmpty(payload["inline_diff"]?.stringValue).flatMap(InlineDiff.unified)
            let output = nonEmpty(payload["result_text"]?.stringValue)
            if !finished.isEmpty, diff != nil || output != nil {
                finished.append(.toolDetails(id: payload["tool_id"]?.stringValue, name: name, diff: diff, output: output))
            }
            if !finished.isEmpty { finished += arguments(payload, name: name) }
            if let todos = PlanItem.list(from: payload["todos"]) {
                finished.append(.plan(todos))
            }
            events = finished
        case "status.update":
            let kind = payload["kind"]?.stringValue ?? ""
            let text = nonEmpty(payload["text"]?.stringValue)
            if let text, let change = ModelSwitch(line: text) {
                // Before the "⚠" warnings: a fallback is a note once per switch, a restore never a line.
                events = [.modelSwitch(change)]
            } else if let text, let warning = warning(kind: kind, text: text) {
                events = [.warning(warning)]
            } else if kind == "process", let text, isProcessNotice(text) {
                // For Hermes, which answers in its next turn: the step and the chip show it.
                events = []
            } else {
                events = ["status", "lifecycle", "compacting", "process"].contains(kind) ? text.map { [.status($0)] } ?? [] : []
                // After the line, which clears it: Hermes holds steers while it compacts, until its
                // `compacted` line (which isn't shown: the turn going on says it).
                if kind == "compacting" { events.append(.compacting(true)) }
                if kind == "compacted" { events.append(.compacting(false)) }
            }
        case "subagent.start":
            events = [.subagentStarted(id: payload["subagent_id"]?.stringValue, goal: payload["goal"]?.stringValue)]
        case "subagent.complete":
            let status = payload["status"]?.stringValue ?? "completed"
            events = [.subagentFinished(
                id: payload["subagent_id"]?.stringValue,
                summary: payload["summary"]?.stringValue,
                failed: !["completed", "complete", "ok", "success"].contains(status)
            )]
        case "message.complete":
            let text = payload["text"]?.stringValue ?? payload["rendered"]?.stringValue ?? ""
            let usage = decodeNested(TokenUsage.self, payload["usage"])
            // Where Hermes stored the turn, before its end: the chat finds its rows by these ids.
            let receipt: [TurnEvent] = PersistedTurn(payload["persisted_turn"]).map { [.persisted($0)] } ?? []
            let before: [TurnEvent] = receipt + (nonEmpty(payload["warning"]?.stringValue).map { [.warning($0)] } ?? [])
            switch payload["status"]?.stringValue {
            case "interrupted":
                events = before + [.finalText(text), .cancelled]
            case "error":
                let failure = ProviderFailure.from(surface: payload["error_surface"])
                let message = Self.failureReason(payload, text: text, failure: failure)
                let why: [TurnEvent] = failure.map { [.providerFailure($0)] } ?? []
                let problem: [TurnEvent] = ProviderProblem.from(surface: payload["error_surface"]).map { [.providerProblem($0)] } ?? []
                events = before + [.finalText(text)] + why + problem + [.failed(message)]
            default:
                events = before + [.finalText(text), .completed(output: text, usage: usage, runtime: nil)]
            }
        case "session.info":
            events = payload["running"]?.boolValue == false ? [.settled] : []
        case "session.title":
            events = nonEmpty(payload["title"]?.stringValue).map { [.titleChanged($0)] } ?? []
        case "request.cancel":
            // `id` is the server request's JSON-RPC id (srq-…), not the approval's request_id.
            events = payload["method"]?.stringValue == "approval" ? [.approvalResolved(requestID: nil)] : []
        case "approval.cancelled":
            events = [.approvalResolved(requestID: nil)]
        case "error":
            let message = nonEmpty(payload["message"]?.stringValue)
            if let hold = message.flatMap(ChatHold.init(refusal:)) {
                // Refused once taken: another Hermes process holds the chat. Not a failure of the turn.
                events = [.held(hold)]
                break
            }
            // `code: provider_not_configured`: no model provider set up, for the setup flow. An agent
            // that couldn't start for a provider's key or sign-in says which in `error_surface`
            // (Hermes 1.0, `session_registry.py`), as a turn's end does.
            let problem: [TurnEvent] = payload["code"]?.stringValue == "provider_not_configured"
                ? [.providerProblem(ProviderProblem(kind: .notConfigured))]
                : ProviderProblem.from(surface: payload["error_surface"]).map { [.providerProblem($0)] } ?? []
            events = problem + [.failed(message)]
        default:
            events = []
        }
        return events.map { SequencedTurnEvent(seq: event.seq, event: $0) }
    }

    /// Why a failed turn failed (`docs/errors.md` §8.2), in Hermes's words first: its `error`, else
    /// the text it put in the reply's place (never retained answer text, `partial`), else what its
    /// `error_surface` says. `failure_reason` is a code, said only in words Hermes has for it, and
    /// "unknown" from anywhere is never the reason. Nil when nothing says why.
    static func failureReason(_ payload: JSONValue, text: String, failure: ProviderFailure?) -> String? {
        if let error = payload["error"]?.stringValue.flatMap(ProviderFailure.meaningful) { return error }
        if payload["partial"]?.boolValue != true, let text = ProviderFailure.meaningful(text) { return text }
        if let failure { return failure.sentence }
        return ProviderFailure.sentence(reason: payload["failure_reason"]?.stringValue)
    }

    /// The call's arguments (`args`), kept on the live step as its stored row has them. Never for
    /// typing into a page or Passwords: those steps say what happened, not what was typed
    /// (`docs/web.md` §4).
    static func arguments(_ payload: JSONValue, name: String) -> [TurnEvent] {
        guard !name.hasPrefix("_"), !WebStep.hidesArguments(name), case .object(let fields)? = payload["args"], !fields.isEmpty
        else { return [] }
        return [.toolArguments(id: payload["tool_id"]?.stringValue, name: name, arguments: .object(fields))]
    }

    /// Desktop's `providerWaitText`: wait notices the core emits after prolonged silence.
    /// A status that's a lasting note about the turn, not progress: Hermes' `warn` kind, and the
    /// "⚠" diagnostics it sends as plain lifecycle text (a safety refusal, a guardrail halt, the
    /// compression model's window). Without the "⚠", which the note draws itself.
    /// A `status.update {kind: "process"}` about a background process ("Background Process
    /// Finished: make release", "[IMPORTANT: Background process proc_… …]"): Hermes's to act on,
    /// never a status line (`docs/background-processes.md` §1).
    public static func isProcessNotice(_ text: String) -> Bool {
        text.range(of: "background process", options: .caseInsensitive) != nil
    }

    static func warning(kind: String, text: String) -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let flagged = text.unicodeScalars.first == "\u{26A0}" // "⚠" or "⚠️"
        // Any kind: the gateway re-tags lifecycle text that mentions compression as `compacting`
        // (tui_gateway/server.py `_status_update`), and the compression warnings all do.
        guard kind == "warn" || (flagged && providerWait(text) == nil) else { return nil }
        guard flagged else { return text }
        let body = String(String.UnicodeScalarView(text.unicodeScalars.drop {
            $0 == "\u{26A0}" || $0 == "\u{FE0F}" || $0.properties.isWhitespace
        }))
        return body.isEmpty ? nil : body
    }

    static func providerWait(_ text: String?) -> String? {
        guard let text = nonEmpty(text) else { return nil }
        let pattern = #"^(?:⏳|⚠|↻|⚙)\s*(?:(?:still\s+)?waiting on|loading|processing prompt|no (?:output|response)|model returned|rate limited|provider (?:overloaded|temporarily unavailable))"#
        return text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil ? text : nil
    }

    /// An `approval` server request as an ``ApprovalRequest`` answerable by its JSON-RPC id.
    public static func approval(from request: GatewayServerRequest) -> ApprovalRequest? {
        guard request.method == "approval", let data = try? JSONEncoder().encode(request.params),
              var approval = try? JSONDecoder().decode(ApprovalRequest.self, from: data)
        else { return nil }
        approval.gatewayRequestID = request.id
        return approval
    }
}
