import Foundation

/// Safety gate for spoken approvals and spoken clarification answers during a live voice call
/// (`docs/voice.md` §4.1a, `AGENTS.md` security rules).
///
/// Enforces:
/// 1. Spoken approval prompts and spoken `allow` are eligible ONLY when the exact approval card is
///    presented in the foreground, NOT flagged (`smart_denied`), has a non-empty `VisibleText`
///    command, and fits completely without scrolling/overflow or truncation.
/// 2. Eligibility resets immediately whenever the card disappears, overflows, goes off-screen or is
///    replaced by another request.
/// 3. Spoken decisions come strictly from fresh user speech (never from model tool arguments),
///    capture the eligible request id at speech onset, revalidate that the exact same request is
///    still foreground-eligible at completion (with at least `minimumReadingDelay` elapsed for
///    `allow`), and consume each utterance at most once.
/// 4. Late callbacks after hang-up (`isCallActive == false`) are always rejected.
public struct LiveApprovalGate: Sendable, Equatable {
    /// Source of a candidate decision. Only `.userSpeech` may ever authorize an approval.
    public enum Source: Sendable, Equatable {
        case userSpeech
        case modelToolArgument
        case replay
    }

    public enum Decision: Sendable, Equatable {
        case allow
        case deny
    }

    /// Foreground visual state reported by the rendered approval card (`TalkScreen` / composer
    /// dock + `CodeBox`).
    public struct Presentation: Sendable, Equatable {
        /// Non-empty wire transport request id (`ApprovalRequest.transportRequestID`).
        public var requestID: String
        /// Unique per-card presentation token so even a replacement card with an identical command
        /// or repeated request id resets the reading delay and invalidates prior speech capture.
        public var presentationToken: UUID
        public var isFlagged: Bool
        /// The `VisibleText`-decoded command text shown in `CodeBox`.
        public var visibleCommand: String
        /// True when `CodeBox` had to scroll/truncate the command.
        public var commandOverflows: Bool
        /// True only when the call UI showing this card is foregrounded and visible (not
        /// connecting, not backgrounded, not minimized in another chat).
        public var isForegroundVisible: Bool
        /// True when a covering sheet, dialog, or floating `TalkPanel` obscures the command box.
        public var isCovered: Bool
        /// True when an ancestor scroll view or container clips any part of the command box out of
        /// its visible bounds.
        public var isClippedByAncestor: Bool

        public init(requestID: String,
                    presentationToken: UUID = LiveApprovalGate.defaultPresentationToken,
                    isFlagged: Bool, visibleCommand: String,
                    commandOverflows: Bool, isForegroundVisible: Bool,
                    isCovered: Bool = false, isClippedByAncestor: Bool = false) {
            self.requestID = requestID
            self.presentationToken = presentationToken
            self.isFlagged = isFlagged
            self.visibleCommand = visibleCommand
            self.commandOverflows = commandOverflows
            self.isForegroundVisible = isForegroundVisible
            self.isCovered = isCovered
            self.isClippedByAncestor = isClippedByAncestor
        }

        /// True when the full command is genuinely visible on screen, unobstructed, unclipped,
        /// backed by a non-empty transport request ID, and not flagged.
        public var isFullyVisibleAndAllowed: Bool {
            !requestID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && isForegroundVisible
                && !isCovered
                && !isClippedByAncestor
                && !isFlagged
                && !commandOverflows
                && !visibleCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && visibleCommand.count <= LiveApprovalGate.maxSpokenCommandCharacters
        }
    }

    /// Stable sentinel token for tests that do not construct a per-card presentation UUID.
    public static let defaultPresentationToken = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!

    /// Minimum reading time after full foreground presentation before a spoken `allow` is accepted.
    public static let minimumReadingDelay: TimeInterval = 2.0
    /// Above this character count, `RealtimeTalk` chunks or TTS cannot safely read the command
    /// verbatim without truncation, so keep it tap-only on the card.
    public static let maxSpokenCommandCharacters = 1_200

