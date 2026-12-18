import Foundation

/// Accumulates streamed ``TurnEvent``s into an ``AssistantTurn`` the UI can render live.
public struct LiveTurn: Sendable, Equatable {
    public var turn: AssistantTurn
    /// Text written since the last tool call; becomes narration or the answer.
    public private(set) var pendingText = ""
    /// Whether `pendingText` has a `MEDIA:` line or the voice marker in it, kept as words arrive
    /// so a snapshot of a reply without either (nearly every one) skips the line by line reading.
    private var pendingMayHoldMedia = false
    public private(set) var runID: String?
    /// The effective session id, which compression can change mid-turn.
    public private(set) var sessionID: String?
    public private(set) var lastSeq: Int?
    public private(set) var approval: ApprovalRequest?
    /// A transient line such as "Compacting context…".
    public private(set) var status: String?
    /// Hermes is compacting the chat: a steer it takes now goes as the next turn.
    public private(set) var isCompacting = false
    public private(set) var usage: TokenUsage?
    public private(set) var runtime: RuntimeInfo?
    /// Events were dropped while disconnected; the transcript must be reloaded.
    public private(set) var needsReload = false
    /// Where Hermes stored the turn's rows, from its end (`message.complete.persisted_turn`).
    public private(set) var persisted: PersistedTurn?
    /// The turn ended without hearing how: the session said it was idle with no end of the turn
    /// before it (a gateway restart, a stream that never came back).
    public private(set) var endedUnheard = false
    /// The steps still running when it ended unheard (`settleUnheard`): the calls and helpers a
    /// Reload may find cut off (`AssistantTurn.settledAfterLoss`).
    public private(set) var cutOff: Set<String> = []

    /// Whether this is `runID`'s turn: its own, or a turn that never learned its run's id (a
    /// session stream's `run.started` that didn't come), whose approvals name the run themselves.
    public func isTurn(ofRun runID: String) -> Bool {
        (self.runID ?? runID) == runID
    }

    public init(id: String, sessionID: String?, startedAt: Date = .now) {
        self.turn = AssistantTurn(id: id, state: .streaming, startedAt: startedAt)
        self.sessionID = sessionID
    }

    /// Carries on a turn the stored chat holds partway (this device joined it running): its steps
    /// and text so far stay, under the same identity, and the live events add to them.
    public init(continuing stored: AssistantTurn, sessionID: String?, startedAt: Date? = nil) {
        var turn = stored
        turn.state = .streaming
        turn.finishedAt = nil
        if let startedAt { turn.startedAt = startedAt }
        pendingText = turn.answer
        pendingMayHoldMedia = Self.mayHoldMedia(turn.answer)
        turn.answer = ""
        self.turn = turn
        self.sessionID = sessionID
    }

    /// A tool call is running (the Bot is working, not thinking).
    public var isUsingTool: Bool {
        turn.steps.contains { step in
            if case .tool(let tool) = step { tool.status == .running } else { false }
        }
    }

    /// Reply prose is currently streaming in, so the turn header holds still (`docs/chat.md` §4a).
    public var isStreamingProse: Bool {
        guard turn.state == .streaming else { return false }
        if pendingMayHoldMedia {
            let media = AgentAudio.split(pendingText)
            return !TranscriptBuilder.cleanAssistantText(media.text).isEmpty
        }
        return !pendingText.allSatisfy(\.isWhitespace)
    }

    /// Pure turn-header motion and title state for this live turn (`docs/chat.md` §4a).
    public func headerState(
        statusWaits: Bool = false,
        waitsForAnswer: Bool = false,
        isStopping: Bool = false,
        runningHelpersCount: Int = 0,
        finishedHelpersCount: Int = 0,
        reduceMotion: Bool = false,
        lowPowerMode: Bool = false,
        now: Date = .now
    ) -> TurnHeaderState {
        TurnHeaderState.resolve(
            turn: snapshot,
            status: status,
            statusWaits: statusWaits,
            waitsForAnswer: waitsForAnswer,
            isStopping: isStopping,
            runningHelpersCount: runningHelpersCount,
            finishedHelpersCount: finishedHelpersCount,
            reduceMotion: reduceMotion,
            lowPowerMode: lowPowerMode,
            now: now
        )
    }

