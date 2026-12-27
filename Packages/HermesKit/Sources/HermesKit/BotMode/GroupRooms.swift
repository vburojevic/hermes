import Foundation

/// A hosted group chat on the gateway (`groups.*`, protocol 2): two to six Bots who take turns
/// on the person's message, server-side. There are no live room events on the socket; a client
/// reads `groups.log` from its last `seq` and `groups.state` for what's waiting.
public struct GroupRoom: Identifiable, Hashable, Sendable {
    public struct Member: Identifiable, Hashable, Sendable {
        public var memberID: String
        /// The Bot's profile on the gateway.
        public var profile: String
        public var handle: String
        public var displayName: String?
        /// Where the Bot runs, as Hermes keeps it (`{kind: "local", profile}`, or `{kind: "peer", …}`
        /// for a Bot on another computer); nil for a member made on this device.
        public var target: JSONValue?

        public var id: String { memberID }

        /// The Bot runs on another computer: Manage Members keeps its seat as it is.
        public var isPeer: Bool { target?["kind"]?.stringValue == "peer" }

        /// The name the room shows: the Bot's title, else its handle.
        public var name: String { displayName ?? handle }

        public init(memberID: String, profile: String, handle: String, displayName: String? = nil, target: JSONValue? = nil) {
            self.memberID = memberID
            self.profile = profile
            self.handle = handle
            self.displayName = displayName
            self.target = target
        }

        /// A member as `groups.create` and `groups.members.update` take it. A kept member goes
        /// back with the target Hermes gave it, so a Bot on another computer keeps its seat.
        public var json: JSONValue {
            var object: [String: JSONValue] = [
                "member_id": .string(memberID),
                "profile": .string(profile),
                "handle": .string(handle),
                "target": target ?? .object(["kind": .string("local"), "profile": .string(profile)]),
            ]
            if let displayName { object["display_name"] = .string(displayName) }
            return .object(object)
        }
    }

    public var id: String
    public var name: String
    public var members: [Member]
    public var revision: Int
    public var updatedAt: Date?
    public var latestSeq: Int?
    public var disbandedAt: Date?

    public init(id: String, name: String, members: [Member], revision: Int = 0, updatedAt: Date? = nil, latestSeq: Int? = nil, disbandedAt: Date? = nil) {
        self.id = id
        self.name = name
        self.members = members
        self.revision = revision
        self.updatedAt = updatedAt
        self.latestSeq = latestSeq
        self.disbandedAt = disbandedAt
    }

    public static func parse(_ json: JSONValue) -> GroupRoom? {
        guard let id = json["room_id"]?.stringValue else { return nil }
        return GroupRoom(
            id: id,
            name: json["name"]?.stringValue ?? id,
            members: members(json["members"]),
            revision: json["revision"]?.truncatedIntValue ?? 0,
            updatedAt: json["updated_at"]?.doubleValue.map { Date(timeIntervalSince1970: $0) },
            latestSeq: json["latest_seq"]?.truncatedIntValue,
            disbandedAt: json["disbanded_at"]?.doubleValue.map { Date(timeIntervalSince1970: $0) }
        )
    }

    /// A room's members as Hermes lists them, in a room row or a `room.members_changed` event.
    public static func members(_ json: JSONValue?) -> [Member] {
        guard case .array(let rows)? = json else { return [] }
        return rows.compactMap { row in
            guard let memberID = row["member_id"]?.stringValue else { return nil }
            let profile = row["profile"]?.stringValue ?? row["target"]?["profile"]?.stringValue ?? memberID
            return Member(memberID: memberID, profile: profile, handle: row["handle"]?.stringValue ?? profile,
                          displayName: row["display_name"]?.stringValue, target: row["target"])
        }
    }

    /// A fresh room id: the name as a slug, made unique.
    public static func newID(for name: String) -> String {
        let slug = name.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" }
        let trimmed = String(slug).split(separator: "-").joined(separator: "-").prefix(40)
        return "\(trimmed.isEmpty ? "room" : String(trimmed))-\(UUID().uuidString.prefix(6).lowercased())"
    }
}

/// One entry in a room's log.
public struct RoomEvent: Hashable, Sendable {
    public var seq: Int
    public var kind: String
    public var actorKind: String
    public var actorID: String?
    public var payload: JSONValue
    public var createdAt: Date?
    /// The event's id in the room (`event_id`): `turn.tools` names the message it belongs to by it.
    public var eventID: String?

    public init(seq: Int, kind: String, actorKind: String, actorID: String?, payload: JSONValue, createdAt: Date?, eventID: String? = nil) {
        self.seq = seq
        self.kind = kind
        self.actorKind = actorKind
        self.actorID = actorID
        self.payload = payload
        self.createdAt = createdAt
        self.eventID = eventID
    }

    public static func parse(_ json: JSONValue) -> RoomEvent? {
        guard let seq = json["seq"]?.truncatedIntValue, let kind = json["kind"]?.stringValue else { return nil }
        return RoomEvent(
            seq: seq,
            kind: kind,
            actorKind: json["actor"]?["kind"]?.stringValue ?? "gateway",
            actorID: json["actor"]?["id"]?.stringValue,
            payload: json["payload"] ?? .object([:]),
            createdAt: json["created_at"]?.doubleValue.map { Date(timeIntervalSince1970: $0) },
            eventID: json["event_id"]?.stringValue
        )
    }
}

/// The exact attempt of a member's turn a room's pending action names (`driver_status`
/// `pending_actions`: `{kind, member_id, task_id, execution_generation}`). `groups.retry`,
/// `groups.discard` and `groups.approve` fence on all of it: Hermes 1.0's session authority refuses
/// one without the member or with a generation under 1, so the app never makes one up
/// (`docs/bots-groups-skills.md` §2). A Hermes before the fields sends only the task.
public struct RoomAttempt: Hashable, Sendable {
    public var taskID: String
    public var memberID: String?
    public var executionGeneration: Int?