    public private(set) var isCallActive = false
    public private(set) var presentation: Presentation?
    public private(set) var eligibleSince: Date?
    /// True when the most recent `consumeApprovalDecision(.allow, ...)` was rejected specifically
    /// because the reading delay had not elapsed at onset or settlement.
    public private(set) var lastAllowRejectedForReadingDelay = false

    private struct SpeechOnset: Sendable, Equatable {
        var utteranceID: UInt64
        var capturedApprovalID: String?
        var capturedPresentationToken: UUID?
        var capturedClarifyID: String?
        /// True only when `minimumReadingDelay` had already elapsed at speech onset (`now`).
        var allowEligibleAtOnset: Bool
    }

    private var activeSpeech: SpeechOnset?
    private var lastConsumedApprovalUtteranceID: UInt64 = 0
    private var lastConsumedClarifyUtteranceID: UInt64 = 0
    private var currentClarifyID: String?

    public init() {}

    /// Marks the call active (connected and live) or inactive (connecting/ended).
    /// Leaving active state clears foreground eligibility and in-flight speech capture.
    public mutating func setCallActive(_ active: Bool) {
        isCallActive = active
        if !active {
            presentation = nil
            eligibleSince = nil
            activeSpeech = nil
            currentClarifyID = nil
            lastAllowRejectedForReadingDelay = false
        }
    }

    /// Updates the currently rendered approval card's foreground presentation.
    /// Starts the reading timer ONLY when the full command is foreground-visible and unflagged;
    /// resets immediately on disappearance, coverage, overflow, backgrounding, or request
    /// replacement and invalidates any in-flight speech onset so a fresh presentation and fresh
    /// speech onset are required.
    public mutating func updatePresentation(_ next: Presentation?, now: Date = .now) {
        lastAllowRejectedForReadingDelay = false
        guard isCallActive, let next else {
            presentation = nil
            eligibleSince = nil
            activeSpeech?.capturedApprovalID = nil
            activeSpeech?.capturedPresentationToken = nil
            activeSpeech?.allowEligibleAtOnset = false
            return
        }
        let previous = presentation
        presentation = next
        guard next.isFullyVisibleAndAllowed else {
            eligibleSince = nil
            activeSpeech?.capturedApprovalID = nil
            activeSpeech?.capturedPresentationToken = nil
            activeSpeech?.allowEligibleAtOnset = false
            return
        }
        if previous?.requestID == next.requestID,
           previous?.presentationToken == next.presentationToken,
           previous?.isFullyVisibleAndAllowed == true,
           eligibleSince != nil {
            // Same fully visible card for the same request stayed continuously eligible; keep clock.
            return
        }
        eligibleSince = now
        activeSpeech?.capturedApprovalID = nil
        activeSpeech?.capturedPresentationToken = nil
        activeSpeech?.allowEligibleAtOnset = false
    }

    /// Tracks the currently active clarify question (by request id + step index) so a single spoken
    /// utterance can never answer two consecutive questions.
    public mutating func updateClarify(id: String?) {
        guard isCallActive else {
            currentClarifyID = nil
            return
        }
        currentClarifyID = id
    }

    /// True when the full command for `requestID` is currently presented in the foreground and
    /// eligible to be prompted/answered by voice (never true for flagged, absent, hidden or
    /// overflowing commands).
    public func canSpeakApproval(id requestID: String) -> Bool {
        guard isCallActive, let presentation, presentation.requestID == requestID else { return false }
        return presentation.isFullyVisibleAndAllowed
    }

    /// True when `requestID` is currently shown and has completed the reading delay for spoken allow.
    public func canAcceptAllow(id requestID: String, now: Date = .now) -> Bool {
        guard canSpeakApproval(id: requestID), let eligibleSince else { return false }
        return now.timeIntervalSince(eligibleSince) >= Self.minimumReadingDelay
    }

