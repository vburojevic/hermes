import Foundation

/// Testable bridge between `VoiceLiveDelegation` and the app's conversation turns
/// (`App/Model/TalkSession.swift` + `ConversationModel`).
///
/// Tracks exact ownership of delegated turns, queued turns, redirect successors, and cancellations
/// so the live voice never steers, claims, reads or cancels an unrelated typed turn, never lets a
/// busy second `ask_hermes` overwrite the active delegation id, and follows a `session.redirect`
/// successor turn through settlement without issuing a preceding `interrupt()`.
public struct LiveDelegationBridge: Sendable {
    /// Snapshot of a settled turn in the conversation.
    public struct SettledTurn: Sendable, Equatable {
        public var id: String
        public var userText: String
        /// The reply as Hermes wrote it, Markdown included. A snapshot is taken on every change of
        /// the chat, so only the reply about to be said becomes speech (`Actions.spokenReply`).
        public var answer: String
        public var wasInterrupted: Bool

        public init(id: String, userText: String, answer: String, wasInterrupted: Bool = false) {
            self.id = id
            self.userText = userText
            self.answer = answer
            self.wasInterrupted = wasInterrupted
        }
    }

    /// The chat's settled turns, each with the message it answers, and the last message overall
    /// (the running turn's, while there is one). Runs on every streamed word of a call, so it only
    /// copies what the rows already hold.
    public static func settledTurns(in rows: [TranscriptItem]) -> (turns: [SettledTurn], lastUserText: String) {
        var turns: [SettledTurn] = []
        var lastUserText = ""
        for row in rows {
            switch row {
            case .user(let entry):
                lastUserText = entry.text
            case .assistant(let turn):
                // The rows include the running reply; only settled turns belong here, so an active
                // provisional row never prematurely cleans up pending cancellation tracking before
                // its receipt arrives.
                let interrupted: Bool
                switch turn.state {
                case .complete, .failed:
                    interrupted = false
                case .stopped:
                    interrupted = true
                case .streaming, .waitingForApproval:
                    continue
                }
                turns.append(SettledTurn(id: turn.id, userText: lastUserText, answer: turn.answer, wasInterrupted: interrupted))
            case .notice, .command:
                break
            }
        }
        return (turns, lastUserText)
    }

    /// Async resolution of an owned voice `session.redirect` call in `ConversationModel`, keyed by
    /// the unique redirect token returned by `redirectOwnedTurn`. Typed redirects never publish
    /// into this map.
    public enum RedirectResolution: Sendable, Equatable {
        /// `changeCourse` replaced the turn with a new live turn `successorTurnID`.
        case succeeded(successorTurnID: String)
        /// Redirect stayed on the same running turn (e.g., tool running or uncertain delivery).
        case stayedOnSameTurn
        /// Redirect could not land on the running turn and was queued as `queuedID`.
        case queuedFallback(queuedID: UUID)
        /// Gateway held the message for the next turn without creating a local successor id yet.
        case heldByHermes
        /// Redirect was cancelled or dropped without mutating a turn or queueing a fallback.
        case dropped
    }

    /// Outcome published by `ConversationModel.hermesTook` when an initially idle-looking
    /// delegated voice submit (`.started(turnID: provisionalLiveID)`) was NOT granted the running
    /// turn by Hermes (`!SubmitAnswer.ownsTheNextTurn`, e.g. `.queuedBehindTurn` behind another
    /// device's turn).
    public struct RepurposedProvisionalTurn: Sendable, Equatable {
        /// Correlation token placed on `GatewayHeldQueue.Entry.voiceRedirectToken` when Hermes
        /// queued the ask on its gateway queue (`queuedBehindTurn` / `queuedOnGateway`), or `nil`
        /// when nothing was queued (`voiceStopped`, or busy-mode `steered`/`redirected`).
        public var heldToken: UUID?
        /// True when `provisionalLiveID` was repurposed to track an unrelated remote turn running
        /// on the chat (`queuedBehindTurn`, `steered`, `redirected`), so the bridge must retire
        /// ownership, mark `provisionalLiveID` unrelated, and NEVER stop or redirect it.
        public var isRemoteTurn: Bool
        /// The submitted delegated prompt text.
        public var text: String

        public init(heldToken: UUID?, isRemoteTurn: Bool, text: String) {
            self.heldToken = heldToken
            self.isRemoteTurn = isRemoteTurn
            self.text = text
        }

        /// Classifies a non-owning `SubmitAnswer` from `ConversationModel.hermesTook`.
        public static func from(outcome: SubmitAnswer, text: String, heldToken: UUID) -> RepurposedProvisionalTurn? {
            guard !outcome.ownsTheNextTurn else { return nil }
            let isRemote = outcome == .queuedBehindTurn || outcome == .steered || outcome == .redirected
            return RepurposedProvisionalTurn(
                heldToken: outcome.isQueued ? heldToken : nil,
                isRemoteTurn: isRemote,
                text: text
            )
        }
    }

    /// Snapshot of the conversation's live/settled/queued state observed by the bridge.
    public struct ConversationSnapshot: Sendable, Equatable {
        public var liveTurnID: String?
        public var liveUserText: String?
        public var settledTurns: [SettledTurn]
        public var queuedIDs: Set<UUID>
        /// When the current `liveTurnID` was started by promoting a `QueuedFollowUp`, its exact id.
        public var promotedFromQueuedID: UUID?
        /// Explicit mapping from promoted `QueuedFollowUp.id` to the turn id it started, preserved
        /// through settlement so promoted fast-settled turns match by UUID instead of text.
        public var promotedQueuedTurns: [UUID: String]
        /// Queued item ids explicitly removed/withdrawn from Up Next without promotion.
        public var withdrawnQueuedIDs: Set<UUID>
        /// Resolved outcomes for owned voice redirects, keyed strictly by each redirect's unique
        /// `UUID` token. Typed redirects never receive a voice token and never populate this map.
        public var redirectResolutions: [UUID: RedirectResolution]
        /// Mapping from persisted stored turn id to the original `"live-..."` turn id handed over
        /// on settlement (`ConversationModel.rowAliases`), so predecessor/owned/cancelled identity
        /// survives persistence even when a repeated steer shares identical user text.
        public var persistedTurnAliases: [String: String]
        /// Explicit mapping from a gateway-held voice redirect token to the turn id promoted by
        /// `ConversationModel.takeExpectedFromGateway` (or recovered stored turn on reconnect),
        /// preserving envelope boundaries when multiple separate held envelopes exist.
        public var promotedHeldTurns: [UUID: String]
        /// Gateway-held voice redirect tokens purged without running (e.g. legacy Stop
        /// `giveBackClearedByStop`, attach drop, or carry-over timeout).
        public var withdrawnHeldTokens: Set<UUID>
        /// Provisional `"live-..."` turn ids created by `submitDelegatedTurn` that `hermesTook`
        /// repurposed (for example, when `prompt.submit` answered `.queuedBehindTurn` behind
        /// another device's running turn).
        public var repurposedProvisionalTurns: [String: RepurposedProvisionalTurn]
        /// Provisional `"live-..."` turn ids where a deferred voice Cancel could not be confirmed
        /// after a lost submit receipt (neither `inflightUser` nor `queuedHead` matched).
        public var unconfirmedCancelledTurnIDs: Set<String>

        public init(liveTurnID: String? = nil, liveUserText: String? = nil,
                    settledTurns: [SettledTurn] = [], queuedIDs: Set<UUID> = [],
                    promotedFromQueuedID: UUID? = nil,
                    promotedQueuedTurns: [UUID: String] = [:],
                    withdrawnQueuedIDs: Set<UUID> = [],
                    redirectResolutions: [UUID: RedirectResolution] = [:],
                    persistedTurnAliases: [String: String] = [:],
                    promotedHeldTurns: [UUID: String] = [:],
                    withdrawnHeldTokens: Set<UUID> = [],
                    repurposedProvisionalTurns: [String: RepurposedProvisionalTurn] = [:],
                    unconfirmedCancelledTurnIDs: Set<String> = []) {
            self.liveTurnID = liveTurnID
            self.liveUserText = liveUserText
            self.settledTurns = settledTurns
            self.queuedIDs = queuedIDs
            self.promotedFromQueuedID = promotedFromQueuedID
            self.promotedQueuedTurns = promotedQueuedTurns
            self.withdrawnQueuedIDs = withdrawnQueuedIDs
            self.redirectResolutions = redirectResolutions
            self.persistedTurnAliases = persistedTurnAliases
            self.promotedHeldTurns = promotedHeldTurns
            self.withdrawnHeldTokens = withdrawnHeldTokens
            self.repurposedProvisionalTurns = repurposedProvisionalTurns
            self.unconfirmedCancelledTurnIDs = unconfirmedCancelledTurnIDs
        }
    }

    /// Result of submitting a delegation turn to the conversation.
    public enum SubmitOutcome: Sendable, Equatable {
        /// Started streaming immediately as `turnID`.
        case started(turnID: String)
        /// Queued behind an unrelated running turn as `queuedID` (without steering it).
        case queued(queuedID: UUID)
        /// Finished synchronously or before a streaming id was visible; adopt via settled snapshot.
        case submittedWithoutID
        /// Could not submit.
        case rejected
    }

    /// Result of redirecting our currently running delegated turn via `session.redirect`.
    public enum RedirectOutcome: Sendable, Equatable {
        /// Redirect accepted with unique correlation `token`; `successorID` is the new turn id if
        /// created immediately, else nil (reconciled via `ConversationSnapshot.redirectResolutions[token]`).
        case redirected(token: UUID, successorID: String?)
        case rejected
    }

    /// Conversation + voice actions executed by the bridge. Implemented by `TalkSession` in the
    /// app and by a recording fake in unit tests.
    public protocol Actions {
        var snapshot: ConversationSnapshot { get }
        var isVoiceAlive: Bool { get }
        var lastResponseSpoke: Bool { get }
        /// True when the gateway supports `session.redirect` with `voice_aside` directly (no
        /// preceding `interrupt()` needed).
        var supportsGatewayRedirect: Bool { get }

        /// Starts or queues a fresh delegation turn WITHOUT steering any unrelated running turn.
        func submitNewDelegation(_ text: String, aside: VoiceAside) -> SubmitOutcome
        /// Updates an owned queued delegation item in place while it is still queued (returns true
        /// if updated in place, false if it could not be updated so a fallback queue item is used).
        func updateOwnedQueued(id queuedID: UUID, text: String, aside: VoiceAside) -> Bool
        /// Redirects the owned running turn `turnID` with `voice_aside`, bound to `delegationID`.
        func redirectOwnedTurn(id turnID: String, delegationID: String?, text: String, aside: VoiceAside) -> RedirectOutcome
        /// Invalidates any in-flight redirect tasks for `turnID` and/or `delegationID` so a late
        /// RPC or CancellationError cannot enqueue work or mutate a later turn.
        func cancelOwnedRedirects(forTurnID turnID: String?, delegationID: String?)
        /// Stops ONLY the owned running turn `turnID`.
        func stopOwnedTurn(id turnID: String)
        /// Withdraws ONLY the owned queued item `queuedID`.
        func withdrawOwnedQueued(id queuedID: UUID)
        /// Persists cancellation intent for a gateway-held ask/correction token inside the
        /// conversation so that even if the call hangs up before Hermes promotes it, promoting the
        /// held token stops the successor turn immediately.
        func markHeldTokenCancelled(_ token: UUID)
        /// Consumes an unconfirmed-cancel notice at the conversation level once delivered to the
        /// originating voice session so later calls never replay it.
        func consumeUnconfirmedCancel(turnID: String)

        func sendToolOutput(callID: String, output: JSONValue, respond: Bool)
        func systemNote(_ text: String, delegationID: String?)
        /// `answer` (Markdown) as the voice says it. Parses the whole reply, so the bridge asks
        /// once, for the finished reply it is about to say.
        func spokenReply(for answer: String) -> String
        func speakVerbatim(_ text: String, delegationID: String?) -> Bool
    }

    private struct PendingRedirect: Sendable, Equatable {
        var token: UUID
        var turnID: String
        var text: String
    }

    private struct Tracking: Sendable {
        var activeDelegationID: String?
        var ownedTurnID: String?
        /// All queued item ids owned by the active delegation (preserving earlier queued asks if a
        /// steer queued an additional entry, so cancel withdraws every one of them).
        var ownedQueuedIDs: [UUID] = []
        /// Outstanding owned voice `session.redirect` calls tracked strictly by their unique
        /// redirect token so concurrent voice steers and typed redirects never collide.
        var pendingRedirects: [PendingRedirect] = []
        /// Settled reply of an owned turn that finished while one or more owned redirects were
        /// still pending. Retained until every pending redirect resolves: cleared if a redirect
        /// produces a successor/fallback/held turn, or completed cleanly if every pending redirect
        /// drops/stays-put with no successor or queued fallback remaining.
        var pendingSettledTurn: SettledTurn?
        /// Gateway-held voice redirects awaiting explicit promotion through
        /// `ConversationModel.takeExpectedFromGateway` (`promotedHeldTurns[token]`), retained per
        /// redirect token so separate envelopes are consumed one promotion at a time and repeated
        /// identical steer text can never complete on the predecessor's reply.
        var heldRedirects: [PendingRedirect] = []
        /// Predecessor turn ids superseded by `.heldByHermes`, excluded from completion/adoption
        /// (including across live-to-stored persistence via `persistedTurnAliases`) yet still
        /// stoppable if the person cancels while the predecessor is still running.
        var heldPredecessorTurnIDs: Set<String> = []
        /// True ONLY when a delegation had no initial turn/queue id (`.submittedWithoutID`) and
        /// therefore needs text-based adoption; never true for explicit `.started(id)`,
        /// `.queued(uuid)`, or token-tracked `.heldByHermes` delegations.
        var allowTextAdoption = false
        var unrelatedLiveTurnIDs: Set<String> = []
        var preSubmitSettledIDs: Set<String> = []
        var cancelledTurnIDs: Set<String> = []
        var withdrawnQueuedIDs: Set<UUID> = []
        var withdrawnHeldTokens: Set<UUID> = []
        /// Gateway-held tokens whose consult was cancelled while Hermes still held the prompt
        /// behind another turn (Hermes has no withdraw-by-identity RPC for its queue). Preserved
        /// across consults so the instant a cancelled token promotes, the bridge stops that
        /// successor turn and discards its reply.
        var cancelledHeldTokens: Set<UUID> = []
        /// Provisional turn ids cancelled by THIS bridge/call, so unconfirmed-cancel notices are
        /// strictly scoped to the originating call and never re-emitted on later calls.
        var originatedCancelTurnIDs: Set<String> = []
        /// Provisional turn ids whose unconfirmed-cancel warning has already been reported.
        var reportedUnconfirmedCancelIDs: Set<String> = []
    }

    public private(set) var delegation = VoiceLiveDelegation()
    private var tracking = Tracking()

    /// Delegation/call id of the currently accepted task (never overwritten by a busy second ask or
    /// a steer).
    public var activeDelegationID: String? { tracking.activeDelegationID }
    /// Exact id of the streaming turn owned by the active delegation.
    public var ownedTurnID: String? { tracking.ownedTurnID }
    /// Most recent queued item id owned by the active delegation.
    public var ownedQueuedID: UUID? { tracking.ownedQueuedIDs.last }
    /// Every queued item id owned by the active delegation.
    public var ownedQueuedIDs: [UUID] { tracking.ownedQueuedIDs }
    /// Gateway-held tokens awaiting immediate stop on promotion after cancellation.
    public var cancelledHeldTokens: Set<UUID> { tracking.cancelledHeldTokens }

    public init() {}

    public var isConsultActive: Bool { delegation.consultActive }

    public mutating func reset() {
        delegation.reset()
        tracking = Tracking()
    }

    /// Handles a tool call (`ask_hermes`, `steer_hermes`, `cancel_hermes`) or GPT-Live delegation.
    /// Synchronously reconciles current redirect resolutions, queued-to-live promotions, and queue
    /// withdrawals before executing `steer_hermes` or `cancel_hermes` so a refused redirect's
    /// `queuedFallback` or a newly promoted ask is never missed when no stream event intervened.
    public mutating func handleToolCall(
        name: String, callID: String, arguments: JSONValue?,
        actions: any Actions, now: Date = .now
    ) {
        reconcileState(snapshot: actions.snapshot, actions: actions)
        if name != VoiceLiveDelegation.Tool.cancel.rawValue {
            _ = completeDeferredSettledIfUnblocked(actions: actions)
        }
        let proxy = HostProxy(tracking: tracking, candidateCallID: callID, actions: actions)
        delegation.handleToolCall(name: name, callID: callID, arguments: arguments, host: proxy, now: now)
        tracking = proxy.tracking
        // If `submitNewDelegation` started the turn synchronously, claim it now so an immediate
        // `steer_hermes` or `cancel_hermes` before the next `sync` knows the turn is running.
        if name == VoiceLiveDelegation.Tool.ask.rawValue, tracking.ownedTurnID != nil {
            let text = VoiceLiveDelegation.argument("request", in: arguments)
            if !text.isEmpty { _ = delegation.claimTurn(text) }
        }
    }

