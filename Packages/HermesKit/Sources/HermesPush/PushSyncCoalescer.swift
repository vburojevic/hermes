import Foundation

/// Event-driven coalescing and digest memoization for `PushCenter`'s extension/widget syncs.
///
/// Replaces fixed 3-second polling: mutations mark one or more dirty areas and arm a short
/// coalescing window (`debounceInterval`, default 2 s). Unchanged digests short-circuit with zero
/// `UserDefaults` or disk I/O. Entering the background flushes synchronous extension surfaces before
/// suspension so extensions stay current.
public struct PushSyncCoalescer: Sendable {
    public struct Dirty: OptionSet, Sendable, Hashable {
        public let rawValue: UInt8

        public init(rawValue: UInt8) { self.rawValue = rawValue }

        public static let catalog = Dirty(rawValue: 1 << 0)
        public static let widgetDirectory = Dirty(rawValue: 1 << 1)
        public static let botChats = Dirty(rawValue: 1 << 2)
        public static let faces = Dirty(rawValue: 1 << 3)
        public static let gateways = Dirty(rawValue: 1 << 4)
        public static let presence = Dirty(rawValue: 1 << 5)
        public static let botNames = Dirty(rawValue: 1 << 6)
        public static let unread = Dirty(rawValue: 1 << 7)

        /// Surfaces safe to publish synchronously on scene resignation or background entry.
        public static let syncFlushMask: Dirty = [.catalog, .widgetDirectory, .botChats, .botNames, .unread]

        public static let all: Dirty = [.catalog, .widgetDirectory, .botChats, .faces, .gateways, .presence, .botNames, .unread]
    }

    public let debounceInterval: TimeInterval
    public private(set) var pending: Dirty = []
    public private(set) var scheduledFor: Date?

    /// Last synced digest per named surface, so unchanged inputs perform zero storage I/O.
    private var syncedDigests: [String: Int] = [:]

    public init(debounceInterval: TimeInterval = 2.0) {
        self.debounceInterval = max(0, debounceInterval)
    }

    /// Marks `areas` dirty at `now`. Returns `true` when the caller should arm (or reschedule) its
    /// debounce timer for `scheduledFor`.
    @discardableResult
    public mutating func markDirty(_ areas: Dirty, now: Date) -> Bool {
        guard !areas.isEmpty else { return false }
        let hadPending = !pending.isEmpty
        pending.formUnion(areas)
        scheduledFor = now.addingTimeInterval(debounceInterval)
        return !hadPending
    }

    /// Returns any dirty areas that are due at `now` and clears them. Returns empty if the
    /// coalescing window hasn't elapsed yet.
    public mutating func takeDue(now: Date) -> Dirty {
        guard !pending.isEmpty, let due = scheduledFor, now >= due else { return [] }
        let ready = pending
        pending = []
        scheduledFor = nil
        return ready
    }

    /// Immediately drains all pending dirty areas.
    public mutating func flushNow() -> Dirty {
        let ready = pending
        pending = []
        scheduledFor = nil
        return ready
    }

    /// Immediately drains only the pending bits contained in `mask` (such as synchronous extension
    /// writes on resign-active), preserving any remaining async-only flags such as `.faces`.
    public mutating func flushSync(_ mask: Dirty = .syncFlushMask) -> Dirty {
        let ready = pending.intersection(mask)
        pending.subtract(mask)
        if pending.isEmpty { scheduledFor = nil }
        return ready
    }

    /// Returns `true` when `digest` differs from the last recorded digest for `surface`.
    /// Call `recordSynced(digest:for:)` once the write completes.
    public func needsSync(digest: Int, for surface: String) -> Bool {
        syncedDigests[surface] != digest
    }

    public mutating func recordSynced(digest: Int, for surface: String) {
        syncedDigests[surface] = digest
    }

    public mutating func invalidate(surface: String) {
        syncedDigests[surface] = nil
    }

    public mutating func invalidateAllDigests() {
        syncedDigests.removeAll()
    }
}

/// Computes the nearest eligible periodic maintenance deadline for `PushCenter`.
///
/// Offline gateways, gateways currently mid-check, and iOS presence without a push token are
/// skipped until state changes re-arm the scheduler, so maintenance neither sleeps past retries
/// and keep-alives nor spins at 1 s while offline.
public enum PushPeriodicSchedule {
    public struct Gateway: Sendable, Equatable {
        public var id: UUID
        public var isOnline: Bool
        public var isOn: Bool
        public var isRegistering: Bool
        public var registeredAt: Date?
        public var facesRenderedAt: Date?
        public var hasFacePhotoFallbacks: Bool
        public var lastPresenceAt: Date?

