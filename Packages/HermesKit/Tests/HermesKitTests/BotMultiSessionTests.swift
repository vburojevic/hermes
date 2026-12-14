import Foundation
import Testing
@testable import HermesKit

/// A Bot's other chats (`docs/bots-groups-skills.md` §1.2b): which sessions are chats, their
/// order, the Bot row's rollup, and the rows the list and the title menu show.
struct BotMultiSessionTests {
    private func row(_ id: String, profile: String = "researcher", source: String = "tui", title: String? = nil,
                     lastActive: Double? = nil, started: Double = 1_000, extra: [String: JSONValue] = [:]) -> JSONValue {
        var object: [String: JSONValue] = [
            "id": .string(id), "profile": .string(profile), "source": .string(source),
            "started_at": .number(started), "message_count": .number(4),
        ]
        if let title { object["title"] = .string(title) }
        if let lastActive { object["last_active"] = .number(lastActive) }
        return .object(object.merging(extra) { $1 })
    }

    private func page(_ rows: [JSONValue]) -> JSONValue {
        .object(["sessions": .array(rows), "total": .number(Double(rows.count))])
    }

    private func chat(_ id: String, at time: Double) -> BotOtherChat {
        BotOtherChat(id: id, title: id, lastActive: Date(timeIntervalSince1970: time))
    }

    // MARK: Listing

    @Test func listsOnlyTheBotsOwnChats() {
        let chats = BotChats.chats(from: page([
            row("bot-chat", title: "Bot Chat"),
            row("plan", title: "Pricing plan", lastActive: 50),
            row("cron-run", source: "cron"),
            row("board", source: "kanban"),
            row("helper", source: "subagent"),
            row("tg", source: "telegram"),
            row("other-bot", profile: "writer"),
            row("hidden", extra: ["hidden": .bool(true)]),
            row("archived", extra: ["archived": .bool(true)]),
            row("cli", source: "cli", lastActive: 40),
        ]), profile: "researcher", excluding: ["bot-chat"])
        #expect(chats.map(\.id) == ["plan", "cli"])
        #expect(chats.first?.title == "Pricing plan")
        #expect(chats.first?.messageCount == 4)
    }

    @Test func untitledChatHasNoTitleUntilHermesNamesIt() {
        let chats = BotChats.chats(from: page([row("new", title: "  ")]), profile: "researcher", excluding: [])
        #expect(chats.count == 1)
        #expect(chats[0].title == nil)
    }

    @Test func emptyOrMalformedPageListsNothing() {
        #expect(BotChats.chats(from: .object([:]), profile: "researcher", excluding: []).isEmpty)
        #expect(BotChats.chats(from: page([.object(["title": .string("no id")])]), profile: "researcher", excluding: []).isEmpty)
    }

    // MARK: Ordering

    @Test func newestFirstByLastActiveThenStart() {
        let chats = BotChats.chats(from: page([
            row("old", lastActive: 10),
            row("new", lastActive: 90),
            row("started-only", started: 50),
        ]), profile: "researcher", excluding: [])
        #expect(chats.map(\.id) == ["new", "started-only", "old"])
    }

    @Test func tiesKeepAStableOrder() {
        let ordered = BotChats.ordered([chat("b", at: 5), chat("a", at: 5), BotOtherChat(id: "none")])
        #expect(ordered.map(\.id) == ["a", "b", "none"])
    }

    // MARK: Opening a chat

    @Test func botRowOpensBotChatAndChatRowsOpenTheirChat() {
        #expect(DetailRoute(selection: .bot("researcher"), mode: .bots, hasBotMode: true) == .chat)
        #expect(DetailRoute(selection: .botChat("researcher", "plan"), mode: .bots, hasBotMode: true) == .chat)
        #expect(SidebarItem.bot("researcher") != SidebarItem.botChat("researcher", "plan"))
    }

    @Test func chatSelectionSurvivesARelaunch() {
        let item = SidebarItem.botChat("researcher", "20261214_101500_ab12")
        #expect(item.storedValue == "botChat:researcher:20261214_101500_ab12")
        #expect(SidebarItem(storedValue: item.storedValue) == item)
        #expect(SidebarItem(storedValue: "botChat:") == nil)
    }

    // MARK: New Chat

    @Test func newChatIsADraftUntilItsFirstSend() {
        let draft = SidebarItem.botChat("researcher", nil)
        #expect(draft.storedValue == "botChat:researcher")
        #expect(SidebarItem(storedValue: "botChat:researcher") == draft)
        #expect(DetailRoute(selection: draft, mode: .bots, hasBotMode: true) == .chat)
    }

    // MARK: Rollup

    @Test func parallelRunningChatsRollUpIntoTheBotRow() {
        let a = chat("a", at: 30), b = chat("b", at: 20)
        let rollup = BotChatsRollup(
            botChat: BotChatState(unread: .count(2)),
            botChatTime: Date(timeIntervalSince1970: 10),
            chats: [(a, BotChatState(running: true, unread: .count(1))), (b, BotChatState(running: true, unread: .dot))]
        )
        #expect(rollup.running)
        #expect(!rollup.needsYou)
        #expect(rollup.unread == .count(4))
        #expect(rollup.lead == a)
        #expect(rollup.time == Date(timeIntervalSince1970: 30))
    }