    /// Captures whichever approval/clarify request was genuinely eligible at the moment the person
    /// began speaking `utteranceID`, along with whether `minimumReadingDelay` had already elapsed at
    /// onset. Prevents overlap (card appearing mid-speech), early-onset yes flushed late, and A → B
    /// swaps from hijacking a spoken yes/no.
    public mutating func noteSpeechStarted(utteranceID: UInt64, now: Date = .now) {
        guard isCallActive else { return }
        let approvalID: String?
        let presentationToken: UUID?
        let allowEligibleAtOnset: Bool
        if let presentation, presentation.isFullyVisibleAndAllowed, let eligibleSince {
            approvalID = presentation.requestID
            presentationToken = presentation.presentationToken
            allowEligibleAtOnset = now.timeIntervalSince(eligibleSince) >= Self.minimumReadingDelay
        } else {
            approvalID = nil
            presentationToken = nil
            allowEligibleAtOnset = false
        }
        activeSpeech = SpeechOnset(
            utteranceID: utteranceID,
            capturedApprovalID: approvalID,
            capturedPresentationToken: presentationToken,
            capturedClarifyID: currentClarifyID,
            allowEligibleAtOnset: allowEligibleAtOnset
        )
    }

    /// Evaluates a candidate spoken decision and returns the exact transport `requestID` to answer
    /// if and only if every safety invariant holds; otherwise returns `nil` and leaves the card
    /// untouched.
    public mutating func consumeApprovalDecision(
        _ decision: Decision,
        source: Source,
        utteranceID: UInt64,
        now: Date = .now
    ) -> String? {
        lastAllowRejectedForReadingDelay = false
        guard isCallActive, source == .userSpeech else { return nil }
        guard utteranceID > lastConsumedApprovalUtteranceID else { return nil }
        guard let speech = activeSpeech, speech.utteranceID == utteranceID,
              let capturedID = speech.capturedApprovalID,
              let capturedToken = speech.capturedPresentationToken else {
            return nil
        }
        // Revalidate at completion: exact same request AND card presentation must STILL be
        // foreground-visible and eligible.
        guard let presentation,
              presentation.requestID == capturedID,
              presentation.presentationToken == capturedToken,
              presentation.isFullyVisibleAndAllowed,
              let eligibleSince else {
            return nil
        }
        if decision == .allow {
            guard speech.allowEligibleAtOnset,
                  now.timeIntervalSince(eligibleSince) >= Self.minimumReadingDelay else {
                lastAllowRejectedForReadingDelay = true
                return nil
            }
        }
        lastConsumedApprovalUtteranceID = utteranceID
        activeSpeech = nil
        // Consume eligibility so a duplicate event cannot fire again for this request.
        self.presentation = nil
        self.eligibleSince = nil
        return capturedID
    }

    /// Consumes a fresh spoken utterance for the active clarify question, ensuring one transcript
    /// can never answer two consecutive questions or a question that appeared mid-speech.
    public mutating func consumeClarifyUtterance(
        source: Source,
        utteranceID: UInt64
    ) -> String? {
        guard isCallActive, source == .userSpeech else { return nil }
        guard utteranceID > lastConsumedClarifyUtteranceID else { return nil }
        guard let speech = activeSpeech, speech.utteranceID == utteranceID,
              let capturedClarifyID = speech.capturedClarifyID,
              currentClarifyID == capturedClarifyID else {
            return nil
        }
        lastConsumedClarifyUtteranceID = utteranceID
        activeSpeech = nil
        return capturedClarifyID
    }
}

