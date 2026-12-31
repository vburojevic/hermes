import Foundation

/// Which opened chats a gateway's window lets go of (`docs/chat.md` §3c): it keeps the most
/// recently opened ones, and never one that is open, pinned, or still has something going on.
/// Bounds the memory a Mac window grows by as the person goes through many chats.
public enum ConversationCacheEviction {
    /// How many opened chats a gateway's window keeps besides the ones it can't let go of.
    public static let defaultCapacity = 12

    /// `order` with `key` moved to its most recent end (added when it wasn't there).
    public static func touching(_ key: String, in order: [String]) -> [String] {
        var order = order
        order.removeAll { $0 == key }
        order.append(key)
        return order
    }

    /// The chats to let go of, oldest first: as few as bring `order` (oldest first, one entry
    /// per opened chat) down to `capacity`, skipping the `pinned` ones and the ones that
    /// `canEvict` keeps. Fewer, or none, when too many are kept.
    public static func victims(
        order: [String], capacity: Int, pinned: Set<String>, canEvict: (String) -> Bool
    ) -> [String] {
        var excess = order.count - max(capacity, 0)
        guard excess > 0 else { return [] }
        var victims: [String] = []
        for key in order where excess > 0 && !pinned.contains(key) && canEvict(key) {
            victims.append(key)
            excess -= 1
        }
        return victims
    }

    /// Everything that makes an opened chat unsafe to drop from the cache (`docs/chat.md` §3c):
    /// on screen, in Talk, running or finishing a turn, holding an approval or waiting question,
    /// carrying unsent composer state (text, command pill, quote, references, attachments, files,
    /// skills, dictation, or a message edit), watching a running process, or holding detached or
    /// unsaved Inspector state.
    public struct Eligibility: Equatable, Sendable {
        public var isOnScreen: Bool = false
        public var isInTalkCall: Bool = false
        public var isWorking: Bool = false
        public var isFinishing: Bool = false
        public var hasLiveTurn: Bool = false
        public var hasPendingUser: Bool = false
        public var hasPendingApproval: Bool = false
        public var hasWaitingApprovals: Bool = false
        public var hasOpenRequests: Bool = false
        public var hasQueuedMessages: Bool = false
        public var hasGatewayHeld: Bool = false
        public var hasWaitingOnGateway: Bool = false
        public var hasDraftText: Bool = false
        public var hasDraftCommand: Bool = false
        public var hasDraftQuotes: Bool = false
        public var hasDraftReferences: Bool = false
        public var isDictating: Bool = false
        public var isEditingMessage: Bool = false
        public var hasAttachments: Bool = false
        public var hasFiles: Bool = false
        public var hasSkills: Bool = false
        public var hasRunningProcess: Bool = false
        public var hasDetachedInspector: Bool = false
        public var hasUnsavedInspectorEdits: Bool = false
        public var hasPendingAttachment: Bool = false
        public var hasVisibleHelpers: Bool = false

        public init(
            isOnScreen: Bool = false,
            isInTalkCall: Bool = false,
            isWorking: Bool = false,
            isFinishing: Bool = false,
            hasLiveTurn: Bool = false,
            hasPendingUser: Bool = false,
            hasPendingApproval: Bool = false,
            hasWaitingApprovals: Bool = false,
            hasOpenRequests: Bool = false,
            hasQueuedMessages: Bool = false,
            hasGatewayHeld: Bool = false,
            hasWaitingOnGateway: Bool = false,
            hasDraftText: Bool = false,
            hasDraftCommand: Bool = false,
            hasDraftQuotes: Bool = false,
            hasDraftReferences: Bool = false,
            isDictating: Bool = false,
            isEditingMessage: Bool = false,
            hasAttachments: Bool = false,
            hasFiles: Bool = false,
            hasSkills: Bool = false,
            hasRunningProcess: Bool = false,
            hasDetachedInspector: Bool = false,
            hasUnsavedInspectorEdits: Bool = false,
            hasPendingAttachment: Bool = false,
            hasVisibleHelpers: Bool = false
        ) {
            self.isOnScreen = isOnScreen
            self.isInTalkCall = isInTalkCall
            self.isWorking = isWorking
            self.isFinishing = isFinishing
            self.hasLiveTurn = hasLiveTurn
            self.hasPendingUser = hasPendingUser
            self.hasPendingApproval = hasPendingApproval
            self.hasWaitingApprovals = hasWaitingApprovals
            self.hasOpenRequests = hasOpenRequests
            self.hasQueuedMessages = hasQueuedMessages
            self.hasGatewayHeld = hasGatewayHeld
            self.hasWaitingOnGateway = hasWaitingOnGateway
            self.hasDraftText = hasDraftText
            self.hasDraftCommand = hasDraftCommand
            self.hasDraftQuotes = hasDraftQuotes
            self.hasDraftReferences = hasDraftReferences
            self.isDictating = isDictating
            self.isEditingMessage = isEditingMessage
            self.hasAttachments = hasAttachments
            self.hasFiles = hasFiles
            self.hasSkills = hasSkills
            self.hasRunningProcess = hasRunningProcess
            self.hasDetachedInspector = hasDetachedInspector
            self.hasUnsavedInspectorEdits = hasUnsavedInspectorEdits
            self.hasPendingAttachment = hasPendingAttachment
            self.hasVisibleHelpers = hasVisibleHelpers
        }

