import Foundation

/// The messages Hermes holds for the chat's next turns, as the Up Next tray shows them, read-only
/// (`docs/follow-ups.md`, `docs/chat.md` §4c): photos, files or a recording sent while a turn ran
/// (`prompt.submit {queued: true}`), a redirect or steer Hermes queued while it compacted, a message
/// it queued behind a turn this device hadn't seen. Each keeps the app's whole message, so one that
/// Hermes drops can be given back with its attachments.
///
/// What Hermes does with its queue (hermes-agent `tui_gateway/session_auto_continue.py`
/// `_enqueue_prompt`, `_drain_queued_prompt`; `session_lifecycle.py`):
/// - it keeps envelopes, a head and a tail. A text-only message joins the head
///   (`"{head}\n\n{text}"`) only while the head is text-only and nothing waits behind it; anything
///   with photos or files, or anything once the tail has started, is an envelope of its own;
/// - as each turn ends it sends one envelope, the head, as the next turn: the rest move up;
/// - Stop (`session.interrupt`) empties it: nothing in it runs;
/// - `session.resume` shows only the head (`queued: {user}`).
public struct GatewayHeldQueue<Item> {
    public struct Entry {
        /// The tray's line.
        public var line: String
        /// The message as sent from here, when there's more to it than its words.
        public var item: Item?
        /// Words only, nothing attached: Hermes may join it into the head envelope.
        public var isTextOnly: Bool
        /// Sent from this device; false for Hermes's head, sent from another device.
        public var isOwn: Bool
        /// Correlation token when this held entry came from an owned voice redirect, so
        /// `takeExpectedFromGateway` and Stop purge can publish exact promotion/withdrawal.
        public var voiceRedirectToken: UUID?

        public init(line: String, item: Item?, isTextOnly: Bool = true, isOwn: Bool = true,
                    voiceRedirectToken: UUID? = nil) {
            self.line = line
            self.item = item
            self.isTextOnly = isTextOnly
            self.isOwn = isOwn
            self.voiceRedirectToken = voiceRedirectToken
        }
    }

    /// Hermes's envelopes, in the order it sends them; each one turn.
    public private(set) var envelopes: [[Entry]] = [] {
        didSet { if envelopes.isEmpty { after = nil } }
    }
    /// The newest stored message before the turn the tray's first message waited behind: what
    /// happened to the tray while this device was away is in the stored chat past it (`Dropped`).
    public private(set) var after: Int?

    public init() {}

    public var entries: [Entry] { envelopes.flatMap { $0 } }
    public var lines: [String] { entries.map(\.line) }
    public var isEmpty: Bool { envelopes.isEmpty }

    /// Hermes took this device's message into its queue, joined to the head as Hermes joins it, or
    /// as an envelope of its own. Pass `separateEnvelope: true` for session-authority `pending`
    /// admissions, which Hermes never joins into a single turn.
    public mutating func hold(_ line: String, item: Item?, isTextOnly: Bool = true, after: Int? = nil,
                              voiceRedirectToken: UUID? = nil, separateEnvelope: Bool = false) {
        if !entries.contains(where: \.isOwn) { self.after = after }
        let entry = Entry(line: line, item: item, isTextOnly: isTextOnly, voiceRedirectToken: voiceRedirectToken)
        if !separateEnvelope, isTextOnly, envelopes.count == 1, envelopes[0].allSatisfy(\.isTextOnly) {
            envelopes[0].append(entry)
        } else {
            envelopes.append([entry])
        }
    }

    /// It never reached Hermes's queue (its submit failed, or it started a turn of its own).
    @discardableResult
    public mutating func release(_ line: String) -> Entry? {
        for index in envelopes.indices {
            guard let at = envelopes[index].firstIndex(where: { $0.line == line }) else { continue }
            let entry = envelopes[index].remove(at: at)
            if envelopes[index].isEmpty { envelopes.remove(at: index) }
            return entry
        }
        return nil
    }