        public init(
            id: UUID,
            isOnline: Bool,
            isOn: Bool,
            isRegistering: Bool,
            registeredAt: Date?,
            facesRenderedAt: Date? = nil,
            hasFacePhotoFallbacks: Bool = false,
            lastPresenceAt: Date? = nil
        ) {
            self.id = id
            self.isOnline = isOnline
            self.isOn = isOn
            self.isRegistering = isRegistering
            self.registeredAt = registeredAt
            self.facesRenderedAt = facesRenderedAt
            self.hasFacePhotoFallbacks = hasFacePhotoFallbacks
            self.lastPresenceAt = lastPresenceAt
        }
    }

    public enum Platform: Sendable, Equatable {
        case iOS(hasDeviceToken: Bool)
        case macOS(openAskedAt: Date)
    }

    public static let registrationRefreshInterval: TimeInterval = 3600
    public static let initialRegistrationDelay: TimeInterval = 2
    public static let faceFallbackRetryInterval: TimeInterval = 60
    public static let presenceRefreshInterval: TimeInterval = 50
    public static let macBadgeRefreshInterval: TimeInterval = 30

    /// Seconds until the next eligible periodic wake, or `nil` when no gateway has eligible
    /// periodic work right now (caller stays idle until a state change re-arms the timer).
    public static func nextDelay(gateways: [Gateway], platform: Platform, now: Date) -> TimeInterval? {
        var nearest: TimeInterval?

        func consider(_ interval: TimeInterval) {
            let clamped = max(1, interval)
            if let existing = nearest {
                nearest = min(existing, clamped)
            } else {
                nearest = clamped
            }
        }

        for gateway in gateways where gateway.isOnline {
            if !gateway.isRegistering {
                if let registered = gateway.registeredAt {
                    consider(registrationRefreshInterval - now.timeIntervalSince(registered))
                } else {
                    consider(initialRegistrationDelay)
                }
            }

            if case .iOS(let hasDeviceToken) = platform {
                if gateway.hasFacePhotoFallbacks {
                    if let rendered = gateway.facesRenderedAt {
                        consider(max(5, faceFallbackRetryInterval - now.timeIntervalSince(rendered)))
                    } else {
                        consider(5)
                    }
                }
                if hasDeviceToken, gateway.isOn {
                    if let last = gateway.lastPresenceAt {
                        consider(presenceRefreshInterval - now.timeIntervalSince(last))
                    } else {
                        consider(1)
                    }
                }
            }
        }

        if case .macOS(let openAskedAt) = platform,
           gateways.contains(where: { $0.isOnline && $0.isOn }) {
            consider(macBadgeRefreshInterval - now.timeIntervalSince(openAskedAt))
        }

        return nearest
    }
}

/// Generation-guarded foreground presence gate for `PushCenter`.
///
/// Prevents a delayed `check` or debounced sync started in an earlier active session from sending
/// `presence foreground` after the app enters the background (or across a rapid background/return).
public struct PushPresenceGate: Sendable, Equatable {
    public private(set) var isActive = false
    public private(set) var generation = 0

    public init() {}

    @discardableResult
    public mutating func didBecomeActive() -> Int {
        isActive = true
        generation &+= 1
        return generation
    }

    @discardableResult
    public mutating func didEnterBackground() -> Int {
        isActive = false
        generation &+= 1
        return generation
    }

    public func canSendForeground(for capturedGeneration: Int) -> Bool {
        isActive && generation == capturedGeneration
    }
}

/// Coordinates a single active `PushCenter` sync worker across rapid dirty batches and brief
/// `inactive -> active` re-entries (where `PushPresenceGate.generation` advances without entering
/// background).
///
/// If a newer generation arrives while an older worker is still suspended awaiting a network call,
/// the older worker is retired and a replacement worker is started for the new generation. When
/// the retired worker later exits, its stale `workerID` cannot clear the replacement's handle, so
/// subsequent dirty batches never stall behind a completed task.
public struct PushSyncWorkerCoordinator: Sendable, Equatable {
    public enum EnqueueAction: Sendable, Equatable {
        case coalescedIntoActive
        case start(workerID: Int, cancellingPrevious: Bool)
    }

    public private(set) var pending: PushSyncCoalescer.Dirty = []
    public private(set) var activeWorkerID: Int?
    public private(set) var activeGeneration: Int?
    private var nextWorkerID = 0

    public init() {}

    public var isRunning: Bool { activeWorkerID != nil }