    /// Emits a 12-second throttled silent progress note for the active delegation.
    public mutating func narrateTool(_ toolName: String, actions: any Actions, now: Date = .now) {
        let proxy = HostProxy(tracking: tracking, candidateCallID: tracking.activeDelegationID ?? "", actions: actions)
        delegation.narrateTool(toolName, host: proxy, now: now)
        tracking = proxy.tracking
    }

    /// Fails an active consult (for example, when the session resets).
    public mutating func failActiveConsult(_ reason: String, actions: any Actions) {
        let redirectTurns = Set(tracking.pendingRedirects.map(\.turnID))
        if redirectTurns.isEmpty {
            actions.cancelOwnedRedirects(forTurnID: tracking.ownedTurnID,
                                         delegationID: tracking.activeDelegationID)
        } else {
            for turnID in redirectTurns {
                actions.cancelOwnedRedirects(forTurnID: turnID, delegationID: tracking.activeDelegationID)
            }
            if let owned = tracking.ownedTurnID, !redirectTurns.contains(owned) {
                actions.cancelOwnedRedirects(forTurnID: owned, delegationID: tracking.activeDelegationID)
            }
        }
        let proxy = HostProxy(tracking: tracking, candidateCallID: tracking.activeDelegationID ?? "", actions: actions)
        delegation.failActiveConsult(reason, host: proxy)
        tracking = proxy.tracking
        tracking.activeDelegationID = nil
        tracking.ownedTurnID = nil
        tracking.ownedQueuedIDs.removeAll()
        tracking.pendingRedirects.removeAll()
        tracking.pendingSettledTurn = nil
        tracking.heldRedirects.removeAll()
        tracking.heldPredecessorTurnIDs.removeAll()
        tracking.allowTextAdoption = false
    }

    /// Speaks a blocking prompt aloud while a delegation is active.
    public func notify(_ text: String, actions: any Actions) {
        let proxy = HostProxy(tracking: tracking, candidateCallID: tracking.activeDelegationID ?? "", actions: actions)
        delegation.notify(text, host: proxy)
    }

    /// Synchronously reconciles token-correlated redirect resolutions, exact-UUID queued-to-live
    /// promotions, and queue withdrawals against `snapshot`. Called both by `sync` and at the start
    /// of `handleToolCall` so `cancel_hermes` / `steer_hermes` never act on stale tracking.
    private mutating func reconcileState(snapshot: ConversationSnapshot, actions: any Actions) {
        // 0. If `ConversationModel.hermesTook` repurposed our provisional `"live-..."` turn id
        // (e.g. `prompt.submit` answered `.queuedBehindTurn` behind another device's running turn),
        // immediately retire `ownedTurnID`, mark that provisional id unrelated (NEVER a stoppable
        // `heldPredecessorTurnID`), and hand tracking to the correlated gateway-held token until
        // actual promotion or withdrawal.
        if let owned = tracking.ownedTurnID,
           let repurposed = snapshot.repurposedProvisionalTurns[owned] {
            tracking.ownedTurnID = nil
            tracking.preSubmitSettledIDs.insert(owned)
            tracking.heldPredecessorTurnIDs.remove(owned)
            if repurposed.isRemoteTurn {
                tracking.unrelatedLiveTurnIDs.insert(owned)
            }
            tracking.allowTextAdoption = false
            if let token = repurposed.heldToken {
                if !tracking.withdrawnHeldTokens.contains(token),
                   !tracking.heldRedirects.contains(where: { $0.token == token }) {
                    tracking.heldRedirects.append(.init(token: token, turnID: owned, text: repurposed.text))
                }
            } else if delegation.consultActive,
                      tracking.ownedQueuedIDs.isEmpty,
                      tracking.pendingRedirects.isEmpty,
                      tracking.heldRedirects.isEmpty {
                let reason = repurposed.isRemoteTurn
                    ? "Hermes was busy with another turn."
                    : "The task was stopped."
                failActiveConsult(reason, actions: actions)
            }
        }

        // 0b. If a provisional turn was cancelled BEFORE its delayed `.queuedBehindTurn` answer
        // arrived, preserve its gateway-held token in `cancelledHeldTokens` (and persist the stop
        // intent in the conversation across hang-up) so we stop it the instant it promotes.
        transferCancelledProvisionalTurns(snapshot: snapshot, actions: actions)

        // 0b2. If a lost submit receipt failed closed on a pending voice Cancel originated by THIS
        // call, explicitly tell the live voice model once and consume it at the conversation level
        // so later calls in the same chat never replay stale cancel failures.
        reportUnconfirmedCancels(snapshot: snapshot, actions: actions)

        // 0c. Early pass for gateway-held promotions so a carried pre-receipt steer whose held ask
        // already promoted resolves against the promoted successor turn in step 1 below instead of
        // leaving the consumed held entry behind.
        promoteNextHeldRedirect(snapshot: snapshot)

        // 1. Reconcile every pending owned voice `session.redirect` strictly by its unique UUID
        // token FIRST so typed redirects (which never carry a voice token) can never spend or
        // collide with voice tracking, and any `.queuedFallback` that already promoted is picked
        // up immediately in step 2 below.
        if delegation.consultActive, !tracking.pendingRedirects.isEmpty {
            var stillPending: [PendingRedirect] = []
            for entry in tracking.pendingRedirects {
                guard let resolution = snapshot.redirectResolutions[entry.token] else {
                    stillPending.append(entry)
                    continue
                }
                let oldID = entry.turnID
                let previousOwned = tracking.ownedTurnID
                switch resolution {
                case .succeeded(let successorID):
                    tracking.preSubmitSettledIDs.insert(oldID)
                    if let previousOwned, previousOwned != successorID {
                        tracking.preSubmitSettledIDs.insert(previousOwned)
                    }
                    tracking.pendingSettledTurn = nil
                    tracking.ownedTurnID = successorID
                    tracking.allowTextAdoption = false
                    delegation.markStarted()
                    if snapshot.liveTurnID == successorID, let text = snapshot.liveUserText {
                        _ = delegation.claimTurn(text)
                    }
                case .stayedOnSameTurn:
                    if tracking.ownedTurnID == nil, snapshot.liveTurnID == oldID {
                        tracking.ownedTurnID = oldID
                        tracking.pendingSettledTurn = nil
                    }
                    tracking.allowTextAdoption = false
                    delegation.markStarted()
                case .queuedFallback(let qid):
                    tracking.preSubmitSettledIDs.insert(oldID)
                    if let previousOwned {
                        tracking.preSubmitSettledIDs.insert(previousOwned)
                    }
                    tracking.pendingSettledTurn = nil
                    // Keep `ownedTurnID = oldID` while the old turn is still live so a cancel
                    // stops BOTH the running old turn AND withdraws every queued fallback.
                    if tracking.ownedTurnID == oldID, snapshot.liveTurnID != oldID {
                        tracking.ownedTurnID = nil
                    }
                    tracking.allowTextAdoption = false
                    if !tracking.ownedQueuedIDs.contains(qid), !tracking.withdrawnQueuedIDs.contains(qid) {
                        tracking.ownedQueuedIDs.append(qid)
                    }
                case .heldByHermes:
                    tracking.preSubmitSettledIDs.insert(oldID)
                    tracking.unrelatedLiveTurnIDs.insert(oldID)
                    tracking.heldPredecessorTurnIDs.insert(oldID)
                    if let previousOwned {
                        tracking.preSubmitSettledIDs.insert(previousOwned)
                        tracking.unrelatedLiveTurnIDs.insert(previousOwned)
                        tracking.heldPredecessorTurnIDs.insert(previousOwned)
                    }
                    tracking.pendingSettledTurn = nil
                    if tracking.ownedTurnID == oldID || tracking.ownedTurnID == previousOwned {
                        tracking.ownedTurnID = nil
                    }
                    if !tracking.heldRedirects.contains(where: { $0.token == entry.token }),
                       !tracking.withdrawnHeldTokens.contains(entry.token) {
                        tracking.heldRedirects.append(entry)
                    }
                    tracking.allowTextAdoption = false
                case .dropped:
                    // Acknowledged steer could not be applied (e.g. lost-receipt fail-closed or
                    // withdrawn held ask): explicitly notify the live voice model instead of
                    // silently dropping the change. If no successor/fallback or other pending
                    // redirect remains, any stashed `pendingSettledTurn` can also complete cleanly.
                    actions.systemNote(
                        "Status (do not read out): the change could not be applied to Hermes: \(entry.text)",
                        delegationID: tracking.activeDelegationID
                    )
                }
            }
            tracking.pendingRedirects = stillPending
        }

        // 2. Promote an owned queued item ONLY when `ConversationModel` reports that exact
        // queued id became a turn (either live now via `promotedFromQueuedID` or recorded through
        // settlement in `promotedQueuedTurns`), never claiming an unrelated typed turn of equal text.
        for qid in tracking.ownedQueuedIDs {
            if let promoted = snapshot.promotedFromQueuedID, promoted == qid, let liveID = snapshot.liveTurnID {
                tracking.ownedQueuedIDs.removeAll { $0 == qid }
                tracking.ownedTurnID = liveID
                tracking.pendingSettledTurn = nil
                tracking.allowTextAdoption = false
                delegation.markStarted()
                if let text = snapshot.liveUserText {
                    _ = delegation.claimTurn(text)
                }
                break
            }
            if let promotedTurnID = snapshot.promotedQueuedTurns[qid] {
                tracking.ownedQueuedIDs.removeAll { $0 == qid }
                tracking.ownedTurnID = promotedTurnID
                tracking.pendingSettledTurn = nil
                tracking.allowTextAdoption = false
                delegation.markStarted()
                if snapshot.liveTurnID == promotedTurnID, let text = snapshot.liveUserText {
                    _ = delegation.claimTurn(text)
                }
                break
            }
        }

        // 2b. Promote a gateway-held voice redirect strictly by its `promotedHeldTurns[token]`
        // mapping from `ConversationModel.takeExpectedFromGateway`. Runs here (not only in `sync`)
        // so an immediate `cancel_hermes` before the async observer runs stops the exact promoted
        // successor turn, and consumes ONLY entries sharing that promoted turn so separate later
        // held envelopes stay tracked.
        promoteNextHeldRedirect(snapshot: snapshot)

        // 2c. Stop any previously cancelled gateway-held ask/correction the instant Hermes promotes
        // it into a live turn, and mark its successor cancelled so its reply is always discarded.
        if !tracking.cancelledHeldTokens.isEmpty {
            var remaining: Set<UUID> = []
            for token in tracking.cancelledHeldTokens {
                if snapshot.withdrawnHeldTokens.contains(token) {
                    tracking.withdrawnHeldTokens.insert(token)
                    continue
                }
                if let successorID = snapshot.promotedHeldTurns[token] {
                    tracking.cancelledTurnIDs.insert(successorID)
                    tracking.originatedCancelTurnIDs.insert(successorID)
                    tracking.preSubmitSettledIDs.insert(successorID)
                    if snapshot.liveTurnID == successorID {
                        actions.stopOwnedTurn(id: successorID)
                    }
                    continue
                }
                remaining.insert(token)
            }
            tracking.cancelledHeldTokens = remaining
        }

        // 3. Any owned queued id that left `queuedIDs` without explicit promotion (or appears in
        // `withdrawnQueuedIDs`) was removed by the person from Up Next. Record withdrawal and, if
        // no owned work remains, end the consult cleanly so a later identical typed message
        // (streaming or fast-settled) can never inherit voice ownership.
        let removedQueued = tracking.ownedQueuedIDs.filter {
            snapshot.withdrawnQueuedIDs.contains($0) || !snapshot.queuedIDs.contains($0)
        }
        if !removedQueued.isEmpty {
            tracking.ownedQueuedIDs.removeAll { removedQueued.contains($0) }
            tracking.withdrawnQueuedIDs.formUnion(removedQueued)
            if delegation.consultActive,
               tracking.ownedTurnID == nil,
               tracking.ownedQueuedIDs.isEmpty,
               tracking.pendingRedirects.isEmpty,
               tracking.heldRedirects.isEmpty {
                actions.cancelOwnedRedirects(forTurnID: nil, delegationID: tracking.activeDelegationID)
                delegation.reset()
                tracking.activeDelegationID = nil
                tracking.pendingSettledTurn = nil
                tracking.heldRedirects.removeAll()
                tracking.heldPredecessorTurnIDs.removeAll()
                tracking.allowTextAdoption = false
            }
        }

        // 3b. Any gateway-held voice redirect purged without running (for example, Chat Stop on a
        // legacy dispatcher moving it back to paused Up Next via `giveBackClearedByStop`) releases
        // its held slot. When no owned live turn, queued item, pending redirect, or remaining held
        // entry survives, fail the consult cleanly without speaking any partial reply.
        let removedHeld = tracking.heldRedirects.filter { snapshot.withdrawnHeldTokens.contains($0.token) }
        if !removedHeld.isEmpty {
            let removedTokens = Set(removedHeld.map(\.token))
            tracking.heldRedirects.removeAll { removedTokens.contains($0.token) }
            tracking.withdrawnHeldTokens.formUnion(removedTokens)
            if delegation.consultActive,
               tracking.ownedTurnID == nil,
               tracking.ownedQueuedIDs.isEmpty,
               tracking.pendingRedirects.isEmpty,
               tracking.heldRedirects.isEmpty {
                failActiveConsult("The task was stopped.", actions: actions)
            }
        }
    }

    /// Promotes the next gateway-held voice redirect envelope recorded in `snapshot.promotedHeldTurns`
    /// once no earlier owned turn is currently active, consuming ONLY entries that share that
    /// promoted turn id so subsequent separate held envelopes remain tracked.
    private mutating func promoteNextHeldRedirect(snapshot: ConversationSnapshot) {
        guard delegation.consultActive,
              tracking.ownedTurnID == nil,
              !tracking.heldRedirects.isEmpty else { return }
        guard let firstPromoted = tracking.heldRedirects.first(where: { snapshot.promotedHeldTurns[$0.token] != nil }),
              let promotedTurnID = snapshot.promotedHeldTurns[firstPromoted.token] else { return }
        tracking.heldRedirects.removeAll { snapshot.promotedHeldTurns[$0.token] == promotedTurnID }
        tracking.ownedTurnID = promotedTurnID
        tracking.pendingSettledTurn = nil
        tracking.allowTextAdoption = false
        delegation.markStarted()
        if snapshot.liveTurnID == promotedTurnID, let text = snapshot.liveUserText {
            _ = delegation.claimTurn(text)
        }
    }

    private func contains(_ ids: Set<String>, settled: SettledTurn, in snapshot: ConversationSnapshot) -> Bool {
        if ids.contains(settled.id) { return true }
        if let alias = snapshot.persistedTurnAliases[settled.id], ids.contains(alias) { return true }
        return false
    }

    private func matchesOwned(_ owned: String, settled: SettledTurn, in snapshot: ConversationSnapshot) -> Bool {
        settled.id == owned || snapshot.persistedTurnAliases[settled.id] == owned
    }

    /// Completes a stashed `pendingSettledTurn` once all pending redirects have resolved without
    /// producing a successor turn, queued fallback, or held follow-up, so waiting can never hang.
    private mutating func completeDeferredSettledIfUnblocked(actions: any Actions) -> Bool {
        guard delegation.consultActive,
              tracking.ownedTurnID == nil,
              tracking.ownedQueuedIDs.isEmpty,
              tracking.pendingRedirects.isEmpty,
              tracking.heldRedirects.isEmpty,
              !tracking.allowTextAdoption,
              let deferred = tracking.pendingSettledTurn else { return false }
        tracking.pendingSettledTurn = nil
        if deferred.wasInterrupted {
            failActiveConsult("The task was stopped.", actions: actions)
            return true
        }
        return complete(settled: deferred, actions: actions)
    }

    /// Transfers any cancelled provisional turn id whose delayed busy receipt appears in
    /// `snapshot.repurposedProvisionalTurns` into `cancelledHeldTokens` (and persists the stop
    /// intent in the conversation across hang-up). Must run BEFORE settled-turn cleanup so a
    /// snapshot carrying both the provisional row and `repurposedProvisionalTurns` never loses
    /// the pending cancellation.
    private mutating func transferCancelledProvisionalTurns(snapshot: ConversationSnapshot, actions: any Actions) {
        guard !tracking.cancelledTurnIDs.isEmpty else { return }
        for cancelledID in tracking.cancelledTurnIDs {
            if let repurposed = snapshot.repurposedProvisionalTurns[cancelledID],
               let token = repurposed.heldToken,
               !tracking.withdrawnHeldTokens.contains(token),
               snapshot.promotedHeldTurns[token] == nil || !tracking.cancelledTurnIDs.contains(snapshot.promotedHeldTurns[token] ?? "") {
                if tracking.cancelledHeldTokens.insert(token).inserted {
                    actions.markHeldTokenCancelled(token)
                }
            }
        }
    }