    public init(taskID: String, memberID: String? = nil, executionGeneration: Int? = nil) {
        self.taskID = taskID
        self.memberID = memberID
        self.executionGeneration = executionGeneration
    }

    public init?(action: JSONValue) {
        guard let taskID = action["task_id"]?.stringValue, !taskID.isEmpty else { return nil }
        let generation = action["execution_generation"]?.truncatedIntValue
        self.init(taskID: taskID, memberID: action["member_id"]?.stringValue,
                  executionGeneration: generation.flatMap { $0 >= 1 ? $0 : nil })
    }

    /// Why Hermes didn't retry, in words. Hermes 1.0 refuses `groups.retry` with the session
    /// authority's bare reason as the message (`tui_gateway/methods_groups.py`, error 5118); older
    /// Hermes already says it in a sentence, which shows as it came. A reason the app doesn't know
    /// reads as a refusal in plain words, never as the code (`docs/errors.md` §2.1).
    public static func retryRefusal(_ message: String) -> String {
        switch message.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "stale_generation", "no retryable room task matches task_id":
            String(localized: "it already finished or was retried on another device.")
        case "session_busy":
            String(localized: "it may still be running. Try again once it stops.")
        case "unknown_execution":
            String(localized: "Hermes can't tell yet whether it started.")
        case "invalid_params":
            String(localized: "this Hermes needs to know which attempt to retry, and the room didn't say.")
        case "permission_denied":
            String(localized: "that Bot is no longer in this group chat.")
        default:
            Problem.refusalWords(message)
        }
    }

    /// The fields that name this attempt in a `groups.*` call, only those Hermes sent.
    public func params(roomID: String) -> [String: JSONValue] {
        var params: [String: JSONValue] = ["room_id": .string(roomID), "task_id": .string(taskID)]
        if let memberID { params["member_id"] = .string(memberID) }
        if let executionGeneration { params["execution_generation"] = .number(Double(executionGeneration)) }
        return params
    }
}

/// One page of a room's log (`groups.log`, Hermes' `read_events`): the events after `since_seq`,
/// oldest first, at most `limit` of them and 2 MiB, with where the next page starts.
public struct RoomLogPage: Sendable {
    public var events: [RoomEvent]
    /// The last event's seq, or `since_seq` when the page is empty.
    public var cursor: Int
    public var hasMore: Bool

    public init(events: [RoomEvent], cursor: Int, hasMore: Bool) {
        self.events = events
        self.cursor = cursor
        self.hasMore = hasMore
    }

    public static func parse(_ json: JSONValue) -> RoomLogPage? {
        guard case .array(let rows)? = json["events"] else { return nil }
        let events = rows.compactMap(RoomEvent.parse)
        return RoomLogPage(events: events,
                           cursor: json["cursor"]?.truncatedIntValue ?? events.last?.seq ?? 0,
                           hasMore: json["has_more"]?.boolValue ?? false)
    }
}

/// A group chat's line in the chat list and the sidebar (`docs/inbox.md` §2): the room's newest
/// message, a member's or the person's, and when it was written. Only messages move it: presence,
/// rounds, settling and renames move the room's `updated_at`, not its line.
public struct RoomRowLine: Hashable, Sendable {
    public var seq: Int
    /// Who wrote it; nil for the person.
    public var memberID: String?
    public var text: String
    public var at: Date?

    public init(seq: Int, memberID: String?, text: String, at: Date?) {
        self.seq = seq
        self.memberID = memberID
        self.text = text
        self.at = at
    }

    /// The newest message among `events`, whatever order they come in.
    public static func newest(in events: [RoomEvent]) -> RoomRowLine? {
        guard let event = events.filter({ $0.kind == "message.member" || $0.kind == "message.user" }).max(by: { $0.seq < $1.seq }) else { return nil }
        let text = LastLine.flatten(event.payload["text"]?.stringValue ?? "")
        let member = event.kind == "message.member" ? (event.payload["member_id"]?.stringValue ?? event.actorID) : nil
        return RoomRowLine(seq: event.seq, memberID: member, text: text, at: event.createdAt)
    }

    /// The later of two lines: an open chat's poll and the list's refresh can land in either order.
    public static func newer(_ a: RoomRowLine?, _ b: RoomRowLine?) -> RoomRowLine? {
        guard let a else { return b }
        guard let b else { return a }
        return b.seq >= a.seq ? b : a
    }

    /// "Writer: Release notes are in." for a member, the person's own words as they are.
    public func preview(memberName: (String) -> String) -> String {
        guard let memberID else { return text }
        return "\(memberName(memberID)): \(text)"
    }
}

extension RoomTranscript {
    /// Hermes' largest `groups.log` page (`MAX_LOG_LIMIT`).
    public static let logPageLimit = 500
    /// How far before the read point a count starts, so a reply quoting what the person wrote
    /// there still counts as a mention.
    public static let quoteLookback = 200
    /// Pages a count reads at most: a room left unread for this long shows what they hold.
    static let maxCountPages = 40

    /// A room's members' messages after `seen`, read page by page up to `latest`
    /// (`docs/inbox.md` §1). `read` asks for the page after a seq; Hermes refuses a seq ahead of
    /// its log, so the count never starts past `latest`. It runs on the caller's actor, so `read`
    /// can ask the caller's own client.
    /// Reads unread count, first mention, and the newest message line from a single `groups.log`
    /// walk so callers don't fetch the same room's log twice per refresh.
    public struct UnreadWithLine: Sendable {
        public var count: Int
        public var mention: (memberID: String, seq: Int)?
        public var lastLine: RoomRowLine?
        public var scannedFrom: Int
        public var readTo: Int

        public init(count: Int, mention: (memberID: String, seq: Int)?, lastLine: RoomRowLine?, scannedFrom: Int, readTo: Int) {
            self.count = count
            self.mention = mention
            self.lastLine = lastLine
            self.scannedFrom = scannedFrom
            self.readTo = readTo
        }
    }