    /// Outcome-first collapsed work summary for this live turn, including its pending approval if any.
    public func outcomeSummary(
        waitingItems: [WaitingItem] = [],
        helpers: [Helper] = [],
        refusals: [OutcomeWorkSummary.Refusal] = [],
        selectedWaitingID: String? = nil,
        inlineFit: OutcomeWorkSummary.InlineFit = .unverified,
        now: Date = .now
    ) -> OutcomeWorkSummary {
        var combinedWaiting = waitingItems
        if let approval, !combinedWaiting.contains(.approval(approval)) {
            combinedWaiting.insert(.approval(approval), at: 0)
        }
        return OutcomeWorkSummary.resolve(
            turn: snapshot,
            waitingItems: combinedWaiting,
            helpers: helpers,
            refusals: refusals,
            selectedWaitingID: selectedWaitingID,
            inlineFit: inlineFit,
            now: now
        )
    }

    public var isFinished: Bool {
        switch turn.state {
        case .streaming, .waitingForApproval: false
        case .complete, .stopped, .failed: true
        }
    }

    /// The turn as it should look right now, with in-flight text shown as the answer.
    public var snapshot: AssistantTurn {
        var current = turn
        if !isFinished {
            if pendingMayHoldMedia {
                let media = AgentAudio.split(pendingText)
                current.answer = TranscriptBuilder.cleanAssistantText(media.text)
                current.audio += media.audio
            } else {
                current.answer = pendingText.trimmedWhitespaceAndNewlines()
            }
        }
        current.relateRewrites()
        return current
    }