        public var canEvict: Bool {
            !isOnScreen && !isInTalkCall
                && !isWorking && !isFinishing && !hasLiveTurn && !hasPendingUser
                && !hasPendingApproval && !hasWaitingApprovals && !hasOpenRequests
                && !hasQueuedMessages && !hasGatewayHeld && !hasWaitingOnGateway
                && !hasDraftText && !hasDraftCommand && !hasDraftQuotes && !hasDraftReferences
                && !isDictating && !isEditingMessage
                && !hasAttachments && !hasFiles && !hasSkills
                && !hasRunningProcess && !hasDetachedInspector && !hasUnsavedInspectorEdits
                && !hasPendingAttachment && !hasVisibleHelpers
        }
    }

    /// How an evicted Bot chat releases its gateway attachment without disturbing a rapid reopen.
    public enum ReleaseAction: Equatable, Sendable {
        /// Nothing to send (no runtime was created, or legacy Hermes already saw a reopen).
        case none
        /// Hermes 1.0 session authority: detach this device's own subscription id.
        case detach(runtime: String, subscription: String)
        /// Legacy Hermes: close the idle runtime only when the chat has not been reopened.
        case close(runtime: String)
    }

    public static func releaseAction(
        sessionAuthority: Bool, runtime: String?, subscription: String?, reopened: Bool
    ) -> ReleaseAction {
        guard let runtime else { return .none }
        if sessionAuthority {
            guard let subscription else { return .none }
            return .detach(runtime: runtime, subscription: subscription)
        }
        return reopened ? .none : .close(runtime: runtime)
    }

    /// The session state decoded from a `session.resume` reply that `ConversationModel` applies
    /// before `PendingAttachment` clears: runtime and subscription ids, running status, queued
    /// prompt, pending connection, open server requests, and Hermes 0.23 session prompts.
    public struct ResumeSnapshot: Sendable {
        public enum OpenRequest: Sendable {
            case approval(id: String, ApprovalRequest)
            case request(id: String, HermesRequest)

            public var id: String {
                switch self {
                case .approval(let id, _), .request(let id, _): id
                }
            }
        }

        public let runtimeSessionID: String
        public let subscriptionID: String?
        public let isRunning: Bool
        public let queuedPrompt: String?
        public let pendingConnection: HermesRequest?
        public let openRequestIDs: Set<String>?
        public let rawOpenRequestIDs: [String]?
        public let openRequests: [OpenRequest]
        public let rawPrompts: JSONValue?
        public let raw: JSONValue

