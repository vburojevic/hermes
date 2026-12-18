import Foundation

/// What the gateway did with a message sent while a turn ran: `prompt.submit` (`streaming`, `queued`,
/// `steered`, `redirected`), `session.steer` and `session.redirect` (`queued`, `redirected`, `rejected`).
///
/// `session.steer` answers `queued` for a steer it accepted but hasn't read yet; `prompt.submit` and
/// `session.redirect` answer `queued` for a message held for the next turn.
public enum FollowUpStatus: String, Sendable, Equatable {
    /// The session was idle: the message started a turn of its own.
    case streaming
    case queued
    case steered
    /// Accepted as a redirect. During a tool call Hermes delivers it like a steer instead.
    case redirected
    /// No turn is running (a steer that came too late).
    case rejected

    public init?(result: JSONValue?) {
        guard let raw = result?["status"]?.stringValue, let status = FollowUpStatus(rawValue: raw) else { return nil }
        self = status
    }
}

/// Hermes' own queue: the message it holds for the next turn (images, files, a steer or redirect
/// while it compacts), as `session.resume` reports it. The session authority lists every unsettled
/// admission in `pending` (`gateway/session_controls.py` `resume`): the running turn and a steer in
/// transfer read `started`, a held message `queued`. Older gateways name the head (`queued: {user}`).
public enum GatewayQueue {
    /// Whether `snapshot` carries explicit gateway queue state (`pending` on session-authority
    /// gateways, `queued` or `queued_prompt` on older gateways). Legacy `session.activate` omits
    /// these keys, so callers must not treat their absence as an empty queue.
    public static func hasQueueInfo(in snapshot: JSONValue) -> Bool {
        snapshot["pending"] != nil || snapshot["queued"] != nil || snapshot["queued_prompt"] != nil
    }

    /// The running turn's user prompt text, decoded unambiguously from either legacy `inflight`
    /// or session-authority `pending` entries (`status == "started"` and `steering != true`).
    /// Returns `nil` (fail-safe) when `running` is explicitly `false`, when no non-empty started
    /// text is reported, when multiple conflicting `started` entries exist, or when `inflight`
    /// and `pending` disagree.
    public static func runningPrompt(in snapshot: JSONValue) -> String? {
        if snapshot["running"]?.boolValue == false { return nil }
        let inflightText = InflightTurn(snapshot: snapshot)?.user
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let nonEmptyInflight = inflightText?.isEmpty == false ? inflightText : nil

        var pendingPrompt: String?
        if case .array(let pending)? = snapshot["pending"] {
            let started = pending.filter {
                $0["status"]?.stringValue == "started"
                    && $0["steering"]?.boolValue != true
                    && $0["display_kind"]?.stringValue != "hidden"
            }
            if !started.isEmpty {
                var agreedText: String?
                var agreedWords: String?
                for entry in started {
                    let text = entry["text"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let words = HeldPromptMatching.words(text)
                    guard !words.isEmpty else {
                        if started.count > 1 { return nil }
                        continue
                    }
                    if let existingWords = agreedWords {
                        if existingWords != words { return nil }
                    } else {
                        agreedText = text
                        agreedWords = words
                    }
                }
                pendingPrompt = agreedText
            }
        }

        if let pendingPrompt, let nonEmptyInflight {
            guard HeldPromptMatching.words(pendingPrompt) == HeldPromptMatching.words(nonEmptyInflight) else {
                return nil
            }
            return pendingPrompt
        }
        return pendingPrompt ?? nonEmptyInflight
    }

    /// Whether `snapshot` uses session-authority `pending` entries (each admission listed
    /// separately in execution order, never joined into a single head envelope).
    public static func usesAuthorityPending(in snapshot: JSONValue) -> Bool {
        if case .array = snapshot["pending"] { return true }
        return false
    }

    /// All non-hidden queued prompts in execution order: every `status == "queued"` entry from
    /// session-authority `pending`, or `[text]` for legacy `queued` / `queued_prompt`.
    public static func queuedPrompts(in snapshot: JSONValue) -> [String] {
        if case .array(let pending)? = snapshot["pending"] {
            // A photo-only admission can have no text and still be held. A `hidden` one is
            // model-facing text (a widget intent, a goal control) that is never the person's message.
            return pending.compactMap { entry in
                guard entry["status"]?.stringValue == "queued",
                      entry["display_kind"]?.stringValue != "hidden"
                else { return nil }
                return entry["text"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            }
        }
        let text = (snapshot["queued"]?["user"] ?? snapshot["queued_prompt"]?["user"])?.stringValue?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let text, !text.isEmpty else { return [] }
        return [text]
    }

    public static func queuedPrompt(in snapshot: JSONValue) -> String? {
        queuedPrompts(in: snapshot).first
    }

    /// `display.busy_input_mode` from `config.get {key: "busy"}`.
    public static func busyMode(in result: JSONValue) -> String? {
        result["value"]?.stringValue
    }
}