/// Pure wire-to-speech-turn state machine for GPT-Live (`live` and `frameless_bidi` dialects).
///
/// Enforces:
/// 1. Only a verifiable `input_audio_buffer.speech_started` event mints an approval-eligible
///    `utteranceID` and fires `onSpeechStarted`; a bare `input_transcript.delta` /
///    `input_transcript.added` with no preceding speech onset NEVER synthesizes an onset and
///    emits `utteranceID == nil` so approval gating fails closed.
/// 2. Words are correlated to their actual speech onset by `item_id` and/or onset `audio_start_ms`
///    against transcript `start_ms`/`end_ms`. A first delayed transcript from an earlier cleared
///    onset never inherits a newer onset's `utteranceID`; any ambiguity after an unresolved empty
///    onset fails closed (`verifiedUtteranceID = nil`). Overlap detected at onset (`heardOverBot`)
///    is preserved across subsequent deltas.
/// 3. Frameless `input_transcript.added` `start_ms` / `end_ms` spans are tracked monotonically:
///    repeated or delayed older spans are ignored.
/// 4. Consumption is bound to the specific user turn that produced the words. An intervening empty
///    `speech_started` never clears consumption, never re-enables delegation of a consumed answer,
///    and consumed turn fragments are excluded from all subsequent `delegationPrompt` construction.
public struct LiveSpeechTurnTracker: Sendable, Equatable {
    private struct Span: Sendable, Hashable {
        var startMS: Int
        var endMS: Int
    }

    private struct Fragment: Sendable, Equatable {
        var isUser: Bool
        var turnID: UInt64?
        var text: String
        var at: Date
    }

    private struct ActiveTurn: Sendable, Equatable {
        /// Monotonic user-turn identity assigned only once non-empty words arrive.
        var turnID: UInt64?
        /// Non-nil ONLY when opened by an explicit `input_audio_buffer.speech_started` event and
        /// correlated cleanly to that onset.
        var verifiedUtteranceID: UInt64?
        var itemID: String?
        var audioStartMS: Int?
        var text: String = ""
        var heardOverBot: Bool = false
        var startMS: Int?
        var endMS: Int?
    }

    private struct SettledTurnRecord: Sendable, Equatable {
        var turnID: UInt64
        var consumed: Bool
    }

    public enum Action: Sendable, Equatable {
        case speechStarted(utteranceID: UInt64)
        case userWords(delta: String, fullHeard: String, heardOverBot: Bool)
        case outputDelta(String)
        case delegate(id: String)
    }

    private var utteranceSequence: UInt64 = 0
    private var turnSequence: UInt64 = 0
    private var activeTurn: ActiveTurn?
    private var seenSpans: Set<Span> = []
    private var maxSettledEndMS: Int?
    /// Every `item_id` ever observed in this call; each source item can mint at most ONE
    /// `utteranceID` across its lifetime so a repeated onset can never re-capture a new card.
    private var seenItemIDs: Set<String> = []
    /// Any `item_id` that settled, cleared empty, or was superseded by a newer onset.
    private var retiredItemIDs: Set<String> = []
    /// Monotonic onset audio timestamps so stale/replayed `audio_start_ms` onsets are rejected.
    private var seenAudioStartMS: Set<Int> = []
    private var maxAudioStartMS: Int?
    /// Count of prior settled, cleared, or superseded turns; while positive, a bare delta lacking
    /// positive correlation (`item_id` or `start_ms`/`end_ms`) cannot be distinguished from a
    /// replay or delayed fragment and therefore fails closed (`verifiedUtteranceID = nil`).
    private var uncorrelatedHistoryCount = 0
    private var lastSettledTurn: SettledTurnRecord?
    private var consumedTurnIDs: Set<UInt64> = []
    private var fragments: [Fragment] = []

    public var heard: String { activeTurn?.text ?? "" }
    public var heardOverBot: Bool { activeTurn?.heardOverBot ?? false }

    public init() {}

    public mutating func reset() {
        utteranceSequence = 0
        turnSequence = 0
        activeTurn = nil
        seenSpans.removeAll()
        maxSettledEndMS = nil
        seenItemIDs.removeAll()
        retiredItemIDs.removeAll()
        seenAudioStartMS.removeAll()
        maxAudioStartMS = nil
        uncorrelatedHistoryCount = 0
        lastSettledTurn = nil
        consumedTurnIDs.removeAll()
        fragments.removeAll()
    }