    private mutating func reportUnconfirmedCancels(snapshot: ConversationSnapshot, actions: any Actions) {
        guard !snapshot.unconfirmedCancelledTurnIDs.isEmpty, !tracking.originatedCancelTurnIDs.isEmpty else { return }
        for turnID in snapshot.unconfirmedCancelledTurnIDs
        where tracking.originatedCancelTurnIDs.contains(turnID)
            && !tracking.reportedUnconfirmedCancelIDs.contains(turnID) {
            tracking.reportedUnconfirmedCancelIDs.insert(turnID)
            tracking.cancelledTurnIDs.remove(turnID)
            tracking.unrelatedLiveTurnIDs.insert(turnID)
            actions.consumeUnconfirmedCancel(turnID: turnID)
            actions.systemNote(
                "Status (do not read out): could not confirm whether Hermes stopped the previous task after reconnecting.",
                delegationID: tracking.activeDelegationID
            )
        }
    }

    private func isCurrentlyLive(_ settled: SettledTurn, in snapshot: ConversationSnapshot) -> Bool {
        guard let liveID = snapshot.liveTurnID else { return false }
        return settled.id == liveID || snapshot.persistedTurnAliases[settled.id] == liveID
    }

    /// Reconciles the bridge against the latest conversation snapshot.
    /// Returns `true` when a delegated turn completed and was handled by the bridge (the caller
    /// must not speak or post it through its own fallback path).
    @discardableResult
    public mutating func sync(snapshot: ConversationSnapshot, actions: any Actions) -> Bool {
        var swallowedCancelledTurn = false

        // 0. Always transfer cancelled provisional turns into `cancelledHeldTokens` and report any
        // call-scoped unconfirmed-cancel failures BEFORE `settledTurns` cleanup so a snapshot that
        // includes both the provisional assistant row and recovery metadata never loses them.
        transferCancelledProvisionalTurns(snapshot: snapshot, actions: actions)
        reportUnconfirmedCancels(snapshot: snapshot, actions: actions)

        // 1. Clean up cancelled owned turns once they truly settle (never wiping an ID while it
        // is still the live streaming row, and never clobbering a newer active ask).
        if !tracking.cancelledTurnIDs.isEmpty {
            for settled in snapshot.settledTurns where contains(tracking.cancelledTurnIDs, settled: settled, in: snapshot) {
                if isCurrentlyLive(settled, in: snapshot) { continue }
                tracking.cancelledTurnIDs.remove(settled.id)
                if let alias = snapshot.persistedTurnAliases[settled.id] {
                    tracking.cancelledTurnIDs.remove(alias)
                }
                swallowedCancelledTurn = true
                if !delegation.consultActive {
                    let proxy = HostProxy(tracking: tracking, candidateCallID: tracking.activeDelegationID ?? "", actions: actions)
                    // Only uses up the cancelled task: its reply is never said.
                    _ = delegation.turnCompleted(message: settled.userText, response: "",
                                                 interrupted: true, host: proxy)
                    tracking = proxy.tracking
                }
            }
        }

        reconcileState(snapshot: snapshot, actions: actions)

        // 1b. If step 2c promoted a cancelled gateway-held successor that already settled in this
        // same snapshot, swallow it now so its reply is never spoken by fallback paths. Never
        // wipe a cancelled ID while it is still the active live turn row.
        if !tracking.cancelledTurnIDs.isEmpty {
            for settled in snapshot.settledTurns where contains(tracking.cancelledTurnIDs, settled: settled, in: snapshot) {
                if isCurrentlyLive(settled, in: snapshot) { continue }
                tracking.cancelledTurnIDs.remove(settled.id)
                if let alias = snapshot.persistedTurnAliases[settled.id] {
                    tracking.cancelledTurnIDs.remove(alias)
                }
                swallowedCancelledTurn = true
            }
        }

        guard delegation.consultActive else { return swallowedCancelledTurn }

        // 2. If an earlier turn settled while redirects were pending and every pending redirect
        // resolved to `.dropped` / `.stayedOnSameTurn` with no successor or fallback, complete now.
        if completeDeferredSettledIfUnblocked(actions: actions) {
            return true
        }

        // 3. Adopt a newly streaming owned turn ONLY when `allowTextAdoption` is active (meaning
        // the submit had no explicit id), with no queued items, pending redirects, or held
        // redirects waiting, and never an unrelated pre-existing, predecessor, or cancelled turn.
        if tracking.allowTextAdoption,
           tracking.ownedTurnID == nil,
           tracking.ownedQueuedIDs.isEmpty,
           tracking.pendingRedirects.isEmpty,
           tracking.heldRedirects.isEmpty,
           let liveID = snapshot.liveTurnID,
           !tracking.unrelatedLiveTurnIDs.contains(liveID),
           !tracking.heldPredecessorTurnIDs.contains(liveID),
           !tracking.cancelledTurnIDs.contains(liveID),
           let liveText = snapshot.liveUserText,
           delegation.claimTurn(liveText) {
            tracking.ownedTurnID = liveID
            tracking.allowTextAdoption = false
        }

        // 4. If our owned turn is still live, keep waiting.
        if let owned = tracking.ownedTurnID, snapshot.liveTurnID == owned {
            return false
        }

        // 5. Check whether our owned turn settled (either under its own id, via its persisted
        // live-to-stored alias, or by text only when no alias was recorded for a `"live-"` id).
        while let owned = tracking.ownedTurnID {
            if snapshot.liveTurnID == owned { return false }
            let matched = snapshot.settledTurns.last(where: { matchesOwned(owned, settled: $0, in: snapshot) })
                ?? (snapshot.liveTurnID == nil && owned.hasPrefix("live-") && !snapshot.persistedTurnAliases.values.contains(owned)
                    ? snapshot.settledTurns.last(where: {
                        !contains(tracking.preSubmitSettledIDs, settled: $0, in: snapshot)
                            && !contains(tracking.cancelledTurnIDs, settled: $0, in: snapshot)
                            && !contains(tracking.heldPredecessorTurnIDs, settled: $0, in: snapshot)
                            && delegation.ownsTurn($0.userText)
                    })
                    : nil)
            guard let settled = matched else { break }
            // If any owned voice redirect is still pending (whether the turn settled normally
            // OR was interrupted), a refused redirect queued a fallback turn, or Hermes still
            // holds a separate redirect envelope, retain ownership so the earlier turn never
            // finishes the consult early.
            let hasPendingRedirect = !tracking.pendingRedirects.isEmpty
            let hasHeldRedirect = !tracking.heldRedirects.isEmpty
            if hasPendingRedirect || !tracking.ownedQueuedIDs.isEmpty || hasHeldRedirect {
                tracking.preSubmitSettledIDs.insert(settled.id)
                if let alias = snapshot.persistedTurnAliases[settled.id] {
                    tracking.preSubmitSettledIDs.insert(alias)
                }
                tracking.ownedTurnID = nil
                if hasPendingRedirect && tracking.ownedQueuedIDs.isEmpty && !hasHeldRedirect {
                    tracking.pendingSettledTurn = settled
                }
                // Advance immediately if another separate held envelope already promoted in this snapshot.
                if hasHeldRedirect {
                    promoteNextHeldRedirect(snapshot: snapshot)
                    if tracking.ownedTurnID != nil { continue }
                }
                return false
            }
            // Direct Chat Stop (or external interruption) with no pending steer/fallback/held
            // successor is terminal: clear the consult without speaking a partial reply.
            if settled.wasInterrupted {
                failActiveConsult("The task was stopped.", actions: actions)
                return true
            }
            return complete(settled: settled, actions: actions)
        }

        // 6. Fast settled reply: our submit returned `.submittedWithoutID` and finished before we
        // ever observed it streaming. Never enabled for explicit-id, withdrawn queued, or
        // token-tracked `.heldByHermes` delegations.
        if tracking.allowTextAdoption,
           tracking.ownedTurnID == nil,
           tracking.ownedQueuedIDs.isEmpty,
           tracking.pendingRedirects.isEmpty,
           tracking.heldRedirects.isEmpty {
            if let fast = snapshot.settledTurns.last(where: {
                !contains(tracking.preSubmitSettledIDs, settled: $0, in: snapshot)
                    && !contains(tracking.cancelledTurnIDs, settled: $0, in: snapshot)
                    && !contains(tracking.heldPredecessorTurnIDs, settled: $0, in: snapshot)
                    && delegation.ownsTurn($0.userText)
            }) {
                tracking.allowTextAdoption = false
                if fast.wasInterrupted {
                    failActiveConsult("The task was stopped.", actions: actions)
                    return true
                }
                _ = delegation.claimTurn(fast.userText)
                return complete(settled: fast, actions: actions)
            }
        }

        return false
    }

    private mutating func complete(settled: SettledTurn, actions: any Actions) -> Bool {
        let finishingDelegationID = tracking.activeDelegationID
        let proxy = HostProxy(tracking: tracking, candidateCallID: finishingDelegationID ?? "", actions: actions)
        let handled = delegation.turnCompleted(
            message: settled.userText,
            response: actions.spokenReply(for: settled.answer),
            interrupted: settled.wasInterrupted,
            host: proxy
        )
        tracking = proxy.tracking
        if handled {
            actions.cancelOwnedRedirects(forTurnID: nil, delegationID: finishingDelegationID)
            tracking.activeDelegationID = nil
            tracking.ownedTurnID = nil
            tracking.ownedQueuedIDs.removeAll()
            tracking.pendingRedirects.removeAll()
            tracking.pendingSettledTurn = nil
            tracking.heldRedirects.removeAll()
            tracking.heldPredecessorTurnIDs.removeAll()
            tracking.allowTextAdoption = false
        } else if delegation.consultActive, !settled.wasInterrupted, !delegation.ownsTurn(settled.userText) {
            // Defense-in-depth: a positively owned turn settled, yet its stored user text still
            // failed ownership matching (for example, gateway-side rewriting). Terminate cleanly
            // instead of stranding `consultActive == true` forever on the same settled id.
            failActiveConsult("Hermes finished the task, but the reply did not match the request.", actions: actions)
            return true
        }
        return handled
    }

    /// Adapter conforming to `VoiceLiveDelegationHost` for a single mutating operation.
    private final class HostProxy: VoiceLiveDelegationHost {
        var tracking: Tracking
        let candidateCallID: String
        let actions: any Actions
        var pendingSteer = false

        init(tracking: Tracking, candidateCallID: String, actions: any Actions) {
            self.tracking = tracking
            self.candidateCallID = candidateCallID
            self.actions = actions
        }

        var isBusy: Bool {
            if !tracking.pendingRedirects.isEmpty || !tracking.heldRedirects.isEmpty { return true }
            guard let owned = tracking.ownedTurnID else { return false }
            return actions.snapshot.liveTurnID == owned
        }

        var isQueueEmpty: Bool {
            tracking.ownedQueuedIDs.allSatisfy { !actions.snapshot.queuedIDs.contains($0) }
        }

        var isAlive: Bool { actions.isVoiceAlive }
        var lastResponseSpoke: Bool { actions.lastResponseSpoke }

        func submit(_ task: String) -> Bool {
            let isSteer = pendingSteer
            if pendingSteer {
                pendingSteer = false
                if let owned = tracking.ownedTurnID, actions.snapshot.liveTurnID == owned {
                    switch actions.redirectOwnedTurn(id: owned, delegationID: tracking.activeDelegationID, text: task, aside: .live) {
                    case .redirected(let token, let successorID):
                        if let successorID {
                            tracking.preSubmitSettledIDs.insert(owned)
                            tracking.ownedTurnID = successorID
                            tracking.pendingSettledTurn = nil
                        } else {
                            tracking.pendingRedirects.append(.init(token: token, turnID: owned, text: task))
                        }
                        tracking.allowTextAdoption = false
                        return true
                    case .rejected:
                        return false
                    }
                }
                // Steer while our ask is still queued behind an unrelated turn: update the owned
                // queued entry in place so no orphaned earlier ask remains in the queue and the
                // accepted ask's `activeDelegationID` stays intact.
                if let queuedID = tracking.ownedQueuedIDs.last(where: { actions.snapshot.queuedIDs.contains($0) }),
                   actions.updateOwnedQueued(id: queuedID, text: task, aside: .live) {
                    return true
                }
            }
            let snap = actions.snapshot
            tracking.preSubmitSettledIDs.formUnion(snap.settledTurns.map(\.id))
            if let currentLive = snap.liveTurnID,
               currentLive != tracking.ownedTurnID,
               !tracking.heldPredecessorTurnIDs.contains(currentLive) {
                tracking.unrelatedLiveTurnIDs.insert(currentLive)
            }
            switch actions.submitNewDelegation(task, aside: .live) {
            case .started(let turnID):
                tracking.ownedTurnID = turnID
                tracking.pendingSettledTurn = nil
                tracking.allowTextAdoption = false
                if !isSteer {
                    tracking.ownedQueuedIDs.removeAll()
                    tracking.activeDelegationID = candidateCallID
                    tracking.pendingRedirects.removeAll()
                    tracking.heldRedirects.removeAll()
                    tracking.heldPredecessorTurnIDs.removeAll()
                }
                return true
            case .queued(let queuedID):
                tracking.pendingSettledTurn = nil
                tracking.allowTextAdoption = false
                if !isSteer {
                    tracking.ownedQueuedIDs = [queuedID]
                    tracking.activeDelegationID = candidateCallID
                    tracking.pendingRedirects.removeAll()
                    tracking.heldRedirects.removeAll()
                    tracking.heldPredecessorTurnIDs.removeAll()
                } else if !tracking.ownedQueuedIDs.contains(queuedID) {
                    // Fallback steer that queued a second entry: retain ALL owned queued ids,
                    // preserve existing heldRedirects / heldPredecessorTurnIDs, and keep the
                    // accepted ask's `activeDelegationID`.
                    tracking.ownedQueuedIDs.append(queuedID)
                }
                tracking.ownedTurnID = nil
                return true
            case .submittedWithoutID:
                tracking.ownedTurnID = nil
                tracking.pendingSettledTurn = nil
                tracking.allowTextAdoption = true
                if !isSteer {
                    tracking.ownedQueuedIDs.removeAll()
                    tracking.activeDelegationID = candidateCallID
                    tracking.pendingRedirects.removeAll()
                    tracking.heldRedirects.removeAll()
                    tracking.heldPredecessorTurnIDs.removeAll()
                }
                return true
            case .rejected:
                return false
            }
        }

        func interrupt() {
            // On a steer that uses gateway `session.redirect`, do NOT send a separate stop first.
            if pendingSteer && actions.supportsGatewayRedirect { return }
            if let owned = tracking.ownedTurnID {
                actions.stopOwnedTurn(id: owned)
                if pendingSteer {
                    tracking.preSubmitSettledIDs.insert(owned)
                } else {
                    tracking.cancelledTurnIDs.insert(owned)
                    tracking.originatedCancelTurnIDs.insert(owned)
                    tracking.ownedTurnID = nil
                }
                return
            }
            if !pendingSteer,
               let liveID = actions.snapshot.liveTurnID,
               tracking.heldPredecessorTurnIDs.contains(liveID) {
                actions.stopOwnedTurn(id: liveID)
                tracking.cancelledTurnIDs.insert(liveID)
                tracking.originatedCancelTurnIDs.insert(liveID)
            }
        }

        func withdraw(_ texts: [String]) {
            for qid in tracking.ownedQueuedIDs {
                actions.withdrawOwnedQueued(id: qid)
            }
            tracking.ownedQueuedIDs.removeAll()
        }

        func sendToolOutput(callID: String, output: JSONValue, respond: Bool) {
            actions.sendToolOutput(callID: callID, output: output, respond: respond)
        }

        func systemNote(_ text: String) {
            actions.systemNote(text, delegationID: tracking.activeDelegationID)
        }

        func speakVerbatim(_ text: String) -> Bool {
            actions.speakVerbatim(text, delegationID: tracking.activeDelegationID)
        }