    nonisolated(nonsending)
    public static func countUnread(after seen: Int, latest: Int, names: [String] = [],
                                   read: nonisolated(nonsending) (_ sinceSeq: Int, _ limit: Int) async throws -> RoomLogPage) async throws -> (count: Int, mention: (memberID: String, seq: Int)?) {
        let result = try await countUnreadWithLine(after: seen, latest: latest, names: names, read: read)
        return (result.count, result.mention)
    }

    nonisolated(nonsending)
    public static func countUnreadWithLine(after seen: Int, latest: Int, names: [String] = [],
                                           read: nonisolated(nonsending) (_ sinceSeq: Int, _ limit: Int) async throws -> RoomLogPage) async throws -> UnreadWithLine {
        let start = min(max(0, seen - quoteLookback), latest)
        var since = start
        var events: [RoomEvent] = []
        var reached = start
        for _ in 0..<maxCountPages where since < latest {
            let page = try await read(since, logPageLimit)
            events += page.events
            reached = max(reached, page.cursor, page.events.last?.seq ?? 0)
            // A page that doesn't move on (a 2 MiB event, a log cut short) ends the count.
            guard page.cursor > since, page.hasMore else { break }
            since = page.cursor
        }
        let found = unread(events, after: seen, names: names)
        return UnreadWithLine(
            count: found.count,
            mention: found.mention,
            lastLine: RoomRowLine.newest(in: events),
            scannedFrom: start,
            readTo: min(latest, max(reached, since))
        )
    }

    /// How many events from the end a row's line is looked for first.
    public static let lineWindow = 50

    /// A room's newest message after `known`, for its row (`docs/inbox.md` §2). `groups.list`
    /// carries no last message and `groups.log` reads only forward, so this reads the log's tail
    /// first, then windows further back (each up to a page) until one holds a message or it reaches
    /// `known`. Nil when nothing after `known` is a message: the row keeps the line it has.
    nonisolated(nonsending)
    public static func lastLine(after known: Int, latest: Int,
                                read: nonisolated(nonsending) (_ sinceSeq: Int, _ limit: Int) async throws -> RoomLogPage) async throws -> RoomRowLine? {
        var end = latest
        var span = lineWindow
        var pages = 0
        while end > known, pages < maxCountPages {
            let start = max(known, end - span)
            var since = start
            var newest: RoomRowLine?
            while since < end, pages < maxCountPages {
                let page = try await read(since, min(logPageLimit, end - since))
                pages += 1
                newest = RoomRowLine.newer(newest, RoomRowLine.newest(in: page.events.filter { $0.seq <= end }))
                // A page that doesn't move on (a 2 MiB event, a log cut short) ends the window.
                guard page.cursor > since, page.hasMore else { break }
                since = page.cursor
            }
            if let newest { return newest }
            end = start
            span = min(span * 4, logPageLimit)
        }
        return nil
    }
}

/// What a room shows (`screens/*/group-chat.elyx`).
public enum RoomItem: Identifiable, Hashable, Sendable {
    case user(id: String, text: String, date: Date?)
    case member(id: String, memberID: String, text: String, date: Date?)
    case passed(id: String, memberID: String)
    case failed(id: String, memberID: String, error: String)
    /// "Round 2 of 3".
    case round(id: String, index: Int)
    /// "Room settled · 2 rounds", or paused at a limit.
    case settled(id: String, rounds: Int, bounded: Bool)
    case renamed(id: String, name: String)
    /// "Scout joined · Ops left" (`room.members_changed`), from this device, another gateway or
    /// Hermes Desktop. Names as the event gave them, so a Bot that left keeps its name.
    case membersChanged(id: String, joined: [String], left: [String])

    public var id: String {
        switch self {
        case .user(let id, _, _), .member(let id, _, _, _), .passed(let id, _), .failed(let id, _, _),
             .round(let id, _), .settled(let id, _, _), .renamed(let id, _), .membersChanged(let id, _, _): id
        }
    }
}

public enum RoomTranscript {
    /// The rounds a discussion can run (the driver's limit).
    public static let maxRounds = 3

    /// What's new in a room after `seq` (`docs/inbox.md` §1): its members' messages, and the
    /// first that mentions the person. Hermes keeps no read mark for rooms and the person has no
    /// handle in them, so a mention is `@all`, `@everyone`, `@you` or one of the names they go by
    /// (Settings → Notifications), or a reply quoting what the person wrote.
    public static func unread(_ events: [RoomEvent], after seq: Int, names: [String] = []) -> (count: Int, mention: (memberID: String, seq: Int)?) {
        let sorted = events.sorted { $0.seq < $1.seq }
        var yours: [String] = []
        var count = 0
        var mention: (memberID: String, seq: Int)?
        for event in sorted {
            let text = event.payload["text"]?.stringValue ?? ""
            switch event.kind {
            case "message.user":
                yours.append(text)
            case "message.member" where event.seq > seq:
                count += 1
                if mention == nil, mentionsYou(text, yourMessages: yours, names: names) {
                    mention = (event.payload["member_id"]?.stringValue ?? event.actorID ?? "", event.seq)
                }
            default:
                break
            }
        }
        return (count, mention)
    }

