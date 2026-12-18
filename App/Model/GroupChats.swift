import Foundation
import HermesKit
import HermesPush
import Observation
import os
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// The gateway's hosted group chats (`groups.*`). Rooms run server-side; there are no room
/// events on the socket, so lists and chats are read by polling.
@MainActor
@Observable
final class GroupRooms {
    private(set) var rooms: [GroupRoom] = [] {
        // A room's `updated_at` moves with every event in its log; its row reads it from its own
        // box, and only while it shows that time (`docs/inbox.md` §2).
        didSet {
            let activity = Dictionary(rooms.map { ($0.id, $0.updatedAt) }, uniquingKeysWith: { first, _ in first })
            rowSlots.update(\.activity, for: Array(rowSlots.keys)) { activity[$0] ?? nil }
        }
    }
    /// The gateway's room list has been read at least once, so a room it doesn't hold isn't one
    /// still on its way (a notice tapped as the app starts waits for this, `docs/notifications.md` §3).
    @ObservationIgnored private(set) var hasListed = false
    /// What the gateway said about rooms (`groups.capabilities.driver`), and what each roster poll
    /// reads for them (`docs/bots-groups-skills.md` §2).
    private(set) var availability = GroupRoomsAvailability()
    /// The gateway runs rooms.
    var isAvailable: Bool { availability.isAvailable }
    /// `dashboard.turn_isolation` is on: Hermes refuses members' turns (4121) and requeues them
    /// for ever, so rooms never answer (`docs/setup.md` §4.12).
    private(set) var turnIsolation = false
    /// Members' messages since the person last looked, by room (`docs/inbox.md` §1). Hermes keeps
    /// no read mark for rooms, so this device does: the last event seen in each.
    private(set) var unreadCounts: [String: Int] = [:] {
        didSet { if unreadCounts != oldValue { roster?.workspace?.unread.update() } }
    }
    /// The first unseen message in a room that mentions the person: who, and where. Rows follow
    /// their own box (`rowSlot(_:)`), so a mention in one room redraws that row alone.
    @ObservationIgnored private(set) var mentions: [String: (memberID: String, seq: Int)] = [:] {
        didSet { rowSlots.update(\.mentioned, for: Array(rowSlots.keys)) { mentions[$0] != nil } }
    }
    /// Each room's newest message, for its row (`docs/inbox.md` §2): read from the log's tail at
    /// each refresh, and from what an open chat polls, whichever is newer. Rows follow their own box.
    @ObservationIgnored private(set) var lines: [String: RoomRowLine] = [:] {
        didSet { rowSlots.update(\.line, for: Array(rowSlots.keys)) { lines[$0] } }
    }
    /// The rows' boxes, by room id.
    @ObservationIgnored private var rowSlots = RowSlots<String, RoomRowSlot>()
    /// How far each room's log was read for its line.
    @ObservationIgnored private var lineSeq: [String: Int] = [:]
    /// Open chats, by room id.
    @ObservationIgnored private var chats: [String: GroupChatModel] = [:]
    @ObservationIgnored private weak var roster: BotRoster?
    @ObservationIgnored private var seenSeq: [String: Int]
    @ObservationIgnored private var countedSeq: [String: Int] = [:]
    @ObservationIgnored private let seenKey: String
    /// When each room was last read here (unix seconds), for its notifications.
    @ObservationIgnored private var readTimes: [String: Double]
    @ObservationIgnored private let readKey: String

    init(roster: BotRoster) {
        self.roster = roster
        seenKey = "groupSeen.\(roster.botID.uuidString)"
        readKey = "groupReadAt.\(roster.botID.uuidString)"
        #if DEBUG
        // `-HERMES_RESET_INBOX YES` starts the rooms from nothing too: a seen mark kept from an earlier
        // mock, whose rooms ran further, would hide every message of a fresh one.
        if UserDefaults.standard.bool(forKey: "HERMES_RESET_INBOX") {
            UserDefaults.standard.removeObject(forKey: seenKey)
            UserDefaults.standard.removeObject(forKey: readKey)
        }
        #endif
        seenSeq = UserDefaults.standard.dictionary(forKey: seenKey) as? [String: Int] ?? [:]
        readTimes = UserDefaults.standard.dictionary(forKey: readKey) as? [String: Double] ?? [:]
    }

    func refresh() async {
        guard let roster, roster.isConnected else { return }
        if availability.asksCapabilities {
            // A check that fails is no answer: it's asked again on the next roster poll, and the
            // rooms are read meanwhile. An older Hermes's "unknown method" is one.
            let capabilities: Result<JSONValue, any Error>
            do {
                capabilities = .success(try await roster.request("groups.capabilities"))
            } catch {
                capabilities = .failure(error)
            }
            availability.capabilitiesRead(capabilities)
            if case .success = capabilities { await checkTurnIsolation() }
        }
        // A gateway without group chats isn't asked for them on every roster poll.
        var listed: [GroupRoom]?
        if availability.readsList,
           let result = try? await roster.request("groups.list", ["limit": .number(100)]),
           case .array(let rows)? = result["rooms"] {
            listed = rows.compactMap(GroupRoom.parse).filter { $0.disbandedAt == nil }
        }
        // A list read that fails keeps the rooms already shown.
        let next = availability.rooms(shown: rooms, listed: listed)
        if next != rooms { rooms = next }
        guard listed != nil else { return }
        hasListed = true
        await countUnread()
        await readLines()
    }