    /// Unions `dirty` into the pending set and reports whether the existing active worker will
    /// drain it or a fresh worker must be spawned (cancelling any retired prior worker).
    public mutating func enqueue(_ dirty: PushSyncCoalescer.Dirty, generation: Int) -> EnqueueAction {
        pending.formUnion(dirty)
        if activeWorkerID != nil, activeGeneration == generation {
            return .coalescedIntoActive
        }
        let hadPrevious = activeWorkerID != nil
        nextWorkerID &+= 1
        let workerID = nextWorkerID
        activeWorkerID = workerID
        activeGeneration = generation
        return .start(workerID: workerID, cancellingPrevious: hadPrevious)
    }

    /// Takes the next pending batch for `workerID`, or returns `nil` when `workerID` is retired or
    /// no work remains (clearing active ownership when the current worker drains cleanly).
    public mutating func takeBatch(for workerID: Int) -> PushSyncCoalescer.Dirty? {
        guard activeWorkerID == workerID else { return nil }
        guard !pending.isEmpty else {
            activeWorkerID = nil
            activeGeneration = nil
            return nil
        }
        let batch = pending
        pending = []
        return batch
    }

    /// Releases worker ownership when `workerID` exits, ignoring retired workers so they never
    /// clear a replacement worker's handle.
    public mutating func finish(workerID: Int) {
        guard activeWorkerID == workerID else { return }
        activeWorkerID = nil
        activeGeneration = nil
    }

    /// Retires any active worker (e.g. when entering background) and optionally discards pending
    /// foreground work.
    public mutating func cancelAll(clearPending: Bool = true) {
        activeWorkerID = nil
        activeGeneration = nil
        if clearPending { pending = [] }
    }
}

/// Tracks the last badge count successfully applied by this process, invalidating across
/// activation, background transitions, and external writes (such as the Notification Service
/// Extension setting the iOS icon badge while the app was away).
public struct BadgeApplyTracker: Sendable, Equatable {
    public private(set) var lastApplied: Int?
    public private(set) var generation = 0

    public init() {}

    public func shouldApply(_ badge: Int) -> Bool {
        lastApplied != badge
    }

    public mutating func beginApply() -> Int {
        generation
    }

    public mutating func didApply(_ badge: Int, generation captured: Int) {
        if generation == captured {
            lastApplied = badge
        }
    }

    public mutating func didFail() {
        lastApplied = nil
    }

    public mutating func invalidate() {
        generation &+= 1
        lastApplied = nil
    }
}

/// Per-gateway comparison and coalescing buffer for `PushCenter.unreadChanged`.
///
/// Identical repeated snapshots short-circuit before touching `PushShared` (`UserDefaults`), while
/// mutations coalesce until flushed (including synchronous flush before `reportAway`). External
/// reads, notices, and scene activation invalidate cached snapshots so storage reconciles.
public struct UnreadSyncBuffer: Sendable, Equatable {
    public struct Snapshot: Equatable, Sendable {
        public var chats: [UnreadChat]
        public var awaiting: [UnreadChat]
        public var countable: CountableChats

        public init(chats: [UnreadChat], awaiting: [UnreadChat], countable: CountableChats) {
            self.chats = chats
            self.awaiting = awaiting
            self.countable = countable
        }
    }

    private struct OffscreenNotice: Equatable, Sendable {
        var entry: UnreadChat
        var chat: ReadNotices.Chat
        var muteKeys: [String]
    }

    private var lastPersisted: [UUID: Snapshot] = [:]
    private var pending: [UUID: Snapshot] = [:]
    private var pendingClears: [UUID: [ReadNotices.Chat]] = [:]
    private var offscreenNotices: [UUID: [OffscreenNotice]] = [:]

    public init() {}

    public var hasPending: Bool { !pending.isEmpty || !pendingClears.isEmpty }

    /// Records a new unread snapshot for `gateway`. Returns `true` only when it differs from what
    /// is already queued or last persisted, so unchanged recomputations perform zero storage I/O.
    @discardableResult
    public mutating func submit(_ snapshot: Snapshot, gateway: UUID) -> Bool {
        if let queued = pending[gateway] {
            guard queued != snapshot else { return false }
            pending[gateway] = snapshot
            pendingClears[gateway] = nil
            return true
        }
        guard lastPersisted[gateway] != snapshot else { return false }
        pending[gateway] = snapshot
        pendingClears[gateway] = nil
        return true
    }