        func delegationEvent(_ event: VoiceLiveDelegation.Event, text: String) {
            switch event {
            case .ask:
                // Already recorded when submit succeeded.
                break
            case .steer:
                pendingSteer = true
            case .cancel:
                let redirectTurns = Set(tracking.pendingRedirects.map(\.turnID))
                if redirectTurns.isEmpty {
                    actions.cancelOwnedRedirects(forTurnID: tracking.ownedTurnID,
                                                 delegationID: tracking.activeDelegationID)
                } else {
                    for turnID in redirectTurns {
                        actions.cancelOwnedRedirects(forTurnID: turnID, delegationID: tracking.activeDelegationID)
                        tracking.cancelledTurnIDs.insert(turnID)
                        tracking.originatedCancelTurnIDs.insert(turnID)
                    }
                    if let owned = tracking.ownedTurnID, !redirectTurns.contains(owned) {
                        actions.cancelOwnedRedirects(forTurnID: owned, delegationID: tracking.activeDelegationID)
                    }
                }
                if let owned = tracking.ownedTurnID {
                    tracking.cancelledTurnIDs.insert(owned)
                    tracking.originatedCancelTurnIDs.insert(owned)
                }
                // Preserve any gateway-held ask/correction tokens that Hermes cannot withdraw by
                // identity yet so we stop them the instant they promote into a live turn.
                let unwithdrawableTokens = tracking.heldRedirects.map(\.token).filter {
                    !tracking.withdrawnHeldTokens.contains($0)
                }
                if !unwithdrawableTokens.isEmpty {
                    tracking.cancelledHeldTokens.formUnion(unwithdrawableTokens)
                    for token in unwithdrawableTokens {
                        actions.markHeldTokenCancelled(token)
                    }
                    unwithdrawableHeldCancelNote = "Hermes already queued that ask behind another turn and can't withdraw it yet; it will be stopped as soon as it starts."
                }
                tracking.ownedTurnID = nil
                tracking.ownedQueuedIDs.removeAll()
                tracking.pendingRedirects.removeAll()
                tracking.pendingSettledTurn = nil
                tracking.heldRedirects.removeAll()
                tracking.heldPredecessorTurnIDs.removeAll()
                tracking.activeDelegationID = nil
                tracking.allowTextAdoption = false
            }
        }

        var unwithdrawableHeldCancelNote: String?
    }
}

/// Generation guard for async call startup & Hermes Voice fallback (`TalkSession`).
/// Prevents a suspended start or fallback (for example awaiting `gatewayTranscription`) from
/// acquiring audio after hang-up or a superseded restart.
public struct CallStartGuard: Sendable, Equatable {
    public private(set) var generation: UInt64 = 0
    public private(set) var isEnded = false

    public init() {}

    public mutating func beginStart() -> UInt64 {
        generation &+= 1
        isEnded = false
        return generation
    }

    public mutating func endCall() {
        generation &+= 1
        isEnded = true
    }

    public func isCurrent(_ token: UInt64) -> Bool {
        !isEnded && token == generation
    }
}

/// Pure completion guard for in-flight `session.redirect` tasks (`App/Model/ConversationModel.swift`).
///
/// Binds redirect completion strictly to its original `(turnID, runtime, delegationID)` so:
/// 1. Cancelling a turn or delegation BEFORE `correctionGeneration` resolves (`CancellationError` →
///    `SteerOutcome.nextMessage`) drops the cancelled redirect instead of enqueuing and draining it.
/// 2. A late successful redirect after cancel or after another typed turn started NEVER calls
///    `changeCourse` or `addSteer` on a different live turn.
public enum LiveRedirectGuard {
    public struct Pending: Sendable, Equatable {
        public var id: UUID
        public var turnID: String
        public var runtime: String
        public var delegationID: String?
        public var isDelegatedVoice: Bool

        public init(id: UUID = UUID(), turnID: String, runtime: String,
                    delegationID: String? = nil, isDelegatedVoice: Bool = false) {
            self.id = id
            self.turnID = turnID
            self.runtime = runtime
            self.delegationID = delegationID
            self.isDelegatedVoice = isDelegatedVoice
        }
    }

    public enum Action: Sendable, Equatable {
        case drop
        case addSteer(answerLost: Bool, targetTurnID: String)
        case reconcileSupersededTurn(capturedTurnID: String, answerLost: Bool)
        case changeCourse
        case holdOnGateway
        case enqueueFallback
    }

    /// Outcome of reconciling a typed redirect whose RPC returned after its captured turn A
    /// started stopping, finished, or was superseded by a different live turn B.
    public enum SupersededReconciliation: Sendable, Equatable {
        /// Stored transcript already recorded the redirect on turn A; do not add a bubble or replay.
        case alreadyInTranscript
        /// Captured turn A is still on screen (stopping/finishing); keep waiting on A's exact
        /// `turnID` so `settleSteers` reconciles it against A's final transcript.
        case waitForCapturedTurn(turnID: String)
        /// Captured turn A ended or live moved to a different turn B; record missed/unattributed on
        /// A's `turnID` (never B's) so B's events never arm or mark it read and nothing replays.
        case recordMissed(turnID: String)
    }

    /// Strictly requires a waiting record bound to the exact live turn before arming or marking it
    /// read, so a steer/redirect captured on turn A can never be attributed into turn B.
    public static func canAttributeSteer(
        isWaiting: Bool,
        recordTurnID: String?,
        liveTurnID: String
    ) -> Bool {
        isWaiting && recordTurnID == liveTurnID
    }

    /// Reconciles a late or uncertain typed redirect against its captured turn A's identity and
    /// stored transcript without ever arming or replaying it on a newer live turn B.
    public static func reconcileSuperseded(
        text: String,
        capturedTurnID: String,
        currentLiveTurnID: String?,
        storedSteersForCapturedTurn: Set<String>,
        storedUserMessagesAfterBaseline: Set<String>
    ) -> SupersededReconciliation {
        if storedSteersForCapturedTurn.contains(text) || storedUserMessagesAfterBaseline.contains(text) {
            return .alreadyInTranscript
        }
        if currentLiveTurnID == capturedTurnID {
            return .waitForCapturedTurn(turnID: capturedTurnID)
        }
        return .recordMissed(turnID: capturedTurnID)
    }

    /// Which pending redirects a stop or cancel operation should cancel. Voice cancel (`voiceOnly: true`)
    /// cancels ONLY delegated voice redirects matching the turn/delegation so a concurrent typed
    /// `Redirect` is never discarded when Talk stops a delegated turn.
    public static func shouldCancel(
        pending: Pending,
        forTurnID turnID: String?,
        delegationID: String?,
        voiceOnly: Bool
    ) -> Bool {
        if voiceOnly && !pending.isDelegatedVoice { return false }
        let matchesTurn = turnID != nil && pending.turnID == turnID
        let matchesDelegation = delegationID != nil && pending.delegationID == delegationID
        return matchesTurn || matchesDelegation
    }

    /// Builds fallback `VoiceTurn` metadata strictly for voice-originated redirects (`isDelegatedVoice`
    /// or an explicit `aside`). Typed redirects always return `nil` so an Up Next fallback never
    /// inherits a running spoken turn's `voice_context` or `isVoiceTurn` flag.
    public static func fallbackVoice(
        isDelegatedVoice: Bool,
        existingVoice: VoiceTurn?,
        aside: VoiceAside?
    ) -> VoiceTurn? {
        guard isDelegatedVoice || aside != nil else { return nil }
        if let aside {
            return VoiceTurn(
                isVoiceTurn: existingVoice?.isVoiceTurn ?? false,
                context: existingVoice?.context ?? "",
                aside: aside
            )
        }
        return existingVoice
    }

    /// True only when an in-flight redirect is still allowed to transmit a wire frame on the
    /// socket right now (not cancelled, still on the same runtime and active owned turn, and still
    /// matching the active voice delegation when delegated).
    public static func canDispatch(
        wasCancelled: Bool,
        pending: Pending,
        currentLiveTurnID: String?,
        currentLiveIsFinished: Bool,
        currentRuntime: String?,
        activeDelegationID: String?,
        isStopping: Bool
    ) -> Bool {
        guard !wasCancelled, !isStopping, currentRuntime == pending.runtime else { return false }
        if pending.isDelegatedVoice, pending.delegationID != activeDelegationID {
            return false
        }
        return currentLiveTurnID == pending.turnID && !currentLiveIsFinished
    }

    public static func resolve(
        outcome: SteerOutcome,
        wasCancelled: Bool,
        pending: Pending,
        currentLiveTurnID: String?,
        currentLiveIsFinished: Bool,
        currentRuntime: String?,
        activeDelegationID: String?,
        isStopping: Bool,
        hasRunningTool: Bool
    ) -> Action {
        if wasCancelled { return .drop }
        guard currentRuntime == pending.runtime else { return .drop }
        if pending.isDelegatedVoice, pending.delegationID != activeDelegationID {
            return .drop
        }
        let sameActiveTurn = currentLiveTurnID == pending.turnID && !currentLiveIsFinished && !isStopping
        switch outcome {
        case .redirected, .accepted:
            if sameActiveTurn {
                return hasRunningTool ? .addSteer(answerLost: false, targetTurnID: pending.turnID) : .changeCourse
            }
            // A typed redirect whose RPC already succeeded after turn A started stopping, ended,
            // or was replaced by turn B must reconcile against A's captured identity and stored
            // transcript without arming or replaying on B.
            return pending.isDelegatedVoice ? .drop : .reconcileSupersededTurn(capturedTurnID: pending.turnID, answerLost: true)
        case .heldByHermes:
            if pending.isDelegatedVoice {
                guard !isStopping else { return .drop }
            }
            return .holdOnGateway
        case .nextMessage:
            if pending.isDelegatedVoice {
                guard !isStopping else { return .drop }
                if let liveID = currentLiveTurnID, liveID != pending.turnID {
                    // An unrelated newer turn is already live: never restart a stale voice redirect.
                    return .drop
                }
            }
            // For a typed redirect aborted before dispatch or refused while stopping, enqueue into
            // paused Up Next (`queuePaused == true`) so the person's text is never silently lost.
            return .enqueueFallback
        case .unknown:
            if sameActiveTurn {
                return .addSteer(answerLost: true, targetTurnID: pending.turnID)
            }
            if pending.isDelegatedVoice {
                return .drop
            }
            // Uncertain delivery for a typed redirect after turn A started stopping, ended, or
            // moved to turn B reconciles against A's captured identity (never B's) without replay.
            return .reconcileSupersededTurn(capturedTurnID: pending.turnID, answerLost: true)
        }
    }
}

/// The redirects still waiting on Hermes, each with the task that carries it.
///
/// Cancelling a redirect cancels its task and forgets it at once. The task's own cancelled state
/// (`Task.isCancelled`) is the only record of it, and ends with the task, so a long chat keeps
/// nothing for the redirects it cancelled.
public struct LiveRedirectTasks: Sendable {
    private var entries: [UUID: (pending: LiveRedirectGuard.Pending, task: Task<Void, Never>)] = [:]

    public init() {}

    /// The redirects still tracked, by their token.
    public var tokens: Set<UUID> { Set(entries.keys) }

    public mutating func track(_ task: Task<Void, Never>, for pending: LiveRedirectGuard.Pending) {
        entries[pending.id] = (pending, task)
    }

    /// Cancels and forgets the redirects `LiveRedirectGuard.shouldCancel` picks, and returns them.
    public mutating func cancel(
        forTurnID turnID: String?,
        delegationID: String?,
        voiceOnly: Bool
    ) -> [LiveRedirectGuard.Pending] {
        let matching = entries.values.filter {
            LiveRedirectGuard.shouldCancel(
                pending: $0.pending,
                forTurnID: turnID,
                delegationID: delegationID,
                voiceOnly: voiceOnly
            )
        }
        for entry in matching {
            entries.removeValue(forKey: entry.pending.id)
            entry.task.cancel()
        }
        return matching.map(\.pending)
    }

    /// A redirect's task ended, however it went.
    public mutating func finish(_ token: UUID) {
        entries.removeValue(forKey: token)
    }
}

/// Shared cancellation- and ownership-checked dispatch sequence for `session.redirect` /
/// `session.steer` across both session-authority and legacy sockets (`BotRoster.correct`).
///
/// Revalidates cancellation and turn/runtime ownership before socket acquisition, immediately after
/// socket acquisition, after optional generation lookup, and immediately before sending the RPC
/// frame so a redirect cancelled while waiting for a socket never transmits a stale frame onto a
/// newer turn.
public enum LiveRedirectDispatcher {
    public static func dispatch<Socket>(
        isolation: isolated (any Actor)? = #isolation,
        acquireSocket: () async throws -> Socket,
        sessionAuthority: (Socket) async -> Bool,
        generation: () async throws -> Int?,
        validateBeforeSend: () -> Bool,
        buildParams: (_ generation: Int?, _ sessionAuthority: Bool) throws -> [String: JSONValue],
        send: (Socket, [String: JSONValue]) async throws -> JSONValue
    ) async throws -> JSONValue {
        try Task.checkCancellation()
        guard validateBeforeSend() else { throw CancellationError() }
        let socket = try await acquireSocket()
        try Task.checkCancellation()
        guard validateBeforeSend() else { throw CancellationError() }
        let authority = await sessionAuthority(socket)
        try Task.checkCancellation()
        guard validateBeforeSend() else { throw CancellationError() }
        let gen = authority ? try await generation() : nil
        try Task.checkCancellation()
        guard validateBeforeSend() else { throw CancellationError() }
        let params = try buildParams(gen, authority)
        try Task.checkCancellation()
        guard validateBeforeSend() else { throw CancellationError() }
        return try await send(socket, params)
    }
}

/// Pure dispatch harness used by `BotRoster.interruptPrompt` for `session.interrupt`.
///
/// Revalidates cancellation and turn/runtime ownership before socket acquisition, immediately after
/// socket acquisition (for both session-authority and legacy sockets), after `sessionAuthority`
/// lookup, after optional generation lookup, and immediately before sending the RPC frame so a
/// deferred voice Cancel whose turn already finished never interrupts a subsequent turn.
public enum LiveInterruptDispatcher {
    /// Production ownership and liveness guard for a voice-scoped `session.interrupt`.
    /// Returns `true` only while `turnID` is still the active, unfinished live turn on `expectedRuntime`
    /// and remains authorized in `voiceTurnControl`.
    public static func canDispatchVoiceStop(
        turnID: String?,
        currentLiveTurnID: String?,
        currentLiveIsFinished: Bool,
        turnHasEnded: Bool,
        expectedRuntime: String,
        currentRuntime: String?,
        isRemoteTurn: Bool,
        promotedVoiceTurnIDs: Set<String>,
        voiceTurnControl: VoiceTurnControl
    ) -> Bool {
        guard let turnID,
              currentLiveTurnID == turnID,
              !currentLiveIsFinished,
              !turnHasEnded,
              currentRuntime == expectedRuntime
        else { return false }
        return voiceTurnControl.canControl(
            turnID: turnID,
            currentLiveTurnID: currentLiveTurnID,
            isRemoteTurn: isRemoteTurn,
            promotedVoiceTurnIDs: promotedVoiceTurnIDs
        )
    }

    public static func dispatch<Socket, Outcome>(
        isolation: isolated (any Actor)? = #isolation,
        acquireSocket: () async throws -> Socket,
        sessionAuthority: (Socket) async -> Bool,
        generation: () async throws -> Int?,
        validateBeforeSend: () -> Bool,
        send: (Socket, Int?) async throws -> Outcome
    ) async throws -> Outcome {
        try Task.checkCancellation()
        guard validateBeforeSend() else { throw CancellationError() }
        let socket = try await acquireSocket()
        try Task.checkCancellation()
        guard validateBeforeSend() else { throw CancellationError() }
        let authority = await sessionAuthority(socket)
        try Task.checkCancellation()
        guard validateBeforeSend() else { throw CancellationError() }
        let target = authority ? try await generation() : nil
        try Task.checkCancellation()
        guard validateBeforeSend() else { throw CancellationError() }
        return try await send(socket, target)
    }
}

/// Production voice turn ownership and pre-receipt deferral gate used directly by
/// `ConversationModel` for `stopOwnedTurn`, `redirectOwnedTurn`, and `redirect`'s
/// `validateBeforeSend`.
///
/// Guarantees two invariants:
/// 1. Between starting a provisional gateway submit (`turnGate.send()`) and receiving the
///    `prompt.submit` answer (`.started`/`.admitted` vs `.queuedBehindTurn`), voice Cancel and
///    Steer are deferred instead of sending a session-wide interrupt or `session.redirect` that
///    could hit another device's running turn. On `.started`/`.admitted`, deferred actions run;
///    on `.queuedBehindTurn` (repurposing), deferred stops are discarded and deferred redirects
///    are dropped without touching the remote turn.
/// 2. When `beginRemoteTurn` promotes a proven voice-held successor (`promotedHeldTurns`),
///    `canControl` permits Stop and Steer (and preserves control across `changeCourse` successors)
///    even though `isRemoteTurn` is `true`, while unrelated remote turns remain strictly blocked.
public struct VoiceTurnControl: Sendable, Equatable {
    public struct DeferredRedirect: Sendable, Equatable {
        public let token: UUID
        public let text: String
        public let aside: VoiceAside
        public let delegationID: String?

