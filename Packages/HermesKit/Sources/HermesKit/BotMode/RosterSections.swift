import Foundation

/// One heading of the Bots roster (`docs/bots-groups-skills.md` §1.2a).
public enum RosterSection: Hashable, Sendable {
    /// The one flat list of a roster where no Bot has a section: group chats, then Bots.
    case yourBots
    case groupChats
    /// A section Desktop made, by the id the Bots carry and the name stamped beside it.
    case named(id: String, name: String)
    /// Bots without a section, below the named ones.
    case other

    /// What its fold is remembered by on this device.
    public var foldKey: String {
        switch self {
        case .yourBots: "yourBots"
        case .groupChats: "groups"
        case .named(let id, _): "section:\(id)"
        case .other: "other"
        }
    }

    /// Only the sections of a sectioned roster fold; "Your Bots" never does.
    public var folds: Bool { self != .yourBots }
}

/// A heading with the rows under it, in the roster's order.
public struct RosterGroup<Bot, Room> {
    public let section: RosterSection
    public let rooms: [Room]
    public let bots: [Bot]

    /// The number after the name: the rows under it, the matches while a search narrows them.
    public var count: Int { rooms.count + bots.count }
}

/// The roster's sections (`docs/bots-groups-skills.md` §1.2a). Membership lives on each Bot
/// (`sectionId` and `sectionName` in `ui_meta['hermes-bots']`); the order Desktop keeps is local
/// to it, so sections come in the order their first Bot appears in `profiles.list`, named by the
/// first of their Bots that carries a name. A section id without a name can't be shown, so its
/// Bots are among the other Bots.
public struct RosterSections: Hashable, Sendable {
    public struct Named: Hashable, Sendable {
        public let id: String
        public let name: String
    }

    /// The named sections, in order.
    public let named: [Named]
    private let names: [String: String]

    /// - Parameter listing: the shown Bots' meta in `profiles.list` order. Hidden Bots stay under
    ///   "Hidden · N" and decide nothing.
    public init(listing: [BotMeta] = []) {
        var named: [Named] = []
        var firstSeen: [String] = []
        var names: [String: String] = [:]
        for meta in listing {
            guard let id = meta.sectionID else { continue }
            if !firstSeen.contains(id) { firstSeen.append(id) }
            if names[id] == nil, let name = meta.sectionName { names[id] = name }
        }
        for id in firstSeen {
            if let name = names[id] { named.append(Named(id: id, name: name)) }
        }
        self.named = named
        self.names = names
    }

    /// No Bot has a section it can show: the roster stays one flat list.
    public var isFlat: Bool { named.isEmpty }

    /// The section a Bot's rows go under.
    public func section(for meta: BotMeta) -> RosterSection {
        guard !isFlat else { return .yourBots }
        guard let id = meta.sectionID, let name = names[id] else { return .other }
        return .named(id: id, name: name)
    }

    /// The headings and their rows. Rows keep the order they come in (pinned, then row time, then
    /// title), and a heading shows only when it has rows, so a search or filter that narrows the
    /// rows takes away the headings with no matches. Flat: one "Your Bots", group chats first.
    public func groups<Bot, Room>(rooms: [Room], bots: [Bot], meta: (Bot) -> BotMeta) -> [RosterGroup<Bot, Room>] {
        if isFlat {
            guard !rooms.isEmpty || !bots.isEmpty else { return [] }
            return [RosterGroup(section: .yourBots, rooms: rooms, bots: bots)]
        }
        var bySection: [RosterSection: [Bot]] = [:]
        for bot in bots { bySection[section(for: meta(bot)), default: []].append(bot) }
        var groups: [RosterGroup<Bot, Room>] = []
        if !rooms.isEmpty { groups.append(RosterGroup(section: .groupChats, rooms: rooms, bots: [])) }
        for named in named {
            let section = RosterSection.named(id: named.id, name: named.name)
            if let bots = bySection[section] { groups.append(RosterGroup(section: section, rooms: [], bots: bots)) }
        }
        if let others = bySection[.other] { groups.append(RosterGroup(section: .other, rooms: [], bots: others)) }
        return groups
    }
}

/// What a folded heading shows of the rows it hides (`docs/bots-groups-skills.md` §1.2a): the hand
/// when any row needs the person, muted or not, and the unread messages of the rows that aren't
/// muted (a row marked unread by hand counts as one). Needing the person adds nothing to the number.
public struct RosterRollup: Hashable, Sendable {
    public struct Row: Hashable, Sendable {
        public let needsYou: Bool
        public let badge: UnreadBadge
        public let muted: Bool

        public init(needsYou: Bool, badge: UnreadBadge, muted: Bool) {
            self.needsYou = needsYou
            self.badge = badge
            self.muted = muted
        }
    }

    public let needsYou: Bool
    public let unread: Int

    public init(_ rows: [Row]) {
        needsYou = rows.contains(where: \.needsYou)
        unread = rows.reduce(0) { total, row in
            guard !row.muted else { return total }
            return switch row.badge {
            case .none: total
            case .dot: total + 1
            case .count(let count): total + max(count, 0)
            }
        }
    }

    /// Nothing to show: the heading has neither mark.
    public var isEmpty: Bool { !needsYou && unread == 0 }
}

/// The sections folded on this device for one gateway, by `RosterSection.foldKey`.
public struct RosterFolds: Hashable, Sendable {
    public private(set) var folded: Set<String>

    public init(folded: Set<String> = []) {
        self.folded = folded
    }

    /// Whether a section's rows are hidden. Sections are open by default, "Your Bots" never folds,
    /// and while a search or filter narrows the list every section with matches is open (its fold
    /// is kept for when the list is whole again).
    public func isFolded(_ section: RosterSection, narrowed: Bool) -> Bool {
        section.folds && !narrowed && folded.contains(section.foldKey)
    }

    /// The same, for the sidebar as it is: a search or any filter but All narrows the list, so
    /// nothing it matches hides in a folded section.
    public func isFolded(_ section: RosterSection, query: String, filter: InboxFilter) -> Bool {
        isFolded(section, narrowed: !query.isEmpty || filter != .all)
    }

    public mutating func toggle(_ section: RosterSection) {
        setFolded(section, !folded.contains(section.foldKey))
    }

    public mutating func setFolded(_ section: RosterSection, _ fold: Bool) {
        guard section.folds else { return }
        if fold { folded.insert(section.foldKey) } else { folded.remove(section.foldKey) }
    }
}