    /// What the person said last (strictly the latest eligible unconsumed user `turnID`, never
    /// merged across distinct user turns) and the recent spoken exchange of the last 5 minutes, at
    /// most 80 fragments (Hermes Desktop's `delegationPrompt`), strictly excluding any consumed
    /// user turn fragments. Returns `nil` when there is no fresh eligible user prompt.
    public func delegationPrompt(now: Date = .now) -> (prompt: String, context: String)? {
        let recent = fragments
            .filter { fragment in
                guard now.timeIntervalSince(fragment.at) < 300 else { return false }
                if let tid = fragment.turnID, consumedTurnIDs.contains(tid) { return false }
                return true
            }
            .suffix(80)
        var grouped: [(isUser: Bool, turnID: UInt64?, text: String)] = []
        for fragment in recent {
            if let last = grouped.last,
               last.isUser == fragment.isUser,
               last.turnID == fragment.turnID {
                grouped[grouped.count - 1].text += fragment.text
            } else {
                grouped.append((fragment.isUser, fragment.turnID, fragment.text))
            }
        }
        let latestPromptText: String
        if let settled = lastSettledTurn, !settled.consumed,
           let matched = grouped.last(where: { $0.isUser && $0.turnID == settled.turnID }) {
            latestPromptText = matched.text
        } else {
            latestPromptText = grouped.last(where: \.isUser)?.text ?? ""
        }
        let prompt = latestPromptText
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        guard !prompt.isEmpty else { return nil }
        let context = VoiceTurn.context(grouped.map { ($0.isUser, $0.text) })
        return (prompt, context)
    }