    /// A turn started from Hermes's queue: it carries the head envelope, and only that one leaves the
    /// tray. The rest stay held for the turns after it.
    @discardableResult
    public mutating func taken() -> [Entry] {
        envelopes.isEmpty ? [] : envelopes.removeFirst()
    }

    /// Drains the head envelope that Hermes started as `liveTurnID`, returning those entries and
    /// the exact `voiceRedirectToken -> liveTurnID` mapping for that envelope alone so subsequent
    /// separate envelopes remain tracked until their own turn starts.
    public mutating func takePromoted(into liveTurnID: String?) -> (entries: [Entry], promotedTokens: [UUID: String]) {
        let takenEntries = taken()
        var promoted: [UUID: String] = [:]
        if let liveTurnID {
            for token in takenEntries.compactMap(\.voiceRedirectToken) {
                promoted[token] = liveTurnID
            }
        }
        return (takenEntries, promoted)
    }

    /// Everything goes from the tray at once (what it held has gone some other way).
    public mutating func removeAll() {
        envelopes = []
    }

    /// Stop emptied Hermes's queue: none of them will run. They come back, in order, with their
    /// attachments, for the person to send again.
    public mutating func purged() -> [Entry] {
        defer { envelopes = [] }
        return entries
    }

    /// Stop emptied Hermes's queue, read against the stored chat once the stopped turn settled: a
    /// message whose own turn had started (Hermes stores it then as a row of its own, not the row it
    /// keeps for a message waiting in its queue) ran, and isn't given back to run again; the rest
    /// never ran. `ranSince` is the person's stored messages since the stopped turn began.
    public mutating func purged(ranSince stored: [SessionMessage]) -> [Entry] {
        var ran = stored.filter { $0.role == "user" && !$0.isWaitingInQueue }.map { Self.words($0.content.text) }
        return purged().filter { !Self.take($0.line, from: &ran) }
    }

    /// Attached again (`session.resume`): `head` is the first message Hermes still holds, or nil.
    /// With nothing held, the tray empties and what it had comes back as `Dropped`: it ran while
    /// this device was away, or Hermes let the chat go (and its queue with it) before it could,
    /// and only the stored chat says which. When Hermes holds a message that matches a later
    /// envelope `k > 0`, the earlier envelopes `0..<k` come back as `Dropped` while `k...` stay.
    /// When Hermes holds a different message that matches no local envelope (our local envelopes
    /// already ran or were dropped offline and another prompt is now at the head), every stale
    /// local envelope comes back as `Dropped` and the tray adopts Hermes's current head.
    @discardableResult
    public mutating func attached(head: String?, displayHead: String? = nil) -> Dropped? {
        guard let head else {
            guard !envelopes.isEmpty else { return nil }
            let dropped = Dropped(entries: entries, after: after)
            envelopes = []
            return dropped
        }
        let shownHead = displayHead ?? head
        if envelopes.isEmpty {
            envelopes = [[Entry(line: shownHead, item: nil, isOwn: false)]]
            return nil
        }
        if let matchIndex = envelopes.firstIndex(where: {
            Self.envelopeMatchesAttachedHead($0, rawHead: head, displayHead: shownHead)
        }) {
            guard matchIndex > 0 else { return nil }
            let droppedEntries = envelopes[..<matchIndex].flatMap { $0 }
            let savedAfter = after
            envelopes.removeFirst(matchIndex)
            return Dropped(entries: droppedEntries, after: savedAfter)
        }
        let dropped = Dropped(entries: entries, after: after)
        envelopes = [[Entry(line: shownHead, item: nil, isOwn: false)]]
        return dropped
    }

    private static func envelopeMatchesAttachedHead(_ envelope: [Entry], rawHead: String, displayHead: String) -> Bool {
        if Self.envelopeMatches(envelope, text: rawHead) {
            return true
        }
        if displayHead != rawHead, Self.envelopeMatches(envelope, text: displayHead) {
            return true
        }
        if HeldPromptMatching.words(rawHead).isEmpty {
            return envelope.contains { !$0.isTextOnly }
        }
        if envelope.contains(where: { !$0.isTextOnly && $0.voiceRedirectToken == nil }),
           rawHead.contains("@file:") {
            return true
        }
        return false
    }