        public init(token: UUID, text: String, aside: VoiceAside, delegationID: String?) {
            self.token = token
            self.text = text
            self.aside = aside
            self.delegationID = delegationID
        }
    }

    public enum StopDecision: Sendable, Equatable {
        case stopNow
        case deferUntilConfirmed
        case reject
    }

    public enum RedirectDecision: Sendable, Equatable {
        case dispatchNow
        case deferUntilConfirmed
        case reject
    }

    public struct ConfirmationActions: Sendable, Equatable {
        public let shouldStop: Bool
        public let deferredRedirects: [DeferredRedirect]

        public init(shouldStop: Bool, deferredRedirects: [DeferredRedirect]) {
            self.shouldStop = shouldStop
            self.deferredRedirects = deferredRedirects
        }
    }

    public struct RepurposeResult: Sendable, Equatable {
        public let hadDeferredStop: Bool
        public let droppedRedirects: [UUID]
        public let carriedRedirects: [DeferredRedirect]

        public init(hadDeferredStop: Bool, droppedRedirects: [UUID], carriedRedirects: [DeferredRedirect]) {
            self.hadDeferredStop = hadDeferredStop
            self.droppedRedirects = droppedRedirects
            self.carriedRedirects = carriedRedirects
        }
    }

    public struct RemoteTurnResult: Sendable, Equatable {
        public let droppedRedirects: [UUID]
        public let shouldStopImmediately: Bool
        public let redirectsToDispatch: [DeferredRedirect]

        public init(droppedRedirects: [UUID], shouldStopImmediately: Bool, redirectsToDispatch: [DeferredRedirect]) {
            self.droppedRedirects = droppedRedirects
            self.shouldStopImmediately = shouldStopImmediately
            self.redirectsToDispatch = redirectsToDispatch
        }
    }

    public struct FailClosedResult: Sendable, Equatable {
        public let hadDeferredStop: Bool
        public let droppedRedirects: [UUID]

        public init(hadDeferredStop: Bool, droppedRedirects: [UUID]) {
            self.hadDeferredStop = hadDeferredStop
            self.droppedRedirects = droppedRedirects
        }
    }

    public enum RecoveredRunningOutcome: Sendable, Equatable {
        /// `inflightUser` positively matches `submittedPrompt` and no queued entry also matches it.
        case ownedRunning
        /// Another turn is running while `queuedPrompts[queueIndex]` uniquely matches `submittedPrompt`.
        case queuedBehindOtherTurn(queueIndex: Int)
        /// Ambiguous (multiple queued matches, or both running and queued match) or unowned
        /// (neither running nor queued matches `submittedPrompt`).
        case ambiguousOrUnowned
    }

    private enum TurnState: Sendable, Equatable {
        case none
        case unconfirmed(turnID: String)
        case confirmed(turnID: String, allowsRemote: Bool)
    }

    private var state: TurnState = .none
    private var deferredStopTurnID: String?
    private var deferredRedirectTurnID: String?
    private var deferredRedirects: [DeferredRedirect] = []
    /// Gateway-held ask/correction tokens whose cancellation was requested before promotion.
    /// Retained inside `ConversationModel` across `TalkSession.end()` so hanging up before
    /// promotion still stops the held ask the instant Hermes promotes it.
    public private(set) var cancelledHeldTokens: Set<UUID> = []
    /// Pre-receipt voice steers carried onto a correlated gateway-held ask (`heldToken`) when
    /// `prompt.submit` answered `.queuedBehindTurn`. Dispatched onto the promoted owned successor
    /// as soon as `beginRemoteTurn` promotes `heldToken` without touching the unrelated remote turn.
    private var carriedHeldRedirects: [UUID: [DeferredRedirect]] = [:]

    public init() {}

    /// Classifies a recovered or admitted turn against `inflightUser` and ALL ordered `queuedPrompts`:
    /// - `.ambiguousOrUnowned`: more than one queued entry matches `submittedPrompt`, OR both
    ///   `inflightUser` and a queued entry match `submittedPrompt`, OR neither matches (fail closed).
    /// - `.queuedBehindOtherTurn(queueIndex:)`: `queuedPrompts[queueIndex]` uniquely matches
    ///   `submittedPrompt` while `inflightUser` does not match.
    /// - `.ownedRunning`: `inflightUser` positively matches `submittedPrompt` and no queued entry matches.
    public static func classifyRecoveredRunning(
        submittedPrompt: String,
        inflightUser: String?,
        queuedPrompts: [String]
    ) -> RecoveredRunningOutcome {
        let submitted = HeldPromptMatching.words(submittedPrompt)
        guard !submitted.isEmpty else { return .ambiguousOrUnowned }
        var matchedIndex: Int?
        var matchCount = 0
        for (index, queued) in queuedPrompts.enumerated() {
            if HeldPromptMatching.matches(entry: submittedPrompt, in: queued) {
                if matchedIndex == nil { matchedIndex = index }
                matchCount += 1
            }
        }
        let runningMatches: Bool = {
            guard let inflightUser, !inflightUser.isEmpty else { return false }
            return HeldPromptMatching.words(inflightUser) == submitted
        }()
        if matchCount > 1 || (runningMatches && matchCount >= 1) {
            return .ambiguousOrUnowned
        }
        if matchCount == 1, let idx = matchedIndex, !runningMatches {
            return .queuedBehindOtherTurn(queueIndex: idx)
        }
        if runningMatches, matchCount == 0 {
            return .ownedRunning
        }
        return .ambiguousOrUnowned
    }

    public static func classifyRecoveredRunning(
        submittedPrompt: String,
        inflightUser: String?,
        queuedHead: String?
    ) -> RecoveredRunningOutcome {
        classifyRecoveredRunning(
            submittedPrompt: submittedPrompt,
            inflightUser: inflightUser,
            queuedPrompts: queuedHead.map { [$0] } ?? []
        )
    }

    /// Evaluates whether recovery provides positive ownership proof for `submittedPrompt` on the
    /// running turn: requires non-empty `inflightUser` matching `submittedPrompt` (normalized
    /// complete entry) AND that NO entry in `queuedPrompts` holds `submittedPrompt`.
    public static func hasPositiveRecoveredOwnership(
        submittedPrompt: String,
        inflightUser: String?,
        queuedPrompts: [String]
    ) -> Bool {
        classifyRecoveredRunning(
            submittedPrompt: submittedPrompt,
            inflightUser: inflightUser,
            queuedPrompts: queuedPrompts
        ) == .ownedRunning
    }

    public static func hasPositiveRecoveredOwnership(
        submittedPrompt: String,
        inflightUser: String?,
        queuedHead: String?
    ) -> Bool {
        hasPositiveRecoveredOwnership(
            submittedPrompt: submittedPrompt,
            inflightUser: inflightUser,
            queuedPrompts: queuedHead.map { [$0] } ?? []
        )
    }

    /// Starts tracking a newly opened turn. Gateway submits begin `.unconfirmed` until
    /// `prompt.submit` confirms `outcome.ownsTheNextTurn`; direct API-server runs confirm at once.
    /// Returns any stale deferred redirect tokens dropped from a prior turn.
    @discardableResult
    public mutating func beginSubmit(turnID: String, requiresGatewayReceipt: Bool) -> [UUID] {
        let dropped = clearDeferred()
        state = requiresGatewayReceipt
            ? .unconfirmed(turnID: turnID)
            : .confirmed(turnID: turnID, allowsRemote: false)
        return dropped
    }

    /// Marks `turnID` confirmed once `prompt.submit` returns `.started`/`.admitted` (or lost-receipt
    /// recovery establishes positive ownership proof). Returns any deferred stop or redirects to
    /// execute immediately.
    public mutating func confirmSubmit(turnID: String) -> ConfirmationActions {
        switch state {
        case .unconfirmed(let id) where id == turnID,
             .confirmed(let id, _) where id == turnID:
            state = .confirmed(turnID: turnID, allowsRemote: false)
            let shouldStop = (deferredStopTurnID == turnID)
            let redirects = (deferredRedirectTurnID == turnID) ? deferredRedirects : []
            deferredStopTurnID = nil
            deferredRedirectTurnID = nil
            deferredRedirects.removeAll()
            return ConfirmationActions(shouldStop: shouldStop, deferredRedirects: shouldStop ? [] : redirects)
        default:
            return ConfirmationActions(shouldStop: false, deferredRedirects: [])
        }
    }

    /// Fails closed when a lost submit receipt recovers `.running` via time-only heuristic without
    /// positive prompt ownership proof. Discards any deferred stop so another device's running turn
    /// is never interrupted, clears provisional state so later Stop/Steer fail closed, and returns
    /// whether a deferred stop was pending plus any deferred redirect tokens to resolve `.dropped`.
    @discardableResult
    public mutating func failClosedUnconfirmed(turnID: String) -> FailClosedResult {
        let hadStop = (deferredStopTurnID == turnID)
        let dropped = clearDeferred()
        if case .unconfirmed(let id) = state, id == turnID {
            state = .none
        }
        return FailClosedResult(hadDeferredStop: hadStop, droppedRedirects: dropped)
    }

    /// Called by `hermesTook` when `prompt.submit` answers busy (`.queuedBehindTurn`, etc.) and
    /// repurposes `turnID` for another device's running turn (or clears `live`).
    ///
    /// - Never interrupts the unrelated remote turn.
    /// - If a deferred stop was pending on `turnID` and Hermes queued the ask under `heldToken`,
    ///   persists `heldToken` in `cancelledHeldTokens` (surviving hang-up) and drops deferred steers.
    /// - Otherwise, if `heldToken` is present, carries any deferred voice steers onto `heldToken`
    ///   so they apply when `heldToken` promotes to an owned live turn instead of vanishing silently.
    @discardableResult
    public mutating func repurposeProvisional(turnID: String, heldToken: UUID? = nil) -> RepurposeResult {
        let hadDeferredStop = (deferredStopTurnID == turnID)
        let matchingRedirects = (deferredRedirectTurnID == turnID) ? deferredRedirects : []
        let otherRedirects = (deferredRedirectTurnID == turnID) ? [] : deferredRedirects
        deferredStopTurnID = nil
        deferredRedirectTurnID = nil
        deferredRedirects.removeAll()

        switch state {
        case .unconfirmed(let id) where id == turnID,
             .confirmed(let id, _) where id == turnID:
            state = .none
        default:
            break
        }

        if hadDeferredStop {
            if let heldToken {
                cancelledHeldTokens.insert(heldToken)
            }
            return RepurposeResult(
                hadDeferredStop: true,
                droppedRedirects: (matchingRedirects + otherRedirects).map(\.token),
                carriedRedirects: []
            )
        }
        if let heldToken, !matchingRedirects.isEmpty {
            carriedHeldRedirects[heldToken, default: []].append(contentsOf: matchingRedirects)
            return RepurposeResult(
                hadDeferredStop: false,
                droppedRedirects: otherRedirects.map(\.token),
                carriedRedirects: matchingRedirects
            )
        }
        return RepurposeResult(
            hadDeferredStop: false,
            droppedRedirects: (matchingRedirects + otherRedirects).map(\.token),
            carriedRedirects: []
        )
    }

    /// Persists cancellation intent for a gateway-held token across hang-up and drops any carried
    /// pre-receipt steers bound to that held token.
    @discardableResult
    public mutating func markHeldTokenCancelled(_ token: UUID) -> [UUID] {
        cancelledHeldTokens.insert(token)
        return (carriedHeldRedirects.removeValue(forKey: token) ?? []).map(\.token)
    }

    /// Releases tracking for a gateway-held token that left the gateway queue without starting a
    /// live turn (or already finished offline), returning any carried steer tokens to resolve `.dropped`.
    @discardableResult
    public mutating func withdrawHeldToken(_ token: UUID) -> [UUID] {
        cancelledHeldTokens.remove(token)
        return (carriedHeldRedirects.removeValue(forKey: token) ?? []).map(\.token)
    }

    /// Called by `beginRemoteTurn` after `takeExpectedFromGateway` records promoted voice tokens.
    /// Allows voice control strictly when `liveID` is a proven promoted voice successor; blocks
    /// unrelated remote turns completely. Also executes any persisted cancellation (stopping
    /// immediately even after hang-up) or dispatches carried pre-receipt steers onto the promoted
    /// owned successor.
    @discardableResult
    public mutating func beginRemoteTurn(
        liveID: String?,
        promotedVoiceTurnIDs: Set<String>,
        promotedTokensForLive: [UUID] = []
    ) -> RemoteTurnResult {
        var dropped = clearDeferred()
        if let liveID, promotedVoiceTurnIDs.contains(liveID) {
            state = .confirmed(turnID: liveID, allowsRemote: true)
        } else {
            state = .none
        }
        let cancelledMatches = promotedTokensForLive.filter { cancelledHeldTokens.contains($0) }
        if !cancelledMatches.isEmpty {
            for token in promotedTokensForLive {
                cancelledHeldTokens.remove(token)
                dropped.append(contentsOf: (carriedHeldRedirects.removeValue(forKey: token) ?? []).map(\.token))
            }
            return RemoteTurnResult(
                droppedRedirects: dropped,
                shouldStopImmediately: liveID != nil,
                redirectsToDispatch: []
            )
        }
        var toDispatch: [DeferredRedirect] = []
        for token in promotedTokensForLive {
            if let carried = carriedHeldRedirects.removeValue(forKey: token) {
                toDispatch.append(contentsOf: carried)
            }
        }
        if liveID == nil {
            dropped.append(contentsOf: toDispatch.map(\.token))
            toDispatch.removeAll()
        }
        return RemoteTurnResult(
            droppedRedirects: dropped,
            shouldStopImmediately: false,
            redirectsToDispatch: toDispatch
        )
    }

    /// Carries confirmed ownership (including `allowsRemote` for promoted voice corrections)
    /// across `changeCourse` replacing `live` with a new `LiveTurn` id.
    public mutating func advanceConfirmedTurn(from oldTurnID: String, to newTurnID: String) {
        if case .confirmed(let id, let allowsRemote) = state, id == oldTurnID {
            state = .confirmed(turnID: newTurnID, allowsRemote: allowsRemote)
        }
    }

    /// Clears live turn ownership when a turn finishes, fails, or resets, returning any leftover
    /// deferred redirect tokens to resolve `.dropped`.
    @discardableResult
    public mutating func clearLiveTurn() -> [UUID] {
        state = .none
        return clearDeferred()
    }

    /// True iff `turnID` is the active live turn and voice is authorized to control it right now.
    public func canControl(
        turnID: String,
        currentLiveTurnID: String?,
        isRemoteTurn: Bool,
        promotedVoiceTurnIDs: Set<String>
    ) -> Bool {
        guard currentLiveTurnID == turnID else { return false }
        if promotedVoiceTurnIDs.contains(turnID) {
            return true
        }
        switch state {
        case .confirmed(let id, let allowsRemote) where id == turnID:
            return !isRemoteTurn || allowsRemote
        case .none, .unconfirmed, .confirmed:
            return false
        }
    }

    /// Evaluates a voice `stopOwnedTurn(id:)` request against confirmed ownership and pre-receipt
    /// deferral rules.
    public mutating func requestStop(
        turnID: String,
        currentLiveTurnID: String?,
        isRemoteTurn: Bool,
        promotedVoiceTurnIDs: Set<String>
    ) -> StopDecision {
        guard currentLiveTurnID == turnID else { return .reject }
        if canControl(turnID: turnID, currentLiveTurnID: currentLiveTurnID,
                      isRemoteTurn: isRemoteTurn, promotedVoiceTurnIDs: promotedVoiceTurnIDs) {
            return .stopNow
        }
        if !isRemoteTurn, case .unconfirmed(let id) = state, id == turnID {
            deferredStopTurnID = turnID
            return .deferUntilConfirmed
        }
        return .reject
    }

    /// Evaluates a voice `redirectOwnedTurn(...)` request against confirmed ownership and
    /// pre-receipt deferral rules.
    public mutating func requestRedirect(
        turnID: String,
        token: UUID,
        text: String,
        aside: VoiceAside,
        delegationID: String?,
        currentLiveTurnID: String?,
        isRemoteTurn: Bool,
        promotedVoiceTurnIDs: Set<String>,
        isWorking: Bool,
        isStopping: Bool,
        waitsForChat: Bool
    ) -> RedirectDecision {
        guard !text.isEmpty, currentLiveTurnID == turnID, isWorking, !isStopping, !waitsForChat else {
            return .reject
        }
        if canControl(turnID: turnID, currentLiveTurnID: currentLiveTurnID,
                      isRemoteTurn: isRemoteTurn, promotedVoiceTurnIDs: promotedVoiceTurnIDs) {
            return .dispatchNow
        }
        if !isRemoteTurn, case .unconfirmed(let id) = state, id == turnID {
            deferredRedirectTurnID = turnID
            deferredRedirects.append(DeferredRedirect(token: token, text: text, aside: aside, delegationID: delegationID))
            return .deferUntilConfirmed
        }
        return .reject
    }