    public static func mentionsYou(_ text: String, yourMessages: [String], names: [String] = []) -> Bool {
        let lower = text.lowercased()
        let handles = names.map { "@" + $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "@ ")) }.filter { $0.count > 1 }
        for token in ["@all", "@everyone", "@you"] + handles {
            var rest = lower[...]
            while let range = rest.range(of: token) {
                let after = rest[range.upperBound...].first
                if after.map({ !($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }) ?? true { return true }
                rest = rest[range.upperBound...]
            }
        }
        // A reply with a quote: `> words you wrote`.
        guard lower.hasPrefix(">") else { return false }
        let quote = text.split(separator: "\n", omittingEmptySubsequences: false)
            .prefix { $0.hasPrefix(">") }
            .map { $0.dropFirst().trimmingCharacters(in: .whitespaces) }
            .joined(separator: " ")
        return quote.count >= 3 && yourMessages.contains { $0.contains(quote) }
    }

    public static func build(_ events: [RoomEvent]) -> [RoomItem] {
        var items: [RoomItem] = []
        var round = 0
        var roundsSeen = 1
        for event in events.sorted(by: { $0.seq < $1.seq }) {
            let id = "e\(event.seq)"
            let roundIndex = event.payload["round_index"]?.truncatedIntValue
            func enterRound() {
                guard let roundIndex, roundIndex > round else { return }
                round = roundIndex
                roundsSeen = max(roundsSeen, roundIndex + 1)
                items.append(.round(id: "\(id)-round", index: roundIndex))
            }
            switch event.kind {
            case "message.user":
                round = 0
                roundsSeen = 1
                items.append(.user(id: id, text: event.payload["text"]?.stringValue ?? "", date: event.createdAt))
            case "message.member":
                enterRound()
                items.append(.member(
                    id: id,
                    memberID: event.payload["member_id"]?.stringValue ?? event.actorID ?? "",
                    text: event.payload["text"]?.stringValue ?? "",
                    date: event.createdAt
                ))
            case "turn.settled" where event.payload["passed"]?.boolValue == true:
                enterRound()
                items.append(.passed(id: id, memberID: event.payload["member_id"]?.stringValue ?? ""))
            case "turn.failed":
                items.append(.failed(id: id, memberID: event.payload["member_id"]?.stringValue ?? "", error: event.payload["error"]?.stringValue ?? "The turn failed."))
            case "room.activity":
                let status = event.payload["status"]?.stringValue
                if status == "settled" || status == "bounded" {
                    items.append(.settled(id: id, rounds: roundsSeen, bounded: status == "bounded"))
                }
            case "room.renamed":
                items.append(.renamed(id: id, name: event.payload["name"]?.stringValue ?? ""))
            case "room.members_changed":
                let change = membersChange(event.payload)
                if !change.joined.isEmpty || !change.left.isEmpty {
                    items.append(.membersChanged(id: id, joined: change.joined, left: change.left))
                }
            default:
                break
            }
        }
        return items
    }

    /// Each member's state in the current discussion, for Activity.
    public enum MemberState: Hashable, Sendable { case waiting, replied, passed, failed }

    public static func memberStates(_ events: [RoomEvent]) -> [String: MemberState] {
        var states: [String: MemberState] = [:]
        for event in events.sorted(by: { $0.seq < $1.seq }) {
            let member = event.payload["member_id"]?.stringValue
            switch event.kind {
            case "message.user": states = [:]
            case "turn.settled": if let member { states[member] = event.payload["passed"]?.boolValue == true ? .passed : .replied }
            case "turn.failed": if let member { states[member] = .failed }
            default: break
            }
        }
        return states
    }

    /// The members thinking before their first words in the current discussion, in the order they
    /// started (`Inbox.botThinkingLine`, `docs/inbox.md` §4): a turn started, and neither their
    /// message nor the turn's end has come since.
    public static func thinkingMembers(_ events: [RoomEvent]) -> [String] {
        var thinking: [String] = []
        for event in events.sorted(by: { $0.seq < $1.seq }) {
            let member = event.payload["member_id"]?.stringValue ?? (event.actorKind == "member" ? event.actorID : nil)
            switch event.kind {
            case "message.user": thinking = []
            case "turn.started": if let member, !thinking.contains(member) { thinking.append(member) }
            case "message.member", "turn.settled", "turn.failed", "turn.cancelled", "turn.deferred", "turn.reassigned":
                thinking.removeAll { $0 == member }
            case "room.activity":
                if let status = event.payload["status"]?.stringValue, ["settled", "bounded", "stopped"].contains(status) { thinking = [] }
            default: break
            }
        }
        return thinking
    }

    /// The member whose turn is running (`turn.started`, not yet settled, failed or cancelled), in
    /// the current discussion.
    public static func activeMember(_ events: [RoomEvent]) -> String? {
        var active: String?
        for event in events.sorted(by: { $0.seq < $1.seq }) {
            let member = event.payload["member_id"]?.stringValue
            switch event.kind {
            case "message.user": active = nil
            case "turn.started": active = member
            case "turn.settled", "turn.failed", "turn.cancelled", "turn.deferred", "turn.reassigned":
                if member == active { active = nil }
            case "room.activity":
                if let status = event.payload["status"]?.stringValue, ["settled", "bounded", "stopped"].contains(status) { active = nil }
            default: break
            }
        }
        return active
    }

    /// The latest hand-off: a member's message that mentions another member (`@handle`), as
    /// (from, to, seq).
    public static func lastHandOff(_ events: [RoomEvent], handles: [String: String]) -> (from: String, to: String, seq: Int)? {
        for event in events.sorted(by: { $0.seq > $1.seq }) where event.kind == "message.member" {
            let from = event.payload["member_id"]?.stringValue ?? event.actorID ?? ""
            let text = event.payload["text"]?.stringValue ?? ""
            let mentioned = handles.compactMap { member, handle -> (String, String.Index)? in
                guard member != from, let range = text.range(of: "@\(handle)", options: .caseInsensitive) else { return nil }
                return (member, range.lowerBound)
            }.min { $0.1 < $1.1 }
            if let mentioned { return (from, mentioned.0, event.seq) }
            return nil
        }
        return nil
    }

    /// The round the current discussion is in, counting from 1.
    public static func currentRound(_ events: [RoomEvent]) -> Int {
        var round = 0
        for event in events.sorted(by: { $0.seq < $1.seq }) {
            if event.kind == "message.user" { round = 0 }
            if let index = event.payload["round_index"]?.truncatedIntValue { round = max(round, index) }
        }
        return round + 1
    }

    /// The discussion ended (settled or at a limit) after the person's last message.
    public static func isSettled(_ events: [RoomEvent]) -> Bool {
        guard let lastUser = events.last(where: { $0.kind == "message.user" })?.seq else { return true }
        return events.contains { $0.seq > lastUser && $0.kind == "room.activity" }
    }
}

// MARK: - Hermes 1.0: members changed, reply tools, teammates and Discard (docs/bots-groups-skills.md §2)

