import Foundation
import Testing
@testable import HermesKit

@Suite("Bot task strip")
struct BotTaskStripTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    /// The gateway's `GET /workflow` today, as in `BoardTests`.
    private func workflow() throws -> BoardWorkflow {
        BoardWorkflow(json: try JSONDecoder().decode(JSONValue.self, from: Data("""
        {"columns": [
          {"key": "triage", "label": "Triage"}, {"key": "todo", "label": "Todo"},
          {"key": "scheduled", "label": "Scheduled", "drag_target": false}, {"key": "ready", "label": "Ready"},
          {"key": "running", "label": "Running", "drag_target": false}, {"key": "blocked", "label": "Blocked"},
          {"key": "review", "label": "Review", "drag_target": false}, {"key": "done", "label": "Done"}],
         "manual": {
          "triage": ["ready", "todo"], "todo": ["ready", "scheduled", "triage"],
          "scheduled": ["ready", "todo", "triage"],
          "ready": ["blocked", "done", "review", "scheduled", "todo", "triage"],
          "running": ["blocked", "done", "ready", "review", "scheduled", "todo", "triage"],
          "blocked": ["done", "ready", "scheduled", "todo", "triage"],
          "review": ["done", "ready", "todo", "triage"], "done": ["ready", "todo", "triage"],
          "archived": ["ready", "todo", "triage"]},
         "archived": "archived"}
        """.utf8)))
    }

    private func source(_ slug: String, project: String? = nil, _ cards: [BoardCard], workflow: BoardWorkflow? = nil,
                        extras: [String: BoardCardExtras] = [:]) throws -> BotTaskStrip.Source {
        let columns = ["triage", "todo", "scheduled", "ready", "running", "blocked", "review", "done", "archived"]
        let lanes = columns.map { key in BoardLane(key: key, cards: cards.filter { $0.column == key }) }
        return BotTaskStrip.Source(
            board: BoardInfo(slug: slug, name: slug.capitalized, projectID: project),
            snapshot: BoardSnapshot(lanes: lanes), workflow: try workflow ?? self.workflow(), extras: extras
        )
    }

    private func card(_ id: String, _ column: String, _ assignee: String? = "writer", minutesAgo: Double = 1) -> BoardCard {
        let at = now.addingTimeInterval(-minutesAgo * 60)
        return BoardCard(
            id: id, title: "Card " + id, column: column, assignee: assignee, startedAt: at,
            completedAt: column == "done" ? at : nil, lastHeartbeatAt: column == "running" ? at : nil
        )
    }

    @Test func keepsOnlyTheBotsCardsAcrossBoards() throws {
        let strip = BotTaskStrip(profile: "writer", sources: [
            try source("app", project: "p_app", [card("a1", "ready"), card("a2", "ready", "default"), card("a3", "todo", nil)]),
            try source("site", project: "p_site", [card("s1", "review"), card("s2", "running", "ops")]),
        ], now: now)

        // In Review comes before Ready, whichever board each is on.
        #expect(strip.cards.map(\.card.id) == ["s1", "a1"])
        #expect(strip.namesBoards)
        let app = try #require(strip.card("app/a1"))
        #expect(app.board == "app")
        #expect(app.boardName == "App")
        #expect(app.projectID == "p_app")
        #expect(strip.card("site/s1")?.projectID == "p_site")
    }

    @Test func oneBoardNamesNoBoard() throws {
        let strip = BotTaskStrip(profile: "writer", sources: [
            try source("app", [card("a1", "ready")]),
            try source("site", [card("s1", "ready", "ops")]),
        ], now: now)
        #expect(!strip.namesBoards)
    }

    @Test func eachStateLandsInItsGroupNeedsYouFirst() throws {
        var gaveUp = card("g", "blocked")
        gaveUp.consecutiveFailures = 3
        gaveUp.lastFailureError = "boom"
        var asks = card("n", "blocked")
        asks.blockKind = "needs_input"
        var transient = card("b", "blocked")
        transient.blockKind = "transient"
        var after = card("w", "todo")
        after.parentCount = 2
        let cards = [
            card("d", "done", minutesAgo: 120), card("t", "todo"), card("tr", "triage"), card("sc", "scheduled"),
            transient, after, card("r", "ready"), card("v", "review"), card("st", "running", minutesAgo: 9),
            card("ru", "running"), asks, gaveUp,
        ]
        let strip = BotTaskStrip(profile: "writer", sources: [try source("app", cards)], now: now)

        #expect(strip.sections.map(\.group) == [.needsYou, .running, .review, .ready, .waiting, .done])
        func ids(_ group: BotTaskStrip.Group) -> Set<String> {
            Set(strip.sections.first { $0.group == group }?.cards.map(\.card.id) ?? [])
        }
        #expect(ids(.needsYou) == ["n", "g"])
        #expect(ids(.running) == ["ru", "st"])
        #expect(ids(.review) == ["v"])
        #expect(ids(.ready) == ["r"])
        #expect(ids(.waiting) == ["t", "tr", "sc", "b", "w"])
        #expect(ids(.done) == ["d"])
        #expect(strip.sections.map(\.count) == [2, 2, 1, 1, 5, 1])
        #expect(strip.count == 12)
        if case .stale = strip.card("app/st")?.state {} else { Issue.record("a quiet run reads as stale") }
        if case .gaveUp(let tries) = strip.card("app/g")?.state { #expect(tries == 3) } else { Issue.record("gave up") }
    }

    @Test func doneCardsShowForADay() throws {
        var unknown = card("x", "done")
        unknown.completedAt = nil
        let strip = BotTaskStrip(profile: "writer", sources: [try source("app", [
            card("fresh", "done", minutesAgo: 60), card("old", "done", minutesAgo: 25 * 60), unknown,
        ])], now: now)
        #expect(strip.cards.map(\.card.id) == ["fresh"])
    }

    @Test func archivedCardsLeave() throws {
        let strip = BotTaskStrip(profile: "writer", sources: [try source("app", [card("z", "archived")])], now: now)
        #expect(strip.isEmpty)
    }

    @Test func markDoneOnlyWhereTheWorkflowAllowsIt() throws {
        let strip = BotTaskStrip(profile: "writer", sources: [try source("app", [
            card("t", "todo"), card("tr", "triage"), card("r", "ready"), card("v", "review"), card("ru", "running"),
            card("b", "blocked"), card("d", "done"),
        ])], now: now)
        let allowed = Set(strip.cards.filter(\.canMarkDone).map(\.card.id))
        #expect(allowed == ["r", "v", "ru", "b"])

        // A board whose workflow forbids it never offers it.
        let strict = BoardWorkflow(columns: try workflow().columns, manual: ["ready": ["todo"]])
        let none = BotTaskStrip(profile: "writer", sources: [try source("app", [card("r", "ready")], workflow: strict)], now: now)
        #expect(none.cards.allSatisfy { !$0.canMarkDone })
    }

    @Test func extrasDecideWaitingCards() throws {
        var after = card("w", "todo")
        after.parentCount = 2
        let open = BotTaskStrip(profile: "writer", sources: [
            try source("app", [after], extras: ["w": BoardCardExtras(openParents: 1)]),
        ], now: now)
        if case .waiting(let parents) = open.cards.first?.state { #expect(parents == 1) } else { Issue.record("waits") }

        let split = BotTaskStrip(profile: "writer", sources: [
            try source("app", [card("p", "ready")], extras: ["p": BoardCardExtras(split: BoardProgress(done: 2, total: 5))]),
        ], now: now)
        #expect(split.cards.first?.group == .waiting)
    }

    @Test func noCardsGivesNoStrip() throws {
        let strip = BotTaskStrip(profile: "scout", sources: [try source("app", [card("a", "ready")])], now: now)
        #expect(strip.isEmpty)
        #expect(strip.count == 0)
        #expect(BotTaskStrip(profile: "writer", sources: [], now: now).isEmpty)
    }

    @Test func lineFoldsTheLaterGroups() throws {
        var asks = card("n", "blocked")
        asks.blockKind = "needs_input"
        let strip = BotTaskStrip(profile: "writer", sources: [try source("app", [
            asks, card("ru", "running"), card("v", "review"), card("r1", "ready"), card("r2", "ready"),
        ])], now: now)
        let two = strip.line(groups: 2)
        #expect(two.shown.map(\.group) == [.needsYou, .running])
        #expect(two.folded == 3)
        #expect(strip.line(groups: 9).folded == 0)
        #expect(strip.line(groups: 0).shown.map(\.group) == [.needsYou])
    }

    @Test func theListShowsFiveAndEveryCardThatNeedsYou() throws {
        func asks(_ id: String) -> BoardCard {
            var card = card(id, "blocked")
            card.blockKind = "needs_input"
            return card
        }
        let few = BotTaskStrip(profile: "writer", sources: [try source("app", [
            asks("n1"), card("r1", "ready"), card("r2", "ready"), card("r3", "ready"), card("r4", "ready"),
            card("r5", "ready"), card("r6", "ready"),
        ])], now: now)
        #expect(few.firstCount == 5)
        #expect(few.isCapped)
        #expect(few.sections(limit: few.firstCount).flatMap(\.cards).map(\.card.id) == ["n1", "r1", "r2", "r3", "r4"])

        let many = BotTaskStrip(profile: "writer", sources: [try source("app", (1...7).map { asks("n\($0)") } + [card("r", "ready")])], now: now)
        #expect(many.firstCount == 7)

        // One group shows every card, with no Show All.
        let one = BotTaskStrip(profile: "writer", sources: [try source("app", (1...8).map { card("r\($0)", "ready") })], now: now)
        #expect(one.firstCount == 8)
        #expect(!one.isCapped)
    }

    @Test func cardsKeepTheBoardsOrder() throws {
        let strip = BotTaskStrip(profile: "writer", sources: [
            try source("app", [card("r1", "ready"), card("r2", "ready")]),
            try source("site", [card("r3", "ready")]),
        ], now: now)
        #expect(strip.cards.map(\.id) == ["app/r1", "app/r2", "site/r3"])
    }
}