    public mutating func apply(_ sequenced: SequencedTurnEvent, now: Date = .now) {
        if let seq = sequenced.seq {
            lastSeq = max(lastSeq ?? seq, seq)
        }
        // The session stream never confirms an approval, and an unanswered one times out
        // as a deny. New assistant text means the model took its next step, so nothing is
        // waiting any more. (Tool events don't count: other tools may run in parallel.)
        if turn.state == .waitingForApproval {
            switch sequenced.event {
            case .textDelta, .finalText, .commentary, .reasoning:
                approval = nil
                turn.state = .streaming
            default:
                break
            }
        }
        switch sequenced.event {
        case .runStarted(let id):
            runID = id

        case .textDelta(let delta):
            appendPending(delta)
            status = nil
            isCompacting = false

        case .commentary(let text, let alreadyStreamed):
            guard !alreadyStreamed else { break }
            flushNarration()
            appendNarration(text)

        case .toolStarted(let callID, let name, let preview, let at):
            flushNarration()
            status = nil
            isCompacting = false
            turn.steps.append(.tool(ToolActivity(
                id: ToolActivity.stableID(callID: callID, fallback: "\(turn.id)-s\(turn.steps.count)", in: turn.steps),
                callID: callID,
                name: name,
                preview: preview,
                status: .running,
                startedAt: at ?? now
            )))

        case .toolFinished(let callID, let name, let failed, let duration, let preview, let at):
            // Pair by call id when the transport has one, else the oldest running call of that tool.
            let byID = callID.flatMap { id in
                turn.steps.firstIndex { step in
                    if case .tool(let tool) = step { return tool.status == .running && tool.callID == id }
                    return false
                }
            }
            guard let index = byID ?? turn.steps.firstIndex(where: { step in
                if case .tool(let tool) = step { return tool.status == .running && tool.name == name }
                return false
            }), case .tool(var tool) = turn.steps[index] else { break }
            tool.status = failed ? .failed : .succeeded
            tool.result = preview ?? tool.result
            if let duration {
                tool.duration = duration
            } else if let start = tool.startedAt {
                tool.duration = max(0, (at ?? now).timeIntervalSince(start))
            }
            turn.steps[index] = .tool(tool)

        case .subagentStarted(let id, let goal):
            flushNarration()
            turn.steps.append(.subagent(SubagentActivity(
                id: id ?? "\(turn.id)-s\(turn.steps.count)",
                goal: goal ?? String(localized: "Subagent"),
                status: .running
            )))

        case .subagentFinished(let id, let summary, let failed):
            let index = turn.steps.firstIndex { step in
                guard case .subagent(let agent) = step, agent.status == .running else { return false }
                return id == nil || agent.id == id
            } ?? turn.steps.firstIndex { step in
                if case .subagent(let agent) = step { return agent.status == .running }
                return false
            }
            if let index, case .subagent(var agent) = turn.steps[index] {
                agent.status = failed ? .failed : .succeeded
                agent.summary = summary
                turn.steps[index] = .subagent(agent)
            }

        case .approvalRequested(let request):
            approval = request
            turn.state = .waitingForApproval

        case .approvalResolved:
            approval = nil
            if turn.state == .waitingForApproval { turn.state = .streaming }

        case .approvalSettled(let promptID, let generation):
            // Only the card for that prompt, asked in that generation, goes.
            guard let shown = approval, shown.requestID == promptID,
                  generation == nil || shown.executionGeneration == nil || shown.executionGeneration == generation else { break }
            approval = nil
            if turn.state == .waitingForApproval { turn.state = .streaming }

        case .finalText(let text):
            setPending(text)

        case .sessionChanged(let id):
            sessionID = id

        case .status(let text):
            status = text
            isCompacting = false

        case .compacting(let compacting):
            isCompacting = compacting

        case .completed(let output, let usage, let runtime):
            if let output, !output.isEmpty {
                setPending(output)
                dropNarrationKeptAsReply(output)
            }
            self.usage = usage
            self.runtime = runtime
            if let usage { turn.usage = usage }
            finish(.complete, now: now)

        case .providerProblem(let problem):
            turn.providerProblem = problem

        case .providerFailure(let failure):
            turn.providerFailure = failure

        case .failed(let message):
            if turn.providerProblem == nil { turn.providerProblem = ProviderProblem.from(message: message) }
            let fallback = pendingText.isEmpty
                ? String(localized: "Hermes couldn't finish this reply.") : String(localized: "The reply was cut short.")
            finish(.failed(message ?? fallback), now: now)

        case .held(let hold):
            // The chat takes it to wait for the chat instead; a turn that gets this far shows Hermes's words.
            finish(.failed(hold.sentence), now: now)

        case .cancelled:
            finish(.stopped, now: now)

        case .interrupted(let message):
            finish(.failed(message ?? String(localized: "The gateway restarted before the reply finished.")), now: now)

        case .replayTruncated:
            needsReload = true

        case .reasoning(let text, let replacing):
            guard !text.isEmpty else { break }
            isCompacting = false
            // A long chain of thought arrives in thousands of pieces: each grows the last step in place.
            if let last = turn.steps.indices.last, turn.steps[last].addReasoning(text, replacing: replacing) { break }
            flushNarration()
            turn.steps.append(.reasoning(id: "\(turn.id)-s\(turn.steps.count)", text: text))

        case .toolDetails(let callID, let name, let diff, let output):
            guard let index = toolIndex(callID: callID, name: name), case .tool(var tool) = turn.steps[index] else { break }
            if let diff { tool.diff = diff }
            if let output { tool.output = output }
            turn.steps[index] = .tool(tool)

        case .toolArguments(let callID, let name, let arguments):
            guard let index = toolIndex(callID: callID, name: name), case .tool(var tool) = turn.steps[index],
                  tool.arguments == nil else { break }
            tool.arguments = arguments
            turn.steps[index] = .tool(tool)

        case .toolRisk(let callID, let name, let risk):
            guard let index = toolIndex(callID: callID, name: name), case .tool(var tool) = turn.steps[index] else { break }
            tool.risk = risk
            turn.steps[index] = .tool(tool)

        case .plan(let items):
            turn.plan = items

        case .warning(let text):
            addWarning(text)

        case .modelSwitch(.fallback(let route)):
            addWarning(route.note)

        case .modelSwitch(.restored):
            break // never a line: it says nothing about whether the primary works (`ModelSwitch`)

        case .models(let label, let done, let total, let text, let aggregator):
            var progress = turn.models ?? ModelsProgress()
            if let label { progress.mark(label, done: done, text: text) }
            if let total { progress.total = max(progress.total, total) }
            if let aggregator { progress.aggregator = aggregator }
            progress.total = max(progress.total, progress.references.count)
            turn.models = progress

        case .persisted(let receipt):
            persisted = receipt

        case .settled, .titleChanged, .questionAsked, .questionSettled:
            break // handled by the transport driver
        }
    }