extension RoomTranscript {
    /// Who joined and who left in a `room.members_changed` event (`{previous_members, members}`),
    /// matched by member id, in the event's order, each by the name the event gave it.
    public static func membersChange(_ payload: JSONValue) -> (joined: [String], left: [String]) {
        let before = GroupRoom.members(payload["previous_members"])
        let after = GroupRoom.members(payload["members"])
        let beforeIDs = Set(before.map(\.memberID))
        let afterIDs = Set(after.map(\.memberID))
        return (after.filter { !beforeIDs.contains($0.memberID) }.map(\.name),
                before.filter { !afterIDs.contains($0.memberID) }.map(\.name))
    }

    /// Every member the room's member changes name, newest first, so a Bot that has left keeps its
    /// name and face on what it already said.
    public static func formerMembers(_ events: [RoomEvent]) -> [String: GroupRoom.Member] {
        var members: [String: GroupRoom.Member] = [:]
        for event in events.sorted(by: { $0.seq > $1.seq }) where event.kind == "room.members_changed" {
            for member in GroupRoom.members(event.payload["members"]) + GroupRoom.members(event.payload["previous_members"])
            where members[member.memberID] == nil {
                members[member.memberID] = member
            }
        }
        return members
    }

    /// "Scout joined · Ops left", "Scout and Ops joined".
    public static func membersChangedText(joined: [String], left: [String]) -> String {
        var parts: [String] = []
        if !joined.isEmpty { parts.append(String(localized: "\(ListFormatter.localizedString(byJoining: joined)) joined")) }
        if !left.isEmpty { parts.append(String(localized: "\(ListFormatter.localizedString(byJoining: left)) left")) }
        return parts.joined(separator: " · ")
    }

    /// Each member reply's tools (`turn.tools`), by the reply's item id ("e<seq>"). Hermes names the
    /// reply by its `event_id` and may write the record before or after it; a record without one
    /// belongs to that member's latest reply before it.
    public static func tools(_ events: [RoomEvent]) -> [String: RoomTools] {
        let sorted = events.sorted { $0.seq < $1.seq }
        var replies: [String: String] = [:]
        for event in sorted where event.kind == "message.member" {
            if let eventID = event.eventID { replies[eventID] = "e\(event.seq)" }
        }
        var latest: [String: String] = [:]
        var tools: [String: RoomTools] = [:]
        for event in sorted {
            let member = event.payload["member_id"]?.stringValue ?? event.actorID ?? ""
            switch event.kind {
            case "message.member":
                latest[member] = "e\(event.seq)"
            case "turn.tools":
                let reply = event.payload["message_event_id"]?.stringValue.map { replies[$0] } ?? latest[member]
                if let reply, let record = RoomTools.parse(event.payload) { tools[reply] = record }
            default:
                break
            }
        }
        return tools
    }
}

/// What one member reply used (`turn.tools`): each call's name, whether it failed and how long it
/// took, in Hermes's order, 32 at most, and how many more Hermes left out. Hermes keeps nothing of a
/// call's arguments or results, so this is all there is to show (`memberToolsSummary`).
public struct RoomTools: Hashable, Sendable {
    public struct Call: Identifiable, Hashable, Sendable {
        public var index: Int
        public var name: String
        public var failed: Bool
        public var seconds: Double?

        public var id: Int { index }

        public init(index: Int, name: String, failed: Bool, seconds: Double?) {
            self.index = index
            self.name = name
            self.failed = failed
            self.seconds = seconds
        }

        /// "Searched the web"; a tool the app doesn't know shows its own name.
        public var title: String {
            let described = ToolDescriptor.describe(name)
            return described.doneTitle == "Used \(ToolDescriptor.prettify(name))" ? name : described.doneTitle
        }

        public var symbol: String { ToolDescriptor.describe(name).symbol }

        /// "1.2s", "Failed · 2.3s", "Failed"; nil for a call that went fine with no time.
        public var detail: String? {
            let time = seconds.map(Self.timeText)
            guard failed else { return time }
            return time.map { String(localized: "Failed · \($0)") } ?? String(localized: "Failed")
        }

        /// "Searched the web, failed, 2.3 seconds", for VoiceOver.
        public var spokenText: String {
            var parts = [title]
            if failed { parts.append(String(localized: "failed")) }
            if let seconds { parts.append(BackgroundProcess.spokenDuration(seconds)) }
            return parts.joined(separator: ", ")
        }

        /// "1.2s" under a minute, "3 min" past it.
        public static func timeText(_ seconds: Double) -> String {
            guard seconds < 60 else { return BackgroundProcess.durationText(seconds) }
            return seconds.formatted(.number.precision(.fractionLength(1))) + "s"
        }
    }

    public var calls: [Call]
    /// Calls Hermes didn't list.
    public var omitted: Int

    public init(calls: [Call], omitted: Int = 0) {
        self.calls = calls
        self.omitted = omitted
    }