        public init?(_ snapshot: JSONValue) {
            guard let runtime = snapshot["session_id"]?.stringValue else { return nil }
            self.runtimeSessionID = runtime
            self.subscriptionID = snapshot["subscription_id"]?.stringValue
            self.isRunning = snapshot["running"]?.boolValue ?? false
            self.queuedPrompt = GatewayQueue.queuedPrompt(in: snapshot)
            self.pendingConnection = snapshot["pending_connection"].flatMap { HermesRequest.connection(from: $0) }
            self.openRequestIDs = RequestSync.openIDs(snapshot["open_requests"])
            if case .array(let rows)? = snapshot["open_requests"] {
                self.rawOpenRequestIDs = rows.compactMap { $0["id"]?.stringValue }
                self.openRequests = rows.compactMap { row -> OpenRequest? in
                    guard let id = row["id"]?.stringValue, let method = row["method"]?.stringValue else { return nil }
                    let serverRequest = GatewayServerRequest(id: id, method: method, params: row["params"] ?? .object([:]))
                    if let approval = GatewayTurnDecoder.approval(from: serverRequest) {
                        return .approval(id: id, approval)
                    }
                    if let other = HermesRequest.parse(serverRequest) {
                        return .request(id: id, other)
                    }
                    return nil
                }
            } else {
                self.rawOpenRequestIDs = nil
                self.openRequests = []
            }
            self.rawPrompts = snapshot["prompts"]
            self.raw = snapshot
        }
    }

    /// Tracks a chat's in-flight `session.resume` attach (`docs/chat.md` §3c.5).
    ///
    /// Keeps `isPending` true (feeding `Eligibility.hasPendingAttachment`) across both the async
    /// `session.resume` call and the synchronous `apply` of its decoded reply. `isPending` clears
    /// only after `apply` returns, followed by `onSettled` to recheck cache capacity, so any active
    /// turn, queued prompt, approval, or open request is already recorded in `Eligibility` before
    /// eviction can inspect the chat, while an idle reply lets an excess chat evict promptly.
    @MainActor
    public final class PendingAttachment {
        private var latestGeneration: UInt64 = 0
        private var inFlight: (generation: UInt64, task: Task<Bool?, Never>)?

        /// `true` while `session.resume` is in flight or applying its snapshot.
        public var isPending: Bool { inFlight != nil }

        public init() {}

        /// Coalesces onto an existing in-flight attach, or starts one that awaits `resume`, decodes
        /// the reply into a `ResumeSnapshot`, applies it while `isPending` is still `true`, then
        /// clears `isPending` and invokes `onSettled` when `shouldContinue()` holds and no newer
        /// attach replaced it.
        public func attach(
            shouldContinue: @escaping @MainActor () -> Bool,
            resume: @escaping @MainActor () async -> JSONValue?,
            apply: @escaping @MainActor (ResumeSnapshot) -> Bool?,
            onSettled: @escaping @MainActor () -> Void
        ) async -> Bool? {
            if let existing = inFlight?.task { return await existing.value }
            guard shouldContinue() else { return nil }
            latestGeneration &+= 1
            let generation = latestGeneration
            let task = Task<Bool?, Never> { [weak self] in
                defer {
                    if let self, self.inFlight?.generation == generation { self.inFlight = nil }
                    if let self, self.latestGeneration == generation, !self.isPending, shouldContinue() {
                        onSettled()
                    }
                }
                guard let raw = await resume() else { return nil }
                guard let self, self.inFlight?.generation == generation, shouldContinue(), !Task.isCancelled else {
                    return nil
                }
                guard let snapshot = ResumeSnapshot(raw) else { return nil }
                return apply(snapshot)
            }
            inFlight = (generation, task)
            return await task.value
        }

        /// Waits for an in-flight attach to finish applying and returns its result, or `nil` when
        /// none is running.
        @discardableResult
        public func waitIfPending() async -> Bool? {
            guard let task = inFlight?.task else { return nil }
            return await task.value
        }

        /// Cancels any in-flight attach and clears `isPending` immediately.
        public func cancel() {
            inFlight?.task.cancel()
            inFlight = nil
        }
    }

    /// How background sync (`keepCurrent`) reads a batch of chats without growing the cache past
    /// capacity or moving foreground recency: cached chats reuse their live model; uncached chats
    /// read through a transient model that writes to `TranscriptCache` and tears down afterward.
    public enum SyncTarget: Equatable, Sendable {
        case cached(String)
        case transient(String)
    }

    public static func syncTargets(for keys: [String], cached: Set<String>) -> [SyncTarget] {
        var seen: Set<String> = []
        var targets: [SyncTarget] = []
        for key in keys where seen.insert(key).inserted {
            targets.append(cached.contains(key) ? .cached(key) : .transient(key))
        }
        return targets
    }
}