    /// Several warnings can arrive in one turn; each is its own paragraph.
    private mutating func addWarning(_ text: String) {
        if let current = turn.warning, !current.isEmpty {
            if !current.components(separatedBy: "\n\n").contains(text) { turn.warning = current + "\n\n" + text }
        } else {
            turn.warning = text
        }
    }

    /// The tool call an event is about: by call id, else the newest call of that tool.
    private func toolIndex(callID: String?, name: String) -> Int? {
        if let callID, let index = turn.steps.lastIndex(where: { if case .tool(let tool) = $0 { tool.callID == callID } else { false } }) {
            return index
        }
        return turn.steps.lastIndex { if case .tool(let tool) = $0 { tool.name == name } else { false } }
    }

    /// The session says it's idle and the turn never heard how it ended. It ends here so the chat
    /// can read how it ended; until the stored chat says, it holds as it last was (`heldTurn`,
    /// `TurnRecovery`).
    public mutating func settleUnheard(now: Date = .now) {
        guard !isFinished else { return }
        endedUnheard = true
        cutOff = Set(turn.steps.compactMap { step in
            switch step {
            case .tool(let tool) where tool.status == .running: tool.id
            case .subagent(let agent) where agent.status == .running: agent.id
            default: nil
            }
        })
        finish(.complete, now: now)
    }

    /// The turn as it stays on screen while its stored rows aren't whole: as it ended, or, when it
    /// never heard its end, as it last was (still working, what was running still running) while
    /// the app finds out how it ended (`TurnRecovery`): recovery is quiet, never "Worked for …".
    public var heldTurn: AssistantTurn {
        var held = snapshot
        guard endedUnheard, !held.endedEmpty else { return held }
        held.state = .streaming
        held.finishedAt = nil
        held.steps = held.steps.map { step in
            switch step {
            case .tool(var tool) where cutOff.contains(tool.id):
                tool.status = .running
                return .tool(tool)
            case .subagent(var agent) where cutOff.contains(agent.id):
                agent.status = .running
                return .subagent(agent)
            default:
                return step
            }
        }
        return held
    }

    /// When a running turn this device joins started. Hermes 1.0's session authority reports no
    /// `turn_started_at` and stamps no time on its events, so the clock falls back to the stored
    /// message the turn answers, when the chat ends with it (`docs/chat.md` §4a). A chat that ends
    /// with a reply still in progress keeps that reply's own start (`joining`); otherwise `nil`,
    /// and the clock starts now. The message's time is the gateway's clock, so one ahead of this
    /// device's, or so old the turn more likely answers a message not stored yet, starts the clock
    /// now rather than show a negative or absurd time.
    public static func joinedStart(reported: Date?, items: [TranscriptItem], now: Date = .now) -> Date? {
        if let reported { return reported }
        let asked: Date?
        switch items.last {
        case .user(let entry)?: asked = entry.timestamp
        case .notice(let notice)?: asked = notice.timestamp
        default: asked = nil
        }
        guard let asked, asked <= now, now.timeIntervalSince(asked) <= joinedStartWindow else { return nil }
        return asked
    }