    /// Cancels deferred pre-receipt voice redirects (and any carried steers waiting on a held ask)
    /// matching `turnID` and/or `delegationID` and returns their tokens so the caller marks them `.dropped`.
    public mutating func cancelDeferredRedirects(forTurnID turnID: String?, delegationID: String?) -> [UUID] {
        var dropped: [UUID] = []
        let cancelAll = (turnID == nil && delegationID == nil)
        if !deferredRedirects.isEmpty {
            var kept: [DeferredRedirect] = []
            for entry in deferredRedirects {
                let turnMatches = (turnID != nil && deferredRedirectTurnID == turnID)
                let delMatches = (delegationID != nil && entry.delegationID == delegationID)
                if cancelAll || turnMatches || delMatches {
                    dropped.append(entry.token)
                } else {
                    kept.append(entry)
                }
            }
            deferredRedirects = kept
            if kept.isEmpty { deferredRedirectTurnID = nil }
        }
        if !carriedHeldRedirects.isEmpty, cancelAll || delegationID != nil {
            for key in Array(carriedHeldRedirects.keys) {
                guard let entries = carriedHeldRedirects[key] else { continue }
                var kept: [DeferredRedirect] = []
                for entry in entries {
                    let delMatches = (delegationID != nil && entry.delegationID == delegationID)
                    if cancelAll || delMatches {
                        dropped.append(entry.token)
                    } else {
                        kept.append(entry)
                    }
                }
                if kept.isEmpty {
                    carriedHeldRedirects.removeValue(forKey: key)
                } else {
                    carriedHeldRedirects[key] = kept
                }
            }
        }
        return dropped
    }

    private mutating func clearDeferred() -> [UUID] {
        let dropped = deferredRedirects.map(\.token)
        deferredStopTurnID = nil
        deferredRedirectTurnID = nil
        deferredRedirects.removeAll()
        return dropped
    }
}

/// One message expected to start as a turn of its own from the gateway (either held in Hermes's
/// queue or a carried-over steer), with an optional voice correlation token when it originated
/// from live voice delegation.
public struct ExpectedGatewayTurn: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case fromQueue
        case steerAfterReply
    }

    public var text: String
    public var kind: Kind
    public var voiceRedirectToken: UUID?

    public init(text: String, kind: Kind, voiceRedirectToken: UUID? = nil) {
        self.text = text
        self.kind = kind
        self.voiceRedirectToken = voiceRedirectToken
    }
}

/// Shared production coordinator for `ConversationModel`'s attach reconciliation, remote-turn
/// held-token promotion, and lost-receipt `.running` recovery. Keeping the exact state transitions
/// here lets both `ConversationModel` and `HermesKitTests` execute the identical promotion and
/// ownership rules end-to-end without preselecting successor IDs.
public enum VoiceHeldTurnCoordinator {
    public enum AttachPlan: Sendable, Equatable {
        /// `running == true`, `live == nil`, and `inflightUser` positively matches the head
        /// envelope while `rawQueuedHead` does not still hold it: promote on `beginRemoteTurn`
        /// FIRST, then reconcile any remaining queued head.
        case promoteAndBeginRemoteThenReconcile
        /// `running == true`, `live == nil`, and the head envelope must NOT promote onto this
        /// running turn: reconcile `gatewayHeld.attached(head:)` FIRST (keeping still-queued
        /// tokens intact or dropping offline-finished/lost entries), then `beginRemoteTurn`
        /// without promoting any held token.
        case reconcileThenBeginRemoteWithoutPromotion
        /// `running == true`, `live != nil` (e.g., `botChatReconnected` attached BEFORE catch-up
        /// replay settled the finished predecessor), and `inflightUser` positively matches the
        /// held head envelope while `rawQueuedHead` does not still hold it: reserve that proven
        /// head envelope BEFORE reconciling any remaining queue so `giveBackDropped` never
        /// withdraws its voice control token, then bind and execute Stop/Steer on the successor
        /// across replay (or directly on `live` if replay does not switch turns).
        case preserveProvenHeadOnLiveAttach
        /// Either idle (`!running`) or already tracking a live turn (`hasLive`) without a newly
        /// promoted head envelope: reconcile `gatewayHeld.attached(head:)` without starting a new
        /// remote turn.
        case reconcileOnly
    }

    public struct PendingAttachPromotion<Item> {
        public let entries: [GatewayHeldQueue<Item>.Entry]
        public let after: Int?
        public let steers: [String]
        public let held: [String]
        public let promotedTokens: [UUID]
        public let executionGeneration: Int?

        public init(
            entries: [GatewayHeldQueue<Item>.Entry],
            after: Int?,
            steers: [String],
            held: [String],
            promotedTokens: [UUID],
            executionGeneration: Int?
        ) {
            self.entries = entries
            self.after = after
            self.steers = steers
            self.held = held
            self.promotedTokens = promotedTokens
            self.executionGeneration = executionGeneration
        }

        public func toDropped() -> GatewayHeldQueue<Item>.Dropped {
            GatewayHeldQueue<Item>.Dropped(entries: entries, after: after)
        }
    }

    public struct AttachedQueueResult<Item> {
        public let dropped: GatewayHeldQueue<Item>.Dropped?
        public let addedCaptionTexts: [String]
        public var addedHeadCaptionText: String? { addedCaptionTexts.first }

        public init(dropped: GatewayHeldQueue<Item>.Dropped?, addedCaptionTexts: [String]) {
            self.dropped = dropped
            self.addedCaptionTexts = addedCaptionTexts
        }

        public init(dropped: GatewayHeldQueue<Item>.Dropped?, addedHeadCaptionText: String?) {
            self.dropped = dropped
            self.addedCaptionTexts = addedHeadCaptionText.map { [$0] } ?? []
        }
    }

    public enum PendingAttachReadResult<Item> {
        /// `inflightUser` positively matches the reserved pending attach promotion (and is not
        /// still queued, and any expected generation agrees): `pendingAttachPromotion` was consumed
        /// onto `liveTurnID` and its voice controls may now execute.
        case promoted(PromotedExpectedResult)
        /// The reserved promotion is still waiting for a later numbered turn (e.g. an earlier
        /// generation is currently running).
        case preserved
        /// The reserved promotion no longer matches the gateway's live turn (e.g. a legacy
        /// unnumbered promotion where another turn is now running, or a numbered generation that
        /// already passed): drop it so its voice tokens reconcile against stored history / withdraw
        /// cleanly without ever targeting the wrong turn.
        case dropped(GatewayHeldQueue<Item>.Dropped)
    }

    public enum RemoteTurnReadResult<Item> {
        case promoted(PromotedExpectedResult, keepQueueUncertain: Bool, dropped: GatewayHeldQueue<Item>.Dropped? = nil)
        case reconciled(AttachedQueueResult<Item>)
        case preservedUncertain
    }

    /// Whether a `readRemoteTurn()` snapshot still applies to `requestedTurnID` before mutating
    /// `gatewayQueueUncertain`, `gatewayHeld`, or voice turn ownership. Rejects late reads after
    /// the turn finishes/starts finishing, switches IDs, reports idle, or carries a different
    /// `execution_generation` than the live turn's `ExecutionFence`.
    public static func shouldApplyRemoteTurnRead(
        requestedTurnID: String,
        currentLiveTurnID: String?,
        liveIsFinished: Bool,
        isFinishing: Bool,
        turnHasEnded: Bool,
        snapshotRunning: Bool?,
        snapshotGeneration: Int?,
        turnGeneration: Int?
    ) -> Bool {
        guard currentLiveTurnID == requestedTurnID,
              !liveIsFinished,
              !isFinishing,
              !turnHasEnded
        else { return false }
        if snapshotRunning == false { return false }
        if let snapshotGeneration, let turnGeneration, snapshotGeneration != turnGeneration {
            return false
        }
        return true
    }

    public enum LostReceiptArrival: Sendable, Equatable {
        case running
        case answered
        case unfollowed
        case unknown
    }

    public struct PromotedExpectedResult: Sendable, Equatable {
        public let steers: [String]
        public let held: [String]
        public let promotedTokens: [UUID]
        public let didConsumeExpected: Bool

        public var texts: [String] { steers + held }

        public init(steers: [String], held: [String], promotedTokens: [UUID], didConsumeExpected: Bool) {
            self.steers = steers
            self.held = held
            self.promotedTokens = promotedTokens
            self.didConsumeExpected = didConsumeExpected
        }
    }

    public enum LostReceiptRunningAction<Item> {
        case confirmOwnedRunning(VoiceTurnControl.ConfirmationActions)
        case repurposedQueuedBehindOther(
            heldToken: UUID,
            repurposed: LiveDelegationBridge.RepurposedProvisionalTurn,
            droppedRedirects: [UUID],
            addedCaptionTexts: [String] = [],
            keepQueueUncertain: Bool = false
        )
        /// Our ask already started on the gateway at a newer generation (or after the provisional
        /// predecessor finished): do not confirm `liveID`, repurpose it without touching its
        /// generation, and reserve `pendingPromotion` for the successor turn.
        case repurposedPendingPromotion(
            heldToken: UUID,
            repurposed: LiveDelegationBridge.RepurposedProvisionalTurn,
            pendingPromotion: PendingAttachPromotion<Item>,
            droppedRedirects: [UUID],
            addedCaptionTexts: [String],
            dropped: GatewayHeldQueue<Item>.Dropped?
        )
        case failedClosed(hadDeferredStop: Bool, droppedRedirects: [UUID])
    }

    public enum AuthorityAdmissionAction<Item> {
        /// Gateway confirms our ask is the running turn on `liveID` with matching/unset generation.
        case confirmOwnedRunning(VoiceTurnControl.ConfirmationActions, snapshotGeneration: Int?)
        /// Our ask is uniquely queued behind another turn (`running == true` keeps `liveID` as the
        /// unrelated remote turn; `running == false` clears the idle provisional turn while keeping
        /// all preceding queued admissions ahead of our voice ask in `gatewayHeld`).
        /// `keepQueueUncertain` is true when `liveID` belongs to an older/finished predecessor than
        /// the currently running turn in `snapshot` so the next released turn won't prematurely
        /// consume our queued voice ask before `readRemoteTurn()` identifies it.
        case repurposedQueuedBehindOther(
            running: Bool,
            heldToken: UUID,
            repurposed: LiveDelegationBridge.RepurposedProvisionalTurn,
            droppedRedirects: [UUID],
            addedCaptionTexts: [String],
            dropped: GatewayHeldQueue<Item>.Dropped?,
            keepQueueUncertain: Bool = false
        )
        /// Our ask already started on the gateway at a newer generation than `liveID` (an earlier
        /// remote turn `B` stamped `liveID` and finished on the server): repurpose `liveID` as
        /// remote `B` without touching `B`'s generation and reserve `pendingPromotion` for our ask.
        case repurposedPendingPromotion(
            heldToken: UUID,
            repurposed: LiveDelegationBridge.RepurposedProvisionalTurn,
            pendingPromotion: PendingAttachPromotion<Item>,
            droppedRedirects: [UUID],
            addedCaptionTexts: [String],
            dropped: GatewayHeldQueue<Item>.Dropped?
        )
        /// Idle chat (`running == false`) with our ask uniquely at index 0: keep `liveID`
        /// unconfirmed until `message.start` triggers authority verification.
        case awaitStartVerification
        /// Ambiguous, unowned, or snapshot unavailable: fail closed without authorizing controls.
        case failedClosed(hadDeferredStop: Bool, droppedRedirects: [UUID])
    }

    public static func planAttach<Item>(
        running: Bool,
        hasLive: Bool,
        inflightUser: String?,
        rawQueuedHead: String?,
        rawQueuedPrompts: [String]? = nil,
        gatewayHeld: GatewayHeldQueue<Item>
    ) -> AttachPlan {
        guard running else { return .reconcileOnly }
        let shouldPromote = gatewayHeld.shouldPromoteHeadOnAttach(
            inflightUser: inflightUser,
            rawQueuedHead: rawQueuedHead,
            rawQueuedPrompts: rawQueuedPrompts
        )
        if hasLive {
            return shouldPromote ? .preserveProvenHeadOnLiveAttach : .reconcileOnly
        }
        return shouldPromote
            ? .promoteAndBeginRemoteThenReconcile
            : .reconcileThenBeginRemoteWithoutPromotion
    }

    /// Drops any leading envelopes in `gatewayHeld` (and matching `.fromQueue` entries in
    /// `expectedFromGateway`) that already finished offline ahead of the promoted envelope matching
    /// `inflightUser`, leaving the promoted envelope at index `0`.
    @discardableResult
    public static func dropSkippedBeforePromotion<Item>(
        inflightUser: String?,
        rawQueuedHead: String?,
        rawQueuedPrompts: [String]? = nil,
        gatewayHeld: inout GatewayHeldQueue<Item>,
        expectedFromGateway: inout [ExpectedGatewayTurn]
    ) -> GatewayHeldQueue<Item>.Dropped? {
        guard let index = gatewayHeld.promotedEnvelopeIndex(
            inflightUser: inflightUser,
            rawQueuedHead: rawQueuedHead,
            rawQueuedPrompts: rawQueuedPrompts
        ), index > 0 else { return nil }
        let dropped = gatewayHeld.dropLeading(index)
        if let dropped {
            removeFromExpected(dropped.entries, expectedFromGateway: &expectedFromGateway)
        }
        return dropped
    }

    private static func removeFromExpected<Item>(
        _ entries: [GatewayHeldQueue<Item>.Entry],
        expectedFromGateway: inout [ExpectedGatewayTurn]
    ) {
        for entry in entries {
            if let token = entry.voiceRedirectToken,
               let idx = expectedFromGateway.firstIndex(where: { $0.voiceRedirectToken == token }) {
                expectedFromGateway.remove(at: idx)
            } else if let idx = expectedFromGateway.firstIndex(where: { $0.kind == .fromQueue && $0.text == entry.line }) {
                expectedFromGateway.remove(at: idx)
            }
        }
    }

    private static func syncExpectedFromAuthorityEnvelopes<Item>(
        gatewayHeld: GatewayHeldQueue<Item>,
        expectedFromGateway: inout [ExpectedGatewayTurn]
    ) {
        let steers = expectedFromGateway.filter { $0.kind == .steerAfterReply }
        let queued = gatewayHeld.envelopes.flatMap { envelope in
            envelope.map { entry in
                ExpectedGatewayTurn(text: entry.line, kind: .fromQueue, voiceRedirectToken: entry.voiceRedirectToken)
            }
        }
        expectedFromGateway = steers + queued
    }

    /// Whether `gatewayQueueUncertain` must stay `true` after `attachGatewayChat` finishes
    /// reconciling the queue: when `.reconcileOnly` sees a running turn while a local `live` turn
    /// is still open (`hasLive`) and local held asks remain (`hasHeld`), catch-up replay can settle
    /// the local predecessor and start an intervening turn that `session.resume` reported ahead of
    /// the held ask. Keeping uncertainty until `readRemoteTurn()` identifies the started remote
    /// turn stops `releaseNextTurn` / `applyTurnEvent` from consuming the held ask onto it.
    public static func keepsQueueUncertainAfterAttach(
        plan: AttachPlan,
        running: Bool,
        hasLive: Bool,
        hasHeld: Bool
    ) -> Bool {
        plan == .reconcileOnly && running && hasLive && hasHeld
    }

    /// Whether a reserved live-attach promotion may be consumed directly inside `beginRemoteTurn`
    /// without waiting for `readRemoteTurn()` to verify the running prompt.
    ///
    /// Only numbered promotions with an exact matching incoming `execution_generation` may
    /// transfer deferred Cancel/Steer directly on `message.start`:
    /// - When `pending.executionGeneration` is set, `incomingGeneration` must equal it (`nil`
    ///   returns `false`, so an unnumbered start never steals a numbered promotion).
    /// - When `pending.executionGeneration` is `nil` (legacy unnumbered gateway), `beginRemoteTurn`
    ///   must wait for `readRemoteTurn()` (`reconcilePendingAttachPromotionOnRead`) to verify the
    ///   running prompt before transferring any voice Cancel/Steer.
    public static func canConsumePendingAttachPromotion<Item>(
        _ pending: PendingAttachPromotion<Item>?,
        for incomingGeneration: Int?
    ) -> Bool {
        guard let pending, let expected = pending.executionGeneration else { return false }
        return incomingGeneration == expected
    }