    /// Persists all pending gateway snapshots and targeted visible-notice clears into `shared`
    /// and returns whether any gateway's badge contribution changed.
    @discardableResult
    public mutating func flush(into shared: PushShared, at date: Date = .now) -> Bool {
        guard !pending.isEmpty || !pendingClears.isEmpty else { return false }
        let batch = pending
        pending.removeAll()
        let clears = pendingClears
        pendingClears.removeAll()
        var changed = false
        for (gateway, snapshot) in batch {
            let listed = shared.recordCountable(snapshot.countable, gateway: gateway)
            var mergedAwaiting = snapshot.awaiting
            if var tracked = offscreenNotices[gateway] {
                let reads = shared.reads(gateway: gateway)
                tracked.removeAll { item in
                    // (a) App has now accounted for this chat in its own unread snapshot.
                    if snapshot.chats.contains(where: { $0.isSameChat(as: item.entry) || $0.matches(item.chat) }) {
                        return true
                    }
                    // (b) No longer countable or unmarked.
                    if !snapshot.countable.contains(item.chat) || snapshot.countable.isUnmarked(item.chat) {
                        return true
                    }
                    // (c) Muted on this gateway.
                    let keys = item.muteKeys + Array(item.chat.ids) + [item.entry.key]
                    if shared.isMuted(gateway: gateway, keys: keys, at: date) {
                        return true
                    }
                    // (d) Already read on any device.
                    if item.entry.isRead(by: reads) {
                        return true
                    }
                    return false
                }
                for item in tracked where !mergedAwaiting.contains(where: { $0.isSameChat(as: item.entry) }) {
                    mergedAwaiting.append(item.entry)
                }
                offscreenNotices[gateway] = tracked.isEmpty ? nil : tracked
            }
            let unread = shared.recordUnread(snapshot.chats, awaiting: mergedAwaiting, gateway: gateway)
            // Prune any tracked offscreen entry no longer present in shared after recordUnread.
            if var tracked = offscreenNotices[gateway] {
                let persisted = shared.unread(gateway: gateway)
                tracked.removeAll { item in
                    !persisted.contains(where: { $0.isSameChat(as: item.entry) || $0.matches(item.chat) })
                }
                offscreenNotices[gateway] = tracked.isEmpty ? nil : tracked
            }
            // Always memoize the reconciled snapshot even while offscreen notices remain tracked,
            // so unchanged recomputations perform zero UserDefaults I/O; actual notice, read, mute,
            // or countability changes invalidate `lastPersisted[gateway]` explicitly.
            lastPersisted[gateway] = snapshot
            if listed || unread { changed = true }
        }
        for (gateway, chats) in clears {
            for chat in chats where shared.clearUnread(chat, gateway: gateway) {
                changed = true
            }
        }
        return changed
    }

    /// Drops the last-persisted memo for `gateway` after an external read/notice so the next
    /// snapshot reconciles with `PushShared`.
    public mutating func invalidate(gateway: UUID) {
        lastPersisted[gateway] = nil
    }

    /// Retains an offscreen foreground notification for `gateway` and invalidates its memo so a
    /// subsequent stale snapshot submission (including replacement of a queued snapshot or a
    /// background `frontMoved` recomputation before the roster catches up) preserves the
    /// extension's unread entry until the app accounts for it or it is read, muted, or uncountable.
    public mutating func noteOffscreenNotice(_ notice: PushNotice, gateway: UUID, at date: Date = .now) {
        lastPersisted[gateway] = nil
        guard let chat = ReadNotices.chat(of: notice),
              let entry = UnreadChat(notice, at: notice.sentAt ?? date)
        else { return }
        let item = OffscreenNotice(entry: entry, chat: chat, muteKeys: notice.muteKeys)
        var list = offscreenNotices[gateway] ?? []
        if let index = list.firstIndex(where: { $0.entry.isSameChat(as: entry) || $0.entry.matches(chat) }) {
            let existing = list[index]
            if entry.since >= existing.entry.since {
                var mergedMuteKeys = existing.muteKeys
                for key in item.muteKeys where !mergedMuteKeys.contains(key) {
                    mergedMuteKeys.append(key)
                }
                list[index] = OffscreenNotice(entry: entry, chat: chat, muteKeys: mergedMuteKeys)
            }
        } else {
            list.append(item)
        }
        offscreenNotices[gateway] = list
    }

    /// Removes locally read chats, rooms, or Bot profiles from retained offscreen notices for
    /// `gateway` and invalidates its memo so the next snapshot (or targeted clear) removes them.
    /// Returns `true` when at least one retained offscreen notice was cleared.
    @discardableResult
    public mutating func noteRead(
        chats: [String],
        rooms: [String],
        profiles: [String] = [],
        gateway: UUID
    ) -> Bool {
        lastPersisted[gateway] = nil
        guard var list = offscreenNotices[gateway] else { return false }
        let chatSet = Set(chats)
        let roomSet = Set(rooms)
        let profileSet = Set(profiles)
        var removed: [ReadNotices.Chat] = []
        list.removeAll { item in
            let matched = item.chat.room.map { roomSet.contains($0) } == true
                || item.chat.profile.map { profileSet.contains($0) } == true
                || !item.chat.ids.isDisjoint(with: chatSet)
                || !Set(item.entry.ids).isDisjoint(with: chatSet)
            if matched { removed.append(item.chat) }
            return matched
        }
        offscreenNotices[gateway] = list.isEmpty ? nil : list
        guard !removed.isEmpty else { return false }
        var clears = pendingClears[gateway] ?? []
        for chat in removed where !clears.contains(chat) {
            clears.append(chat)
        }
        pendingClears[gateway] = clears
        return true
    }