    /// Processes a raw wire JSON event (either `live` or `frameless_bidi` dialect), invoking
    /// `onPersonTurn(verifiedUtteranceID, spoken, heardOverBot) -> consumed` whenever a user turn
    /// settles, and returns the resulting ordered actions for the transport.
    @discardableResult
    public mutating func ingest(
        rawEvent: JSONValue,
        isOverBot: Bool,
        now: Date = .now,
        onPersonTurn: (_ verifiedUtteranceID: UInt64?, _ spoken: String, _ heardOverBot: Bool) -> Bool
    ) -> [Action] {
        let event = VoiceLiveWire.decode(rawEvent)
        guard let type = event["type"]?.stringValue else { return [] }
        switch type {
        case "input_audio_buffer.speech_started":
            let onsetItemID = Self.nonEmpty(event["item_id"]?.stringValue)
            let audioStartMS = event["audio_start_ms"]?.truncatedIntValue
            // One stable identity per source item_id across its entire lifetime: a repeated
            // speech_started for an already-seen item (empty OR non-empty, active OR retired) NEVER
            // mints a fresh utteranceID that could capture a newly presented approval card.
            if let onsetItemID, seenItemIDs.contains(onsetItemID) {
                if var existing = activeTurn, existing.itemID == onsetItemID {
                    existing.heardOverBot = existing.heardOverBot || isOverBot
                    activeTurn = existing
                } else {
                    retiredItemIDs.insert(onsetItemID)
                }
                return []
            }
            // Reject duplicate or out-of-order audio_start_ms onsets as well.
            if let audioStartMS,
               seenAudioStartMS.contains(audioStartMS) || (maxAudioStartMS.map { audioStartMS <= $0 } ?? false) {
                if var existing = activeTurn,
                   existing.audioStartMS == audioStartMS,
                   existing.itemID == onsetItemID {
                    existing.heardOverBot = existing.heardOverBot || isOverBot
                    activeTurn = existing
                }
                return []
            }
            // Duplicate completely-bare onset while an empty bare onset is already open keeps its
            // existing identity; a new onset superseding an active turn retires the prior turn
            // first so bare replays cannot inherit a fresh verified identity.
            if var existing = activeTurn {
                if onsetItemID == nil, audioStartMS == nil,
                   existing.itemID == nil, existing.audioStartMS == nil,
                   existing.verifiedUtteranceID != nil, existing.text.isEmpty {
                    existing.heardOverBot = existing.heardOverBot || isOverBot
                    activeTurn = existing
                    return []
                }
                retireActiveTurn()
            }
            if let onsetItemID { seenItemIDs.insert(onsetItemID) }
            if let audioStartMS {
                seenAudioStartMS.insert(audioStartMS)
                maxAudioStartMS = max(maxAudioStartMS ?? audioStartMS, audioStartMS)
            }
            // Do NOT clear `lastSettledTurn` here: an empty onset with no new words must never
            // re-enable delegation of an already consumed answer.
            utteranceSequence &+= 1
            let uid = utteranceSequence
            activeTurn = ActiveTurn(
                verifiedUtteranceID: uid,
                itemID: onsetItemID,
                audioStartMS: audioStartMS,
                text: "",
                heardOverBot: isOverBot
            )
            return [.speechStarted(utteranceID: uid)]

        case "session.input_transcript.delta":
            let delta = event["delta"]?.stringValue ?? ""
            let deltaItemID = Self.nonEmpty(event["item_id"]?.stringValue)
            let startMS = event["start_ms"]?.truncatedIntValue
            let endMS = event["end_ms"]?.truncatedIntValue
            // Deduplicate and reject stale/delayed frameless spans and retired/earlier items.
            if let deltaItemID {
                if retiredItemIDs.contains(deltaItemID) { return [] }
                if seenItemIDs.contains(deltaItemID), activeTurn?.itemID != deltaItemID { return [] }
            }
            if let startMS, let endMS {
                let span = Span(startMS: startMS, endMS: endMS)
                if seenSpans.contains(span) { return [] }
                if let maxEnd = maxSettledEndMS, endMS <= maxEnd { return [] }
                seenSpans.insert(span)
            } else if let endMS, let maxEnd = maxSettledEndMS, endMS <= maxEnd {
                return []
            }
            guard !delta.isEmpty else { return [] }

            if var turn = activeTurn {
                // Correlate this delta against the open onset (`item_id` and `audio_start_ms`).
                var itemMatched = false
                if let turnItemID = turn.itemID {
                    if let deltaItemID {
                        if deltaItemID != turnItemID {
                            // Belongs to a different item (e.g., A's delayed transcript arriving
                            // during B's onset): ignore without touching B's active turn.
                            return []
                        }
                        itemMatched = true
                    }
                }
                var timeMatched = false
                if let onsetAudioMS = turn.audioStartMS {
                    let candidateMS = startMS ?? endMS
                    if let candidateMS {
                        if candidateMS < onsetAudioMS {
                            // Predates this onset: belongs to an earlier turn, never to B.
                            return []
                        }
                        timeMatched = true
                    }
                }
                if turn.verifiedUtteranceID != nil {
                    let positivelyCorrelated = itemMatched || timeMatched
                    let onsetHadMetadata = turn.itemID != nil || turn.audioStartMS != nil
                    if !positivelyCorrelated && (uncorrelatedHistoryCount > 0 || onsetHadMetadata) {
                        // Ambiguous: cannot prove these words belong to this onset rather than a
                        // settled, cleared, or superseded turn (or onset metadata is missing).
                        // Fail closed for spoken approvals while still allowing captions.
                        turn.verifiedUtteranceID = nil
                    }
                }
                if turn.itemID == nil, let deltaItemID {
                    turn.itemID = deltaItemID
                    seenItemIDs.insert(deltaItemID)
                }
                // Never clear overlap detected at speech_started.
                turn.heardOverBot = turn.heardOverBot || isOverBot
                if let startMS, turn.startMS == nil { turn.startMS = startMS }
                if let endMS {
                    let previousEnd = turn.endMS ?? endMS
                    turn.endMS = max(previousEnd, endMS)
                }
                if turn.turnID == nil {
                    turnSequence &+= 1
                    turn.turnID = turnSequence
                }
                turn.text += delta
                activeTurn = turn
                appendFragment(Fragment(isUser: true, turnID: turn.turnID, text: delta, at: now))
                return [.userWords(delta: delta, fullHeard: turn.text, heardOverBot: turn.heardOverBot)]
            } else {
                // No `speech_started` preceded this delta: open an UNVERIFIED turn (`nil`
                // utteranceID) so captions still update while spoken approvals fail closed.
                turnSequence &+= 1
                let tid = turnSequence
                if let deltaItemID { seenItemIDs.insert(deltaItemID) }
                let turn = ActiveTurn(
                    turnID: tid,
                    verifiedUtteranceID: nil,
                    itemID: deltaItemID,
                    audioStartMS: nil,
                    text: delta,
                    heardOverBot: isOverBot,
                    startMS: startMS,
                    endMS: endMS
                )
                activeTurn = turn
                appendFragment(Fragment(isUser: true, turnID: tid, text: delta, at: now))
                return [.userWords(delta: delta, fullHeard: turn.text, heardOverBot: turn.heardOverBot)]
            }

        case "session.output_transcript.delta":
            let delta = event["delta"]?.stringValue ?? ""
            if let turn = activeTurn, !turn.text.isEmpty {
                flushActiveTurn(onPersonTurn: onPersonTurn)
            } else if activeTurn != nil {
                retireEmptyActiveTurn()
            }
            if !delta.isEmpty {
                appendFragment(Fragment(isUser: false, turnID: nil, text: delta, at: now))
            }
            return [.outputDelta(delta)]

        case "session.delegation.created":
            guard let id = event["delegation"]?["id"]?.stringValue else { return [] }
            if let turn = activeTurn, !turn.text.isEmpty {
                flushActiveTurn(onPersonTurn: onPersonTurn)
            } else if activeTurn != nil {
                retireEmptyActiveTurn()
            }
            // Require a settled, unconsumed user turn AND a fresh eligible prompt; an intervening
            // empty speech onset never re-enables delegation of a consumed approval/answer.
            guard let last = lastSettledTurn, !last.consumed, delegationPrompt(now: now) != nil else {
                return []
            }
            return [.delegate(id: id)]

        default:
            return []
        }
    }