    /// Reconciles a deferred `pendingAttachPromotion` (such as an unnumbered legacy
    /// `reserveProvenHeadForLiveAttach` that `beginRemoteTurn` refused to consume before prompt
    /// verification) once `readRemoteTurn()` returns the live turn's `inflightUser` and optional
    /// `snapshotGeneration`.
    public static func reconcilePendingAttachPromotionOnRead<Item>(
        pending: inout PendingAttachPromotion<Item>?,
        liveTurnID: String?,
        inflightUser: String?,
        rawQueuedPrompts: [String],
        snapshotGeneration: Int?,
        promotedHeldTurns: inout [UUID: String],
        withdrawnHeldTokens: inout Set<UUID>
    ) -> PendingAttachReadResult<Item> {
        guard let current = pending else { return .preserved }
        if let expected = current.executionGeneration, let snapshotGeneration {
            if snapshotGeneration < expected {
                return .preserved
            }
            if snapshotGeneration > expected {
                pending = nil
                return .dropped(current.toDropped())
            }
        }
        guard let inflightUser, !HeldPromptMatching.words(inflightUser).isEmpty else {
            if current.executionGeneration == nil {
                pending = nil
                return .dropped(current.toDropped())
            }
            return .preserved
        }
        let entriesMatch = !current.entries.isEmpty
            && current.entries.allSatisfy { HeldPromptMatching.matches(entry: $0.line, in: inflightUser) }
        let stillQueued = rawQueuedPrompts.contains { queued in
            current.entries.allSatisfy { HeldPromptMatching.matches(entry: $0.line, in: queued) }
        }
        if entriesMatch && !stillQueued {
            pending = nil
            let promoted = consumePendingAttachPromotion(
                current,
                into: liveTurnID,
                promotedHeldTurns: &promotedHeldTurns,
                withdrawnHeldTokens: &withdrawnHeldTokens
            )
            return .promoted(promoted)
        }
        if current.executionGeneration != nil, snapshotGeneration == nil {
            return .preserved
        }
        pending = nil
        return .dropped(current.toDropped())
    }

    /// Reserves the proven head envelope on a `hasLive == true` reconnect BEFORE `reconcileAttachedQueue`
    /// runs so `giveBackDropped` never drops or withdraws the voice control token of a queued ask
    /// that already started remotely during the outage.
    public static func reserveProvenHeadForLiveAttach<Item>(
        executionGeneration: Int?,
        gatewayHeld: inout GatewayHeldQueue<Item>,
        expectedFromGateway: inout [ExpectedGatewayTurn]
    ) -> PendingAttachPromotion<Item>? {
        guard !gatewayHeld.isEmpty else { return nil }
        let savedAfter = gatewayHeld.after
        let steers = expectedFromGateway.filter { $0.kind == .steerAfterReply }.map(\.text)
        let takenEntries = gatewayHeld.taken()
        guard !takenEntries.isEmpty else { return nil }
        let held = takenEntries.map(\.line)
        var promotedTokens = takenEntries.compactMap(\.voiceRedirectToken)
        for entry in takenEntries {
            if let token = entry.voiceRedirectToken,
               let index = expectedFromGateway.firstIndex(where: { $0.voiceRedirectToken == token }) {
                expectedFromGateway.remove(at: index)
            } else if let index = expectedFromGateway.firstIndex(where: { $0.kind == .fromQueue && $0.text == entry.line }) {
                if let token = expectedFromGateway[index].voiceRedirectToken, !promotedTokens.contains(token) {
                    promotedTokens.append(token)
                }
                expectedFromGateway.remove(at: index)
            }
        }
        expectedFromGateway.removeAll { $0.kind == .steerAfterReply }
        return PendingAttachPromotion(
            entries: takenEntries,
            after: savedAfter,
            steers: steers,
            held: held,
            promotedTokens: promotedTokens,
            executionGeneration: executionGeneration
        )
    }

    /// Binds a reserved live-attach promotion onto `liveTurnID`, recording `promotedHeldTurns` and
    /// clearing `withdrawnHeldTokens` for every promoted voice token.
    public static func consumePendingAttachPromotion<Item>(
        _ pending: PendingAttachPromotion<Item>,
        into liveTurnID: String?,
        promotedHeldTurns: inout [UUID: String],
        withdrawnHeldTokens: inout Set<UUID>
    ) -> PromotedExpectedResult {
        if let liveTurnID, !pending.promotedTokens.isEmpty {
            for token in pending.promotedTokens {
                promotedHeldTurns[token] = liveTurnID
                withdrawnHeldTokens.remove(token)
            }
        }
        return PromotedExpectedResult(
            steers: pending.steers,
            held: pending.held,
            promotedTokens: pending.promotedTokens,
            didConsumeExpected: true
        )
    }

    public static func reconcileAttachedQueue<Item>(
        rawHead: String? = nil,
        displayHead: String?,
        rawQueuedPrompts: [String]? = nil,
        displayPrompts: [String]? = nil,
        usesAuthorityPending: Bool = false,
        gatewayHeld: inout GatewayHeldQueue<Item>,
        expectedFromGateway: inout [ExpectedGatewayTurn]
    ) -> AttachedQueueResult<Item> {
        if usesAuthorityPending {
            let queued = rawQueuedPrompts ?? (rawHead.map { [$0] } ?? (displayHead.map { [$0] } ?? []))
            let shown = displayPrompts ?? (displayHead.map { [$0] } ?? queued)
            let previousForeignLines = Set(gatewayHeld.entries.filter { !$0.isOwn }.map(\.line))
            let dropped = gatewayHeld.attachedAuthority(queuedPrompts: queued, displayPrompts: shown)
            syncExpectedFromAuthorityEnvelopes(gatewayHeld: gatewayHeld, expectedFromGateway: &expectedFromGateway)
            let addedCaptions = gatewayHeld.entries
                .filter { !$0.isOwn && !previousForeignLines.contains($0.line) }
                .map(\.line)
            return AttachedQueueResult(dropped: dropped, addedCaptionTexts: addedCaptions)
        }
        let heldNone = gatewayHeld.isEmpty
        let matchHead = rawHead ?? displayHead
        let dropped = gatewayHeld.attached(head: matchHead, displayHead: displayHead)
        var addedCaption: String?
        if let displayHead {
            if heldNone {
                addedCaption = displayHead
                expectedFromGateway.append(ExpectedGatewayTurn(text: displayHead, kind: .fromQueue, voiceRedirectToken: nil))
            } else if let dropped {
                let replacedWithForeignHead = gatewayHeld.envelopes.count == 1
                    && gatewayHeld.envelopes[0].count == 1
                    && gatewayHeld.envelopes[0][0].isOwn == false
                    && gatewayHeld.envelopes[0][0].line == displayHead
                if replacedWithForeignHead {
                    expectedFromGateway.removeAll { $0.kind == .fromQueue }
                    expectedFromGateway.append(ExpectedGatewayTurn(text: displayHead, kind: .fromQueue, voiceRedirectToken: nil))
                    addedCaption = displayHead
                } else {
                    removeFromExpected(dropped.entries, expectedFromGateway: &expectedFromGateway)
                }
            }
        } else if !heldNone {
            expectedFromGateway.removeAll { $0.kind == .fromQueue }
        }
        return AttachedQueueResult(dropped: dropped, addedHeadCaptionText: addedCaption)
    }

    /// Reconciles an uncertain held queue once `readRemoteTurn()` returns the live turn's
    /// `inflightUser` and reported queue: promotes ONLY when `inflightUser` positively matches
    /// a held envelope (and remaining queued entries do not still hold it); when `hasQueueInfo`
    /// is `false` (legacy `session.activate`, which omits queue keys), preserves `gatewayHeld` and
    /// `expectedFromGateway` intact so a still-queued ask is never dropped; otherwise reconciles
    /// `gatewayHeld` against the reported queue without touching the running turn.
    public static func reconcileRemoteTurnRead<Item>(
        liveTurnID: String?,
        inflightUser: String?,
        rawQueuedHead: String?,
        displayHead: String?,
        rawQueuedPrompts: [String]? = nil,
        displayPrompts: [String]? = nil,
        usesAuthorityPending: Bool = false,
        hasQueueInfo: Bool = true,
        gatewayHeld: inout GatewayHeldQueue<Item>,
        expectedFromGateway: inout [ExpectedGatewayTurn],
        promotedHeldTurns: inout [UUID: String],
        withdrawnHeldTokens: inout Set<UUID>
    ) -> RemoteTurnReadResult<Item> {
        if gatewayHeld.shouldPromoteHeadOnAttach(
            inflightUser: inflightUser,
            rawQueuedHead: rawQueuedHead,
            rawQueuedPrompts: rawQueuedPrompts
        ) {
            let skippedDropped = dropSkippedBeforePromotion(
                inflightUser: inflightUser,
                rawQueuedHead: rawQueuedHead,
                rawQueuedPrompts: rawQueuedPrompts,
                gatewayHeld: &gatewayHeld,
                expectedFromGateway: &expectedFromGateway
            )
            let promoted = takeExpectedForRemoteTurn(
                liveTurnID: liveTurnID,
                promoteExpected: true,
                gatewayHeld: &gatewayHeld,
                expectedFromGateway: &expectedFromGateway,
                promotedHeldTurns: &promotedHeldTurns,
                withdrawnHeldTokens: &withdrawnHeldTokens
            )
            return .promoted(
                promoted,
                keepQueueUncertain: !hasQueueInfo && !gatewayHeld.isEmpty,
                dropped: skippedDropped
            )
        }
        guard hasQueueInfo else {
            return .preservedUncertain
        }
        let attached = reconcileAttachedQueue(
            rawHead: rawQueuedHead,
            displayHead: displayHead,
            rawQueuedPrompts: rawQueuedPrompts,
            displayPrompts: displayPrompts,
            usesAuthorityPending: usesAuthorityPending,
            gatewayHeld: &gatewayHeld,
            expectedFromGateway: &expectedFromGateway
        )
        return .reconciled(attached)
    }

    /// Whether `session.resume` already gives positive running or queued-behind-running evidence
    /// for `submittedPrompt`, independent of `LostPrompt`'s 15-second turn-start clock heuristic.
    public static func hasPositiveRecoveredRunningMatch(
        running: Bool?,
        submittedPrompt: String,
        inflightUser: String?,
        queuedPrompts: [String]
    ) -> Bool {
        guard running == true else { return false }
        return VoiceTurnControl.classifyRecoveredRunning(
            submittedPrompt: submittedPrompt,
            inflightUser: inflightUser,
            queuedPrompts: queuedPrompts
        ) != .ambiguousOrUnowned
    }

    public static func hasPositiveRecoveredRunningMatch(
        running: Bool?,
        submittedPrompt: String,
        inflightUser: String?,
        queuedHead: String?
    ) -> Bool {
        hasPositiveRecoveredRunningMatch(
            running: running,
            submittedPrompt: submittedPrompt,
            inflightUser: inflightUser,
            queuedPrompts: queuedHead.map { [$0] } ?? []
        )
    }

    /// Maps `LostPrompt.Finding` plus `session.resume`'s `inflightUser` / `queuedPrompts` into an
    /// arrival outcome so positive queued evidence (at any index in `queuedPrompts` while another
    /// older turn >15 s runs and `_queued_prompt` is already stored) routes into `.running`
    /// queued correlation instead of returning `.unfollowed`.
    public static func resolveLostReceiptArrival(
        finding: LostPrompt.Finding,
        running: Bool?,
        submittedPrompt: String,
        inflightUser: String?,
        queuedPrompts: [String]
    ) -> LostReceiptArrival {
        if hasPositiveRecoveredRunningMatch(
            running: running,
            submittedPrompt: submittedPrompt,
            inflightUser: inflightUser,
            queuedPrompts: queuedPrompts
        ) {
            return .running
        }
        switch finding {
        case .taken: return .running
        case .stored: return running == false ? .answered : .unfollowed
        case .nothingYet: return .unknown
        }
    }

    public static func resolveLostReceiptArrival(
        finding: LostPrompt.Finding,
        running: Bool?,
        submittedPrompt: String,
        inflightUser: String?,
        queuedHead: String?
    ) -> LostReceiptArrival {
        resolveLostReceiptArrival(
            finding: finding,
            running: running,
            submittedPrompt: submittedPrompt,
            inflightUser: inflightUser,
            queuedPrompts: queuedHead.map { [$0] } ?? []
        )
    }

    public static func takeExpectedForRemoteTurn<Item>(
        liveTurnID: String?,
        promoteExpected: Bool,
        gatewayHeld: inout GatewayHeldQueue<Item>,
        expectedFromGateway: inout [ExpectedGatewayTurn],
        promotedHeldTurns: inout [UUID: String],
        withdrawnHeldTokens: inout Set<UUID>
    ) -> PromotedExpectedResult {
        guard promoteExpected, !expectedFromGateway.isEmpty else {
            return PromotedExpectedResult(steers: [], held: [], promotedTokens: [], didConsumeExpected: false)
        }
        let steers = expectedFromGateway.filter { $0.kind == .steerAfterReply }.map(\.text)
        let (takenEntries, promotedFromHeld) = gatewayHeld.takePromoted(into: liveTurnID)
        var held = takenEntries.map(\.line)
        var promotedTokens = Array(promotedFromHeld.keys)
        if held.isEmpty, steers.isEmpty, let first = expectedFromGateway.first {
            held = [first.text]
            if let token = first.voiceRedirectToken { promotedTokens.append(token) }
        }
        for entry in takenEntries {
            if let token = entry.voiceRedirectToken,
               let index = expectedFromGateway.firstIndex(where: { $0.voiceRedirectToken == token }) {
                expectedFromGateway.remove(at: index)
            } else if let index = expectedFromGateway.firstIndex(where: { $0.kind == .fromQueue && $0.text == entry.line }) {
                if let token = expectedFromGateway[index].voiceRedirectToken, !promotedTokens.contains(token) {
                    promotedTokens.append(token)
                }
                expectedFromGateway.remove(at: index)
            }
        }
        if takenEntries.isEmpty, !held.isEmpty {
            for line in held {
                if let index = expectedFromGateway.firstIndex(where: { $0.kind == .fromQueue && $0.text == line }) {
                    expectedFromGateway.remove(at: index)
                }
            }
        }
        expectedFromGateway.removeAll { $0.kind == .steerAfterReply }
        if let liveTurnID, !promotedTokens.isEmpty {
            for token in promotedTokens {
                promotedHeldTurns[token] = liveTurnID
                withdrawnHeldTokens.remove(token)
            }
        }
        return PromotedExpectedResult(
            steers: steers,
            held: held,
            promotedTokens: promotedTokens,
            didConsumeExpected: true
        )
    }

    private static func bindVoiceAskInQueue<Item>(
        queueIndex: Int,
        queuedPrompts: [String],
        displayPrompts: [String]?,
        usesAuthorityPending: Bool,
        itemLine: String,
        submittedPrompt: String,
        item: Item?,
        isTextOnly: Bool,
        after: Int?,
        heldToken: UUID,
        gatewayHeld: inout GatewayHeldQueue<Item>,
        expectedFromGateway: inout [ExpectedGatewayTurn]
    ) -> AttachedQueueResult<Item> {
        var attachedResult = AttachedQueueResult<Item>(dropped: nil, addedCaptionTexts: [])
        if usesAuthorityPending {
            attachedResult = reconcileAttachedQueue(
                rawHead: queuedPrompts.first,
                displayHead: (displayPrompts ?? queuedPrompts).first,
                rawQueuedPrompts: queuedPrompts,
                displayPrompts: displayPrompts,
                usesAuthorityPending: true,
                gatewayHeld: &gatewayHeld,
                expectedFromGateway: &expectedFromGateway
            )
            gatewayHeld.bindAtQueueIndex(
                queueIndex,
                line: itemLine,
                alternateLine: submittedPrompt,
                item: item,
                isTextOnly: isTextOnly,
                after: after,
                voiceRedirectToken: heldToken,
                separateEnvelope: true
            )
            syncExpectedFromAuthorityEnvelopes(gatewayHeld: gatewayHeld, expectedFromGateway: &expectedFromGateway)
            return attachedResult
        }
        gatewayHeld.bindOrHold(
            itemLine,
            alternateLine: submittedPrompt,
            item: item,
            isTextOnly: isTextOnly,
            after: after,
            voiceRedirectToken: heldToken,
            separateEnvelope: false
        )
        let candidates = [submittedPrompt, itemLine].filter { !HeldPromptMatching.words($0).isEmpty }
        if let idx = expectedFromGateway.firstIndex(where: { entry in
            entry.kind == .fromQueue && entry.voiceRedirectToken == nil && candidates.contains { candidate in
                HeldPromptMatching.words(candidate) == HeldPromptMatching.words(entry.text)
                    || HeldPromptMatching.matches(entry: candidate, in: entry.text)
            }
        }) {
            expectedFromGateway[idx].voiceRedirectToken = heldToken
        } else {
            expectedFromGateway.append(ExpectedGatewayTurn(text: itemLine, kind: .fromQueue, voiceRedirectToken: heldToken))
        }
        return attachedResult
    }