    /// Drops `count` leading envelopes that already finished offline ahead of a newly promoted
    /// envelope at index `count`, returning them as `Dropped` for stored-history reconciliation.
    @discardableResult
    public mutating func dropLeading(_ count: Int) -> Dropped? {
        guard count > 0, !envelopes.isEmpty else { return nil }
        let clamped = min(count, envelopes.count)
        let savedAfter = after
        let droppedEntries = envelopes[..<clamped].flatMap { $0 }
        envelopes.removeFirst(clamped)
        return droppedEntries.isEmpty ? nil : Dropped(entries: droppedEntries, after: savedAfter)
    }

    /// Reconciles ordered session-authority `pending` queued admissions (`status == "queued"`).
    /// Each authority admission is kept as its own separate envelope (never coalesced), preserving
    /// existing local `voiceRedirectToken`, `item`, and `isOwn` metadata for matched entries in
    /// order and returning any unreferenced local entries as `Dropped`.
    @discardableResult
    public mutating func attachedAuthority(queuedPrompts: [String], displayPrompts: [String]? = nil) -> Dropped? {
        guard !queuedPrompts.isEmpty else {
            guard !envelopes.isEmpty else { return nil }
            let dropped = Dropped(entries: entries, after: after)
            envelopes = []
            return dropped
        }
        let shown = displayPrompts ?? queuedPrompts
        if envelopes.isEmpty {
            envelopes = shown.map { [Entry(line: $0, item: nil, isOwn: false)] }
            return nil
        }
        let savedAfter = after
        let localEnvelopes = envelopes
        var consumedLocal = Set<Int>()
        var nextLocalSearch = 0
        var rebuilt: [[Entry]] = []

        for idx in queuedPrompts.indices {
            let raw = queuedPrompts[idx]
            let display = idx < shown.count ? shown[idx] : raw
            if let matchIdx = (nextLocalSearch..<localEnvelopes.count).first(where: {
                !consumedLocal.contains($0)
                    && Self.envelopeMatchesAttachedHead(localEnvelopes[$0], rawHead: raw, displayHead: display)
            }) {
                consumedLocal.insert(matchIdx)
                nextLocalSearch = matchIdx + 1
                rebuilt.append(localEnvelopes[matchIdx])
            } else {
                rebuilt.append([Entry(line: display, item: nil, isOwn: false)])
            }
        }

        let droppedEntries = localEnvelopes.enumerated()
            .filter { !consumedLocal.contains($0.offset) }
            .flatMap(\.element)
        envelopes = rebuilt
        return droppedEntries.isEmpty ? nil : Dropped(entries: droppedEntries, after: savedAfter)
    }

    /// Returns the index of the envelope that has positively promoted into `inflightUser`,
    /// checking ALL reported `rawQueuedPrompts` (not just the head) so an envelope that is still
    /// queued behind another turn never promotes onto an earlier matching turn, while skipping
    /// earlier envelopes that already finished offline ahead of the promoted one.
    public func promotedEnvelopeIndex(
        inflightUser: String?,
        rawQueuedHead: String?,
        rawQueuedPrompts: [String]? = nil
    ) -> Int? {
        guard let inflightUser, !HeldPromptMatching.words(inflightUser).isEmpty else { return nil }
        let queuedList = rawQueuedPrompts ?? (rawQueuedHead.map { [$0] } ?? [])
        for index in envelopes.indices {
            let envelope = envelopes[index]
            guard !envelope.isEmpty,
                  envelope.allSatisfy({ HeldPromptMatching.matches(entry: $0.line, in: inflightUser) })
            else { continue }
            let localMatchingCount = envelopes[index...].filter { Self.envelopeMatches($0, text: inflightUser) }.count
            let remoteMatchingCount = queuedList.filter { Self.envelopeMatches(envelope, text: $0) }.count
            if remoteMatchingCount < localMatchingCount {
                return index
            }
        }
        return nil
    }

