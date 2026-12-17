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
            hasPendingAttachment: Bool = false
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
                && !hasPendingAttachment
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
        sessionAuthority: Bool, runtime: String?, subscription: String?, reopened: Bool, sessionBusy: Bool = false
    ) -> ReleaseAction {
        guard let runtime else { return .none }
        if sessionAuthority {
            guard let subscription else { return .none }
            return .detach(runtime: runtime, subscription: subscription)
        }
        return (reopened || sessionBusy) ? .none : .close(runtime: runtime)
    }

    /// Whether a `session.resume` reply reports active work on the gateway (running turn, queued
    /// prompt, pending connection, open requests, or open prompts), so legacy eviction never closes
    /// a session another device is still driving.
    public static func snapshotLooksBusy(_ snapshot: JSONValue) -> Bool {
        if snapshot["running"]?.boolValue == true { return true }
        if GatewayQueue.queuedPrompt(in: snapshot) != nil { return true }
        if let pending = snapshot["pending_connection"], HermesRequest.connection(from: pending) != nil { return true }
        if case .array(let requests)? = snapshot["open_requests"], !requests.isEmpty { return true }
        if case .array(let prompts)? = snapshot["prompts"], !prompts.isEmpty { return true }
        return false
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