    /// Bot Mode came back: ask again whether rooms run and turn isolation is on, so a room
    /// service that started late (or stopped) shows (`docs/setup.md` §4.12).
    func connected() {
        availability.connected()
        for chat in chats.values { chat.connected() }
    }

    /// Asks the gateway again which Bots it can seat (`seatable_profiles`), after Hermes refused
    /// one that Manage Members offered.
    func recheckCapabilities() async {
        availability.connected()
        await refresh()
    }

    /// Reads `dashboard.turn_isolation` (`GET /api/config`): on first load, and as a room opens.
    func checkTurnIsolation() async {
        guard let roster, roster.isConnected,
              let config = try? await roster.backendClient.config(profile: nil) else { return }
        let on = config["dashboard"]?["turn_isolation"]?.boolValue ?? false
        if on != turnIsolation { turnIsolation = on }
    }

    /// Turn Off Turn Isolation, after the person confirmed (`PUT /api/config`, read by Hermes on
    /// each call, so rooms answer again without a restart).
    func turnOffTurnIsolation() async throws {
        guard let roster else { return }
        try await roster.backendClient.updateConfig(.object(["dashboard": .object(["turn_isolation": .bool(false)])]), profile: nil)
        await checkTurnIsolation()
    }

    /// Rooms that moved since they were last seen: their members' messages counted again.
    private func countUnread() async {
        guard let roster else { return }
        var seededAny = false
        for room in rooms {
            guard let latest = room.latestSeq else { continue }
            guard let seen = seenSeq[room.id] else {
                // First sight: what's there is read.
                seenSeq[room.id] = latest
                seededAny = true
                continue
            }
            // The room being read is read; left open in the background, behind other apps or a
            // locked screen, its news counts (`docs/inbox.md` §4).
            if roster.workspace?.unread.readingKey == UnreadStore.groupKey(room.id) {
                markRead(room.id)
                continue
            }
            guard latest > seen, countedSeq[room.id] != latest else { continue }
            // Read from near where the person got to, page by page: a room whose log ran past one
            // page counted none of its news. Also extracts the newest message line from the same
            // `groups.log` pages so `readLines()` skips a duplicate fetch for this room.
            guard let found = try? await RoomTranscript.countUnreadWithLine(after: seen, latest: latest, names: PushShared.current.preferences.mentionNames, read: { since, limit in
                let page = try await roster.request("groups.log", ["room_id": .string(room.id), "since_seq": .number(Double(since)), "limit": .number(Double(limit))])
                guard let page = RoomLogPage.parse(page) else { throw URLError(.cannotParseResponse) }
                return page
            }) else { continue }
            countedSeq[room.id] = latest
            unreadCounts[room.id] = found.count
            mentions[room.id] = found.mention
            let knownLine = max(lineSeq[room.id] ?? 0, lines[room.id]?.seq ?? 0)
            if found.lastLine != nil || found.scannedFrom <= knownLine {
                noteLine(found.lastLine, room: room.id, readTo: found.readTo)
            }
        }
        let ids = Set(rooms.map(\.id))
        unreadCounts = unreadCounts.filter { ids.contains($0.key) }
        if seededAny { UserDefaults.standard.set(seenSeq, forKey: seenKey) }
    }

    /// Rooms whose log moved since their line was read: the newest message since, from the log's
    /// tail. Rooms never opened this launch get theirs here too; a read that fails is tried again
    /// at the next refresh.
    private func readLines() async {
        guard let roster else { return }
        for room in rooms {
            guard let latest = room.latestSeq else { continue }
            let read = lineSeq[room.id] ?? 0
            if latest < read {
                // The log started again (a room recreated under its id): what the row had is gone.
                lines[room.id] = nil
                lineSeq[room.id] = nil
            }
            guard latest > (lineSeq[room.id] ?? 0) else { continue }
            let known = max(lineSeq[room.id] ?? 0, lines[room.id]?.seq ?? 0)
            do {
                let line = try await RoomTranscript.lastLine(after: known, latest: latest, read: { since, limit in
                    let page = try await roster.request("groups.log", ["room_id": .string(room.id), "since_seq": .number(Double(since)), "limit": .number(Double(limit))])
                    guard let page = RoomLogPage.parse(page) else { throw URLError(.cannotParseResponse) }
                    return page
                })
                noteLine(line, room: room.id, readTo: latest)
            } catch {
                continue
            }
        }
        let ids = Set(rooms.map(\.id))
        if lines.keys.contains(where: { !ids.contains($0) }) { lines = lines.filter { ids.contains($0.key) } }
        lineSeq = lineSeq.filter { ids.contains($0.key) }
        rowSlots.prune(keeping: ids)
    }

    /// A room's log was read up to `readTo`, with `line` the newest message in what was read.
    func noteLine(_ line: RoomRowLine?, room id: String, readTo: Int) {
        lineSeq[id] = max(lineSeq[id] ?? 0, readTo)
        guard let newer = RoomRowLine.newer(lines[id], line), newer != lines[id] else { return }
        lines[id] = newer
    }