    @Test func aChatThatNeedsYouLeadsOverARunningOne() {
        let running = chat("running", at: 30), waiting = chat("waiting", at: 20)
        let rollup = BotChatsRollup(botChat: BotChatState(), botChatTime: nil, chats: [
            (running, BotChatState(running: true)),
            (waiting, BotChatState(needsYou: true, running: true)),
        ])
        #expect(rollup.needsYou)
        #expect(rollup.lead == waiting)
    }

    @Test func theBotChatsOwnWorkKeepsItsLine() {
        let other = chat("other", at: 30)
        let busy = BotChatsRollup(botChat: BotChatState(running: true), botChatTime: nil, chats: [(other, BotChatState(running: true))])
        #expect(busy.lead == nil)
        #expect(busy.running)
        let waiting = BotChatsRollup(botChat: BotChatState(needsYou: true), botChatTime: nil, chats: [(other, BotChatState(needsYou: true))])
        #expect(waiting.lead == nil)
    }

    @Test func mutedChatsAddNoUnread() {
        let rollup = BotChatsRollup(botChat: BotChatState(), botChatTime: nil, chats: [
            (chat("a", at: 1), BotChatState(unread: .count(3), muted: true)),
            (chat("b", at: 2), BotChatState(unread: .dot)),
        ])
        #expect(rollup.unread == .dot)
    }

    // MARK: One chat, as before

    @Test func aBotWithOnlyItsBotChatLooksAsBefore() {
        let rollup = BotChatsRollup(botChat: BotChatState(running: true, unread: .count(1)),
                                    botChatTime: Date(timeIntervalSince1970: 7), chats: [])
        #expect(rollup.lead == nil)
        #expect(rollup.unread == .count(1))
        #expect(rollup.running)
        #expect(rollup.time == Date(timeIntervalSince1970: 7))
        #expect(BotChats.foldedLine(count: 0) == nil)
        #expect(BotChats.openRows([], showAll: false).rows.isEmpty)
    }

    // MARK: Layout

    @Test func foldedLineCountsTheOtherChats() {
        #expect(BotChats.foldedLine(count: 1) == "1 more chat")
        #expect(BotChats.foldedLine(count: 4) == "4 more chats")
    }

    @Test func openBotShowsFiveThenShowMore() {
        let chats = (0..<8).map { chat("c\($0)", at: Double(100 - $0)) }
        let folded = BotChats.openRows(chats, showAll: false)
        #expect(folded.rows.map(\.id) == ["c0", "c1", "c2", "c3", "c4"])
        #expect(folded.more == 3)
        let all = BotChats.openRows(chats, showAll: true)
        #expect(all.rows.count == 8)
        #expect(all.more == 0)
        #expect(BotChats.openRows(Array(chats.prefix(5)), showAll: false).more == 0)
    }

    @Test func titleMenuListsFourThenAllChats() {
        let chats = (0..<6).map { chat("c\($0)", at: Double(100 - $0)) }
        let menu = BotChats.menuRows(chats)
        #expect(menu.rows.map(\.id) == ["c0", "c1", "c2", "c3"])
        #expect(menu.showsAll)
        #expect(!BotChats.menuRows(Array(chats.prefix(4))).showsAll)
    }

    @Test func searchMatchesChatTitles() {
        let plan = BotOtherChat(id: "p", title: "Pricing plan")
        #expect(plan.matches("pricing"))
        #expect(!plan.matches("migration"))
        #expect(plan.matches(""))
        #expect(!BotOtherChat(id: "n").matches("pricing"))
    }

    @Test func foldsAreClosedByDefaultAndOpenWhileNarrowed() {
        var folds = BotChatFolds()
        #expect(!folds.isOpen("researcher", narrowed: false))
        #expect(folds.isOpen("researcher", narrowed: true))
        folds.toggle("researcher")
        #expect(folds.isOpen("researcher", narrowed: false))
        folds.setOpen("researcher", false)
        #expect(!folds.isOpen("researcher", narrowed: false))
    }

    @Test func chatKeysRoundTripAndANewChatHasNone() {
        let key = BotChats.key("researcher", chatID: "20261214_0900_ab")
        #expect(key == "botchat:researcher:20261214_0900_ab")
        #expect(BotChats.parse(key: key)?.bot == "researcher")
        #expect(BotChats.parse(key: key)?.chatID == "20261214_0900_ab")
        #expect(BotChats.parse(key: BotChats.key("researcher", chatID: nil)) == nil)
        #expect(BotChats.parse(key: "bot:researcher") == nil)
    }

    /// Settings → Setup (`docs/setup.md` §4.1a): ready where the list answers, partly set up on an
    /// older Hermes, with the update step and the Bot Chat as its fallback.
    @Test func setupRowSaysWhenChatsNeedANewerHermes() {
        var facts = GatewaySetupFacts(gatewayName: "Studio Mac", gatewayOnline: true, botMode: .online)
        #expect(GatewaySetup.botChats(facts).state == .ready)
        facts.botChatsMissing = true
        let older = GatewaySetup.botChats(facts)
        #expect(older.state == .limited)
        #expect(older.detail == "New chats need a newer Hermes on Studio Mac.")
        #expect(older.steps == [.updateHermes])
        #expect(older.fallback != nil)
        let unlinked = GatewaySetup.botChats(GatewaySetupFacts(gatewayName: "Studio Mac", gatewayOnline: true, botMode: .notLinked))
        #expect(unlinked.state == .notSetUp)
    }
}