    /// Removes offscreen notices satisfied by remote read marks for `gateway` and invalidates its
    /// memo so storage reconciles.
    public mutating func noteRead(_ marks: ReadMarks, gateway: UUID) {
        lastPersisted[gateway] = nil
        guard !marks.isEmpty, var list = offscreenNotices[gateway] else { return }
        list.removeAll { $0.entry.isRead(by: marks) }
        offscreenNotices[gateway] = list.isEmpty ? nil : list
    }

    /// Invalidates `gateway`'s memo after a mute update so the next flush prunes muted offscreen
    /// notices even when the app's snapshot is otherwise unchanged.
    public mutating func noteMutesChanged(gateway: UUID) {
        lastPersisted[gateway] = nil
    }

    /// Currently retained offscreen unread entries for `gateway` that haven't yet been absorbed by
    /// the app's own unread snapshot or pruned.
    public func retainedOffscreen(gateway: UUID) -> [UnreadChat] {
        offscreenNotices[gateway]?.map(\.entry) ?? []
    }

    /// Resolved session and room IDs to include in `presence away`'s `unread` payload.
    public struct AwayUnread: Equatable, Sendable {
        public var chats: [String]
        public var rooms: [String]

        public init(chats: [String] = [], rooms: [String] = []) {
            self.chats = chats
            self.rooms = rooms
        }

        public var count: Int { chats.count + rooms.count }
    }

    /// O(1)-lookup index of `UnreadChat` identities matching `UnreadChat.isSameChat(as:)`:
    /// canonical key, room ID, and every session alias.
    private struct ChatIdentityIndex {
        private var keys: Set<String>
        private var rooms: Set<String> = []
        private var ids: Set<String>

        init(minimumCapacity: Int = 0) {
            keys = Set(minimumCapacity: minimumCapacity)
            ids = Set(minimumCapacity: minimumCapacity)
        }

        func containsMatch(for chat: UnreadChat, probes: inout Int) -> Bool {
            probes &+= 1
            if keys.contains(chat.key) { return true }
            if let room = chat.room {
                probes &+= 1
                if rooms.contains(room) { return true }
            }
            for id in chat.ids {
                probes &+= 1
                if ids.contains(id) { return true }
            }
            return false
        }

        mutating func insert(_ chat: UnreadChat) {
            keys.insert(chat.key)
            if let room = chat.room {
                rooms.insert(room)
            }
            for id in chat.ids {
                ids.insert(id)
            }
        }
    }

    /// O(1)-lookup index over an ordered `[UnreadChat]` array returning the first entry matching
    /// `UnreadChat.isSameChat(as:)` in exact array order.
    private struct FirstChatMatchIndex {
        private let entries: [UnreadChat]
        private var firstIndexByKey: [String: Int]
        private var firstIndexByRoom: [String: Int]
        private var firstIndexByID: [String: Int]

        init(_ entries: [UnreadChat]) {
            self.entries = entries
            var byKey: [String: Int] = [:]
            var byRoom: [String: Int] = [:]
            var byID: [String: Int] = [:]
            byKey.reserveCapacity(entries.count)
            byID.reserveCapacity(entries.count)
            for (index, entry) in entries.enumerated() {
                if byKey[entry.key] == nil {
                    byKey[entry.key] = index
                }
                if let room = entry.room, byRoom[room] == nil {
                    byRoom[room] = index
                }
                for id in entry.ids where byID[id] == nil {
                    byID[id] = index
                }
            }
            self.firstIndexByKey = byKey
            self.firstIndexByRoom = byRoom
            self.firstIndexByID = byID
        }

        func containsMatch(for chat: UnreadChat, probes: inout Int) -> Bool {
            probes &+= 1
            if firstIndexByKey[chat.key] != nil { return true }
            if let room = chat.room {
                probes &+= 1
                if firstIndexByRoom[room] != nil { return true }
            }
            for id in chat.ids {
                probes &+= 1
                if firstIndexByID[id] != nil { return true }
            }
            return false
        }

        func firstMatch(for chat: UnreadChat, probes: inout Int) -> UnreadChat? {
            probes &+= 1
            var best = firstIndexByKey[chat.key]
            if let room = chat.room {
                probes &+= 1
                if let index = firstIndexByRoom[room] {
                    best = best.map { min($0, index) } ?? index
                }
            }
            for id in chat.ids {
                probes &+= 1
                if let index = firstIndexByID[id] {
                    best = best.map { min($0, index) } ?? index
                }
            }
            return best.map { entries[$0] }
        }
    }

