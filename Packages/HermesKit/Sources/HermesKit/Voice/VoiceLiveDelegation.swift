import Foundation

/// What the delegation needs from the call: the turn runner (Hermes' chat) and the live voice.
/// The app's call model conforms; tests use a recording fake. Mirrors `TurnRunner` and the session
/// half of `speech/voice/live_delegation.py`.
public protocol VoiceLiveDelegationHost {
    /// Queues `task` as a Hermes turn. True when it was accepted.
    func submit(_ task: String) -> Bool
    /// Interrupts the running Hermes turn.
    func interrupt()
    /// True while a Hermes turn runs.
    var isBusy: Bool { get }
    /// True when no Hermes turn is queued.
    var isQueueEmpty: Bool { get }
    /// Drops queued turns that haven't started and were submitted with any of `texts`.
    func withdraw(_ texts: [String])

    /// True while the live voice session is connected.
    var isAlive: Bool { get }
    /// True when the voice's last response said something aloud.
    var lastResponseSpoke: Bool { get }
    /// Answers a tool call. `respond` asks the voice for a response after it.
    func sendToolOutput(callID: String, output: JSONValue, respond: Bool)
    /// A note the voice reads but never says aloud.
    func systemNote(_ text: String)
    /// Says `text` aloud word for word. False when the session has ended.
    func speakVerbatim(_ text: String) -> Bool
    /// The delegation started, steered or cancelled a task (for the transcript).
    func delegationEvent(_ event: VoiceLiveDelegation.Event, text: String)
    /// Non-nil when cancelling left a gateway-held ask that Hermes cannot withdraw before it
    /// promotes (the bridge will stop it as soon as it starts).
    var unwithdrawableHeldCancelNote: String? { get }
}

public extension VoiceLiveDelegationHost {
    func delegationEvent(_ event: VoiceLiveDelegation.Event, text: String) {}
    var unwithdrawableHeldCancelNote: String? { nil }
}

/// The hand-off between a live voice and Hermes (`docs/voice.md` §10): the voice calls
/// `ask_hermes`, `steer_hermes` or `cancel_hermes`, Hermes runs the work as chat turns, and the
/// finished answer is said back word for word, cut when long. Progress reaches the voice only as
/// silent notes. A port of `LiveDelegationController` (hermes-agent
/// `speech/voice/live_delegation.py`), with the clock passed in so it can be tested.
public struct VoiceLiveDelegation: Sendable {
    public enum Tool: String, Sendable, CaseIterable {
        case ask = "ask_hermes"
        case steer = "steer_hermes"
        case cancel = "cancel_hermes"

        /// The argument that carries the text; `cancel_hermes` takes none.
        var argument: String? {
            switch self {
            case .ask: "request"
            case .steer: "message"
            case .cancel: nil
            }
        }
    }

    public enum Event: String, Sendable {
        case ask, steer, cancel
    }

    /// A task whose turn is provably gone (runner idle, queue empty) must be this old before it
    /// is dropped, which rules out the window between queueing a turn and running it.
    public static let staleTaskMinimumAge: TimeInterval = 30
    public static let statusNoteInterval: TimeInterval = 12
    /// Spoken answers are cut only past this many words; the cut keeps about `spokenKeepWords`.
    public static let spokenWordCap = 90
    public static let spokenKeepWords = 60
    public static let fullAnswerPointer = "The full answer is in the chat."
    static let busyNote = "The task already running was NOT replaced and this request was NOT started. "
        + "If it changes the running task call steer_hermes; otherwise wait for it to finish."

    struct Consult: Sendable, Equatable {
        var callID: String
        /// Every text the task ran under: the request, then each steer.
        var texts: [String]
        var at: Date
        var cancelled = false
        /// A turn of this task began (`claimTurn`); only then does a cancel interrupt it.
        var started = false
    }

    var task: Consult?
    var lastStatus: Date = .distantPast

    public init() {}

    /// True while a handed-off task runs; the app keeps its own speech off it.
    public var consultActive: Bool { task.map { !$0.cancelled } ?? false }

    public mutating func reset() { task = nil }

    // MARK: Tool calls

    /// Handles a tool call from the voice. `arguments` is the call's argument object, or the JSON
    /// string the vendor sent.
    public mutating func handleToolCall(name: String, callID: String, arguments: JSONValue?,
                                        host: some VoiceLiveDelegationHost, now: Date = .now) {
        guard let tool = Tool(rawValue: name) else {
            host.sendToolOutput(callID: callID, output: .object(["error": .string("Unknown tool: \(name)")]),
                                respond: true)
            return
        }
        let text = tool.argument.map { Self.argument($0, in: arguments) } ?? ""
        switch tool {
        case .ask: ask(callID: callID, request: text, host: host, now: now)
        case .steer: steer(callID: callID, message: text, host: host, now: now)
        case .cancel: cancel(callID: callID, host: host)
        }
    }