    private struct PendingPromotionPayload<Item> {
        let heldToken: UUID
        let repurposed: LiveDelegationBridge.RepurposedProvisionalTurn
        let pendingPromotion: PendingAttachPromotion<Item>
        let droppedRedirects: [UUID]
        let addedCaptionTexts: [String]
        let dropped: GatewayHeldQueue<Item>.Dropped?
    }

    /// True ONLY when a running `session.resume` snapshot carries positive execution-generation
    /// proof that it describes a newer successor turn than `liveID`. `liveIsFinished` alone does
    /// NOT prove a newer successor because `attachGatewayChat` captures `session.resume` BEFORE
    /// `events.since` and `applyCatchUp` run (so the snapshot's own turn commonly finishes during
    /// catch-up replay).
    private static func hasProvenNewerSuccessorGeneration(
        running: Bool,
        turnGeneration: Int?,
        snapshotGeneration: Int?
    ) -> Bool {
        guard running, let snapshotGeneration, let turnGeneration else { return false }
        return snapshotGeneration != turnGeneration
    }

    /// True when a running `session.resume` snapshot may describe a different turn than `liveID`
    /// (because `liveID` already finished or carries a different `execution_generation`). Used ONLY
    /// as a conservative guard (`keepQueueUncertain`) to block premature promotion onto an
    /// intervening turn until `readRemoteTurn()` verifies identity — NEVER to authorize a
    /// `PendingAttachPromotion`.
    private static func hasPredecessorGenerationOrFinishMismatch(
        running: Bool,
        liveIsFinished: Bool,
        turnGeneration: Int?,
        snapshotGeneration: Int?
    ) -> Bool {
        guard running else { return false }
        return liveIsFinished || hasProvenNewerSuccessorGeneration(
            running: true,
            turnGeneration: turnGeneration,
            snapshotGeneration: snapshotGeneration
        )
    }

    /// Shared successor-promotion builder used by BOTH `.admitted` correlation and lost-receipt
    /// recovery when `liveID` belongs to a finished/older predecessor while our voice ask is
    /// already running at `snapshotGeneration`.
    private static func makeRepurposedPendingPromotion<Item>(
        liveID: String,
        itemLine: String,
        itemText: String,
        item: Item?,
        isTextOnly: Bool,
        after: Int?,
        queuedPrompts: [String],
        displayPrompts: [String]?,
        usesAuthorityPending: Bool,
        snapshotGeneration: Int?,
        gatewayHeld: inout GatewayHeldQueue<Item>,
        expectedFromGateway: inout [ExpectedGatewayTurn],
        repurposedProvisionalTurns: inout [String: LiveDelegationBridge.RepurposedProvisionalTurn],
        voiceTurnControl: inout VoiceTurnControl,
        makeHeldToken: () -> UUID
    ) -> PendingPromotionPayload<Item> {
        let heldToken = makeHeldToken()
        let attached = reconcileAttachedQueue(
            rawHead: queuedPrompts.first,
            displayHead: (displayPrompts ?? queuedPrompts).first,
            rawQueuedPrompts: queuedPrompts,
            displayPrompts: displayPrompts,
            usesAuthorityPending: usesAuthorityPending,
            gatewayHeld: &gatewayHeld,
            expectedFromGateway: &expectedFromGateway
        )
        let repurposeResult = voiceTurnControl.repurposeProvisional(turnID: liveID, heldToken: heldToken)
        let repurposed = LiveDelegationBridge.RepurposedProvisionalTurn(
            heldToken: heldToken,
            isRemoteTurn: true,
            text: itemText
        )
        repurposedProvisionalTurns[liveID] = repurposed
        let entry = GatewayHeldQueue<Item>.Entry(
            line: itemLine,
            item: item,
            isTextOnly: isTextOnly,
            isOwn: true,
            voiceRedirectToken: heldToken
        )
        let pending = PendingAttachPromotion<Item>(
            entries: [entry],
            after: after,
            steers: [],
            held: [itemLine],
            promotedTokens: [heldToken],
            executionGeneration: snapshotGeneration
        )
        return PendingPromotionPayload(
            heldToken: heldToken,
            repurposed: repurposed,
            pendingPromotion: pending,
            droppedRedirects: repurposeResult.droppedRedirects,
            addedCaptionTexts: attached.addedCaptionTexts,
            dropped: attached.dropped
        )
    }

    public static func reconcileLostReceiptRunning<Item>(
        liveID: String,
        liveIsFinished: Bool = false,
        turnGeneration: Int? = nil,
        snapshotGeneration: Int? = nil,
        submittedPrompt: String,
        itemLine: String,
        itemText: String,
        item: Item?,
        isTextOnly: Bool,
        after: Int?,
        isDelegatedVoice: Bool,
        inflightUser: String?,
        queuedHead: String? = nil,
        queuedPrompts: [String]? = nil,
        displayPrompts: [String]? = nil,
        usesAuthorityPending: Bool = false,
        gatewayHeld: inout GatewayHeldQueue<Item>,
        expectedFromGateway: inout [ExpectedGatewayTurn],
        repurposedProvisionalTurns: inout [String: LiveDelegationBridge.RepurposedProvisionalTurn],
        unconfirmedCancelledTurnIDs: inout Set<String>,
        voiceTurnControl: inout VoiceTurnControl,
        makeHeldToken: () -> UUID = { UUID() }
    ) -> LostReceiptRunningAction<Item> {
        let effectiveQueued = queuedPrompts ?? (queuedHead.map { [$0] } ?? [])
        let hasProvenNewerSuccessor = hasProvenNewerSuccessorGeneration(
            running: true,
            turnGeneration: turnGeneration,
            snapshotGeneration: snapshotGeneration
        )
        let predecessorMismatch = hasPredecessorGenerationOrFinishMismatch(
            running: true,
            liveIsFinished: liveIsFinished,
            turnGeneration: turnGeneration,
            snapshotGeneration: snapshotGeneration
        )
        switch VoiceTurnControl.classifyRecoveredRunning(
            submittedPrompt: submittedPrompt,
            inflightUser: inflightUser,
            queuedPrompts: effectiveQueued
        ) {
        case .ownedRunning:
            if isDelegatedVoice && hasProvenNewerSuccessor {
                let payload = makeRepurposedPendingPromotion(
                    liveID: liveID,
                    itemLine: itemLine,
                    itemText: itemText,
                    item: item,
                    isTextOnly: isTextOnly,
                    after: after,
                    queuedPrompts: effectiveQueued,
                    displayPrompts: displayPrompts,
                    usesAuthorityPending: usesAuthorityPending,
                    snapshotGeneration: snapshotGeneration,
                    gatewayHeld: &gatewayHeld,
                    expectedFromGateway: &expectedFromGateway,
                    repurposedProvisionalTurns: &repurposedProvisionalTurns,
                    voiceTurnControl: &voiceTurnControl,
                    makeHeldToken: makeHeldToken
                )
                return .repurposedPendingPromotion(
                    heldToken: payload.heldToken,
                    repurposed: payload.repurposed,
                    pendingPromotion: payload.pendingPromotion,
                    droppedRedirects: payload.droppedRedirects,
                    addedCaptionTexts: payload.addedCaptionTexts,
                    dropped: payload.dropped
                )
            }
            if liveIsFinished {
                // Either same-generation completion (`turnGeneration == snapshotGeneration`) or an
                // ambiguous unnumbered completion (`turnGeneration == nil || snapshotGeneration == nil`):
                // `liveID` already finished during catch-up replay with NO positive proof of a newer
                // successor. Settle / fail closed cleanly with NO `pendingAttachPromotion` so
                // `releaseNextTurn` cannot recreate this turn or transfer controls to the next turn.
                let fail = voiceTurnControl.failClosedUnconfirmed(turnID: liveID)
                if fail.hadDeferredStop {
                    unconfirmedCancelledTurnIDs.insert(liveID)
                }
                return .failedClosed(hadDeferredStop: fail.hadDeferredStop, droppedRedirects: fail.droppedRedirects)
            }
            let actions = voiceTurnControl.confirmSubmit(turnID: liveID)
            return .confirmOwnedRunning(actions)

        case .queuedBehindOtherTurn(let queueIndex):
            guard isDelegatedVoice else {
                let fail = voiceTurnControl.failClosedUnconfirmed(turnID: liveID)
                return .failedClosed(hadDeferredStop: fail.hadDeferredStop, droppedRedirects: fail.droppedRedirects)
            }
            let heldToken = makeHeldToken()
            let attached = bindVoiceAskInQueue(
                queueIndex: queueIndex,
                queuedPrompts: effectiveQueued,
                displayPrompts: displayPrompts,
                usesAuthorityPending: usesAuthorityPending,
                itemLine: itemLine,
                submittedPrompt: submittedPrompt,
                item: item,
                isTextOnly: isTextOnly,
                after: after,
                heldToken: heldToken,
                gatewayHeld: &gatewayHeld,
                expectedFromGateway: &expectedFromGateway
            )
            let repurposeResult = voiceTurnControl.repurposeProvisional(turnID: liveID, heldToken: heldToken)
            let repurposed = LiveDelegationBridge.RepurposedProvisionalTurn(
                heldToken: heldToken,
                isRemoteTurn: true,
                text: itemText
            )
            repurposedProvisionalTurns[liveID] = repurposed
            return .repurposedQueuedBehindOther(
                heldToken: heldToken,
                repurposed: repurposed,
                droppedRedirects: repurposeResult.droppedRedirects,
                addedCaptionTexts: attached.addedCaptionTexts,
                keepQueueUncertain: predecessorMismatch
            )

        case .ambiguousOrUnowned:
            let fail = voiceTurnControl.failClosedUnconfirmed(turnID: liveID)
            if fail.hadDeferredStop {
                unconfirmedCancelledTurnIDs.insert(liveID)
            }
            return .failedClosed(hadDeferredStop: fail.hadDeferredStop, droppedRedirects: fail.droppedRedirects)
        }
    }

    /// Correlates a session-authority `.admitted` receipt (`status: "queued"` for both idle and
    /// busy chats) against a `session.resume` snapshot BEFORE authorizing voice controls on
    /// `liveID`, preventing another device's intervening `message.start` from receiving our
    /// deferred Cancel or Steer.
    public static func reconcileAuthorityAdmission<Item>(
        liveID: String,
        liveIsFinished: Bool,
        turnGeneration: Int?,
        submittedPrompt: String,
        itemLine: String,
        itemText: String,
        item: Item?,
        isTextOnly: Bool,
        after: Int?,
        snapshot: JSONValue?,
        displayPrompts: [String]? = nil,
        gatewayHeld: inout GatewayHeldQueue<Item>,
        expectedFromGateway: inout [ExpectedGatewayTurn],
        repurposedProvisionalTurns: inout [String: LiveDelegationBridge.RepurposedProvisionalTurn],
        unconfirmedCancelledTurnIDs: inout Set<String>,
        voiceTurnControl: inout VoiceTurnControl,
        makeHeldToken: () -> UUID = { UUID() }
    ) -> AuthorityAdmissionAction<Item> {
        guard let snapshot else {
            let fail = voiceTurnControl.failClosedUnconfirmed(turnID: liveID)
            if fail.hadDeferredStop { unconfirmedCancelledTurnIDs.insert(liveID) }
            return .failedClosed(hadDeferredStop: fail.hadDeferredStop, droppedRedirects: fail.droppedRedirects)
        }
        let running = snapshot["running"]?.boolValue ?? false
        let runningPrompt = running ? GatewayQueue.runningPrompt(in: snapshot) : nil
        let queuedPrompts = GatewayQueue.queuedPrompts(in: snapshot)
        let usesAuthorityPending = GatewayQueue.usesAuthorityPending(in: snapshot)
        let snapshotGeneration = snapshot["execution_generation"]?.truncatedIntValue
        let hasProvenNewerSuccessor = hasProvenNewerSuccessorGeneration(
            running: running,
            turnGeneration: turnGeneration,
            snapshotGeneration: snapshotGeneration
        )
        let predecessorMismatch = hasPredecessorGenerationOrFinishMismatch(
            running: running,
            liveIsFinished: liveIsFinished,
            turnGeneration: turnGeneration,
            snapshotGeneration: snapshotGeneration
        )

        switch VoiceTurnControl.classifyRecoveredRunning(
            submittedPrompt: submittedPrompt,
            inflightUser: runningPrompt,
            queuedPrompts: queuedPrompts
        ) {
        case .ownedRunning:
            if hasProvenNewerSuccessor {
                // Another turn stamped `liveID` with an earlier generation while our ask started at
                // `snapshotGeneration`: repurpose `liveID` without touching its generation and
                // reserve our ask for promotion onto the verified successor generation.
                let payload = makeRepurposedPendingPromotion(
                    liveID: liveID,
                    itemLine: itemLine,
                    itemText: itemText,
                    item: item,
                    isTextOnly: isTextOnly,
                    after: after,
                    queuedPrompts: queuedPrompts,
                    displayPrompts: displayPrompts,
                    usesAuthorityPending: usesAuthorityPending,
                    snapshotGeneration: snapshotGeneration,
                    gatewayHeld: &gatewayHeld,
                    expectedFromGateway: &expectedFromGateway,
                    repurposedProvisionalTurns: &repurposedProvisionalTurns,
                    voiceTurnControl: &voiceTurnControl,
                    makeHeldToken: makeHeldToken
                )
                return .repurposedPendingPromotion(
                    heldToken: payload.heldToken,
                    repurposed: payload.repurposed,
                    pendingPromotion: payload.pendingPromotion,
                    droppedRedirects: payload.droppedRedirects,
                    addedCaptionTexts: payload.addedCaptionTexts,
                    dropped: payload.dropped
                )
            }
            if liveIsFinished {
                // `liveID` already finished without positive proof of a newer successor generation:
                // settle / fail closed cleanly with NO `pendingAttachPromotion`.
                let fail = voiceTurnControl.failClosedUnconfirmed(turnID: liveID)
                if fail.hadDeferredStop { unconfirmedCancelledTurnIDs.insert(liveID) }
                return .failedClosed(hadDeferredStop: fail.hadDeferredStop, droppedRedirects: fail.droppedRedirects)
            }
            let actions = voiceTurnControl.confirmSubmit(turnID: liveID)
            return .confirmOwnedRunning(actions, snapshotGeneration: snapshotGeneration)

        case .queuedBehindOtherTurn(let queueIndex):
            if !running, queueIndex == 0, !liveIsFinished {
                // Idle chat where our ask is uniquely queued at index 0 and has not started yet:
                // keep `liveID` unconfirmed until `message.start` triggers verification.
                return .awaitStartVerification
            }
            let heldToken = makeHeldToken()
            let attached = bindVoiceAskInQueue(
                queueIndex: queueIndex,
                queuedPrompts: queuedPrompts,
                displayPrompts: displayPrompts,
                usesAuthorityPending: usesAuthorityPending,
                itemLine: itemLine,
                submittedPrompt: submittedPrompt,
                item: item,
                isTextOnly: isTextOnly,
                after: after,
                heldToken: heldToken,
                gatewayHeld: &gatewayHeld,
                expectedFromGateway: &expectedFromGateway
            )
            let repurposeResult = voiceTurnControl.repurposeProvisional(turnID: liveID, heldToken: heldToken)
            let repurposed = LiveDelegationBridge.RepurposedProvisionalTurn(
                heldToken: heldToken,
                isRemoteTurn: running,
                text: itemText
            )
            repurposedProvisionalTurns[liveID] = repurposed
            return .repurposedQueuedBehindOther(
                running: running,
                heldToken: heldToken,
                repurposed: repurposed,
                droppedRedirects: repurposeResult.droppedRedirects,
                addedCaptionTexts: attached.addedCaptionTexts,
                dropped: attached.dropped,
                keepQueueUncertain: predecessorMismatch
            )

        case .ambiguousOrUnowned:
            let fail = voiceTurnControl.failClosedUnconfirmed(turnID: liveID)
            if fail.hadDeferredStop { unconfirmedCancelledTurnIDs.insert(liveID) }
            return .failedClosed(hadDeferredStop: fail.hadDeferredStop, droppedRedirects: fail.droppedRedirects)
        }
    }
}

public extension LiveDelegationBridge.Actions {
    func markHeldTokenCancelled(_ token: UUID) {}
    func consumeUnconfirmedCancel(turnID: String) {}
}