    /// Resolves the outgoing `presence away` unread session and room IDs by combining the app's
    /// counted `badgeChats`, any `awaitingChats` present on `onBadge`, and any `retained` offscreen
    /// notices present on `onBadge` — deduplicated by `isSameChat(as:)` and respecting read, mute,
    /// and countable/listed exclusions.
    public static func awayUnreadLists(
        badgeChats: [UnreadChat],
        awaitingChats: [UnreadChat],
        onBadge: [UnreadChat],
        retained: [UnreadChat] = [],
        countable: CountableChats? = nil,
        reads: ReadMarks = ReadMarks(),
        isMuted: ([String]) -> Bool = { _ in false },
        resolveBotSession: (String) -> String? = { _ in nil },
        resolveSession: (String) -> String? = { _ in nil }
    ) -> AwayUnread {
        var probes = 0
        return awayUnreadLists(
            badgeChats: badgeChats,
            awaitingChats: awaitingChats,
            onBadge: onBadge,
            retained: retained,
            countable: countable,
            reads: reads,
            isMuted: isMuted,
            resolveBotSession: resolveBotSession,
            resolveSession: resolveSession,
            identityProbes: &probes
        )
    }

    static func awayUnreadLists(
        badgeChats: [UnreadChat],
        awaitingChats: [UnreadChat],
        onBadge: [UnreadChat],
        retained: [UnreadChat] = [],
        countable: CountableChats? = nil,
        reads: ReadMarks = ReadMarks(),
        isMuted: ([String]) -> Bool = { _ in false },
        resolveBotSession: (String) -> String? = { _ in nil },
        resolveSession: (String) -> String? = { _ in nil },
        identityProbes: inout Int
    ) -> AwayUnread {
        var counted: [UnreadChat] = []
        counted.reserveCapacity(badgeChats.count)
        var countedIndex = ChatIdentityIndex(minimumCapacity: badgeChats.count)

        func appendUnique(_ chat: UnreadChat) {
            guard !countedIndex.containsMatch(for: chat, probes: &identityProbes) else { return }
            counted.append(chat)
            countedIndex.insert(chat)
        }

        for chat in badgeChats {
            appendUnique(chat)
        }

        if !onBadge.isEmpty && (!awaitingChats.isEmpty || !retained.isEmpty) {
            let onBadgeIndex = FirstChatMatchIndex(onBadge)
            for chat in awaitingChats where onBadgeIndex.containsMatch(for: chat, probes: &identityProbes) {
                appendUnique(chat)
            }
            for entry in retained {
                guard let badgeEntry = onBadgeIndex.firstMatch(for: entry, probes: &identityProbes) else { continue }
                let mergedIDs = Array(Set(badgeEntry.ids).union(entry.ids)).sorted()
                let mergedKey = badgeEntry.key.hasPrefix("push:") && !entry.key.hasPrefix("push:")
                    ? entry.key : badgeEntry.key
                let candidate = UnreadChat(
                    key: mergedKey,
                    ids: mergedIDs,
                    room: badgeEntry.room ?? entry.room,
                    since: max(badgeEntry.since, entry.since)
                )
                guard !countedIndex.containsMatch(for: candidate, probes: &identityProbes) else { continue }
                guard !candidate.isRead(by: reads) else { continue }
                let noticeChat = ReadNotices.Chat(
                    ids: Set(candidate.ids),
                    profile: candidate.key.hasPrefix("bot:") ? String(candidate.key.dropFirst(4)) : nil,
                    room: candidate.room
                )
                if let countable {
                    guard countable.contains(noticeChat), !countable.isUnmarked(noticeChat) else { continue }
                }
                var muteKeys = candidate.ids
                if !muteKeys.contains(candidate.key) { muteKeys.append(candidate.key) }
                if let room = candidate.room {
                    let roomKey = "group:\(room)"
                    if !muteKeys.contains(roomKey) { muteKeys.append(roomKey) }
                }
                guard !isMuted(muteKeys) else { continue }
                counted.append(candidate)
                countedIndex.insert(candidate)
            }
        }

        var chats: [String] = []
        var seenChats: Set<String> = []
        var rooms: [String] = []
        var seenRooms: Set<String> = []
        for chat in counted {
            if let room = chat.room {
                if seenRooms.insert(room).inserted { rooms.append(room) }
                continue
            }
            let resolvedID: String?
            if chat.key.hasPrefix("bot:") {
                let botName = String(chat.key.dropFirst(4))
                resolvedID = resolveBotSession(botName) ?? chat.ids.first
            } else if let live = resolveSession(chat.key) {
                resolvedID = live
            } else if let live = chat.ids.lazy.compactMap(resolveSession).first {
                resolvedID = live
            } else if let firstID = chat.ids.first, !firstID.isEmpty {
                resolvedID = firstID
            } else {
                let stripped = chat.key.hasPrefix("push:") ? String(chat.key.dropFirst(5)) : chat.key
                resolvedID = stripped.isEmpty ? nil : stripped
            }
            if let resolvedID, seenChats.insert(resolvedID).inserted {
                chats.append(resolvedID)
            }
        }
        return AwayUnread(chats: chats, rooms: rooms)
    }

