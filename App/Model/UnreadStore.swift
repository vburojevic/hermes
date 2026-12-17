import Foundation
import HermesKit
import HermesPush
import os

/// What's new in one gateway's chats, Bots and group chats (`docs/inbox.md` §1): each row's
/// badge, the read marks shared with other devices, mutes, and where each chat was left.
///
/// Chats are keyed by session (its stable key), Bots as `bot:<name>`, group chats as
/// `group:<id>`. Read marks come from Hermes' dashboard rows (`last_read_at`) when Bot Mode is
/// linked; a gateway without them keeps a watermark on this device, as `BotRoster` does, and
/// then read state doesn't sync. Counts are the app's own, cached so the list draws at once.
@Observable
final class UnreadStore {
    /// What each row shows. Only rows with something to show have an entry. The totals and the
    /// filters follow it; a row follows only its own `RowSlot`.
    private(set) var badges: [String: UnreadBadge] = [:] {
        didSet { shownBadges = badges }
    }
    private(set) var mutes: MuteList {
        didSet { shownMutes = mutes }
    }
    /// `mutes` as last set, read without following it (a slot made in a row's body seeds from it).
    @ObservationIgnored private var shownMutes: MuteList
    /// Each row's last message. Hermes' list rows carry the first message, never the last, so the
    /// app reads it itself (`book`). Rows and the order read it through their `RowSlot`, so a line
    /// that lands redraws its own row and the order, never every row.
    @ObservationIgnored private var lastLines: [String: LastLine] = [:]
    /// `badges` as last set, read without following it (a slot made in a row's body seeds from it).
    @ObservationIgnored private var shownBadges: [String: UnreadBadge] = [:]
    /// Each row's own share of the store (`RowSlot`), made when a row first asks for it.
    @ObservationIgnored private var slots = RowSlots<String, RowSlot>()
    /// The chats the slots were last told are open and being read.
    @ObservationIgnored private var slotFocus: (open: String?, reading: String?)
    /// Last lines that landed but aren't on their rows yet: they go together (`flushLines`).
    @ObservationIgnored private var landedLines: Set<String> = []
    @ObservationIgnored private var linesFlush: Task<Void, Never>?
    /// The lines with the chat activity each was read at, kept on the device (`docs/inbox.md` §2).
    @ObservationIgnored private var book = LastLineBook()
    @ObservationIgnored private var bookSave: Task<Void, Never>?

    @ObservationIgnored weak var workspace: BotWorkspace?
    @ObservationIgnored private let gatewayID: UUID
    @ObservationIgnored private var cache: Cache
    /// Hermes keeps read marks for this gateway's chats (its dashboard answered).
    @ObservationIgnored private var hasGatewayMarks = false
    /// Marks and counts this device just changed, until Hermes' rows catch up (a list fetched
    /// before the edit landed must not undo it).
    @ObservationIgnored private var pending: [String: (mark: ReadMark, at: Date)] = [:]
    /// Chats whose mark is on its way to the gateway: theirs holds until the call is back (a busy
    /// Mac takes far longer than the 10 s a mark otherwise holds), so a list read meanwhile
    /// doesn't bring the badge back.
    @ObservationIgnored private var sending: [String: Int] = [:]
    @ObservationIgnored private var countedAt: [String: Date] = [:]
    @ObservationIgnored private var counting: Set<String> = []
    @ObservationIgnored private var countRetry: Task<Void, Never>?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var muteTimer: Task<Void, Never>?
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var listRefresh: Task<Void, Never>?
    @ObservationIgnored private var listRefreshedAt = Date.distantPast
    /// Chats whose last line was asked for, at the activity it was asked at.
    @ObservationIgnored private var lineAsked: [String: Date] = [:]
    @ObservationIgnored private var lineFetches = 0
    /// Chats unread by their mark whose count since that mark isn't in yet: the badge keeps what
    /// the extension noted for them until it is (`docs/notifications.md` §2 Badge).
    @ObservationIgnored private var awaiting: Set<String> = []
    /// How far each chat being opened was read, taken just before opening marks anything read.
    @ObservationIgnored private var openings: [String: Opening] = [:]

    /// Where a chat with something new was read up to when it opened (`docs/inbox.md` §4).
    struct Opening: Equatable {
        /// Hermes' read mark, when it's a time.
        var since: Date?
        /// The last row this device showed.
        var seenThrough: String?
    }
    @ObservationIgnored private lazy var recheck = ReadRecheck { [weak self] now in self?.fetchMarks(now: now) }
    /// Reads that didn't reach the gateway (busy, offline): they go when it answers (`ReadOutbox`).
    @ObservationIgnored private lazy var outbox: ReadOutbox = {
        guard let data = UserDefaults.standard.data(forKey: outboxKey) else { return ReadOutbox() }
        // An outbox an older build wrote in another shape starts empty: those reads are sent again
        // the next time the chats are opened.
        return (try? JSONDecoder().decode(ReadOutbox.self, from: data)) ?? ReadOutbox()
    }()
    @ObservationIgnored private var outboxFlush: Task<Void, Never>?
    private var outboxKey: String { "readOutbox.\(gatewayID.uuidString)" }

    init(gatewayID: UUID) {
        self.gatewayID = gatewayID
        #if DEBUG
        // `-HERMES_RESET_INBOX YES`: start from nothing (UI tests).
        if UserDefaults.standard.bool(forKey: "HERMES_RESET_INBOX") {
            UserDefaults.standard.removeObject(forKey: Self.cacheKey(gatewayID))
        }
        #endif
        // A cache an older build wrote in another shape starts empty and fills from the gateway.
        let cache = (UserDefaults.standard.data(forKey: Self.cacheKey(gatewayID))).flatMap { try? JSONDecoder().decode(Cache.self, from: $0) } ?? Cache()
        self.cache = cache
        var mutes = cache.mutes
        let pruned = mutes.prune()
        self.mutes = mutes
        self.shownMutes = mutes
        if pruned {
            self.cache.mutes = mutes
            scheduleSave()
        }
        hasGatewayMarks = !cache.marks.isEmpty
        restoreLastLines()
        scheduleMuteEnd()
    }

    /// Everything kept on the device, per gateway. Never message text: ids, times and counts.
    private struct Cache: Codable {
        struct Count: Codable, Equatable {
            var value: Int
            /// The chat's activity and read mark it was counted at.
            var lastActive: Double
            var since: Double
        }

        var counts: [String: Count] = [:]
        /// Hermes' marks as last fetched, so the list draws them before the first fetch.
        var marks: [String: ReadMark] = [:]
        /// A gateway without read marks: the activity seen when each chat was last read here.
        var watermarks: [String: Double] = [:]
        var mutes = MuteList()
        /// The last row shown on this device, per chat (the New Messages line resumes after it).
        var seen: [String: String] = [:]
        /// The row at the top of a chat left scrolled up.
        var scroll: [String: String] = [:]
    }

    private static func cacheKey(_ id: UUID) -> String { "inbox.\(id.uuidString)" }

    // MARK: Keys

    static func botKey(_ name: String) -> String { "bot:\(name)" }
    static func groupKey(_ id: String) -> String { "group:\(id)" }