    /// How old a stored message can be and still date the turn this device joins.
    static let joinedStartWindow: TimeInterval = 6 * 60 * 60

    /// A turn this device joins while it runs (back from the background, a dropped stream,
    /// another device's turn). When the stored chat stops partway through a turn, that is this
    /// one (Hermes takes one writer per chat): its stored part carries on live as the same turn,
    /// rather than settling as done with a second turn below it. Its time is the run's own
    /// (`turn_started_at`), so the live count and the final "Worked for" agree.
    /// - Returns: the rows without the stored part taken over, and the live turn.
    public static func joining(_ items: [TranscriptItem], sessionID: String?, startedAt: Date?,
                               id: String = "live-\(UUID().uuidString)") -> (rest: [TranscriptItem], live: LiveTurn) {
        guard let last = items.indices.last, case .assistant(let stored) = items[last], stored.isWorking else {
            return (items, LiveTurn(id: id, sessionID: sessionID, startedAt: startedAt ?? .now))
        }
        return (Array(items.dropLast()), LiveTurn(continuing: stored, sessionID: sessionID, startedAt: startedAt))
    }

    /// The part of this turn Hermes has stored so far (it stores as it goes): the rows after
    /// `after`, the newest stored message from before the turn. `nil` while nothing of it is.
    public static func storedPart(of messages: [SessionMessage], after: Int?) -> AssistantTurn? {
        let rows = messages.filter { message in
            guard let after else { return true }
            return (message.id ?? .max) > after
        }
        guard case .assistant(let stored)? = TranscriptBuilder.build(rows).last else { return nil }
        return stored
    }

    /// A re-attach's replay (`session.events.since`): one with a hole marks the turn for its stored
    /// rows (`needsReload`), as a run's `replay.truncated` does.
    public mutating func note(_ replay: EventReplay) {
        if replay.truncated { needsReload = true }
    }

    /// Hermes stopped sending this socket the session's events (`session.replay_gap`: it fell too
    /// far behind): what it missed comes from the stored rows, as after a replay with a hole.
    public mutating func noteGap() {
        needsReload = true
    }

    /// A turn marked for its stored rows takes the steps it missed from them (`takeStored`): the
    /// rows after `after`, the newest stored message from before the turn. Nothing while none of
    /// it is stored; it stays marked then.
    public mutating func takeStored(from messages: [SessionMessage], after: Int?) {
        guard needsReload, !isFinished, let part = Self.storedPart(of: messages, after: after) else { return }
        takeStored(part)
    }