    /// Invalidates `gateway` after a foreground notification for a chat already visible on screen
    /// and queues a targeted clear for ONLY that chat (never replaying an older whole-gateway
    /// snapshot) so `NotificationService`'s `noteUnread` write for the visible chat clears without
    /// erasing unread entries for unrelated offscreen chats.
    @discardableResult
    public mutating func reconcileVisibleNotice(_ notice: PushNotice, gateway: UUID) -> Bool {
        lastPersisted[gateway] = nil
        guard let chat = ReadNotices.chat(of: notice) else { return false }
        if var list = offscreenNotices[gateway] {
            list.removeAll { $0.entry.matches(chat) }
            offscreenNotices[gateway] = list.isEmpty ? nil : list
        }
        if var queued = pending[gateway] {
            queued.chats.removeAll { $0.matches(chat) }
            queued.awaiting.removeAll { $0.matches(chat) }
            pending[gateway] = queued
        }
        var clears = pendingClears[gateway] ?? []
        if !clears.contains(chat) {
            clears.append(chat)
            pendingClears[gateway] = clears
        }
        return true
    }

    /// Drops all last-persisted memos (e.g. on activation after the extension could have written).
    public mutating func invalidateAll() {
        lastPersisted.removeAll()
    }

    /// Clears all state for a removed gateway.
    public mutating func remove(gateway: UUID) {
        lastPersisted[gateway] = nil
        pending[gateway] = nil
        pendingClears[gateway] = nil
        offscreenNotices[gateway] = nil
    }
}

/// Exact published inputs observed by `PushCenter` to decide which extension surfaces are dirty.
///
/// Tracks actual key-value maps (never just counts), Bot names across all profiles, catalog fields
/// (canonical session IDs, chat activity, session dates, capabilities, installation ID), and widget
/// fields so equal-size replacements and post-registration updates are never missed.
public struct PushWatchInputs: Equatable, Sendable {
    public struct BotEntry: Equatable, Sendable {
        public var name: String
        public var title: String
        public var canonicalSessionID: String?
        public var chatActivity: Date?
        public var isDefault: Bool
        public var widgetSignature: Int

        public init(
            name: String,
            title: String,
            canonicalSessionID: String?,
            chatActivity: Date?,
            isDefault: Bool,
            widgetSignature: Int
        ) {
            self.name = name
            self.title = title
            self.canonicalSessionID = canonicalSessionID
            self.chatActivity = chatActivity
            self.isDefault = isDefault
            self.widgetSignature = widgetSignature
        }
    }

    public struct SessionEntry: Equatable, Sendable {
        public var stableID: String
        public var title: String?
        public var preview: String?
        public var updatedAt: Date?

        public init(stableID: String, title: String?, preview: String?, updatedAt: Date?) {
            self.stableID = stableID
            self.title = title
            self.preview = preview
            self.updatedAt = updatedAt
        }
    }

    public struct GatewaySnapshot: Equatable, Sendable {
        public var id: UUID
        public var name: String
        public var isOnline: Bool
        public var isConnected: Bool
        public var hasBackend: Bool
        public var sessionChatStreaming: Bool
        public var installationID: String?
        public var visibleBots: [BotEntry]
        public var botNames: [String: String]
        public var botChats: [String: String]
        public var botOtherChats: [String: String]
        public var faceSignatures: [String: Int]
        public var recentSessions: [SessionEntry]
        public var visibleChat: String?

        public init(
            id: UUID,
            name: String,
            isOnline: Bool,
            isConnected: Bool,
            hasBackend: Bool,
            sessionChatStreaming: Bool,
            installationID: String?,
            visibleBots: [BotEntry],
            botNames: [String: String],
            botChats: [String: String],
            botOtherChats: [String: String],
            faceSignatures: [String: Int],
            recentSessions: [SessionEntry],
            visibleChat: String?
        ) {
            self.id = id
            self.name = name
            self.isOnline = isOnline
            self.isConnected = isConnected
            self.hasBackend = hasBackend
            self.sessionChatStreaming = sessionChatStreaming
            self.installationID = installationID
            self.visibleBots = visibleBots
            self.botNames = botNames
            self.botChats = botChats
            self.botOtherChats = botOtherChats
            self.faceSignatures = faceSignatures
            self.recentSessions = recentSessions
            self.visibleChat = visibleChat
        }
    }