    private mutating func retireActiveTurn() {
        guard let existing = activeTurn else { return }
        activeTurn = nil
        uncorrelatedHistoryCount += 1
        if let endMS = existing.endMS {
            maxSettledEndMS = max(maxSettledEndMS ?? endMS, endMS)
        }
        if let itemID = existing.itemID {
            seenItemIDs.insert(itemID)
            retiredItemIDs.insert(itemID)
        }
    }

    private mutating func retireEmptyActiveTurn() {
        retireActiveTurn()
    }

    private mutating func appendFragment(_ fragment: Fragment) {
        fragments.append(fragment)
        if fragments.count > 2000 { fragments.removeFirst(500) }
    }

    private mutating func flushActiveTurn(
        onPersonTurn: (_ verifiedUtteranceID: UInt64?, _ spoken: String, _ heardOverBot: Bool) -> Bool
    ) {
        guard let turn = activeTurn else { return }
        activeTurn = nil
        uncorrelatedHistoryCount += 1
        if let endMS = turn.endMS {
            maxSettledEndMS = max(maxSettledEndMS ?? endMS, endMS)
        }
        if let itemID = turn.itemID {
            seenItemIDs.insert(itemID)
            retiredItemIDs.insert(itemID)
        }
        let consumed = onPersonTurn(turn.verifiedUtteranceID, turn.text, turn.heardOverBot)
        if let tid = turn.turnID {
            lastSettledTurn = SettledTurnRecord(turnID: tid, consumed: consumed)
            if consumed {
                consumedTurnIDs.insert(tid)
                fragments.removeAll { $0.turnID == tid }
            }
        }
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }
}