    /// Whether an envelope of `gatewayHeld` has positively promoted into the running turn
    /// reported by `session.resume` (`inflightUser`), rather than still waiting in the gateway
    /// queue or belonging to another task (including when the held ask already finished offline).
    public func shouldPromoteHeadOnAttach(
        inflightUser: String?,
        rawQueuedHead: String?,
        rawQueuedPrompts: [String]? = nil
    ) -> Bool {
        promotedEnvelopeIndex(
            inflightUser: inflightUser,
            rawQueuedHead: rawQueuedHead,
            rawQueuedPrompts: rawQueuedPrompts
        ) != nil
    }

    private static func envelopeMatches(_ envelope: [Entry], text: String) -> Bool {
        guard !envelope.isEmpty else { return false }
        let joined = envelope.map(\.line).joined(separator: "\n\n")
        if HeldPromptMatching.words(joined) == HeldPromptMatching.words(text) {
            return true
        }
        return envelope.contains { HeldPromptMatching.matches(entry: $0.line, in: text) }
    }

    /// Upgrades the `nil`-token envelope at `queueIndex` (for ordered authority `pending` queues)
    /// or falls back to `bindOrHold(...)` so preceding foreign queued admissions stay ahead in
    /// their own separate envelopes.
    @discardableResult
    public mutating func bindAtQueueIndex(
        _ queueIndex: Int,
        line: String,
        alternateLine: String? = nil,
        item: Item?,
        isTextOnly: Bool = true,
        after: Int? = nil,
        voiceRedirectToken: UUID,
        separateEnvelope: Bool = false
    ) -> Bool {
        let candidates = [alternateLine, line].compactMap { $0 }.filter { !HeldPromptMatching.words($0).isEmpty }
        if queueIndex >= 0, queueIndex < envelopes.count {
            for entryIdx in envelopes[queueIndex].indices {
                let existing = envelopes[queueIndex][entryIdx]
                guard existing.voiceRedirectToken == nil else { continue }
                let existingWords = HeldPromptMatching.words(existing.line)
                let matches = candidates.contains { candidate in
                    HeldPromptMatching.words(candidate) == existingWords
                        || HeldPromptMatching.matches(entry: candidate, in: existing.line)
                }
                guard matches else { continue }
                envelopes[queueIndex][entryIdx].voiceRedirectToken = voiceRedirectToken
                envelopes[queueIndex][entryIdx].isOwn = true
                if let item { envelopes[queueIndex][entryIdx].item = item }
                envelopes[queueIndex][entryIdx].isTextOnly = isTextOnly
                if self.after == nil { self.after = after }
                return true
            }
        }
        return bindOrHold(
            line,
            alternateLine: alternateLine,
            item: item,
            isTextOnly: isTextOnly,
            after: after,
            voiceRedirectToken: voiceRedirectToken,
            separateEnvelope: separateEnvelope
        )
    }

    /// Upgrades an existing `nil`-token entry matching `line` or `alternateLine` (created by
    /// `attached(head:)` during lost-receipt recovery) with `voiceRedirectToken`, `isOwn = true`,
    /// and `item`, returning `true` when upgraded in place. Otherwise appends a new held entry via
    /// `hold(...)` and returns `false`, preventing duplicate entries in the tray or queue.
    @discardableResult
    public mutating func bindOrHold(
        _ line: String,
        alternateLine: String? = nil,
        item: Item?,
        isTextOnly: Bool = true,
        after: Int? = nil,
        voiceRedirectToken: UUID,
        separateEnvelope: Bool = false
    ) -> Bool {
        let candidates = [alternateLine, line].compactMap { $0 }.filter { !HeldPromptMatching.words($0).isEmpty }
        for envIdx in envelopes.indices {
            for entryIdx in envelopes[envIdx].indices {
                let existing = envelopes[envIdx][entryIdx]
                guard existing.voiceRedirectToken == nil else { continue }
                let existingWords = HeldPromptMatching.words(existing.line)
                let matches = candidates.contains { candidate in
                    HeldPromptMatching.words(candidate) == existingWords
                        || HeldPromptMatching.matches(entry: candidate, in: existing.line)
                }
                guard matches else { continue }
                envelopes[envIdx][entryIdx].voiceRedirectToken = voiceRedirectToken
                envelopes[envIdx][entryIdx].isOwn = true
                if let item { envelopes[envIdx][entryIdx].item = item }
                envelopes[envIdx][entryIdx].isTextOnly = isTextOnly
                if self.after == nil { self.after = after }
                return true
            }
        }
        hold(
            line,
            item: item,
            isTextOnly: isTextOnly,
            after: after,
            voiceRedirectToken: voiceRedirectToken,
            separateEnvelope: separateEnvelope
        )
        return false
    }

