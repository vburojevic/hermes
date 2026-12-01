import Foundation

/// A Bot's cards across every board, for its Bot Chat (`docs/bots-groups-skills.md` §1.4): the
/// cards assigned to the Bot's profile, grouped by what they need, needs you first, with what
/// each card's row may offer. Built from what the Board already reads (`GET /boards`, then
/// `GET /board` and `GET /workflow`); the app draws it.
public struct BotTaskStrip: Hashable, Sendable {
    /// The groups, in the order the line and the list show them.
    public enum Group: Int, CaseIterable, Comparable, Hashable, Sendable {
        /// Waiting for an answer, or stopped after its tries.
        case needsYou
        /// Running, quiet ones included.
        case running
        case review
        case ready
        /// Every other open card: to do, triage, scheduled, blocked for a while, after others.
        case waiting
        /// Done in the last 24 hours.
        case done

        public static func < (lhs: Group, rhs: Group) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    /// One board's part: its cards and the moves its workflow allows.
    public struct Source: Sendable {
        public var board: BoardInfo
        public var snapshot: BoardSnapshot
        public var workflow: BoardWorkflow
        /// What a card's detail adds (waiting and split cards), by card id.
        public var extras: [String: BoardCardExtras]

        public init(board: BoardInfo, snapshot: BoardSnapshot, workflow: BoardWorkflow, extras: [String: BoardCardExtras] = [:]) {
            self.board = board
            self.snapshot = snapshot
            self.workflow = workflow
            self.extras = extras
        }
    }

    /// A card with its board and what its row may offer.
    public struct Card: Identifiable, Hashable, Sendable {
        public var card: BoardCard
        public var board: String
        public var boardName: String
        /// The project the board belongs to, for Inspect; nil for a board no project owns.
        public var projectID: String?
        public var state: BoardCardState
        public var group: Group
        /// The workflow lets a person move it to Done from where it is.
        public var canMarkDone: Bool

        /// Boards keep their own cards, so the id carries the board.
        public var id: String { board + "/" + card.id }
    }

    public struct Section: Identifiable, Hashable, Sendable {
        public var group: Group
        public var cards: [Card]
        public var id: Group { group }
        public var count: Int { cards.count }
    }

    /// Done cards show for a day, then leave.
    public static let doneWindow: TimeInterval = 24 * 3600
    /// The open list shows this many cards at first (and every card that needs you).
    public static let firstCards = 5

    public let profile: String
    /// The groups with cards, in order.
    public let sections: [Section]
    /// The cards come from more than one board, so each names its board.
    public let namesBoards: Bool

    /// The cards assigned to `profile` on each board, grouped. Within a group they keep the
    /// board's order (queue order, Done newest first), boards in the order given.
    public init(profile: String, sources: [Source], now: Date = .now) {
        self.profile = profile
        var grouped: [Group: [Card]] = [:]
        var boards: Set<String> = []
        for source in sources {
            for card in source.snapshot.cards where card.assignee == profile && card.column != BoardWorkflow.archived {
                let state = card.state(now: now, extras: source.extras[card.id])
                guard let group = Self.group(card, state: state, now: now) else { continue }
                let entry = Card(
                    card: card, board: source.board.slug, boardName: source.board.name ?? source.board.slug,
                    projectID: source.board.projectID ?? card.projectID, state: state, group: group,
                    canMarkDone: card.column != "done" && source.workflow.allows(from: card.column, to: "done")
                )
                grouped[group, default: []].append(entry)
                boards.insert(source.board.slug)
            }
        }
        sections = Group.allCases.compactMap { group in
            grouped[group].map { Section(group: group, cards: $0) }
        }
        namesBoards = boards.count > 1
    }

    /// Which group a card is in; nil for a card done more than a day ago (or at no known time).
    static func group(_ card: BoardCard, state: BoardCardState, now: Date) -> Group? {
        switch state {
        case .needsYou, .gaveUp: return .needsYou
        case .running, .stale: return .running
        case .review: return .review
        case .done(let at):
            guard let at, now.timeIntervalSince(at) <= doneWindow else { return nil }
            return .done
        case .idle where card.column == "ready": return .ready
        case .idle, .blocked, .waiting, .parent: return .waiting
        }
    }

    public var isEmpty: Bool { sections.isEmpty }
    public var count: Int { sections.reduce(0) { $0 + $1.count } }
    public var cards: [Card] { sections.flatMap(\.cards) }

    public func card(_ id: String) -> Card? {
        cards.first { $0.id == id }
    }

    /// The line of counts when it has room for `groups` groups: the groups shown, and how many
    /// cards the rest hold ("+N"; 0 = nothing folded). Needs you is always first, so it never folds.
    public func line(groups: Int) -> (shown: [Section], folded: Int) {
        let shown = Array(sections.prefix(max(1, groups)))
        let folded = sections.dropFirst(shown.count).reduce(0) { $0 + $1.count }
        return (shown, folded)
    }

    /// The cards the open list shows before Show All: the first five, and every card that needs
    /// you past them. One group shows all its cards.
    public var firstCount: Int {
        guard sections.count > 1 else { return count }
        let needYou = sections.first { $0.group == .needsYou }?.count ?? 0
        return min(count, max(Self.firstCards, needYou))
    }

    /// The list needs a Show All button.
    public var isCapped: Bool { firstCount < count }

    /// The sections trimmed to the first `limit` cards, in order.
    public func sections(limit: Int) -> [Section] {
        var left = limit
        var out: [Section] = []
        for section in sections where left > 0 {
            let cards = Array(section.cards.prefix(left))
            out.append(Section(group: section.group, cards: cards))
            left -= cards.count
        }
        return out
    }
}