    public static func parse(_ payload: JSONValue) -> RoomTools? {
        let rows = payload["tools"]?.arrayValue ?? []
        let calls = rows.compactMap { row -> (String, Bool, Double?)? in
            guard let name = row["name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
            let seconds = row["duration_s"]?.doubleValue.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
            return (name, row["status"]?.stringValue == "error", seconds)
        }.enumerated().map { Call(index: $0.offset, name: $0.element.0, failed: $0.element.1, seconds: $0.element.2) }
        let omitted = max(0, payload["omitted"]?.truncatedIntValue ?? 0)
        // Hermes lists the first 32 calls, so a record with none listed is empty.
        guard !calls.isEmpty else { return nil }
        return RoomTools(calls: calls, omitted: omitted)
    }

    /// The listed calls; the ones Hermes left out read on their own line (`omittedText`).
    public var count: Int { calls.count }
    /// Failures among the listed calls: Hermes says nothing of the others.
    public var failures: Int { calls.filter(\.failed).count }

    /// "Used 3 tools · 1 failed", "Used 1 tool".
    public var summary: String {
        let used = count == 1 ? String(localized: "Used 1 tool") : String(localized: "Used \(count) tools")
        return failures > 0 ? String(localized: "\(used) · \(failures) failed") : used
    }

    /// "Ada used 3 tools, 1 failed".
    public func spokenSummary(name: String) -> String {
        let used = count == 1 ? String(localized: "\(name) used 1 tool") : String(localized: "\(name) used \(count) tools")
        return failures > 0 ? String(localized: "\(used), \(failures) failed") : used
    }

    /// "4 more not listed"; nil when Hermes listed them all.
    public var omittedText: String? {
        omitted > 0 ? String(localized: "\(omitted) more not listed") : nil
    }

    /// "4 more tools not listed", for VoiceOver.
    public var spokenOmitted: String? {
        guard omitted > 0 else { return nil }
        return omitted == 1 ? String(localized: "1 more tool not listed") : String(localized: "\(omitted) more tools not listed")
    }
}

/// A message a Bot sent a teammate and is waiting on (`bot_delivery.list`, Hermes 1.0): a group
/// chat member that asked others shows "Ada is waiting on Ops" instead of thinking, and Activity
/// lists each one (`deliveryRow`).
public struct BotDelivery: Identifiable, Hashable, Sendable {
    public enum State: String, Hashable, Sendable {
        case queued, claimed, working
        case waitingOnYou = "waiting_on_you"
        case failed
    }

    /// How a row reads (`deliveryRow`): a teammate that picked it up counts as working.
    public enum Look: Hashable, Sendable { case queued, working, needsYou, failed, mayHaveActed }

    public var id: String
    /// The teammate's profile.
    public var target: String
    public var targetHandle: String
    public var state: State
    /// When its state last changed.
    public var since: Date?
    public var preview: String
    public var waitingOn: String?
    public var reason: String?
    public var error: String?

    public init(id: String, target: String, targetHandle: String, state: State, since: Date?, preview: String,
                waitingOn: String? = nil, reason: String? = nil, error: String? = nil) {
        self.id = id
        self.target = target
        self.targetHandle = targetHandle
        self.state = state
        self.since = since
        self.preview = preview
        self.waitingOn = waitingOn
        self.reason = reason
        self.error = error
    }

    /// Hermes's rows, newest first; a row in a state this app doesn't know is left out.
    public static func list(_ json: JSONValue) -> [BotDelivery] {
        (json["deliveries"]?.arrayValue ?? []).compactMap { row in
            guard let id = row["delivery_id"]?.stringValue, let target = row["target"]?.stringValue,
                  let state = row["state"]?.stringValue.flatMap(State.init(rawValue:)) else { return nil }
            return BotDelivery(
                id: id, target: target, targetHandle: row["target_handle"]?.stringValue ?? target, state: state,
                since: row["since"]?.doubleValue.map { Date(timeIntervalSince1970: $0) },
                preview: LastLine.flatten(row["preview"]?.stringValue ?? ""),
                waitingOn: row["waiting_on"]?.stringValue, reason: row["reason"]?.stringValue,
                error: row["error"]?.stringValue)
        }
    }

    /// Still waited on: a failed one is over.
    public var isOpen: Bool { state != .failed }

    public var look: Look {
        switch state {
        case .queued: .queued
        case .claimed, .working: .working
        case .waitingOnYou: .needsYou
        case .failed: reason == "unknown_outcome" ? .mayHaveActed : .failed
        }
    }

    /// "Queued", "Working · 2 min", "Needs you", "Failed", "May have acted".
    public func status(now: Date) -> String {
        switch look {
        case .queued: String(localized: "Queued")
        case .working: since.map { String(localized: "Working · \(BackgroundProcess.durationText(now.timeIntervalSince($0)))") } ?? String(localized: "Working")
        case .needsYou: String(localized: "Needs you")
        case .failed: String(localized: "Failed")
        case .mayHaveActed: String(localized: "May have acted")
        }
    }

    /// The line under a row that ended: Hermes's reason for a failure, and for one that may have
    /// acted, that Hermes won't send it again.
    public func note(targetName: String) -> String? {
        switch look {
        case .failed: error.flatMap { $0.isEmpty ? nil : $0 }
        case .mayHaveActed: String(localized: "\(targetName) may have acted on it. Hermes won't send it again.")
        default: nil
        }
    }

    /// "Ops, asked: Check the release notes, working for 2 minutes".
    public func spokenText(targetName: String, now: Date) -> String {
        let state: String = switch look {
        case .queued: String(localized: "queued")
        case .working: since.map { String(localized: "working for \(BackgroundProcess.spokenDuration(now.timeIntervalSince($0)))") } ?? String(localized: "working")
        case .needsYou: String(localized: "needs you")
        case .failed: String(localized: "failed")
        case .mayHaveActed: String(localized: "may have acted")
        }
        return String(localized: "\(targetName), asked: \(preview), \(state)")
    }

    /// A member's caption in Activity: "Asked 3 teammates", one per message it is waiting on.
    public static func askedText(_ count: Int) -> String {
        count == 1 ? String(localized: "Asked 1 teammate") : String(localized: "Asked \(count) teammates")
    }

    /// A member's tag in Activity while its messages are listed: "Waiting on 3".
    public static func waitingTag(_ count: Int) -> String {
        String(localized: "Waiting on \(count)")
    }