/// Widths a layout reads only through its breakpoints: a value that moves with every frame of a
/// resize or a panel's slide changes only when it crosses one, so the views reading it aren't
/// invalidated on every frame (`docs/chat.md` §3c).
public enum LayoutBucket {
    /// The largest of `breakpoints` that `width` reaches, or 0 below all of them.
    public static func breakpoint(_ width: CGFloat, among breakpoints: [CGFloat]) -> CGFloat {
        breakpoints.filter { width >= $0 }.max() ?? 0
    }

    /// `value` rounded to the nearest multiple of `step` (unchanged for a step of 0 or less).
    public static func rounded(_ value: CGFloat, step: CGFloat) -> CGFloat {
        guard step > 0, value.isFinite else { return value }
        return (value / step).rounded() * step
    }

    /// Whether a view that reads a width in `step`-sized moves and against `marks` should take
    /// `new` over the `shown` one: it moved at least `step`, crossed a mark (`width >= mark` on
    /// one side, not the other), or appeared or went away. Every comparison with a mark reads the
    /// same on the shown width as on the exact one, so a narrow or compact switch is never late.
    public static func moves(_ shown: CGFloat, to new: CGFloat, step: CGFloat, marks: [CGFloat] = []) -> Bool {
        guard shown != new else { return false }
        if (shown > 0) != (new > 0) || abs(new - shown) >= step { return true }
        return marks.contains { (shown >= $0) != (new >= $0) }
    }

    /// `moves(_:to:step:marks:)` for a size, which also moves when its height does or when it
    /// turns (wider than tall on one side, not the other). The turn is read against
    /// `comparedWidth` when the view compares the height with another width, the window's.
    public static func moves(
        _ shown: CGSize, to new: CGSize, step: CGFloat, widthMarks: [CGFloat] = [], comparedWidth: CGFloat? = nil
    ) -> Bool {
        guard shown != new else { return false }
        if moves(shown.width, to: new.width, step: step, marks: widthMarks)
            || moves(shown.height, to: new.height, step: step) { return true }
        return ((comparedWidth ?? shown.width) > shown.height) != ((comparedWidth ?? new.width) > new.height)
    }
}

/// What a reply's text view does when its width changes (`docs/chat.md` §3c). Laying out a long
/// reply again costs a frame of its own, so while the width moves with every frame (a live
/// resize, a panel sliding) it lays out at most every `interval` and once more when the width
/// holds still: the words keep following the edge without laying out each reply every frame.
public enum ReplyRelayout: Equatable, Sendable {
    /// Too small a change to show: keep the layout.
    case keep
    /// Laid out a moment ago: keep the layout and lay out once the width settles.
    case settleLater
    /// Lay out for the new width now.
    case now

    /// The least time between two layouts while the width moves, and how long it holds still
    /// before the last one.
    public static let interval: TimeInterval = 0.1
    /// A jump this large outside a live resize is a new place (a window snapped, a panel shown
    /// at once), laid out now.
    public static let jump: CGFloat = 160
    /// Widths this close lay out the same lines.
    public static let tolerance: CGFloat = 0.25

    /// What to do when the width goes from `laidOut` (nil before the first layout) to `width`,
    /// `sinceLayout` after the last layout, inside a live resize or not.
    public static func decide(
        laidOut: CGFloat?, width: CGFloat, inLiveResize: Bool, sinceLayout: TimeInterval
    ) -> ReplyRelayout {
        guard let laidOut, width > 0 else { return .now }
        let change = abs(width - laidOut)
        if change <= tolerance { return .keep }
        if sinceLayout >= interval { return .now }
        return inLiveResize || change < jump ? .settleLater : .now
    }
}

extension LiveTurn {
    /// Words and reasoning streaming into a turn that's already writing change only its text, so
    /// the chat takes them in without redrawing the turn and its derived state for each one, and
    /// catches up a frame or so later (`docs/chat.md` §3). An event that changes anything else
    /// redraws at once: one that ends a wait on an approval, clears a status line or the
    /// compacting note, or starts a new reasoning step.
    public func redrawsLater(for event: TurnEvent) -> Bool {
        guard turn.state == .streaming, !isCompacting else { return false }
        switch event {
        case .textDelta: return status == nil
        case .reasoning(let text, _):
            guard !text.isEmpty, case .reasoning? = turn.steps.last else { return false }
            return true
        default: return false
        }
    }
}