    public var selectedBotID: UUID?
    public var gatewayOrder: [UUID]
    public var gateways: [UUID: GatewaySnapshot]

    public init(selectedBotID: UUID?, gatewayOrder: [UUID], gateways: [UUID: GatewaySnapshot]) {
        self.selectedBotID = selectedBotID
        self.gatewayOrder = gatewayOrder
        self.gateways = gateways
    }

    /// Computes exactly which sync areas changed between `previous` and `self`.
    public func dirtyAreas(from previous: PushWatchInputs) -> PushSyncCoalescer.Dirty {
        var dirty: PushSyncCoalescer.Dirty = []

        if selectedBotID != previous.selectedBotID {
            dirty.formUnion([.catalog, .widgetDirectory])
        }
        if gatewayOrder != previous.gatewayOrder {
            dirty.insert(.widgetDirectory)
        }

        let allIDs = Set(gateways.keys).union(previous.gateways.keys)
        for id in allIDs {
            guard let current = gateways[id], let prior = previous.gateways[id] else {
                dirty.formUnion([.gateways, .faces, .botChats, .botNames, .catalog, .widgetDirectory])
                continue
            }
            if current.isOnline != prior.isOnline {
                dirty.formUnion([.gateways, .faces, .botChats, .botNames, .catalog, .widgetDirectory])
            }
            if current.visibleChat != prior.visibleChat {
                dirty.insert(.presence)
            }
            if current.botChats != prior.botChats || current.botOtherChats != prior.botOtherChats {
                dirty.insert(.botChats)
            }
            if current.botNames != prior.botNames {
                dirty.formUnion([.botNames, .catalog, .widgetDirectory])
            }
            if current.faceSignatures != prior.faceSignatures {
                dirty.insert(.faces)
            }
            if current.name != prior.name {
                dirty.formUnion([.catalog, .widgetDirectory])
            }
            if current.isConnected != prior.isConnected
                || current.hasBackend != prior.hasBackend
                || current.sessionChatStreaming != prior.sessionChatStreaming
                || current.installationID != prior.installationID
                || current.recentSessions != prior.recentSessions
                || Self.catalogBotsChanged(current.visibleBots, prior.visibleBots) {
                dirty.insert(.catalog)
            }
            if Self.widgetBotsChanged(current.visibleBots, prior.visibleBots) {
                dirty.insert(.widgetDirectory)
            }
        }
        return dirty
    }

    private static func catalogBotsChanged(_ lhs: [BotEntry], _ rhs: [BotEntry]) -> Bool {
        guard lhs.count == rhs.count else { return true }
        for (a, b) in zip(lhs, rhs) {
            if a.name != b.name || a.title != b.title || a.canonicalSessionID != b.canonicalSessionID
                || a.chatActivity != b.chatActivity || a.isDefault != b.isDefault {
                return true
            }
        }
        return false
    }

    private static func widgetBotsChanged(_ lhs: [BotEntry], _ rhs: [BotEntry]) -> Bool {
        guard lhs.count == rhs.count else { return true }
        for (a, b) in zip(lhs, rhs) {
            if a.name != b.name || a.title != b.title || a.widgetSignature != b.widgetSignature {
                return true
            }
        }
        return false
    }

    /// Computes a digest covering every field consumed by `ShareInbox.syncCatalog`, including
    /// each gateway's `installationID`.
    public func catalogDigest() -> Int {
        var hasher = Hasher()
        hasher.combine(selectedBotID)
        for id in gateways.keys.sorted(by: { $0.uuidString < $1.uuidString }) {
            guard let gw = gateways[id] else { continue }
            hasher.combine(gw.id)
            hasher.combine(gw.name)
            hasher.combine(gw.installationID)
            hasher.combine(gw.isConnected)
            hasher.combine(gw.hasBackend)
            hasher.combine(gw.sessionChatStreaming)
            for bot in gw.visibleBots {
                hasher.combine(bot.name)
                hasher.combine(bot.title)
                hasher.combine(bot.canonicalSessionID)
                hasher.combine(bot.chatActivity)
                hasher.combine(bot.isDefault)
            }
            for session in gw.recentSessions {
                hasher.combine(session.stableID)
                hasher.combine(session.title)
                hasher.combine(session.preview)
                hasher.combine(session.updatedAt)
            }
        }
        return hasher.finalize()
    }
}