    /// Where a room was read up to on this device, for its New Messages line; taken as it opens.
    func seenSeq(_ id: String) -> Int? {
        seenSeq[id]
    }

    /// The room was read here: everything up to its latest event.
    func markRead(_ id: String) {
        let latest = max(room(id)?.latestSeq ?? 0, chats[id]?.latestSeq ?? 0)
        let hadNews = latest > (seenSeq[id] ?? 0) || unreadCounts[id] != nil
        if latest > (seenSeq[id] ?? 0) {
            seenSeq[id] = latest
            UserDefaults.standard.set(seenSeq, forKey: seenKey)
        }
        if hadNews {
            readTimes[id] = Date.now.timeIntervalSince1970
            UserDefaults.standard.set(readTimes, forKey: readKey)
        }
        if unreadCounts[id] != nil { unreadCounts[id] = nil }
        if mentions[id] != nil { mentions[id] = nil }
        // Rooms keep no read mark on the gateway: the plugin tells the other devices instead.
        if hadNews { roster?.workspace?.unread.didRead(rooms: [id]) }
    }

    /// Rooms read on another device by then (the push plugin passes reads on: rooms have no read
    /// mark on the gateway, `docs/notifications.md` §2 Reading): read here too, unless they moved since.
    func readElsewhere(_ reads: [String: Date]) {
        var changed = false
        for (id, at) in reads where unreadCounts[id] != nil || mentions[id] != nil {
            guard let room = room(id), (room.updatedAt ?? .distantPast) <= at.addingTimeInterval(1) else { continue }
            seenSeq[id] = max(seenSeq[id] ?? 0, room.latestSeq ?? 0, chats[id]?.latestSeq ?? 0)
            readTimes[id] = max(readTimes[id] ?? 0, at.timeIntervalSince1970)
            unreadCounts[id] = nil
            mentions[id] = nil
            changed = true
        }
        guard changed else { return }
        UserDefaults.standard.set(seenSeq, forKey: seenKey)
        UserDefaults.standard.set(readTimes, forKey: readKey)
    }

    /// When the room was last read here: its notifications from before can go.
    func readAt(_ id: String) -> Date? {
        readTimes[id].map { Date(timeIntervalSince1970: $0) }
    }

    func room(_ id: String) -> GroupRoom? {
        rooms.first { $0.id == id }
    }

    func chat(for id: String) -> GroupChatModel? {
        guard let roster, let room = room(id) else { return nil }
        if let chat = chats[id] { return chat }
        let chat = GroupChatModel(room: room, roster: roster, rooms: self)
        chats[id] = chat
        return chat
    }

    /// New Group Chat: two to six Bots.
    func create(name: String, bots: [BotProfile]) async throws -> GroupRoom {
        guard let roster else { throw GatewaySocket.Failure.notConnected }
        let members = bots.map { GroupRoom.Member(memberID: $0.name, profile: $0.name, handle: $0.mentionTag, displayName: $0.title) }
        let result = try await roster.request("groups.create", [
            "room_id": .string(GroupRoom.newID(for: name)),
            "name": .string(name),
            "members": .array(members.map(\.json)),
        ], timeout: .seconds(30))
        guard let room = result["room"].flatMap(GroupRoom.parse) else { throw HermesError.invalidResponse("groups.create") }
        rooms.insert(room, at: 0)
        return room
    }

    func rename(_ room: GroupRoom, to name: String) async throws {
        guard let roster else { return }
        _ = try await roster.request("groups.rename", ["room_id": .string(room.id), "event_id": .string(UUID().uuidString), "name": .string(name)])
        if let index = rooms.firstIndex(where: { $0.id == room.id }) { rooms[index].name = name }
        chats[room.id]?.room.name = name
    }

    func disband(_ room: GroupRoom) async throws {
        guard let roster else { return }
        _ = try await roster.request("groups.disband", ["room_id": .string(room.id), "cancel_id": .string(UUID().uuidString)], timeout: .seconds(30))
        rooms.removeAll { $0.id == room.id }
        chats[room.id]?.close()
        chats[room.id] = nil
    }

    /// A chat saw new activity: keep the list's order and preview current.
    func touched(_ room: GroupRoom) {
        if let index = rooms.firstIndex(where: { $0.id == room.id }) {
            rooms[index] = room
        }
    }

    /// Who's at work in a room open this launch (who goes in front on its row).
    func workingMembers(_ id: String) -> [String] {
        guard let chat = chats[id], chat.isWorking else { return [] }
        return chat.activeMemberID.map { [$0] } ?? []
    }

    /// The room's row box: its newest message, whether or not it was opened this launch, and
    /// whether an unseen message mentions the person.
    func rowSlot(_ id: String) -> RoomRowSlot {
        rowSlots.slot(for: id) {
            RoomRowSlot(line: lines[id], mentioned: mentions[id] != nil, activity: rooms.first { $0.id == id }?.updatedAt)
        }
    }

    /// The room waits on the person: a member asked for an approval in a chat open this launch.
    func needsYou(_ id: String) -> Bool {
        chats[id]?.pendingApproval != nil
    }
}

/// One group chat row's box (`GroupRooms.rowSlot(_:)`, `docs/inbox.md` §2).
@Observable
final class RoomRowSlot {
    var line: RoomRowLine?
    var mentioned: Bool
    /// The room's `updated_at`: the row's time before it has a message, and while a turn runs.
    var activity: Date?