    /// "Ada is waiting on Ops and Research Buddy": the teammates its open messages went to, each
    /// once, two by name and then a count. Nil when it waits on no one.
    public static func waitingLine(name: String, on deliveries: [BotDelivery], targetName: (BotDelivery) -> String) -> String? {
        var names: [String] = []
        var seen = Set<String>()
        for delivery in deliveries where delivery.isOpen && seen.insert(delivery.target).inserted {
            names.append(targetName(delivery))
        }
        guard !names.isEmpty else { return nil }
        var listed = Array(names.prefix(2))
        let rest = names.count - listed.count
        if rest > 0 { listed.append(rest == 1 ? String(localized: "1 other") : String(localized: "\(rest) others")) }
        return String(localized: "\(name) is waiting on \(ListFormatter.localizedString(byJoining: listed))")
    }
}

/// The tray over the composer when a member's turn didn't finish (`failedTurnTray`), built from
/// the attempts Hermes offers in `pending_actions` (`gateway/session_hosted_controls.py`
/// `_attempt_actions`): Retry for a deferred turn or a round whose members never got ready
/// (`prepare:` tasks), Discard for a turn whose outcome is unknown, and both for a deferred turn
/// of a Bot on another gateway. A `discard` action is the offer itself: Hermes's local
/// `groups.capabilities` never lists `groups.discard` (`docs/bots-groups-skills.md` §2).
public struct RoomTurnTray: Hashable, Sendable {
    public var retry: RoomAttempt?
    public var discard: RoomAttempt?
    public var title: String
    public var detail: String?

    /// The task id Hermes gives a round's preparation (`hosted_room_service.RETRY_TASK_PREFIX`).
    public static let preparePrefix = "prepare:"

    public init?(retry: RoomAttempt?, discard: RoomAttempt?, memberName: (String) -> String?, canDiscard: Bool) {
        // Hermes offers Discard only for a turn whose outcome it can't tell: that turn stopped
        // partway, even once Discard is hidden after a refusal. Retry alone is a turn that
        // didn't finish.
        let offered = discard
        let discard = canDiscard ? discard : nil
        guard retry != nil || discard != nil else { return nil }
        self.retry = retry
        self.discard = discard
        let attempt = offered ?? retry
        guard let attempt, !attempt.taskID.hasPrefix(Self.preparePrefix), let name = attempt.memberID.flatMap(memberName) else {
            title = String(localized: "A Bot's turn didn't finish.")
            detail = nil
            return
        }
        guard offered != nil else {
            title = String(localized: "\(name)'s turn didn't finish")
            detail = nil
            return
        }
        title = String(localized: "\(name)'s turn stopped partway")
        switch (retry != nil, discard != nil) {
        case (true, true): detail = String(localized: "It may have acted already. Retry runs it again. Discard drops it.")
        case (true, false): detail = String(localized: "It may have acted already. Retry runs it again.")
        default: detail = String(localized: "It may have acted already. Discard drops it.")
        }
    }

    /// What Discard asks first (`groupDiscardConfirm`).
    public static func confirmTitle(memberName: String) -> String {
        String(localized: "Discard \(memberName)'s turn?")
    }

    public static let confirmMessage = String(localized: "Hermes won't run it again. Anything it already did stays done.")
    /// A refused Discard (`groupDiscardRefused`): Hermes's own words follow.
    public static let refusedTitle = String(localized: "Hermes didn't discard that turn")

    /// Why Hermes didn't discard, in words. A gateway that doesn't own the room says so in a
    /// sentence (4127); the owner's session authority answers with its bare reason, as for Retry.
    public static func refusal(_ error: GatewayRPCError) -> String {
        error.code == 4127 ? Problem.refusalWords(error.message) : RoomAttempt.retryRefusal(error.message)
    }
}

/// Manage Members (`manageMembers*`, Hermes 1.0 `groups.members.update`): the room's members and
/// the gateway's other Bots, which are picked, and what Save sends. Hermes edits only a quiet
/// room it owns, seats only Bots it lists in `seatable_profiles`, and keeps a Bot on another
/// computer where it is, so those seats can't be cleared here (`docs/bots-groups-skills.md` §2).
public struct MembersEdit: Hashable, Sendable {
    /// How many Bots a group chat has.
    public static let sizes = 2...6

    public struct Row: Identifiable, Hashable, Sendable {
        public var member: GroupRoom.Member
        public var role: String?
        /// In the room when the sheet opened.
        public var isCurrent: Bool
        /// A new Bot this gateway can't seat yet.
        public var isUnavailable: Bool

        public var id: String { member.memberID }
        /// On another computer: it keeps its seat.
        public var isKept: Bool { isCurrent && member.isPeer }
    }

    public private(set) var rows: [Row]
    /// The picked rows' ids, in the order Save sends them: members first, as they sat, then
    /// added Bots in the order they were picked.
    public private(set) var picked: [String]
    private let original: [String]

    /// `bots` are the gateway's Bots; `seatable` the profiles Hermes can seat now.
    public init(room: GroupRoom, bots: [BotProfile], seatable: Set<String>) {
        let roles = Dictionary(bots.map { ($0.name, $0.role) }, uniquingKeysWith: { first, _ in first })
        let seated = Set(room.members.filter { !$0.isPeer }.map(\.profile))
        let current = room.members.map { Row(member: $0, role: $0.isPeer ? nil : roles[$0.profile] ?? nil, isCurrent: true, isUnavailable: false) }
        let memberIDs = Set(room.members.map(\.memberID))
        let others = bots.filter { !seated.contains($0.name) && !memberIDs.contains($0.name) }.map { bot in
            Row(member: GroupRoom.Member(memberID: bot.name, profile: bot.name, handle: bot.mentionTag, displayName: bot.title),
                role: bot.role, isCurrent: false, isUnavailable: !seatable.contains(bot.name))
        }
        rows = current + others
        original = room.members.map(\.memberID)
        picked = original
    }

    /// The room changed while the person edited (`room_membership_conflict`): reads its members
    /// again and keeps what the person added and cleared, so Save sends the same intent.
    public func rebased(on room: GroupRoom, bots: [BotProfile], seatable: Set<String>) -> MembersEdit {
        var next = MembersEdit(room: room, bots: bots, seatable: seatable)
        let added = picked.filter { !original.contains($0) }
        let removed = Set(original.filter { !picked.contains($0) })
        // Clears first, so a swap still fits when the room filled up meanwhile.
        for id in removed {
            if let row = next.rows.first(where: { $0.id == id }), next.isOn(row) { next.toggle(row) }
        }
        for id in added where !next.picked.contains(id) {
            if let row = next.rows.first(where: { $0.id == id }), next.canToggle(row) { next.toggle(row) }
        }
        return next
    }