    /// What the tray held when an attach found Hermes holding nothing (`attached(head:)`). Hermes
    /// lets a chat go about 20 s after its last socket closes (hermes-agent `tui_gateway`
    /// `_close_sessions_for_transport`, the WS-orphan reap), and the next `session.resume` retires
    /// the rows of messages its queue never sent (`retire_undrained_queue_rows`): those messages
    /// are gone from Hermes, and this device's copy is the only one left.
    public struct Dropped {
        public let entries: [Entry]
        /// The newest stored message before the turn they waited behind.
        public let after: Int?

        public struct GivenBack {
            public let entry: Entry
            /// Its waiting row is still stored, or the chat couldn't be read: Hermes may yet have it.
            public let maybeSent: Bool
        }

        public struct Reconciliation {
            /// Entries that did not run and come back to Up Next.
            public let givenBack: [GivenBack]
            /// Voice tokens proven to have run in `stored`, mapped to their unambiguous stored
            /// `AssistantTurn.id` (from `TranscriptBuilder.fold(stored)`).
            public let promotedStoredTurns: [UUID: String]
            /// Voice tokens that did not run (`givenBack`), could not be checked (`stored == nil`),
            /// or ran without an unambiguous settled `AssistantTurn` in `stored`.
            public let withdrawnTokens: Set<UUID>

            public init(givenBack: [GivenBack], promotedStoredTurns: [UUID: String], withdrawnTokens: Set<UUID>) {
                self.givenBack = givenBack
                self.promotedStoredTurns = promotedStoredTurns
                self.withdrawnTokens = withdrawnTokens
            }
        }