    /// The chat on screen: never unread, and read as it's shown. A chat backed out of on iPhone
    /// stays selected under the list, but isn't on screen.
    var openKey: String? {
        guard workspace?.navigation.showsDetail != false else { return nil }
        return switch workspace?.selection {
        case .session(let key): key
        case .bot(let name): Self.botKey(name)
        case .group(let id): Self.groupKey(id)
        default: nil
        }
    }

    /// The chat being read (`BadgeScope.reading`): the open one while the app is in front. Left
    /// open in the background, behind other apps or a locked screen, its news counts like any
    /// other chat's.
    var readingKey: String? {
        // Front moves aren't observable on their own; reading the counter lets a view that asks
        // for the chat being read redraw when Hermes comes to the front or leaves it.
        _ = frontMoves
        return BadgeScope.reading(open: openKey, inFront: BotRoster.isInFront)
    }

    /// Moves each time the app comes to the front or leaves it, so the open chat reads what came
    /// in meanwhile (`TranscriptView`'s read trigger).
    private(set) var frontMoves = 0

    /// The app came to the front or left it: every badge again, with the open chat read or not.
    func frontMoved() {
        frontMoves &+= 1
        if pruneExpiredMutes() { scheduleMuteEnd() }
        update()
    }

    // MARK: Reading

    func badge(for key: String) -> UnreadBadge {
        badges[key] ?? .none
    }

    /// One row's badge, last line, mute and focus, which only that row follows (`RowSlot`). The
    /// list's order follows every row's last line through it as well.
    func slot(for key: String) -> RowSlot {
        slots.slot(for: key) {
            let slot = RowSlot()
            slot.badge = shownBadges[key] ?? .none
            slot.lastLine = lastLines[key]
            slot.isOpen = key == slotFocus.open
            slot.isReading = key == slotFocus.reading
            slot.isMuted = shownMutes.isMuted(key)
            return slot
        }
    }

    /// A row's last message, followed for that row alone.
    func lastLine(for key: String) -> LastLine? {
        slot(for: key).lastLine
    }