    init(line: RoomRowLine?, mentioned: Bool, activity: Date?) {
        self.line = line
        self.mentioned = mentioned
        self.activity = activity
    }

    /// The newest message as the row shows it, with the member's name from `members`.
    func preview(members: [GroupRoom.Member]) -> String? {
        line?.preview { memberID in members.first { $0.memberID == memberID }?.displayName ?? memberID }
    }
}

/// One open group chat: its log, who's done what this round, and what's waiting on the person.
@MainActor
@Observable
final class GroupChatModel {
    struct PendingApproval: Equatable {
        var memberID: String
        var attempt: RoomAttempt
        var requestID: String
        var request: ApprovalRequest
    }

    var room: GroupRoom
    private(set) var events: [RoomEvent] = []
    private(set) var items: [RoomItem] = []
    /// The room's log has been read once since it opened. Rows shown before that are only your
    /// messages kept from the last launch, so the room's first fill is still to come.
    private(set) var hasReadLog = false
    private(set) var isWorking = false
    private(set) var pendingApproval: PendingApproval?
    /// A member's turn that didn't finish, which Retry runs again.
    private(set) var retryTask: RoomAttempt?
    /// A member's turn that stopped partway, which Discard drops (`groups.discard`, Hermes 1.0).
    private(set) var discardTask: RoomAttempt?
    /// Hermes refused to discard that attempt, in its words (`groupDiscardRefused`). The tray
    /// then offers Retry alone for it.
    private(set) var discardRefusal: (taskID: String, message: String)?
    /// The tools each member's reply used, by its row id (`turn.tools`, Hermes 1.0).
    private(set) var tools: [String: RoomTools] = [:]
    /// What each member asked its teammates and still waits on, by member id
    /// (`bot_delivery.list`, Hermes 1.0), read while the room works.
    private(set) var deliveries: [String: [BotDelivery]] = [:]
    /// This Hermes has no `bot_delivery.list`: it isn't asked again until Bot Mode reconnects.
    @ObservationIgnored private var deliveriesMissing = false
    private(set) var error: String?
    var draft = "" {
        didSet {
            // A pill whose text was edited away goes with it.
            if !draftReferences.isEmpty {
                let valid = MessageParts.valid(draftReferences, in: draft)
                if valid != draftReferences { draftReferences = valid }
            }
        }
    }
    /// Bots picked into the draft, drawn as pills (`composerReferences`); sent as `@handle`.
    var draftReferences: [MessageReference] = []

    /// Your messages on their way to the room: shown at once, sent and sent again under the same
    /// `event_id` until Hermes takes them (it appends a person's message once per id), and gone
    /// when the room's log has them (`docs/bots-groups-skills.md` §2).
    struct PendingPost: Identifiable, Equatable {
        /// The `event_id` it goes with.
        let id: String
        let text: String
        /// Not taken after a moment: the row says it's waiting for the Mac.
        var isWaiting = false
        /// Written to the socket at least once: Hermes may have it, so it can't be taken back.
        var isWritten = false
        /// Hermes took it (`groups.send` answered); the row stays until the log has it.
        var isTaken = false
        /// Its event in the room's log, when Hermes said.
        var seq: Int?
    }
    private(set) var pendingPosts: [PendingPost] = [] {
        didSet {
            // Kept on the device until Hermes takes them (`KeptPost`): a relaunch sends them again
            // under the same id.
            let kept = pendingPosts.filter { !$0.isTaken }.map { KeptPost(eventID: $0.id, text: $0.text) }
            if kept != oldValue.filter({ !$0.isTaken }).map({ KeptPost(eventID: $0.id, text: $0.text) }) {
                GroupPostStore.save(kept, room: room.id)
            }
        }
    }
    @ObservationIgnored private var postTasks: [String: Task<Void, Never>] = [:]
    /// Log rows that took over from a pending row keep its identity, so the row doesn't go and
    /// come back as the log catches up: `e<seq>` → `post-<event id>`.
    @ObservationIgnored private var rowAliases: [String: String] = [:]

    /// The room's rows, then your messages still on their way.
    var shownItems: [RoomItem] {
        let logged = rowAliases.isEmpty ? items : items.map { item in
            guard case .user(let id, let text, let date) = item, let alias = rowAliases[id] else { return item }
            return RoomItem.user(id: alias, text: text, date: date)
        }
        return logged + pendingPosts.map { RoomItem.user(id: Self.pendingRowID($0.id), text: $0.text, date: nil) }
    }

    static func pendingRowID(_ postID: String) -> String { "post-\(postID)" }