    public func isOn(_ row: Row) -> Bool { picked.contains(row.id) }

    public var count: Int { picked.count }
    public var isChanged: Bool { picked != original }
    public var isFull: Bool { count >= Self.sizes.upperBound }
    public var isAtMinimum: Bool { count <= Self.sizes.lowerBound }

    /// A row the person can tap: a kept seat, an unavailable Bot and a new Bot past six can't
    /// change; clearing at two is caught by the footer, not by dimming every row.
    public func canToggle(_ row: Row) -> Bool {
        if row.isKept || row.isUnavailable { return false }
        return isOn(row) || !isFull
    }

    public mutating func toggle(_ row: Row) {
        guard canToggle(row) else { return }
        if isOn(row) {
            guard !isAtMinimum else { return }
            picked.removeAll { $0 == row.id }
        } else {
            picked.append(row.id)
            // Members keep their seats' order; added Bots follow.
            let order = Dictionary(uniqueKeysWithValues: original.enumerated().map { ($0.element, $0.offset) })
            picked.sort { (order[$0] ?? Int.max) < (order[$1] ?? Int.max) }
        }
    }

    /// The line under a row's name: "@ops · On another computer, keeps its seat".
    public func caption(_ row: Row) -> String {
        let handle = "@\(row.member.handle)"
        if row.isKept { return String(localized: "\(handle) · On another computer, keeps its seat") }
        if row.isUnavailable { return String(localized: "\(handle) · Can't join group chats yet") }
        if !isOn(row), isFull { return String(localized: "\(handle) · Clear a Bot to add this one") }
        if let role = row.role, !role.isEmpty { return "\(handle) · \(role)" }
        return handle
    }

    /// "3 of 6 · Added Bots read the recent history on their first turn. Removed Bots take no more
    /// turns." The count, then what an edit does, or why a row won't change.
    public var footer: String {
        let total = Self.sizes.upperBound
        if isAtMinimum { return String(localized: "\(count) of \(total) · A group chat needs at least 2 Bots. Pick another before you clear one.") }
        if isFull { return String(localized: "\(count) of \(total) · A group chat has 2 to 6 Bots.") }
        if isChanged { return String(localized: "\(count) of \(total) · Added Bots read the recent history on their first turn. Removed Bots take no more turns.") }
        return String(localized: "\(count) of \(total) · Add or remove several at once.")
    }

    /// Save is on once something changed, while the room is quiet and nothing is saving.
    public func canSave(busy: Bool, saving: Bool) -> Bool {
        isChanged && !busy && !saving && Self.sizes.contains(count)
    }

    /// `groups.members.update`'s params: the whole roster, kept members as Hermes gave them.
    public func params(room: GroupRoom, eventID: String) -> [String: JSONValue] {
        let byID = Dictionary(rows.map { ($0.id, $0.member) }, uniquingKeysWith: { first, _ in first })
        return [
            "room_id": .string(room.id),
            "event_id": .string(eventID),
            "expected_revision": .number(Double(room.revision)),
            "members": .array(picked.compactMap { byID[$0]?.json }),
        ]
    }
}

/// Why Hermes didn't change a room's members, in words (`docs/bots-groups-skills.md` §2). Only
/// two refusals show as Hermes said them: the room belonging to another gateway, and a new Bot
/// this gateway can't seat. The rest are Hermes's internal reasons, said plainly.
public struct MembersRefusal: Hashable, Sendable {
    public var message: String
    /// The words are Hermes's own, so VoiceOver says "Hermes said: …".
    public var isHermesWords: Bool
    /// The room changed under the edit: the sheet reads the members again and Save stays on.
    public var reloadsMembers: Bool
    /// A Bot couldn't be seated: the sheet reads `seatable_profiles` again.
    public var rereadsSeatable: Bool

    public static let title = String(localized: "Hermes didn't change the members")
    /// Any other failure, a dropped connection included (the design's "Anything else" row).
    public static let other = MembersRefusal(message: String(localized: "Hermes couldn't change the members. Try again, and if it keeps happening, update Hermes on this gateway."))

    public init(message: String, isHermesWords: Bool = false, reloadsMembers: Bool = false, rereadsSeatable: Bool = false) {
        self.message = message
        self.isHermesWords = isHermesWords
        self.reloadsMembers = reloadsMembers
        self.rereadsSeatable = rereadsSeatable
    }

    /// The message Hermes sends for a new Bot it won't seat (`hosted_room_service.replace_members`).
    static let ineligible = "A new Bot must be eligible on this gateway."

    public init(_ error: GatewayRPCError) {
        let text = error.message.trimmingCharacters(in: .whitespacesAndNewlines)
        switch (error.code, error.data?["reason"]?.stringValue) {
        case (4129, "authority_conflict"):
            self.init(message: text, isHermesWords: true)
        case (4129, "room_membership_conflict"):
            self.init(message: String(localized: "Someone changed the members while you were editing. Check them and save again."), reloadsMembers: true)
        case (4129, "room_membership_busy"):
            self.init(message: String(localized: "Bots are replying. You can change members when the group chat is quiet."))
        case (4129, "room_membership_peer"):
            self.init(message: String(localized: "Bots on other gateways can change only when you start a new group chat."))
        case (4129, "room_membership_lead"):
            self.init(message: String(localized: "Choose another lead in Group Settings before you remove this Bot."))
        case (4129, "room_membership_identity"):
            self.init(message: String(localized: "Hermes can't give a former member's name to another Bot. Pick a different Bot."))
        case (5127, _) where text == Self.ineligible:
            self.init(message: text, isHermesWords: true, rereadsSeatable: true)
        case (5127, _) where text == "invalid_params":
            // A new Bot's profile failed a seating check; Hermes sends only the bare code.
            self.init(message: String(localized: "One of the new Bots can't join group chats yet."), rereadsSeatable: true)
        case (5127, _) where text.hasPrefix("members must contain between"):
            self.init(message: String(localized: "A group chat has 2 to 6 Bots."))
        default:
            self = Self.other
        }
    }
}