    /// Takes the steps this turn missed (`needsReload`) from its stored part: the stored steps
    /// in their order, each call and each piece of words already on screen kept as it was seen
    /// (same identity; a call seen running that finished in the hole takes its stored end), words
    /// seen that Hermes didn't store kept before the call they came before, then what streamed
    /// in after the newest call seen (with none in common, from the live turn's first call: the
    /// words before a call are stored with it; with no call at all, the words not stored yet).
    /// A stored call without its result still runs.
    /// Calls pair by their ids, which the socket's events carry and the API server's don't.
    public mutating func takeStored(_ stored: AssistantTurn) {
        let live = turn.steps
        func callID(_ step: AssistantStep) -> String? {
            if case .tool(let tool) = step { tool.callID } else { nil }
        }
        func words(_ step: AssistantStep) -> String? {
            switch step {
            case .narration(_, let text): "narration:" + text
            case .reasoning(_, let text): "reasoning:" + text
            case .tool, .subagent: nil
            }
        }
        var kept: Set<String> = []
        var newestSeen: Int?
        var steps = stored.steps.map { step -> AssistantStep in
            if case .tool(var tool) = step, let id = tool.callID {
                if let index = live.firstIndex(where: { callID($0) == id }), case .tool(var seen) = live[index] {
                    newestSeen = max(newestSeen ?? index, index)
                    kept.insert(seen.id)
                    if seen.status == .running, let result = tool.result {
                        seen.status = tool.status
                        seen.result = seen.result ?? result
                    }
                    // A run's events carry no arguments: the stored call has them (a message's words).
                    seen.arguments = seen.arguments ?? tool.arguments
                    return .tool(seen)
                }
                if tool.result == nil { tool.status = .running }
                return .tool(tool)
            }
            if let stored = words(step), let same = live.first(where: { !kept.contains($0.id) && words($0) == stored }) {
                kept.insert(same.id)
                return same
            }
            return step
        }
        if let newestSeen {
            for index in live.indices where index < newestSeen && words(live[index]) != nil && !kept.contains(live[index].id) {
                let next = live[(index + 1)...].first { step in callID(step).map { id in steps.contains { callID($0) == id } } ?? false }
                let at = next.flatMap { next in steps.firstIndex { $0.id == next.id } } ?? steps.count
                steps.insert(live[index], at: at)
                kept.insert(live[index].id)
            }
        }
        let firstCall: Int? = live.firstIndex { step in
            if case .tool = step { return true }
            return false
        }
        if newestSeen == nil, firstCall == nil {
            steps += live.filter { words($0) != nil && !kept.contains($0.id) }
        } else {
            steps += live[((newestSeen.map { $0 + 1 }) ?? firstCall ?? live.count)...].filter { !kept.contains($0.id) }
        }
        turn.steps = steps
        if !stored.plan.isEmpty { turn.plan = stored.plan }
        needsReload = false
    }

    /// Marks the turn as stopped locally (e.g. the user cancelled before the server confirmed).
    public mutating func markStopped(now: Date = .now) {
        guard !isFinished else { return }
        finish(.stopped, now: now)
    }

    public mutating func markFailed(_ message: String, now: Date = .now) {
        guard !isFinished else { return }
        finish(.failed(message), now: now)
    }

    private mutating func finish(_ state: AssistantTurn.State, now: Date) {
        let media = AgentAudio.split(pendingText)
        turn.answer = TranscriptBuilder.cleanAssistantText(media.text)
        turn.audio += media.audio
        setPending("")
        approval = nil
        status = nil
        for index in turn.steps.indices {
            switch turn.steps[index] {
            case .tool(var tool) where tool.status == .running:
                tool.status = state == .complete ? .succeeded : .failed
                turn.steps[index] = .tool(tool)
            case .subagent(var agent) where agent.status == .running:
                agent.status = state == .complete ? .succeeded : .failed
                turn.steps[index] = .subagent(agent)
            default:
                break
            }
        }
        turn.state = state
        turn.finishedAt = now
    }

    /// Hermes keeps the words written beside only its housekeeping calls as the turn's reply when
    /// the follow-up comes back empty (`fallback_prior_turn_content`), and the run's output names
    /// them. They became narration when the call started; they show once, as the reply
    /// (`docs/chat.md` §1, 8).
    private mutating func dropNarrationKeptAsReply(_ output: String) {
        let reply = TranscriptBuilder.cleanAssistantText(AgentAudio.split(output).text)
        guard let index = turn.steps.lastIndex(where: { if case .narration = $0 { true } else { false } }),
              case .narration(_, let text) = turn.steps[index], text == reply else { return }
        let after = turn.steps[(index + 1)...]
        let calledTools = after.contains { if case .tool = $0 { true } else { false } }
        let onlyHousekeeping = after.allSatisfy { step in
            switch step {
            case .tool(let tool): TranscriptBuilder.lineIsReplyTools.contains(tool.name)
            case .reasoning: true
            case .narration, .subagent: false
            }
        }
        if calledTools, onlyHousekeeping { turn.steps.remove(at: index) }
    }

    /// The markers a snapshot reads lines for (`AgentAudio.split`, `cleanAssistantText`).
    private static let mediaMarkers = ["MEDIA:", "[[audio_as_voice]]"]
    private static let longestMediaMarker = mediaMarkers.map(\.utf8.count).max() ?? 0