    static func argument(_ key: String, in arguments: JSONValue?) -> String {
        var object = arguments
        if case .string(let raw)? = arguments { object = JSONValue.parse(raw) }
        guard case .object(let fields)? = object else { return "" }
        let value: String = switch fields[key] {
        case .string(let text)?: text
        case .number(let number)?: number == number.rounded() && abs(number) < 1e15 ? String(Int(number)) : String(number)
        case .bool(let flag)?: flag ? "True" : ""
        default: ""
        }
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private mutating func ask(callID: String, request: String, host: some VoiceLiveDelegationHost, now: Date) {
        guard !request.isEmpty else {
            return host.sendToolOutput(callID: callID, output: Self.error("No request provided."), respond: true)
        }
        dropStaleTask(host: host, now: now)
        if consultActive {
            return host.sendToolOutput(callID: callID, output: .object([
                "status": .string("busy"), "note": .string(Self.busyNote),
            ]), respond: true)
        }
        // Tracked before the submit: the app may start the turn, and ask `ownsTurn`, at once.
        task = Consult(callID: callID, texts: [request], at: now)
        guard host.submit(request) else {
            task = nil
            return host.sendToolOutput(callID: callID, output: Self.error("Could not start that task."), respond: true)
        }
        // The voice often hands off without a word: give it a turn to restate the task.
        host.sendToolOutput(callID: callID, output: .object(["status": .string("working")]),
                            respond: !host.lastResponseSpoke)
        host.delegationEvent(.ask, text: request)
    }

    private mutating func steer(callID: String, message: String, host: some VoiceLiveDelegationHost, now: Date) {
        guard !message.isEmpty else {
            return host.sendToolOutput(callID: callID, output: Self.error("No change provided."), respond: true)
        }
        guard consultActive, var running = task else {
            return host.sendToolOutput(callID: callID,
                                       output: Self.error("No task is running; call ask_hermes to start one."),
                                       respond: true)
        }
        host.delegationEvent(.steer, text: message)
        running.texts.append(message)
        running.at = now
        task = running
        if running.started && host.isBusy { host.interrupt() }
        guard host.submit(message) else {
            task?.texts.removeLast()
            return host.sendToolOutput(callID: callID, output: Self.error("Could not apply the change."), respond: true)
        }
        host.sendToolOutput(callID: callID, output: .object(["status": .string("steered")]), respond: true)
    }

    /// Withdraws the task's queued turns and interrupts one of them that already runs (never an
    /// unrelated turn ahead of it). The task stays tracked, cancelled, so that interrupted turn is
    /// swallowed instead of reaching the app's own speech.
    private mutating func cancel(callID: String, host: some VoiceLiveDelegationHost) {
        var pendingNote: String?
        if consultActive, let running = task {
            task?.cancelled = true
            host.withdraw(running.texts)
            if running.started {
                host.interrupt()
            } else {
                task = nil
            }
            host.delegationEvent(.cancel, text: "")
            pendingNote = host.unwithdrawableHeldCancelNote
            if pendingNote != nil {
                task = nil
            }
        }
        if let pendingNote {
            host.sendToolOutput(callID: callID, output: .object([
                "status": .string("cancel_pending"),
                "note": .string(pendingNote),
            ]), respond: true)
        } else {
            host.sendToolOutput(callID: callID, output: .object(["status": .string("cancelled")]), respond: true)
        }
    }

    private mutating func dropStaleTask(host: some VoiceLiveDelegationHost, now: Date) {
        guard let running = task, !host.isBusy, host.isQueueEmpty,
              now.timeIntervalSince(running.at) >= Self.staleTaskMinimumAge else { return }
        task = nil
    }

    private static func error(_ message: String) -> JSONValue { .object(["error": .string(message)]) }

    // MARK: Turns

    /// True when `message` is the task's turn (any text it ran under); the app keeps its own
    /// speech off it.
    public func ownsTurn(_ message: String) -> Bool {
        guard let task else { return false }
        return task.texts.contains { Self.owns(task: $0, message: message) }
    }

    /// `ownsTurn` for a turn that starts now: from here on a cancel interrupts it.
    public mutating func claimTurn(_ message: String) -> Bool {
        guard ownsTurn(message) else { return false }
        task?.started = true
        return true
    }

    /// Marks the active task as running once proven by exact queued-to-live promotion identity.
    public mutating func markStarted() {
        guard consultActive else { return }
        task?.started = true
    }

    /// Normalized complete-entry or contiguous normalized line-segment match shared with
    /// `GatewayHeldQueue.Dropped.reconcile` (`HeldPromptMatching`); never partial substring
    /// containment inside a line, so `"ls"` doesn't match `"please list files"`.
    static func owns(task: String, message: String) -> Bool {
        HeldPromptMatching.matches(entry: task, in: message)
    }

    /// A turn finished. True when it was the task's turn and is used up here: the app must not
    /// speak or post it. An interrupted turn of a live task is a steer's predecessor, so its
    /// partial output is never the result and the task stays tracked. `response` is the reply as
    /// it should be said (Markdown already turned into speech), worked out only when it is said.
    public mutating func turnCompleted(message: String, response: @autoclosure () -> String, interrupted: Bool = false,
                                       host: some VoiceLiveDelegationHost) -> Bool {
        guard let finished = task, ownsTurn(message), !interrupted || finished.cancelled else { return false }
        task = nil
        if finished.cancelled { return true }
        guard host.isAlive else { return false }
        let spoken = Self.spokenReply(response()).nonEmpty ?? "That's done."
        guard host.speakVerbatim(spoken) else { return false }
        host.systemNote("Status (do not read out): the task is finished and its result was just said to the user: "
                        + String(spoken.prefix(600)))
        return true
    }

    /// A silent status note while a task runs, at most every 12 seconds, so "how's it going?" gets
    /// a true answer.
    public mutating func narrateTool(_ functionName: String, host: some VoiceLiveDelegationHost, now: Date = .now) {
        guard !functionName.isEmpty, consultActive, host.isAlive,
              now.timeIntervalSince(lastStatus) >= Self.statusNoteInterval else { return }
        lastStatus = now
        host.systemNote("Status (do not read out): still working, nothing is finished yet; now running "
                        + functionName.replacingOccurrences(of: "_", with: " ") + ".")
    }

    /// Drops the running task (the session restarted) and tells the voice it is gone.
    public mutating func failActiveConsult(_ reason: String, host: some VoiceLiveDelegationHost) {
        let dropped = task
        task = nil
        if let dropped, !dropped.cancelled, host.isAlive {
            host.systemNote("Status (do not read out): \(reason)")
        }
    }

    /// Says a blocking prompt aloud (an approval waiting on screen) while a task runs.
    public func notify(_ text: String, host: some VoiceLiveDelegationHost) {
        if consultActive { _ = host.speakVerbatim(text) }
    }

    // MARK: Spoken answers

    /// Hermes' answer as the voice says it: whitespace collapsed, and past 90 words cut to its
    /// opening sentences plus a pointer to the chat, still ending on the question the answer
    /// asks within the 90-word cap (including the pointer) without duplicating a run-on question.
    /// `text` is already speech (no Markdown).
    public static func spokenReply(_ text: String) -> String {
        let spoken = words(text).joined(separator: " ")
        guard words(spoken).count > spokenWordCap else { return spoken }
        let sentences = sentences(spoken)
        let pointerWords = words(fullAnswerPointer).count
        let openingCap = min(spokenKeepWords, max(1, spokenWordCap - pointerWords))
        let hasTrailingQuestion = sentences.last?.hasSuffix("?") == true
        // One long run-on question: keep its opening once plus the pointer instead of repeating it.
        if sentences.count == 1, hasTrailingQuestion, let only = sentences.first {
            let opening = words(only).prefix(openingCap).joined(separator: " ")
            return String(opening.trimmingSuffix(in: ",;:?")) + "…? " + fullAnswerPointer
        }
        let bodySentences = hasTrailingQuestion ? Array(sentences.dropLast()) : sentences
        var kept: [String] = []
        var keptWords = 0
        for sentence in bodySentences {
            let sentenceCount = words(sentence).count
            if keptWords + sentenceCount > openingCap {
                if kept.isEmpty {
                    // One run-on sentence (a long list): keep its opening words.
                    let opening = words(sentence).prefix(openingCap).joined(separator: " ")
                    kept.append(String(opening.trimmingSuffix(in: ",;:")) + "…")
                    keptWords = min(sentenceCount, openingCap)
                }
                break
            }
            kept.append(sentence)
            keptWords += sentenceCount
        }
        var tail = [fullAnswerPointer]
        if hasTrailingQuestion, let last = sentences.last {
            let remaining = spokenWordCap - keptWords - pointerWords
            if remaining > 0 {
                let questionWords = words(last)
                if questionWords.count <= remaining {
                    tail.append(last)
                } else {
                    let trimmed = questionWords.prefix(remaining).joined(separator: " ")
                    tail.append(String(trimmed.trimmingSuffix(in: ",;:?")) + "…?")
                }
            }
        }
        return (kept + tail).joined(separator: " ")
    }

    static func words(_ text: String) -> [Substring] { text.split(whereSeparator: \.isWhitespace) }

    /// Runs of text, each with the end marks (`.`, `!`, `?`, or line breaks) that close it, trimmed;
    /// the Python reply cutter's `[^.!?\n]+(?:[.!?]+|\n+|$)`.
    static func sentences(_ text: String) -> [String] {
        var result: [String] = []
        var current = ""
        var index = text.startIndex
        func flush() {
            let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { result.append(trimmed) }
            current = ""
        }
        while index < text.endIndex {
            let character = text[index]
            let isMark = ".!?".contains(character)
            guard isMark || character == "\n" else {
                current.append(character)
                index = text.index(after: index)
                continue
            }
            // An end mark with no text before it starts no sentence and is skipped.
            let marks: (Character) -> Bool = isMark ? { ".!?".contains($0) } : { $0 == "\n" }
            var end = index
            while end < text.endIndex, marks(text[end]) { end = text.index(after: end) }
            if !current.isEmpty {
                current += text[index..<end]
                flush()
            }
            index = end
        }
        flush()
        return result
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }

    func trimmingSuffix(in characters: String) -> Substring {
        var result = self[...]
        while let last = result.last, characters.contains(last) { result = result.dropLast() }
        return result
    }
}