        /// Reconciles every dropped entry against `stored`: returns entries that did not run
        /// (`givenBack`), maps ran voice-redirect tokens to their unambiguous stored
        /// `AssistantTurn.id` (`promotedStoredTurns`), and puts every other dropped voice token in
        /// `withdrawnTokens` so live delegation never hangs after an outage.
        public func reconcile(stored: [SessionMessage]?) -> Reconciliation {
            let own = entries.filter(\.isOwn)
            guard let stored else {
                let given = own.map { GivenBack(entry: $0, maybeSent: true) }
                let withdrawn = Set(own.compactMap(\.voiceRedirectToken))
                return Reconciliation(givenBack: given, promotedStoredTurns: [:], withdrawnTokens: withdrawn)
            }
            // A hidden row is nobody's turn (a row Hermes set aside, a summary): it says nothing ran.
            let since = stored.filter { $0.role == "user" && $0.displayKind != "hidden" && ($0.id ?? 0) > (after ?? -1) }
            // The turn they waited behind stored its own message first: it isn't one of theirs.
            let rows = since.firstIndex { !$0.isWaitingInQueue }.map { Array(since[since.index(after: $0)...]) } ?? since
            var ranRows = rows
                .filter { !$0.isWaitingInQueue }
                .map { StoredRowSegments(userRowID: $0.id, rawText: $0.content.text) }
            var waiting = rows
                .filter(\.isWaitingInQueue)
                .map { StoredRowSegments(userRowID: $0.id, rawText: $0.content.text) }

            // Map stored user entry id (`"m<rowID>"`) -> immediately following settled
            // `AssistantTurn.id` via the exact same `TranscriptBuilder.build` that
            // `ConversationModel` uses.
            let folded = TranscriptBuilder.build(stored)
            var turnByUserEntryID: [String: String] = [:]
            for idx in folded.indices {
                guard case .user(let userEntry) = folded[idx],
                      idx + 1 < folded.count,
                      case .assistant(let turn) = folded[idx + 1] else { continue }
                turnByUserEntryID[userEntry.id] = turn.id
            }

            var given: [GivenBack] = []
            var promotedStoredTurns: [UUID: String] = [:]
            var withdrawnTokens: Set<UUID> = []

            let remainingNeedleCounts: [String: Int] = own.reduce(into: [:]) { counts, entry in
                let key = GatewayHeldQueue.words(entry.line)
                if !key.isEmpty { counts[key, default: 0] += 1 }
            }
            var unseenNeedleCounts = remainingNeedleCounts

            for entry in own {
                let needle = GatewayHeldQueue.words(entry.line)
                let needleLines = GatewayHeldQueue.normalizedLines(entry.line)
                let remainingForNeedle = unseenNeedleCounts[needle] ?? 0
                if !needle.isEmpty, remainingForNeedle > 0 {
                    unseenNeedleCounts[needle] = remainingForNeedle - 1
                }
                let matchingIndices: [Int] = needle.isEmpty ? [] : ranRows.indices.filter {
                    ranRows[$0].matches(needle: needle, needleLines: needleLines)
                }
                if let matchedRowIndex = matchingIndices.first {
                    let isAmbiguous = matchingIndices.count > remainingForNeedle
                    _ = ranRows[matchedRowIndex].consume(needle: needle, needleLines: needleLines)
                    if let token = entry.voiceRedirectToken {
                        if !isAmbiguous,
                           let userRowID = ranRows[matchedRowIndex].userRowID,
                           let turnID = turnByUserEntryID["m\(userRowID)"] {
                            promotedStoredTurns[token] = turnID
                        } else {
                            // Ambiguous match, or ran without an unambiguous settled AssistantTurn
                            // in storage: terminate cleanly instead of speaking a wrong reply or hanging.
                            withdrawnTokens.insert(token)
                        }
                    }
                    continue
                }
                let maybeSent = !needle.isEmpty && {
                    for idx in waiting.indices where waiting[idx].consume(needle: needle, needleLines: needleLines) {
                        return true
                    }
                    return false
                }()
                given.append(GivenBack(entry: entry, maybeSent: maybeSent))
                if let token = entry.voiceRedirectToken {
                    withdrawnTokens.insert(token)
                }
            }
            return Reconciliation(
                givenBack: given,
                promotedStoredTurns: promotedStoredTurns,
                withdrawnTokens: withdrawnTokens
            )
        }

        private struct StoredRowSegments {
            let userRowID: Int?
            let whole: String
            var remainingLines: [String]
            var consumedWhole: Bool = false

            init(userRowID: Int?, rawText: String) {
                self.userRowID = userRowID
                self.whole = GatewayHeldQueue.words(rawText)
                self.remainingLines = GatewayHeldQueue.normalizedLines(rawText)
            }

            func matches(needle: String, needleLines: [String]) -> Bool {
                if !consumedWhole, whole == needle { return true }
                if needleLines.count == 1 {
                    return remainingLines.contains(needleLines[0])
                }
                guard !needleLines.isEmpty, remainingLines.count >= needleLines.count else { return false }
                for start in 0...(remainingLines.count - needleLines.count) {
                    if Array(remainingLines[start..<(start + needleLines.count)]) == needleLines {
                        return true
                    }
                }
                return false
            }