    private static func mayHoldMedia(_ text: String) -> Bool {
        mediaMarkers.contains { text.containsBytes($0) }
    }

    private mutating func setPending(_ text: String) {
        pendingText = text
        pendingMayHoldMedia = Self.mayHoldMedia(text)
    }

    /// Adds streamed words, looking for a marker only in them and the bytes before them a marker
    /// could start in, so the search costs the words, not the whole reply.
    private mutating func appendPending(_ delta: String) {
        let from = max(0, pendingText.utf8.count - (Self.longestMediaMarker - 1))
        let held = pendingMayHoldMedia
        pendingText += delta
        pendingMayHoldMedia = held || Self.mediaMarkers.contains { pendingText.containsBytes($0, from: from) }
    }

    private mutating func flushNarration() {
        let text = pendingText.trimmedWhitespaceAndNewlines()
        setPending("")
        appendNarration(text)
    }

    private mutating func appendNarration(_ text: String) {
        let media = AgentAudio.split(text)
        turn.audio += media.audio
        let cleaned = TranscriptBuilder.cleanAssistantText(media.text)
        guard !cleaned.isEmpty else { return }
        turn.steps.append(.narration(id: "\(turn.id)-s\(turn.steps.count)", text: cleaned))
    }
}

/// What `session.events.since` answers a chat attaching again on the socket: the events it
/// missed, newest last, and whether Hermes still held them all. It keeps 512 events or 4 MiB a
/// session (tui_gateway/event_replay.py); older ones are gone, and `truncated` says the replay
/// has a hole, so the turn takes its stored rows (`LiveTurn.takeStored`).
///
/// Hermes Agent 0.23 also answers with the session's replay epoch, and replays nothing when the
/// call's epoch isn't it (`snapshot_required`): its events were released and numbered again. An
/// answer in another epoch than the one asked about is a hole too, whatever else it says.
public struct EventReplay: Sendable, Equatable {
    public var events: [GatewayEvent]
    public var truncated: Bool
    /// The session's replay epoch now; nil from gateways that don't number events in epochs.
    public var epoch: String?
    /// The newest event Hermes had for the session when it answered.
    public var latestSeq: Int?

    /// `sentEpoch` is the epoch the call asked about (`ReplayCursor.sinceParams`).
    public init?(_ result: JSONValue, runtime: String, sentEpoch: String? = nil) {
        guard case .array(let frames)? = result["events"] else { return nil }
        // Only the 0.23 session authority answers `replay_epoch`; the older `epoch` names the
        // gateway process, not the session's numbering.
        let epoch = result["replay_epoch"]?.stringValue
        events = frames.map { frame in
            GatewayEvent(
                type: frame["type"]?.stringValue ?? "", sessionID: runtime,
                seq: frame["seq"]?.truncatedIntValue, payload: frame["payload"] ?? .object([:]),
                replayEpoch: frame["replay_epoch"]?.stringValue ?? epoch,
                executionGeneration: frame["execution_generation"]?.truncatedIntValue
            )
        }
        self.epoch = epoch
        latestSeq = (result["latest_seq"] ?? result["last_sequence"])?.truncatedIntValue
        let otherEpoch = sentEpoch != nil && epoch != nil && sentEpoch != epoch
        truncated = result["truncated"]?.boolValue == true || result["snapshot_required"]?.boolValue == true || otherEpoch
    }
}

private extension AssistantStep {
    /// Adds to a reasoning step's text where it lies: the text is taken out of the step first, so
    /// it grows in place rather than being copied whole for every piece. False for other steps.
    mutating func addReasoning(_ text: String, replacing: Bool) -> Bool {
        guard case .reasoning(let id, var existing) = self else { return false }
        self = .reasoning(id: id, text: "")
        if replacing { existing = text } else { existing += text }
        self = .reasoning(id: id, text: existing)
        return true
    }
}