    /// Whether one row is muted, followed for that row alone (`RowSlot`). Totals and filters read
    /// `mutes` directly. If a timed mute already passed its deadline before `muteTimer` fired,
    /// returns `false` right away and queues a slot/store prune asynchronously.
    func isMuted(_ key: String) -> Bool {
        let row = slot(for: key)
        if row.isMuted && !shownMutes.isMuted(key) {
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.pruneExpiredMutes() { self.scheduleMuteEnd() }
            }
            return false
        }
        return row.isMuted
    }

    /// Hermes' read mark for a chat as this device knows it, for the New Messages line. Without
    /// Hermes' marks, this device's (a watermark of 0 is marked unread).
    func readMark(for key: String) -> ReadMark? {
        if let pending = pending[key] { return pending.mark }
        if hasGatewayMarks, let mark = cache.marks[key] { return mark }
        return cache.watermarks[key].map { $0 == 0 ? .markedUnread : .readUntil(Date(timeIntervalSince1970: $0)) }
    }

    /// Unread chats (not messages) that aren't muted or hidden Bots, leaving out the one being read.
    func unreadChats(in keys: some Sequence<String>) -> Int {
        let open = readingKey
        let hidden = hiddenBots
        return keys.reduce(0) { total, key in
            counts(key, open: open, hidden: hidden) ? total + 1 : total
        }
    }

    /// Bots folded under "Hidden · N": they count like muted ones (`BadgeScope`).
    private var hiddenBots: Set<String> {
        Set(workspace?.roster?.hiddenBots.map(\.name) ?? [])
    }

    private func counts(_ key: String, open: String?, hidden: Set<String>) -> Bool {
        BadgeScope.counts(key, isUnread: badge(for: key).isUnread, open: open, isMuted: mutes.isMuted(key), hiddenBots: hidden)
    }

    /// Every unread, unmuted chat, Bot and group chat but the open one (the back button on iPhone).
    var unreadElsewhere: Int {
        unreadChats(in: badges.keys)
    }

    /// Unread Bots and group chats (the Bots segment), or chats (the Chats segment).
    func unreadCount(inBots: Bool) -> Int {
        unreadChats(in: badges.keys.filter { BadgeScope.isBotsRow($0) == inBots })
    }

    // MARK: Updating

    /// The chat list, Hermes' marks, the open chat or a count moved: every badge again.
    func update() {
        guard let workspace else { return }
        if pruneExpiredMutes() { scheduleMuteEnd() }
        let open = readingKey
        var next: [String: UnreadBadge] = [:]
        awaiting = []
        var marksSeeded = false
        for session in workspace.sessions {
            let key = session.stableID
            guard key != open, let active = session.lastActive else { continue }
            guard let mark = readMark(for: key) ?? (hasGatewayMarks ? .untracked : nil) else {
                // First sight on a gateway without marks: what's there is read.
                cache.watermarks[key] = active.timeIntervalSince1970
                marksSeeded = true
                continue
            }
            if let badge = badge(for: key, mark: mark, lastActive: active, session: session) { next[key] = badge }
        }
        if let roster = workspace.roster {
            for name in roster.unread where Self.botKey(name) != open {
                if roster.markedUnread.contains(name) {
                    next[Self.botKey(name)] = .dot
                } else if let badge = botBadge(name, roster: roster) {
                    next[Self.botKey(name)] = badge
                }
            }
            for (id, count) in roster.groupRooms.unreadCounts where Self.groupKey(id) != open && count > 0 {
                next[Self.groupKey(id)] = .count(count)
            }
        }
        if next != badges {
            slots.update(\.badge, for: Set(badges.keys).union(next.keys)) { next[$0] ?? .none }
            badges = next
        }
        focusSlots(open: openKey, reading: open)
        pruneSlots(in: workspace)
        if marksSeeded { scheduleSave() }
        readStaleLines()
        #if HERMES_PUSH
        // The app icon (or Dock) badge counts them when the person chose Unread Chats; a mute moves
        // it without moving a row, so it's recorded every time (unchanged costs nothing).
        recordUnread()
        // Whatever moved may have read a chat with notifications still on the Lock Screen.
        PushCenter.shared.readMayHaveMoved(in: workspace)
        #endif
    }

    /// Only the rows that open or close, or start or stop being read, hear about it: picking a
    /// chat redraws two rows, not the list.
    private func focusSlots(open: String?, reading: String?) {
        let before = slotFocus
        slotFocus = (open, reading)
        slots.move(\.isOpen, from: before.open, to: open)
        slots.move(\.isReading, from: before.reading, to: reading)
    }

    /// Slots for chats, Bots and group chats the gateway no longer lists go, with their activity
    /// slots (`LiveActivity.prune`) and selection boxes (`SelectionTracker.prune`). A row that comes back makes a new one from what's kept.
    private func pruneSlots(in workspace: BotWorkspace) {
        guard RowSlots<String, RowSlot>.needsPruning(counts: [slots.count, workspace.activity.slotCount], loose: Self.slotsKeptLoose) else { return }
        var keys = Set(workspace.allSessions.map(\.stableID))
        keys.formUnion(workspace.sessions.map(\.stableID))
        keys.formUnion(workspace.waitingChats.map(\.rowKey))
        if let projects = workspace.projects {
            for project in projects.tree.explicitProjects {
                keys.formUnion(projects.chats(in: project.id).map(\.stableID))
            }
        }
        if let roster = workspace.roster {
            for bot in roster.profiles {
                keys.insert(Self.botKey(bot.name))
                for chat in roster.otherChats[bot.name] ?? [] { keys.insert(BotChats.key(bot.name, chatID: chat.id)) }
            }
            keys.formUnion(roster.groupRooms.rooms.map { Self.groupKey($0.id) })
        }
        if let open = slotFocus.open { keys.insert(open) }
        slots.prune(keeping: keys)
        workspace.activity.prune(keeping: keys)
        workspace.selected.prune(keeping: keys)
    }

    /// Slots kept before any are pruned: a short list never pays for working out which go.
    private static let slotsKeptLoose = 64

    private func badge(for key: String, mark: ReadMark, lastActive: Date, session: HermesSession) -> UnreadBadge? {
        switch mark {
        case .untracked:
            return nil
        case .markedUnread:
            return .dot
        case .readUntil(let read):
            guard mark.isUnread(lastActive: lastActive) else { return nil }
            let cached = cache.counts[key]
            let fresh = cached.map { $0.since == read.timeIntervalSince1970 && $0.lastActive >= lastActive.timeIntervalSince1970 } ?? false
            if !fresh, !isRunning(key) { scheduleCount(key) { [weak self] in try await self?.countChat(session, since: read) } }
            return shown(key, cached, since: read)
        }
    }

    private func botBadge(_ name: String, roster: BotRoster) -> UnreadBadge? {
        let key = Self.botKey(name)
        guard let bot = roster.bot(named: name), let active = bot.chatActivity, let chat = bot.canonicalSession else { return nil }
        let since = roster.readPoint(name) ?? .distantPast
        let cached = cache.counts[key]
        let fresh = cached.map { $0.since == since.timeIntervalSince1970 && $0.lastActive >= active.timeIntervalSince1970 } ?? false
        if !fresh, !isRunning(key) {
            scheduleCount(key) { [weak self] in
                guard let client = self?.workspace?.roster?.boardClient else { return nil }
                let transcript = try await client.transcript(storedSessionID: chat.resolvedID, profile: name, limit: 100)
                let tally = await Self.tally(transcript.messages, hidesSilence: true, after: since)
                self?.noteLastLine(key, tally.lastLine, asOf: active)
                return Cache.Count(value: tally.count, lastActive: active.timeIntervalSince1970, since: since.timeIntervalSince1970)
            }
        }
        return shown(key, cached, since: since)
    }

    /// Until a chat is counted again, its last count stands (`BadgeScope.lastCount`). A chat still
    /// waiting for its count shows nothing yet, and the badge keeps what the extension noted for it
    /// meanwhile (`awaiting`).
    private func shown(_ key: String, _ cached: Cache.Count?, since: Date) -> UnreadBadge? {
        guard let cached, let value = BadgeScope.lastCount(cached.value, countedSince: cached.since, readSince: since) else {
            awaiting.insert(key)
            return nil
        }
        return value > 0 ? .count(value) : nil
    }

    private func countChat(_ session: HermesSession, since: Date) async throws -> Cache.Count? {
        guard let client = workspace?.client, let active = session.lastActive else { return nil }
        let transcript = try await client.transcript(sessionID: session.id, limit: 100)
        let tally = await Self.tally(transcript.messages, hidesSilence: false, after: since)
        workspace?.activity.lastTurn(of: session.stableID, failed: tally.failedTurn)
        noteLastLine(session.stableID, tally.lastLine, asOf: active)
        return Cache.Count(value: tally.count, lastActive: active.timeIntervalSince1970, since: since.timeIntervalSince1970)
    }

    /// A chat whose turn is still running: only replies that end a turn count, so it's counted
    /// once it stops, not with every heartbeat that moves its row while it streams.
    private func isRunning(_ key: String) -> Bool {
        workspace?.activity.current(key)?.isLive == true
    }

    /// What a count needs from a chat's newest rows. Built off the main actor: 100 rows of
    /// transcript take a few milliseconds, and came up every 2 s for each chat that changed.
    private struct Tally: Sendable {
        let count: Int
        let lastLine: LastLine?
        /// The `failed_turn` notice the chat ends on, if it does.
        let failedTurn: String?
    }

    @concurrent
    private nonisolated static func tally(_ messages: [SessionMessage], hidesSilence: Bool, after since: Date) async -> Tally {
        let items = TranscriptBuilder.build(messages, hidesSilence: hidesSilence)
        let failed: String? = if case .notice(let notice)? = items.last, notice.kind == "failed_turn" { notice.text } else { nil }
        return Tally(count: UnreadCounter.count(items, after: since), lastLine: LastLine.of(items), failedTurn: failed)
    }

    /// Counts a row again, at most every 2 s (`docs/inbox.md` §1 Counting).
    private func scheduleCount(_ key: String, _ count: @escaping () async throws -> Cache.Count?) {
        guard !counting.contains(key) else { return }
        let wait = 2 - Date.now.timeIntervalSince(countedAt[key] ?? .distantPast)
        guard wait <= 0 else {
            retryCountsSoon(after: wait)
            return
        }
        counting.insert(key)
        countedAt[key] = .now
        Task { [weak self] in
            // A count that fails keeps the last one shown; the next change to the lists counts again.
            let result = try? await count()
            guard let self else { return }
            self.counting.remove(key)
            guard let result else { return }
            if self.cache.counts[key] != result {
                self.cache.counts[key] = result
                self.scheduleSave()
            }
            self.update()
        }
    }

    private func retryCountsSoon(after wait: TimeInterval) {
        guard countRetry == nil else { return }
        countRetry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait + 0.05))
            guard let self, !Task.isCancelled else { return }
            self.countRetry = nil
            self.update()
        }
    }

    // MARK: Last lines

    /// The lines this device kept, shown at once; the rows whose chat moved on since are read again.
    private func restoreLastLines() {
        Task { [weak self, gatewayID] in
            guard let kept = await LastLinesCache.load(gatewayID), let self else { return }
            self.book.merge(kept)
            let lines = self.book.entries.mapValues(\.line)
            if lines != self.lastLines {
                self.lastLines = lines
                self.slots.update(\.lastLine, for: self.slots.keys) { lines[$0] }
                self.workspace?.roster?.reorder()
            }
            LaunchTrace.mark("kept last lines shown (\(lines.count))", id: "kept last lines")
            self.readStaleLines()
        }
    }

    /// A row's last message, read at the chat's activity `asOf` (the open chat's: when it showed).
    /// An older read than the line there changes nothing (`LastLineBook`).
    func noteLastLine(_ key: String, _ line: LastLine?, asOf: Date) {
        let before = book.entries[key]
        let changed = book.note(key, line, asOf: asOf)
        guard book.entries[key] != before else { return }
        if changed, let line {
            lastLines[key] = line
            landedLines.insert(key)
            scheduleLinesFlush()
            LaunchTrace.mark("last line \(key) (\(lastLines.count) rows have one)", id: "line \(key)")
            LoadTrace.mark(key, "row's last line now \(line.speaker), \(line.text.count) characters")
        }
        guard bookSave == nil else { return }
        bookSave = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self, !Task.isCancelled else { return }
            self.bookSave = nil
            LastLinesCache.save(self.gatewayID, book: self.book)
        }
    }

    /// Lines land a few at a time as the rows are read, most of them at launch: they go onto their
    /// rows together, a moment later, so the list sorts once for the lot rather than once a line
    /// (`docs/inbox.md` §2).
    private func scheduleLinesFlush() {
        guard linesFlush == nil else { return }
        linesFlush = Task { [weak self] in
            try? await Task.sleep(for: Self.linesGathered)
            guard let self, !Task.isCancelled else { return }
            self.linesFlush = nil
            self.flushLines()
        }
    }

    private func flushLines() {
        let landed = landedLines
        landedLines = []
        slots.update(\.lastLine, for: landed) { lastLines[$0] }
        // A Bot's row sorts by its line's time (`RowTime`); the chats sort as they're drawn.
        if landed.contains(where: { $0.hasPrefix("bot:") }) { workspace?.roster?.reorder() }
    }

    /// How long lines that land together wait to go onto their rows.
    private static let linesGathered = Duration.milliseconds(150)

    /// Rows whose chat moved on since their last line was read, or that have none: their newest
    /// few rows, the Bots, the most recent chats and each project's newest few first (the rest as
    /// they come on screen, `needsLastLine`), since a project's time is its chats'
    /// (`ProjectsModel.rowTime`). A chat in the middle of a turn shows what it's doing instead, and
    /// is read once it stops.
    func readStaleLines() {
        guard let workspace, lineFetches < lineFetchLimit else { return }
        if let roster = workspace.roster {
            for bot in roster.visibleBots {
                let key = Self.botKey(bot.name)
                guard !isRunning(key), book.isStale(key, activity: bot.chatActivity) else { continue }
                needsBotLine(bot)
            }
        }
        for session in workspace.sessions.prefix(Self.linesReadAhead) {
            let key = session.stableID
            guard !isRunning(key), book.isStale(key, activity: session.lastActive) else { continue }
            needsLastLine(session)
        }
        for row in (workspace.projects?.tree.explicitProjects ?? []).flatMap(\.previewSessions) {
            guard !isRunning(row.stableID), book.isStale(row.stableID, activity: row.lastActive) else { continue }
            needsLastLine(row.session)
        }
    }

    /// The chats near the top whose last lines are read before they come on screen.
    private static let linesReadAhead = 20
    /// Reads at a time: one while the gateway's Mac is busy, so they don't hold up the open chat.
    private var lineFetchLimit: Int {
        workspace?.isBusy == true || workspace?.roster?.isBusy == true ? 1 : 4
    }

    /// A row came on screen without its last message, or its chat moved on: the chat's newest few
    /// rows, once per activity, a few at a time.
    func needsLastLine(_ session: HermesSession) {
        // A waiting chat's row says what it waits for; Hermes may not have the chat yet.
        guard let client = workspace?.client, workspace?.waitingChat(forKey: session.stableID) == nil else { return }
        readLine(session.stableID, activity: session.lastActive) {
            let transcript = try await client.transcript(sessionID: session.id, limit: 8)
            return await Self.lastLine(of: transcript.messages, hidesSilence: false)
        }
    }

    private func needsBotLine(_ bot: BotProfile) {
        guard let chat = bot.canonicalSession, let client = workspace?.roster?.boardClient else { return }
        readLine(Self.botKey(bot.name), activity: bot.chatActivity) {
            let transcript = try await client.transcript(storedSessionID: chat.resolvedID, profile: bot.name, limit: 8)
            return await Self.lastLine(of: transcript.messages, hidesSilence: true)
        }
    }

    /// A row's last line, folded off the main actor like `tally`: rows come on screen in bursts
    /// while a list scrolls, each with its own fetch.
    @concurrent
    private nonisolated static func lastLine(of messages: [SessionMessage], hidesSilence: Bool) async -> LastLine? {
        LastLine.of(TranscriptBuilder.build(messages, hidesSilence: hidesSilence))
    }

    private func readLine(_ key: String, activity: Date?, _ read: @escaping () async throws -> LastLine?) {
        guard let activity, lineAsked[key].map({ $0 < activity }) ?? true, lineFetches < lineFetchLimit else { return }
        lineAsked[key] = activity
        lineFetches += 1
        Task { [weak self] in
            do {
                let line = try await read()
                guard let self else { return }
                self.lineFetches -= 1
                self.noteLastLine(key, line, asOf: activity)
                self.readStaleLines()
            } catch {
                // Asked again at the next change to the lists, not straight away.
                self?.lineFetches -= 1
                self?.lineAsked[key] = nil
            }
        }
    }

    // MARK: Notifications

    /// How far the chat a notification is about was read, by what this device knows
    /// (`docs/notifications.md` §2 Reading): the chat on screen while the app is in front, now; a
    /// read chat, through its newest activity seen here and a little after (the plugin stamps a
    /// notice just after the reply lands); an unread one, through its mark. Nil keeps it.
    func readThrough(_ chat: ReadNotices.Chat) -> Date? {
        guard let workspace else { return nil }
        let slack: TimeInterval = 10
        let open = readingKey
        if let room = chat.room {
            if Self.groupKey(room) == open { return .now }
            guard let rooms = workspace.roster?.groupRooms, let read = rooms.readAt(room) else { return nil }
            return rooms.unreadCounts[room] == nil ? read.addingTimeInterval(slack) : read
        }
        let botChats = workspace.roster?.botChats ?? [:]
        if let roster = workspace.roster, let profile = chat.profile ?? chat.ids.lazy.compactMap({ botChats[$0] }).first {
            if Self.botKey(profile) == open { return .now }
            guard let point = roster.readPoint(profile) else { return nil }
            if roster.unread.contains(profile) { return point }
            return max(point, roster.bot(named: profile)?.chatActivity ?? point).addingTimeInterval(slack)
        }
        guard let session = workspace.sessions.first(where: { chat.ids.contains($0.id) || chat.ids.contains($0.stableID) })
        else { return nil }
        let key = session.stableID
        if key == open { return .now }
        guard let mark = readMark(for: key), let read = mark.readUntil else { return nil }
        if mark.isUnread(lastActive: session.lastActive) { return read }
        return max(read, session.lastActive ?? read).addingTimeInterval(slack)
    }

    /// Lazily caches `roster.botChats` and its grouped Bot-to-session mapping for one snapshot so
    /// `badgeChats`, `awaitingChats`, `countableChats` and `badgeLists` read `botChats` at most
    /// once and look up each Bot's sorted session aliases in O(1).
    private struct BotSessionCache {
        private let workspace: BotWorkspace?
        private var chats: [String: String]?
        private var sessionsByName: [String: [String]]?

        init(workspace: BotWorkspace?) {
            self.workspace = workspace
        }

        mutating func botChats() -> [String: String] {
            if let chats { return chats }
            let resolved = workspace?.roster?.botChats ?? [:]
            chats = resolved
            return resolved
        }

        mutating func sessionsByBot() -> [String: [String]] {
            if let sessionsByName { return sessionsByName }
            let grouped = BadgeScope.botSessionIDsByBot(botChats())
            sessionsByName = grouped
            return grouped
        }

        mutating func sessionsByBot(forAcceptedKeys keys: [String]) -> [String: [String]] {
            if let sessionsByName { return sessionsByName }
            var fetched = false
            let grouped = BadgeScope.botSessionIDsByBot(forAcceptedKeys: keys) {
                fetched = true
                return botChats()
            }
            if fetched { sessionsByName = grouped }
            return grouped
        }
    }

    #if HERMES_PUSH
    private func recordUnread() {
        var cache = BotSessionCache(workspace: workspace)
        let badgeItems = badgeChats(cache: &cache)
        let awaitingItems = awaitingChats(cache: &cache)
        let countable = countableChats(cache: &cache)
        PushCenter.shared.unreadChanged(badgeItems, awaiting: awaitingItems, countable: countable, gateway: gatewayID)
    }
    #endif

    /// The chats the app icon badge counts (`PushShared.recordUnread`): unread, unmuted, not on
    /// screen, not a hidden Bot, named every way a notice may name them.
    func badgeChats() -> [UnreadChat] {
        var cache = BotSessionCache(workspace: workspace)
        return badgeChats(cache: &cache)
    }

    private func badgeChats(cache: inout BotSessionCache) -> [UnreadChat] {
        let open = readingKey
        let hidden = hiddenBots
        let accepted = badges.keys.filter { counts($0, open: open, hidden: hidden) }.sorted()
        return unreadChats(for: accepted, cache: &cache)
    }

    /// The chats unread by their mark whose count isn't in yet, which the badge would count once
    /// it is: what the extension already noted for them stays on the badge meanwhile
    /// (`PushShared.recordUnread`).
    func awaitingChats() -> [UnreadChat] {
        var cache = BotSessionCache(workspace: workspace)
        return awaitingChats(cache: &cache)
    }

    private func awaitingChats(cache: inout BotSessionCache) -> [UnreadChat] {
        let open = readingKey
        let hidden = hiddenBots
        let accepted = awaiting.filter {
            BadgeScope.counts($0, isUnread: true, open: open, isMuted: mutes.isMuted($0), hiddenBots: hidden)
        }.sorted()
        return unreadChats(for: accepted, cache: &cache)
    }

    private func unreadChats(for acceptedKeys: [String], cache: inout BotSessionCache) -> [UnreadChat] {
        guard workspace != nil, !acceptedKeys.isEmpty else { return [] }
        let botSessionsByName = cache.sessionsByBot(forAcceptedKeys: acceptedKeys)
        return acceptedKeys.compactMap { unreadChat($0, botSessionsByName: botSessionsByName) }
    }

    /// A chat as notices may name it: a Bot by its chats' ids, a group chat by its room, a chat by
    /// its session's id and stable key.
    private func unreadChat(_ key: String, botSessionsByName: [String: [String]]) -> UnreadChat? {
        guard let workspace else { return nil }
        if key.hasPrefix("bot:") {
            let name = String(key.dropFirst(4))
            return UnreadChat(key: key, ids: botSessionsByName[name] ?? [],
                              since: workspace.roster?.bot(named: name)?.chatActivity ?? .now)
        }
        if key.hasPrefix("group:") {
            let id = String(key.dropFirst(6))
            return UnreadChat(key: key, room: id, since: workspace.roster?.groupRooms.room(id)?.updatedAt ?? .now)
        }
        guard let session = workspace.session(forKey: key) else { return nil }
        return UnreadChat(key: key, ids: Array(Set([session.id, key])).sorted(), since: session.lastActive ?? .now)
    }

    /// Every chat, Bot and group chat the app lists for this gateway: the badge never counts
    /// anything else (a notice for a routine's run or a Bot-to-Bot one-shot chat), nor a hidden
    /// Bot's. Nil until the list has loaded, so a cold start doesn't wipe what the badge knew.
    func countableChats() -> CountableChats? {
        var cache = BotSessionCache(workspace: workspace)
        return countableChats(cache: &cache)
    }

    private func countableChats(cache: inout BotSessionCache) -> CountableChats? {
        guard let workspace, !workspace.sessions.isEmpty || workspace.roster?.profiles.isEmpty == false else { return nil }
        let hidden = hiddenBots
        var ids: Set<String> = []
        for session in workspace.sessions {
            ids.insert(session.id)
            ids.insert(session.stableID)
        }
        let botChats = cache.botChats()
        // A hidden Bot's own chat leaves the list's sessions too (the primary Bot's is one of them).
        ids.subtract(botChats.filter { hidden.contains($0.value) }.keys)
        ids.formUnion(BadgeScope.countedBotChats(botChats, hiddenBots: hidden).keys)
        return CountableChats(ids: ids, bots: Set(workspace.roster?.profiles.map(\.name) ?? []).subtracting(hidden),
                              rooms: Set(workspace.roster?.groupRooms.rooms.map(\.id) ?? []),
                              unmarked: namesUnmarked ? Set(unmarkedSessions(botChats: botChats).flatMap { [$0.id, $0.stableID] }) : [])
    }

    /// Against an older push plugin, which counts never-marked chats, the extension counts them too.
    private var namesUnmarked: Bool {
        #if HERMES_PUSH
        PushCenter.shared.namesUnmarked(gatewayID)
        #else
        false
        #endif
    }

    /// Listed chats Hermes never marked (`last_read_at` empty), which it reads as read and so does
    /// this list (`update`): the extension and the plugin don't count their news either, until a
    /// read marks them (`docs/notifications.md` §2 Badge). Bot Chats count by the Bot's read point.
    private func unmarkedSessions(botChats cachedBotChats: [String: String]? = nil) -> [HermesSession] {
        guard let workspace, hasGatewayMarks else { return [] }
        let botChats = cachedBotChats ?? (workspace.roster?.botChats ?? [:])
        return workspace.sessions.filter { session in
            (readMark(for: session.stableID) ?? .untracked) == .untracked
                && botChats[session.id] == nil && botChats[session.stableID] == nil
        }
    }

    /// The listed chats Hermes never marked, as the plugin names them (`presence away` with `unmarked`).
    func unmarkedChats() -> AppPushClient.ChatLists {
        AppPushClient.ChatLists(chats: Set(unmarkedSessions().map(\.id)).sorted(), rooms: [])
    }

    /// The chats the app lists, as the plugin names them (`presence away` with `listed`): a reply
    /// for anything else, or for a hidden Bot, never counts in its badge either.
    func listedChats() -> AppPushClient.ChatLists {
        guard let workspace else { return AppPushClient.ChatLists() }
        let hidden = hiddenBots
        let botChats = workspace.roster?.botChats ?? [:]
        let hiddenChats = Set(botChats.filter { hidden.contains($0.value) }.keys)
        return AppPushClient.ChatLists(
            chats: Array(Set(workspace.sessions.map(\.id)).subtracting(hiddenChats)
                .union(BadgeScope.countedBotChats(botChats, hiddenBots: hidden).keys)).sorted(),
            rooms: (workspace.roster?.groupRooms.rooms.map(\.id) ?? []).sorted()
        )
    }

    /// What the badge counts and what's muted, as the plugin names them (`presence away`), so it
    /// keeps the badge right while the app is away. `onBadge` is what the badge holds now: a chat
    /// still being counted (or a retained offscreen notice whose roster state hasn't caught up yet)
    /// stays on the plugin's list when the extension noted it there.
    func badgeLists(
        onBadge: [UnreadChat] = [],
        retained: [UnreadChat] = [],
        reads: ReadMarks = ReadMarks(),
        sharedMutes: [String: Date] = [:],
        at date: Date = .now
    ) -> (unread: AppPushClient.ChatLists, muted: AppPushClient.ChatLists) {
        // The plugin counts ids: one per chat, the one its notices carry (the newest session).
        var cache = BotSessionCache(workspace: workspace)
        let badgeItems = badgeChats(cache: &cache)
        let awaitingItems = awaitingChats(cache: &cache)
        let countable = countableChats(cache: &cache)
        let resolved = UnreadSyncBuffer.awayUnreadLists(
            badgeChats: badgeItems,
            awaitingChats: awaitingItems,
            onBadge: onBadge,
            retained: retained,
            countable: countable,
            reads: reads,
            isMuted: { keys in
                for key in keys {
                    if mutes.isMuted(key) || (sharedMutes[key] ?? .distantPast) > date { return true }
                    if let stableID = workspace?.session(forKey: key)?.stableID,
                       mutes.isMuted(stableID) || (sharedMutes[stableID] ?? .distantPast) > date {
                        return true
                    }
                    if let bot = cache.botChats()[key] {
                        let botKey = "bot:\(bot)"
                        if mutes.isMuted(botKey) || (sharedMutes[botKey] ?? .distantPast) > date { return true }
                    }
                }
                return false
            },
            resolveBotSession: { name in
                workspace?.roster?.bot(named: name)?.canonicalSession?.resolvedID
            },
            resolveSession: { key in
                workspace?.session(forKey: key)?.id
            }
        )
        let unread = AppPushClient.ChatLists(chats: resolved.chats, rooms: resolved.rooms)
        var muted = AppPushClient.ChatLists()
        for key in mutes.ends.keys.sorted() where mutes.isMuted(key) {
            if key.hasPrefix("bot:") {
                let name = String(key.dropFirst(4))
                muted.chats += cache.sessionsByBot()[name] ?? []
            } else if key.hasPrefix("group:") {
                muted.rooms.append(String(key.dropFirst(6)))
            } else {
                muted.chats += Array(Set([key, workspace?.session(forKey: key)?.id].compactMap { $0 })).sorted()
            }
        }
        return (unread, muted)
    }

    /// Read here (opened, or Mark as Read): the gateway tells the person's other devices, whose
    /// notifications for it go (`docs/notifications.md` §2 Reading).
    func didRead(chats: [String] = [], rooms: [String] = []) {
        #if HERMES_PUSH
        guard let workspace else { return }
        PushCenter.shared.didRead(chats: chats, rooms: rooms, in: workspace)
        #endif
    }

    // MARK: Read and unread

    /// Read now, on every device: the chat was opened (or its newest message was on screen for a
    /// second), or Mark as Read.
    func markRead(_ key: String) {
        if key.hasPrefix("bot:") {
            workspace?.roster?.markRead(String(key.dropFirst(4)))
            return
        }
        if key.hasPrefix("group:") {
            workspace?.roster?.groupRooms.markRead(String(key.dropFirst(6)))
            update()
            return
        }
        guard let session = workspace?.session(forKey: key), let active = session.lastActive else { return }
        let wasUnread = readMark(for: key).map { $0 == .markedUnread || $0.isUnread(lastActive: active) } ?? true
        cache.watermarks[key] = active.timeIntervalSince1970
        if hasGatewayMarks { pending[key] = (.readUntil(active), .now) }
        scheduleSave()
        update()
        guard wasUnread else { return }
        didRead(chats: [session.id, key])
        Task { await self.setUnread(false, session: session) }
    }

    /// A Mark as Unread that didn't reach Hermes: the dot is gone again, and this says why
    /// (`docs/errors.md` §14.6 `inbox.sync`).
    var refusal: RefusedChange?

    /// Mark as Unread (`docs/inbox.md` §4): the dot on every device, until opened. One that
    /// doesn't reach Hermes is put back and says why: a dot only this device shows would go
    /// at the next sync anyway.
    func markUnread(_ key: String) {
        if key.hasPrefix("bot:") {
            let name = String(key.dropFirst(4))
            Task {
                do {
                    try await self.workspace?.roster?.markUnread(name)
                } catch {
                    // The roster has taken its dot back already.
                    self.unreadRefused(error)
                }
            }
            return
        }
        guard let session = workspace?.session(forKey: key) else { return }
        let before = cache.watermarks[key]
        if hasGatewayMarks {
            pending[key] = (.markedUnread, .now)
        } else {
            cache.watermarks[key] = 0
            scheduleSave()
        }
        update()
        Task {
            guard let error = await self.setUnread(true, session: session) else { return }
            if self.pending[key]?.mark == .markedUnread { self.pending[key] = nil }
            if !self.hasGatewayMarks, self.cache.watermarks[key] == 0 {
                self.cache.watermarks[key] = before
                self.scheduleSave()
            }
            self.update()
            self.unreadRefused(error)
        }
    }

    private func unreadRefused(_ error: any Error) {
        let failure = error as NSError
        ConnectionLog.logger.notice("inbox: couldn't mark a chat unread (\(failure.domain, privacy: .public) \(failure.code, privacy: .public))")
        guard let workspace else { return }
        refusal = RefusedChange(String(localized: "Couldn't mark it unread"), error: error, in: workspace.problemContext(for: error))
    }

    /// Mark All as Read: every badge clears at once; the gateway hears of them 4 calls at a time.
    func markAllRead(_ keys: [String]) async {
        let unread = keys.filter { badge(for: $0).isUnread }
        var sessions: [HermesSession] = []
        for key in unread {
            if key.hasPrefix("bot:") || key.hasPrefix("group:") {
                markRead(key)
                continue
            }
            guard let session = workspace?.session(forKey: key), let active = session.lastActive else { continue }
            cache.watermarks[key] = active.timeIntervalSince1970
            if hasGatewayMarks { pending[key] = (.readUntil(active), .now) }
            sending[key, default: 0] += 1
            sessions.append(session)
        }
        update()
        scheduleSave()
        didRead(chats: sessions.flatMap { Array(Set([$0.id, $0.stableID])) })
        for start in stride(from: 0, to: sessions.count, by: 4) {
            await withTaskGroup(of: Void.self) { group in
                for session in sessions[start..<min(start + 4, sessions.count)] {
                    group.addTask { await self.setUnread(false, session: session, counted: true) }
                }
            }
        }
    }

    /// The gateway's API server takes `unread` (Hermes 0.22); an older one refuses the field and
    /// the dashboard takes it instead.
    /// - Parameter counted: `markAllRead` has counted it in `sending` already.
    /// - Returns: why it didn't reach Hermes. A read waits in the outbox instead; Mark as Unread
    ///   is put back by its caller.
    @discardableResult
    private func setUnread(_ unread: Bool, session: HermesSession, counted: Bool = false) async -> (any Error)? {
        let key = session.stableID
        if !counted { sending[key, default: 0] += 1 }
        defer {
            sending[key, default: 1] -= 1
            if sending[key] == 0 { sending[key] = nil }
            // The 10 s a mark holds start now.
            if pending[key] != nil { pending[key]?.at = .now }
        }
        guard let workspace else { return nil }
        let through = session.lastActive ?? .now
        do {
            guard let client = workspace.client else { return nil }
            _ = try await client.setSessionFlags(id: session.id, unread: unread)
            if !unread { readSent(key, through: through) }
            return nil
        } catch HermesError.server(status: 400, _, _) {
            // An older gateway refuses the field; without Bot Mode nothing else takes the mark, so
            // it stays a dot only this device shows, as it always has there.
            guard let backend = workspace.roster?.boardClient else {
                ConnectionLog.logger.notice("inbox: this gateway keeps no read marks; the mark stays on this device")
                return nil
            }
            do {
                if unread {
                    try await backend.markUnread(storedSessionID: session.id, profile: workspace.bot.profileName)
                } else {
                    try await backend.markRead(storedSessionID: session.id, profile: workspace.bot.profileName)
                    readSent(key, through: through)
                }
                return nil
            } catch {
                ConnectionLog.logger.notice("inbox: couldn't share a read mark: \(String(describing: type(of: error)), privacy: .public)")
                if !unread { readFailed(key, through: through) }
                return error
            }
        } catch {
            ConnectionLog.logger.notice("inbox: couldn't share a read mark: \(String(describing: type(of: error)), privacy: .public)")
            if !unread { readFailed(key, through: through) }
            return error
        }
    }

    // MARK: Hermes' marks

    /// The chat list or the Bots' sessions moved (`sessions.changed`), or the app came to the
    /// front: marks may have moved on another device.
    func sessionsMayHaveMoved() {
        recheck.mayHaveMoved()
    }

    /// Bot Mode came online: Hermes' marks, the list kept fresh while the app runs, and reads that
    /// waited for the gateway.
    func connected() {
        fetchMarks(now: true)
        startPolling()
        flushReads()
        // And the list, against which the reads the push plugin hasn't heard yet are judged
        // (`PushCenter.chatListFetched`), so the other devices' badges drop.
        refreshListSoon()
    }

    // MARK: The read outbox

    /// A read reached the gateway.
    func readSent(_ key: String, through: Date) {
        outbox.sent(key, through: through)
        saveOutbox()
    }

    /// A read didn't reach the gateway: it waits, like a message in the send outbox.
    func readFailed(_ key: String, through: Date) {
        outbox.queue(key, through: through)
        outbox.failed(key)
        saveOutbox()
        scheduleOutboxFlush()
    }

    /// Sends the reads whose turn it is, unless their chat has news since (Hermes would stamp that
    /// read too, unseen).
    func flushReads() {
        guard let workspace else { return }
        for entry in outbox.due() {
            // Counted as a try now, so the next pass doesn't send it twice; landing clears it.
            outbox.failed(entry.key)
            if entry.key.hasPrefix("bot:") {
                if workspace.roster?.resendRead(String(entry.key.dropFirst(4)), through: entry.through) != true {
                    outbox.drop(entry.key)
                }
            } else if let session = workspace.session(forKey: entry.key), ReadOutbox.isCurrent(entry, lastActive: session.lastActive) {
                Task { await self.setUnread(false, session: session) }
            } else {
                outbox.drop(entry.key)
            }
        }
        saveOutbox()
        scheduleOutboxFlush()
    }

    private func scheduleOutboxFlush() {
        outboxFlush?.cancel()
        guard let next = outbox.entries.values.map(\.nextTry).min() else { return }
        outboxFlush = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(1, next.timeIntervalSinceNow)))
            guard let self, !Task.isCancelled else { return }
            self.flushReads()
        }
    }

    private func saveOutbox() {
        if outbox.isEmpty {
            UserDefaults.standard.removeObject(forKey: outboxKey)
        } else if let data = try? JSONEncoder().encode(outbox) {
            // Encoding plain Codable values doesn't fail; the outbox in memory is what sends anyway.
            UserDefaults.standard.set(data, forKey: outboxKey)
        }
    }

    func disconnected() {
        pollTask?.cancel()
        pollTask = nil
        #if HERMES_PUSH
        if let workspace { PushCenter.shared.gatewayWentAway(workspace) }
        #endif
    }

    func tearDown() {
        disconnected()
        recheck.cancel()
        countRetry?.cancel()
        muteTimer?.cancel()
        listRefresh?.cancel()
        linesFlush?.cancel()
        saveTask?.cancel()
        save()
    }

    /// Between change events, unread chats are asked about with the Bots' backoff (every 60 s at
    /// most while the Mac app is behind other apps).
    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                let interval: Double = AppPresence.isInBack ? 60 : 15
                try? await Task.sleep(for: .seconds(interval), tolerance: .seconds(interval * 0.2))
                guard let self, !Task.isCancelled else { return }
                if self.badges.keys.contains(where: { !$0.hasPrefix("bot:") && !$0.hasPrefix("group:") }) {
                    self.fetchMarks(now: false)
                }
            }
        }
    }

    /// Hermes' marks for the newest chats (the dashboard's rows), and the chat list itself when
    /// something moved.
    private func fetchMarks(now: Bool) {
        guard let workspace, let backend = workspace.roster?.boardClient, recheck.isDue("chats", now: now) else { return }
        if now { refreshListSoon() }
        Task { [weak self] in
            defer { self?.recheck.answered("chats") }
            do {
                let rows = try await backend.recentSessions(limit: 100, profile: workspace.bot.profileName)
                self?.adopt(rows)
            } catch {
                // The marks already shown stay, and the next recheck asks again; the gateway's own
                // state shows on its card when it is down, so this read adds nothing to show.
                Self.logMarksFailure(error)
            }
        }
    }

    /// Hermes' marks now, awaited: an app woken in the background (a `sync` push, an app refresh)
    /// counts from them, never from the marks it left with, or a chat read on another device while it
    /// slept would go back on the icon (`docs/notifications.md` §2 Badge).
    func catchUpMarks() async {
        guard let workspace, let backend = workspace.roster?.boardClient else { return }
        do {
            adopt(try await backend.recentSessions(limit: 100, profile: workspace.bot.profileName))
        } catch {
            // A background wake has no one to tell: the badge keeps its count until the app opens
            // and reads the marks again.
            Self.logMarksFailure(error)
        }
    }

    private static func logMarksFailure(_ error: any Error) {
        let failure = error as NSError
        ConnectionLog.logger.notice("inbox: couldn't read the read marks (\(failure.domain, privacy: .public) \(failure.code, privacy: .public))")
    }

    private func adopt(_ rows: [HermesSession]) {
        var marks: [String: ReadMark] = [:]
        for row in rows {
            marks[row.stableID] = row.readMark ?? .untracked
        }
        // A dashboard without read marks (older Hermes): the device keeps them.
        guard rows.contains(where: { $0.readMark != nil }) else { return }
        // A mark this device just set holds until Hermes' agrees, or for 10 s.
        for (key, edit) in pending {
            let agrees: Bool = switch (edit.mark, marks[key]) {
            case (.markedUnread, .markedUnread?): true
            case (.readUntil(let mine), .readUntil(let theirs)?): theirs.timeIntervalSince(mine) > -1
            default: false
            }
            if agrees || (sending[key] == nil && Date.now.timeIntervalSince(edit.at) > 10) { pending[key] = nil }
        }
        hasGatewayMarks = true
        recheck.keep(badges.isEmpty ? [] : ["chats"])
        if marks != cache.marks {
            cache.marks = marks
            scheduleSave()
        }
        update()
    }

    /// The chat list again after a change event: rows move to the top as they get activity. At
    /// most every 3 s.
    private func refreshListSoon() {
        guard listRefresh == nil else { return }
        let wait = max(0, 3 - Date.now.timeIntervalSince(listRefreshedAt))
        listRefresh = Task { [weak self] in
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            guard let self, !Task.isCancelled else { return }
            self.listRefreshedAt = .now
            await self.workspace?.refreshSessions()
            self.listRefresh = nil
        }
    }

    // MARK: Mute

    func mute(_ key: String, for duration: MuteList.Duration) {
        mutes.mute(key, for: duration)
        slots.update(\.isMuted, for: [key]) { self.shownMutes.isMuted($0) }
        cache.mutes = mutes
        scheduleSave()
        scheduleMuteEnd()
        sharePushMutes()
    }

    func unmute(_ key: String) {
        mutes.unmute(key)
        slots.update(\.isMuted, for: [key]) { self.shownMutes.isMuted($0) }
        cache.mutes = mutes
        scheduleSave()
        scheduleMuteEnd()
        sharePushMutes()
    }

    #if DEBUG
    /// Debug-only helper to test timed-mute persistence and automatic expiry across relaunches.
    func debugMute(_ key: String, forSeconds seconds: TimeInterval) {
        var next = mutes.ends
        next[key] = Date.now.addingTimeInterval(seconds)
        mutes = MuteList(ends: next)
        slots.update(\.isMuted, for: [key]) { self.shownMutes.isMuted($0) }
        cache.mutes = mutes
        save()
        scheduleMuteEnd()
        sharePushMutes()
    }
    #endif

    /// The Notification Service reads the mutes (it delivers muted chats quietly). A notice names
    /// a chat by its live session id, which compression moves on from the key kept here.
    private func sharePushMutes() {
        var ends = mutes.ends
        for (key, end) in mutes.ends {
            if let session = workspace?.session(forKey: key), session.id != key { ends[session.id] = end }
        }
        PushShared.current.setMutes(ends, gateway: gatewayID)
        #if HERMES_PUSH
        // A muted chat leaves the app icon badge, an unmuted unread one comes back.
        PushCenter.shared.mutesChanged(gateway: gatewayID)
        recordUnread()
        #endif
    }

    /// Drops timed mutes whose deadline has passed and refreshes every affected `RowSlot`.
    @discardableResult
    private func pruneExpiredMutes(now: Date = .now) -> Bool {
        var next = mutes
        guard next.prune(now: now) else { return false }
        let expired = Set(mutes.ends.keys).subtracting(next.ends.keys)
        mutes = next
        let refresh = expired.union(slots.keys.filter { !shownMutes.isMuted($0, now: now) })
        slots.update(\.isMuted, for: refresh) { self.shownMutes.isMuted($0, now: now) }
        cache.mutes = next
        scheduleSave()
        sharePushMutes()
        return true
    }

    /// Redraws when the next mute ends.
    private func scheduleMuteEnd() {
        muteTimer?.cancel()
        muteTimer = nil
        guard let end = mutes.nextEnd() else { return }
        muteTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0.1, end.timeIntervalSinceNow + 0.1)))
            guard let self, !Task.isCancelled else { return }
            self.pruneExpiredMutes()
            self.scheduleMuteEnd()
        }
    }

    // MARK: Opening a chat

    /// A chat is about to open: how far it was read, if there's something new in it. Bots are
    /// marked read as they open, so this comes first.
    func noteOpening(_ key: String) {
        openings[key] = nil
        if key.hasPrefix("bot:") {
            let name = String(key.dropFirst(4))
            guard let roster = workspace?.roster, roster.unread.contains(name), !roster.markedUnread.contains(name) else { return }
            openings[key] = Opening(since: roster.readPoint(name), seenThrough: cache.seen[key])
            return
        }
        guard let session = workspace?.session(forKey: key), let mark = readMark(for: key) else { return }
        switch mark {
        case .readUntil(let read) where mark.isUnread(lastActive: session.lastActive):
            openings[key] = Opening(since: read, seenThrough: cache.seen[key])
        case .markedUnread where cache.seen[key] != nil:
            openings[key] = Opening(since: nil, seenThrough: cache.seen[key])
        default:
            break
        }
    }

    /// The opening noted for a chat, once: the transcript places its New Messages line by it.
    func takeOpening(_ key: String) -> Opening? {
        defer { openings[key] = nil }
        return openings[key]
    }

    /// The opening for a chat. The app opened straight into it before Hermes' marks (Bot Mode)
    /// or the chat list had ever come in: wait for them, up to 2.5 s.
    func opening(for key: String) async -> Opening? {
        if let noted = takeOpening(key) { return noted }
        guard !key.hasPrefix("bot:"), let workspace else { return nil }
        var waited = 0
        while waited < 2500, !Task.isCancelled,
              (workspace.bot.backend != nil && !hasGatewayMarks) || workspace.sessions.isEmpty {
            try? await Task.sleep(for: .milliseconds(100))
            waited += 100
        }
        noteOpening(key)
        return takeOpening(key)
    }

    // MARK: Where a chat was left

    /// The last row shown on this device (the New Messages line resumes after it).
    func seenThrough(_ key: String) -> String? {
        cache.seen[key]
    }

    func setSeenThrough(_ key: String, rowID: String) {
        guard cache.seen[key] != rowID else { return }
        cache.seen[key] = rowID
        scheduleSave()
    }

    /// The row at the top of a chat left scrolled up; nil at the bottom.
    func scrollRow(_ key: String) -> String? {
        cache.scroll[key]
    }

    func setScrollRow(_ key: String, rowID: String?) {
        guard cache.scroll[key] != rowID else { return }
        cache.scroll[key] = rowID
        scheduleSave()
    }

    // MARK: Saving

    private func scheduleSave() {
        guard saveTask == nil else { return }
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard let self, !Task.isCancelled else { return }
            self.saveTask = nil
            self.save()
        }
    }

    private func save() {
        // Only chats still in the list (and every Bot, group and mute) are kept.
        if let workspace, !workspace.sessions.isEmpty {
            let keys = Set(workspace.sessions.map(\.stableID))
            func keep(_ key: String) -> Bool { keys.contains(key) || key.contains(":") }
            cache.counts = cache.counts.filter { keep($0.key) }
            cache.marks = cache.marks.filter { keep($0.key) }
            cache.watermarks = cache.watermarks.filter { keep($0.key) }
            cache.seen = cache.seen.filter { keep($0.key) }
            cache.scroll = cache.scroll.filter { keep($0.key) }
        }
        if let data = try? JSONEncoder().encode(cache) {
            // Encoding plain Codable values doesn't fail; the cache in memory is what shows anyway.
            UserDefaults.standard.set(data, forKey: Self.cacheKey(gatewayID))
        }
    }
}

/// One row's share of `UnreadStore` (`docs/inbox.md` §1): its badge, its last line and whether
/// its chat is open or being read. A row reads its own slot, so another row's news, or picking
/// another chat, doesn't redraw it. Each value is set only when it changes.
@Observable
final class RowSlot {
    fileprivate(set) var badge: UnreadBadge = .none
    fileprivate(set) var lastLine: LastLine?
    /// The chat is on screen (`UnreadStore.openKey`): its draft is in the composer, not the row.
    fileprivate(set) var isOpen = false
    /// The chat is being read (`UnreadStore.readingKey`): its row shows no badge.
    fileprivate(set) var isReading = false
    /// The chat or Bot is muted: muting another row never invalidates this one.
    fileprivate(set) var isMuted = false
}