    /// Words only: Hermes may store the message's spacing differently.
    private static func words(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    func pendingPost(rowID: String) -> PendingPost? {
        pendingPosts.first { Self.pendingRowID($0.id) == rowID }
    }

    @ObservationIgnored private weak var roster: BotRoster?
    @ObservationIgnored private weak var rooms: GroupRooms?
    @ObservationIgnored private var poller: Task<Void, Never>?
    @ObservationIgnored private var lastSeq = 0
    /// The newest event read so far.
    var latestSeq: Int { lastSeq }

    init(room: GroupRoom, roster: BotRoster, rooms: GroupRooms) {
        self.room = room
        self.roster = roster
        self.rooms = rooms
        // Messages that were on their way when the app last ran: they go again, under their ids.
        // Each may have been written to the socket already, so none can be taken back.
        for kept in GroupPostStore.load(room: room.id) {
            let post = PendingPost(id: kept.eventID, text: kept.text, isWaiting: true, isWritten: true)
            pendingPosts.append(post)
            isWorking = true
            postTasks[post.id] = Task { [weak self] in
                await self?.deliver(post)
                self?.postTasks[post.id] = nil
            }
        }
    }

    var memberStates: [String: RoomTranscript.MemberState] { RoomTranscript.memberStates(events) }
    /// The member whose turn is running (`turn.started` in the room's log).
    var activeMemberID: String? { RoomTranscript.activeMember(events) }
    /// The members thinking before their first words (`botThinkingLine`).
    var thinkingMemberIDs: [String] { RoomTranscript.thinkingMembers(events) }
    /// The latest member message that hands work to another member by `@handle`.
    var lastHandOff: (from: String, to: String, seq: Int)? {
        RoomTranscript.lastHandOff(events, handles: Dictionary(room.members.map { ($0.memberID, $0.handle) }, uniquingKeysWith: { a, _ in a }))
    }
    var currentRound: Int { RoomTranscript.currentRound(events) }

    /// A member of the room, or one that has left it (named in its member changes), so what a Bot
    /// said before it left keeps its name and face.
    func member(_ id: String) -> GroupRoom.Member? {
        room.members.first { $0.memberID == id } ?? formerMembers[id]
    }
    private var formerMembers: [String: GroupRoom.Member] { RoomTranscript.formerMembers(events) }

    // MARK: Polling

    /// Reads the log from where it left off: quickly while Bots are replying, slowly otherwise.
    func open() {
        guard poller == nil else { return }
        poller = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.poll()
                // Not in front (a Mac window behind others, iOS on its way out): every 15 s.
                let quick = self.isWorking || self.pendingApproval != nil
                try? await Task.sleep(for: !Self.isInFront ? .seconds(15) : quick ? .milliseconds(1200) : .seconds(5))
            }
        }
    }

    func close() {
        poller?.cancel()
        poller = nil
    }

    private static var isInFront: Bool { BotRoster.isInFront }

    func poll() async {
        // Paused (the app away, or just back): no poll brings the socket back; the next one after
        // it's back catches up.
        guard let roster, roster.isConnected, !roster.isPaused else { return }
        do {
            var hasMore = true
            var fresh: [RoomEvent] = []
            while hasMore {
                let page = try await roster.request("groups.log", ["room_id": .string(room.id), "since_seq": .number(Double(lastSeq)), "limit": .number(200)])
                if case .array(let rows)? = page["events"] {
                    fresh += rows.compactMap(RoomEvent.parse)
                }
                if let cursor = page["cursor"]?.doubleValue { lastSeq = max(lastSeq, Int(cursor)) }
                if let last = fresh.last?.seq { lastSeq = max(lastSeq, last) }
                hasMore = page["has_more"]?.boolValue ?? false
            }
            hasReadLog = true
            if !fresh.isEmpty {
                events += fresh
                items = RoomTranscript.build(events)
                if fresh.contains(where: { $0.kind == "turn.tools" || $0.kind == "message.member" }) {
                    tools = RoomTranscript.tools(events)
                }
                #if DEBUG
                if UserDefaults.standard.bool(forKey: "HERMES_SCROLL_LOG") {
                    print("GROUPLOG \(Int(Date().timeIntervalSince1970 * 1000) % 100_000)ms model \(room.id) events=\(events.count) items=\(items.count) shown=\(shownItems.count) working=\(isWorking) last=\(String(describing: items.last).prefix(60))")
                }
                #endif
                // Yours, in the log now: no longer on their way. By the event Hermes said it was,
                // else by its words.
                for event in fresh where event.kind == "message.user" {
                    let text = Self.words(event.payload["text"]?.stringValue ?? "")
                    let index = pendingPosts.firstIndex { $0.seq == event.seq }
                        ?? pendingPosts.firstIndex { $0.seq == nil && Self.words($0.text) == text }
                    if let index {
                        rowAliases["e\(event.seq)"] = Self.pendingRowID(pendingPosts[index].id)
                        pendingPosts.remove(at: index)
                    }
                }
                if roster.workspace?.widgets.isAvailable == true {
                    widgetFacts = WidgetChatFacts.build(room: items)
                    await refreshAnsweredWidgets()
                }
                if let name = fresh.last(where: { $0.kind == "room.renamed" })?.payload["name"]?.stringValue { room.name = name }
                // Members changed here or on another device: the room takes Hermes's new roster,
                // and the revision a later edit has to name.
                if let change = fresh.last(where: { $0.kind == "room.members_changed" }) {
                    let members = GroupRoom.members(change.payload["members"])
                    if !members.isEmpty { room.members = members }
                    room.revision = max(room.revision, (change.payload["expected_revision"]?.truncatedIntValue ?? room.revision - 1) + 1)
                }
                room.updatedAt = fresh.last?.createdAt ?? room.updatedAt
                rooms?.touched(room)
                rooms?.noteLine(RoomRowLine.newest(in: fresh), room: room.id, readTo: lastSeq)
                // Read as it comes in, while it's on screen.
                if roster.workspace?.unread.readingKey == UnreadStore.groupKey(room.id) { rooms?.markRead(room.id) }
            }
            let state = try await roster.request("groups.state", ["room_id": .string(room.id)])
            if let revision = state["room"]?["revision"]?.truncatedIntValue { room.revision = revision }
            readDriverStatus(state["driver_status"])
            await readDeliveries()
            error = nil
        } catch {
            self.error = (error as? GatewayRPCError)?.message ?? error.localizedDescription
        }
    }

    private func readDriverStatus(_ status: JSONValue?) {
        isWorking = (status?["working"]?.boolValue ?? false) || !RoomTranscript.isSettled(events) || pendingPosts.contains { !$0.isTaken }
        var approval: PendingApproval?
        var retry: RoomAttempt?
        var discard: RoomAttempt?
        if case .array(let actions)? = status?["pending_actions"] {
            for action in actions {
                switch action["kind"]?.stringValue {
                case "approval":
                    guard let attempt = RoomAttempt(action: action), let requestID = action["request_id"]?.stringValue,
                          let memberID = attempt.memberID, let details = action["approval"],
                          let data = try? JSONEncoder().encode(details),
                          var request = try? JSONDecoder().decode(ApprovalRequest.self, from: data) else { continue }
                    // Rooms take once or deny.
                    request.choices = [.once, .deny]
                    approval = PendingApproval(memberID: memberID, attempt: attempt, requestID: requestID, request: request)
                case "retry":
                    retry = RoomAttempt(action: action)
                case "discard":
                    discard = RoomAttempt(action: action)
                default:
                    break
                }
            }
        }
        if approval != pendingApproval { pendingApproval = approval }
        if retry != retryTask { retryTask = retry }
        if discard != discardTask { discardTask = discard }
        if let refused = discardRefusal?.taskID, discard?.taskID != refused, retry?.taskID != refused { discardRefusal = nil }
    }

    /// What the members at work asked their teammates (`botWaitingLine`, `deliveryRow`): read
    /// with each quick poll while the room works, and emptied once it's quiet.
    /// Bot Mode came back: Hermes may have been updated meanwhile, so ask it about teammates again.
    func connected() {
        deliveriesMissing = false
    }

    private func readDeliveries() async {
        guard let roster, !deliveriesMissing else { return }
        let asking = Set(thinkingMemberIDs + (activeMemberID.map { [$0] } ?? []))
        guard isWorking, !asking.isEmpty else {
            if !deliveries.isEmpty { deliveries = [:] }
            return
        }
        var next: [String: [BotDelivery]] = [:]
        for memberID in asking {
            guard let member = member(memberID), !member.isPeer else { continue }
            do {
                let answer = try await roster.request("bot_delivery.list", ["profile": .string(member.profile)])
                let open = BotDelivery.list(answer)
                if !open.isEmpty { next[memberID] = open }
            } catch let error where HermesVersionGap.isMissing(error) {
                deliveriesMissing = true
                return
            } catch {
                // A read that fails keeps what was shown until the next poll.
                if let shown = deliveries[memberID] { next[memberID] = shown }
            }
        }
        if next != deliveries { deliveries = next }
    }

    /// A teammate's name for a delivery line: the room's member, else the gateway's Bot.
    func teammateName(_ delivery: BotDelivery) -> String {
        room.members.first { $0.profile == delivery.target && !$0.isPeer }?.name
            ?? roster?.profiles.first { $0.name == delivery.target }?.title
            ?? delivery.targetHandle
    }

    /// The tray over the composer when a member's turn stopped: Retry, and Discard where the room's
    /// pending actions offer it and Hermes hasn't refused this attempt (`failedTurnTray`).
    var turnTray: RoomTurnTray? {
        let refused = discardRefusal?.taskID
        let canDiscard = refused == nil || discardTask?.taskID != refused
        return RoomTurnTray(retry: retryTask, discard: discardTask, memberName: { [room] id in
            room.members.first { $0.memberID == id }?.name
        }, canDiscard: canDiscard)
    }

    /// Hermes edits members only when nothing runs or waits in the room (`membersBusyNote`).
    var isBusyForMembers: Bool {
        isWorking || pendingApproval != nil || retryTask != nil || discardTask != nil
    }

    // MARK: Widgets (`docs/widgets.md` §7)

    /// What the room's rows say about its widgets.
    private(set) var widgetFacts = WidgetChatFacts()
    @ObservationIgnored private var widgetHostStorage: WidgetHost?

    /// The cards' host, on gateways with the widgets plugin.
    var widgetHost: WidgetHost? {
        guard let store = roster?.workspace?.widgets, store.isAvailable else { return nil }
        if let widgetHostStorage { return widgetHostStorage }
        let host = WidgetHost(room: self, store: store)
        widgetHostStorage = host
        return host
    }

    /// Tells the plugin this room is the app's, once a run: its members' replies then carry their
    /// widgets as inline blocks (the app never sees their tool rows).
    func markForWidgets() async {
        let key = "room:" + room.id
        guard let roster, roster.isConnected, let store = roster.workspace?.widgets, store.isAvailable, store.needsMark(key) else { return }
        let client = AppWidgetsClient { method, params in try await roster.request(method, params) }
        if (try? await client.markRoom(room.id)) != nil { store.noteMarked(key) }
    }

    /// A room shows no tool rows, so an update to a widget the person answered is read from the
    /// plugin's store when the room moves on.
    private func refreshAnsweredWidgets() async {
        guard let roster, let store = roster.workspace?.widgets else { return }
        let client = AppWidgetsClient { method, params in try await roster.request(method, params) }
        for (id, answers) in widgetFacts.answers {
            guard let answer = answers.last, let current = store.payload(id), current.rev <= answer.rev,
                  current.envelope.resolution == nil else { continue }
            if let json = try? await client.widget(id) { store.ingest(json) }
        }
    }

    var canSendWidgetAnswer: Bool { roster?.isConnected == true }

    /// Why an answer can't go to the room now (`docs/errors.md` §13.3 `widget.cantSend`).
    var widgetNotSentLine: String {
        let context = roster.map { Problem.Context($0.link.url, place: .backend, device: VoiceSetup.deviceKind) } ?? Problem.Context()
        return Problem.widgetNotSent(roster?.state.problem, botMode: true, in: context)
    }

    func sendWidgetAnswer(_ answer: WidgetAnswer) {
        roster?.workspace?.widgets.noteSent(answer, queued: false)
        sendWidgetText(answer.message)
    }

    /// An answer goes to the room as the person's message, like a typed one.
    func sendWidgetText(_ text: String) {
        guard let roster else { return }
        isWorking = true
        Task {
            do {
                _ = try await roster.request("groups.send", [
                    "room_id": .string(room.id),
                    "event_id": .string(UUID().uuidString),
                    "payload": .object(["text": .string(text), "thread_id": .string("main")]),
                ], timeout: .seconds(30))
                await poll()
            } catch {
                if let answer = WidgetAnswer.parse(text), let workspace = roster.workspace {
                    let line = Problem.widgetNotSent(Problem.of(error, in: workspace.problemContext(for: error)), botMode: true, in: workspace.problemContext(for: error))
                    workspace.widgets.noteNotSent(answer, line: line)
                }
                self.error = (error as? GatewayRPCError)?.message ?? error.localizedDescription
                isWorking = false
            }
        }
    }

    // MARK: Actions

    func receiveShared(text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let existing = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        draft = existing.isEmpty ? trimmed : "\(existing)\n\n\(trimmed)"
    }

    func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, roster != nil else { return }
        draftReferences = []
        draft = ""
        post(text)
    }

    /// A voice message's transcript (`docs/voice.md` §2): group chats carry text, so the words
    /// go and the recording stays on the device. What's typed in the field stays there.
    func sendSpoken(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        post(text)
    }

    /// Shows the message at once and sends it; a busy or away Mac only makes it wait.
    private func post(_ text: String) {
        guard roster != nil else { return }
        let post = PendingPost(id: UUID().uuidString, text: text)
        pendingPosts.append(post)
        error = nil
        isWorking = true
        postTasks[post.id] = Task { [weak self] in
            await self?.deliver(post)
            self?.postTasks[post.id] = nil
        }
    }

    /// Sends a pending post until Hermes takes it: over a socket that's away it waits for one, and
    /// a timeout or a dropped socket sends it again under the same `event_id`. Only a refusal
    /// gives it back to the field.
    private func deliver(_ post: PendingPost) async {
        let waiting = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled, let self else { return }
            self.update(post.id) { if !$0.isTaken { $0.isWaiting = true } }
        }
        defer { waiting.cancel() }
        var failures = 0
        // Waiting for a socket: the row says so now, not after the moment it gives a send.
        if roster?.isConnected != true { update(post.id) { $0.isWaiting = true } }
        var marked = false
        while !Task.isCancelled {
            guard let roster, await roster.untilConnected() else { return }
            if !marked {
                // Before the first send, so the members' replies carry their widgets.
                await markForWidgets()
                marked = true
            }
            update(post.id) { $0.isWritten = true }
            do {
                let sent = try await roster.request("groups.send", [
                    "room_id": .string(room.id),
                    "event_id": .string(post.id),
                    "payload": .object(["text": .string(post.text), "thread_id": .string("main")]),
                ], timeout: .seconds(30))
                update(post.id) { taken in
                    taken.isTaken = true
                    taken.isWaiting = false
                    taken.seq = sent["event"]?["seq"]?.truncatedIntValue
                }
                await poll()
                // Taken, and the log has moved past it without a match (Hermes stored the words
                // differently, or didn't say which event it was): the row goes.
                if let taken = pendingPosts.first(where: { $0.id == post.id }), taken.seq.map({ $0 <= lastSeq }) ?? true {
                    pendingPosts.removeAll { $0.id == post.id }
                }
                return
            } catch let refusal as GatewayRPCError {
                // Hermes said no (the room's gone, its Bots are unavailable): not lost, back in the field.
                giveBack(post, saying: refusal.message)
                return
            } catch is CancellationError {
                return
            } catch {
                failures += 1
                try? await Task.sleep(for: .seconds(min(15, pow(2, Double(failures)))))
            }
        }
    }

    /// Don't Send: a message not written to the socket yet goes back to the field. One that was may
    /// be with Hermes already, so it isn't offered then: taking it back and sending it again would
    /// put it in the room twice.
    func takeBack(_ post: PendingPost) {
        guard let current = pendingPosts.first(where: { $0.id == post.id }), !current.isWritten else { return }
        postTasks.removeValue(forKey: post.id)?.cancel()
        giveBack(post, saying: nil)
    }

    private func update(_ id: String, _ change: (inout PendingPost) -> Void) {
        guard let index = pendingPosts.firstIndex(where: { $0.id == id }) else { return }
        change(&pendingPosts[index])
    }

    private func giveBack(_ post: PendingPost, saying message: String?) {
        guard pendingPosts.contains(where: { $0.id == post.id }) else { return }
        pendingPosts.removeAll { $0.id == post.id }
        draft = draft.isEmpty ? post.text : draft + " " + post.text
        if let message { error = message }
        if !pendingPosts.contains(where: { !$0.isTaken }), RoomTranscript.isSettled(events) { isWorking = false }
    }

    func stop() {
        guard let roster else { return }
        Task {
            _ = try? await roster.request("groups.stop", ["room_id": .string(room.id), "cancel_id": .string(UUID().uuidString)])
            await poll()
        }
    }

    /// Answers the approval the card showed (`requestID`); one that replaced it waits for its own.
    func respond(_ choice: ApprovalChoice, requestID: String) {
        guard let roster, let approval = pendingApproval, approval.requestID == requestID else { return }
        pendingApproval = nil
        Task {
            var params = approval.attempt.params(roomID: room.id)
            params["choice"] = .string(choice == .deny ? "deny" : "once")
            params["request_id"] = .string(approval.requestID)
            _ = try? await roster.request("groups.approve", params)
            await poll()
        }
    }

    func retry() {
        guard let roster, let attempt = retryTask else { return }
        retryTask = nil
        Task {
            var refusal: String?
            do {
                _ = try await roster.request("groups.retry", attempt.params(roomID: room.id))
            } catch {
                refusal = (error as? GatewayRPCError).map { RoomAttempt.retryRefusal($0.message) } ?? error.localizedDescription
            }
            await poll()
            // Refused (it finished, or was retried on another device): said after the read, which
            // shows whether Retry still applies and would otherwise clear the note.
            if let refusal { self.error = String(localized: "Hermes didn't retry that turn: \(refusal)") }
        }
    }

    /// Discard, after the person confirmed: Hermes won't run that attempt again
    /// (`groups.discard`, fenced on the exact attempt like Retry).
    func discard() {
        guard let roster, let attempt = discardTask else { return }
        discardTask = nil
        Task {
            var refusal: String?
            do {
                _ = try await roster.request("groups.discard", attempt.params(roomID: room.id))
            } catch {
                refusal = (error as? GatewayRPCError).map(RoomTurnTray.refusal) ?? error.localizedDescription
                Self.log.error("groups.discard refused: \((error as NSError).domain, privacy: .public) \((error as NSError).code)")
            }
            await poll()
            if let refusal { discardRefusal = (attempt.taskID, refusal) }
        }
    }

    /// Manage Members' Save: the whole roster at the revision this chat read
    /// (`groups.members.update`). The room takes Hermes's answer; a refusal comes back in words.
    func updateMembers(_ edit: MembersEdit) async -> MembersRefusal? {
        guard let roster else { return .other }
        do {
            let answer = try await roster.request("groups.members.update", edit.params(room: room, eventID: UUID().uuidString), timeout: .seconds(30))
            if let updated = answer["room"].flatMap(GroupRoom.parse) {
                room.members = updated.members
                room.revision = updated.revision
                rooms?.touched(room)
            }
            await poll()
            return nil
        } catch {
            Self.log.error("groups.members.update refused: \((error as NSError).domain, privacy: .public) \((error as NSError).code)")
            let refusal = (error as? GatewayRPCError).map(MembersRefusal.init) ?? .other
            if refusal.reloadsMembers { await poll() }
            if refusal.rereadsSeatable { await rooms?.recheckCapabilities() }
            return refusal
        }
    }

    private static let log = Logger(subsystem: "co.caffeinatedcode.hermes", category: "groups")
}

extension GroupChatModel: WidgetAnswerSender {}

/// Each group chat's messages on their way, on the device (Application Support), until Hermes
/// takes them (`KeptPost`).
enum GroupPostStore {
    private static func path(room: String) -> String {
        let safe = room.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_" ? String($0) : "_" }.joined()
        return "GroupPosts/\(safe).json"
    }

    static func load(room: String) -> [KeptPost] {
        // The release Mac app's own file from the shared folder is carried over (`StorageLayout.itemToRead`).
        let file = HermesStorage.supportItemToRead(path(room: room), isDirectory: false) { legacy in
            (try? Data(contentsOf: legacy)).map { !KeptPost.decode($0).isEmpty } ?? false
        }
        guard let data = try? Data(contentsOf: file) else { return [] }
        return KeptPost.decode(data)
    }

    static func save(_ posts: [KeptPost], room: String) {
        let file = HermesStorage.supportRoot.appending(path: path(room: room))
        guard !posts.isEmpty, let data = KeptPost.encode(posts) else {
            try? FileManager.default.removeItem(at: file)
            return
        }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