            mutating func consume(needle: String, needleLines: [String]) -> Bool {
                if !consumedWhole, whole == needle {
                    consumedWhole = true
                    remainingLines.removeAll()
                    return true
                }
                if needleLines.count == 1, let idx = remainingLines.firstIndex(of: needleLines[0]) {
                    remainingLines.remove(at: idx)
                    if remainingLines.isEmpty { consumedWhole = true }
                    return true
                }
                guard !needleLines.isEmpty, remainingLines.count >= needleLines.count else { return false }
                for start in 0...(remainingLines.count - needleLines.count) {
                    if Array(remainingLines[start..<(start + needleLines.count)]) == needleLines {
                        remainingLines.removeSubrange(start..<(start + needleLines.count))
                        if remainingLines.isEmpty { consumedWhole = true }
                        return true
                    }
                }
                return false
            }
        }

        /// Read against the stored chat (`stored`, nil when it couldn't be read): a message whose
        /// own turn started (a row of its own, not the one Hermes keeps while it waits) ran, and
        /// isn't given back to run again; one whose waiting row is still stored comes back Maybe
        /// sent; the rest never ran and come back Not sent. In order, each with this device's whole
        /// message. Hermes's head, sent from another device, isn't given back here: the device
        /// that sent it keeps its own copy.
        public func givenBack(stored: [SessionMessage]?) -> [GivenBack] {
            reconcile(stored: stored).givenBack
        }
    }

    /// Words only: Hermes joins messages with blank lines and the tray collapses them.
    static func words(_ text: String) -> String {
        HeldPromptMatching.words(text)
    }

    /// Complete non-empty lines normalized by whitespace, preserving joined-message boundaries
    /// (`task\n\nsteer`) without matching partial substrings like `"Check disk"` in `"Check disk quotas"`.
    static func normalizedLines(_ text: String) -> [String] {
        HeldPromptMatching.normalizedLines(text)
    }

    /// Whether `line` is in one of the stored `rows` (words only); if so, its words leave that row.
    /// Hermes runs text-only messages it joined as one turn (one row), so each of them is found
    /// in it, once.
    static func take(_ line: String, from rows: inout [String]) -> Bool {
        let words = words(line)
        guard !words.isEmpty else { return false }
        for index in rows.indices {
            guard let range = rows[index].range(of: words) else { continue }
            rows[index].removeSubrange(range)
            return true
        }
        return false
    }
}

extension GatewayHeldQueue: Sendable where Item: Sendable {}
extension GatewayHeldQueue.Entry: Sendable where Item: Sendable {}
extension GatewayHeldQueue.Dropped: Sendable where Item: Sendable {}
extension GatewayHeldQueue.Dropped.GivenBack: Sendable where Item: Sendable {}
extension GatewayHeldQueue.Dropped.Reconciliation: Sendable where Item: Sendable {}

/// Canonical complete-entry / contiguous normalized line-segment matching shared across
/// `GatewayHeldQueue.Dropped.reconcile`, `VoiceLiveDelegation.owns`, and
/// `VoiceTurnControl.hasPositiveRecoveredOwnership`.
///
/// Matches complete entries (after whitespace normalization) or complete contiguous normalized
/// line sequences (such as a single- or multi-line correction coalesced into `other\n\nline1\nline2`),
/// never partial substrings inside a line (`"Check disk"` never matches `"Check disk quotas"`).
public enum HeldPromptMatching: Sendable {
    public static func words(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    public static func normalizedLines(_ text: String) -> [String] {
        text.split(separator: "\n", omittingEmptySubsequences: true)
            .map { words(String($0)) }
            .filter { !$0.isEmpty }
    }

    public static func matches(entry needle: String, in haystack: String) -> Bool {
        let needleWhole = words(needle)
        guard !needleWhole.isEmpty else { return false }
        if words(haystack) == needleWhole { return true }
        let needleLines = normalizedLines(needle)
        let haystackLines = normalizedLines(haystack)
        guard !needleLines.isEmpty, haystackLines.count >= needleLines.count else { return false }
        if needleLines.count == 1 {
            return haystackLines.contains(needleLines[0])
        }
        for start in 0...(haystackLines.count - needleLines.count) {
            if Array(haystackLines[start..<(start + needleLines.count)]) == needleLines {
                return true
            }
        }
        return false
    }
}
