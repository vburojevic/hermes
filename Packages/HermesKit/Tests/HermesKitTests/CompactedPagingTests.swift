import Foundation
import Testing
@testable import HermesKit

/// A chat as Hermes stores and pages it with `include_compacted=true`. A compaction writes the
/// messages it keeps again, under new ids, and each message shows once, under its newest id, in
/// the place of its first one (`_dedupe_display_generations`): ids don't ascend. A row's text is
/// its message's first id, so a transcript's texts say which messages it shows, and in what order.
/// Its time is the message's own, which every copy keeps.
private struct CompactedChat {
    /// Every message shown, oldest first: its first id, and the id it has now.
    private(set) var shown: [(first: Int, id: Int)] = []
    /// The messages the model still reads, by first id.
    private var active: [Int] = []
    private var newest = 0

    init(rows: Int) { add(rows) }

    var texts: [String] { shown.map { "\($0.first)" } }
    var ids: [Int] { shown.map(\.id) }

    mutating func add(_ count: Int) {
        for _ in 0..<count {
            newest += 1
            shown.append((newest, newest))
            active.append(newest)
        }
    }

    /// Keeps the first 3 messages and the last 20, with the summary stored between them.
    mutating func compact() {
        let head = active.prefix(3), tail = active.suffix(20)
        func store(_ first: Int) {
            newest += 1
            shown[shown.firstIndex { $0.first == first }!].id = newest
        }
        head.forEach(store)
        newest += 1
        let summary = newest
        shown.append((summary, summary))
        tail.forEach(store)
        active = head + [summary] + tail
    }

    /// `order=latest`: counted back from the newest row, given oldest first.
    func page(_ limit: Int, offset: Int = 0) -> SessionTranscript {
        let rows = shown.dropLast(offset).suffix(limit)
        return SessionTranscript(
            sessionID: "s",
            messages: rows.map {
                SessionMessage(
                    id: $0.id, role: "user", content: .text("\($0.first)"),
                    timestamp: Date(timeIntervalSince1970: 1_790_000_000 + Double($0.first))
                )
            },
            hasEarlier: rows.count >= limit
        )
    }
}

/// The rows a chat on screen holds, brought up to date as `ConversationModel` does it.
private struct HeldRows {
    var rows: [SessionMessage] = []
    var hasEarlier = false

    var texts: [String] { rows.map(\.content.text) }
    var ids: [Int] { rows.compactMap(\.id) }

    /// Opening the chat: the first page.
    mutating func open(_ chat: CompactedChat) {
        take(chat.page(SessionTranscript.firstPage))
    }

    /// The short page, followed by bigger ones until it reaches the rows held (`fetchLatest`).
    mutating func catchUp(_ chat: CompactedChat) {
        var page = chat.page(SessionTranscript.catchUpPage)
        while !page.reaches(rows) {
            let more = chat.page(200, offset: page.messages.count)
            page = SessionTranscript(
                sessionID: "s",
                messages: SessionTranscript.merge(earlier: more.messages, before: page.messages),
                hasEarlier: more.hasEarlier
            )
        }
        take(page)
    }

    /// Scrolling up (`loadEarlier`).
    mutating func loadEarlier(_ chat: CompactedChat, limit: Int = 200) async {
        let page = await SessionTranscript.above(rows) { chat.page(limit, offset: $0) }
        rows = SessionTranscript.merge(earlier: page.messages, before: rows)
        hasEarlier = page.hasEarlier
    }

    private mutating func take(_ page: SessionTranscript) {
        let merged = page.caughtUp(with: rows, hasEarlier: hasEarlier)
        rows = merged.messages
        hasEarlier = merged.hasEarlier
    }
}

@Suite("Paging a compacted chat")
struct CompactedPagingTests {
    /// The order Hermes 1.0.3 gives a 120-row chat after a compaction, which the rest relies on.
    @Test func idsDoNotAscendAfterACompaction() {
        var chat = CompactedChat(rows: 120)
        chat.compact()
        chat.add(1)
        #expect(chat.ids == [121, 122, 123] + Array(4...100) + Array(125...144) + [124, 145])
    }

    /// Every reply after a compaction is caught up with 24 rows. The page starts in the rows before
    /// the kept ones, then in the kept ones, at the summary, and after it.
    @Test(arguments: [120, 240])
    func catchUpsKeepEveryMessageOnce(count: Int) async {
        var chat = CompactedChat(rows: count)
        var held = HeldRows()
        held.open(chat)
        await held.loadEarlier(chat)
        chat.compact()
        for step in 1...30 {
            chat.add(2)
            held.catchUp(chat)
            #expect(held.texts == chat.texts, "catch-up \(step)")
            #expect(Set(held.ids).count == held.ids.count, "catch-up \(step)")
        }
        #expect(!held.hasEarlier)
    }

    /// The rows as they come, id by id: the summary once, and the kept messages after row 100.
    @Test func aPageThatStartsAtTheSummaryKeepsTheRowsAboveIt() {
        func rows(_ ids: [Int]) -> [SessionMessage] {
            ids.map { SessionMessage(id: $0, role: "user", content: .text("\($0)")) }
        }
        let held = rows([99, 100] + Array(125...144) + [124, 145])
        let atTheSummary = SessionTranscript(sessionID: "s", messages: rows([124] + Array(145...167)), hasEarlier: true)
        #expect(atTheSummary.appending(toEarlier: held).compactMap(\.id) == [99, 100] + Array(125...144) + [124] + Array(145...167))
        let inTheKeptRows = SessionTranscript(sessionID: "s", messages: rows(Array(125...144) + [124] + Array(145...147)), hasEarlier: true)
        #expect(inTheKeptRows.appending(toEarlier: held).compactMap(\.id) == [99, 100] + Array(125...144) + [124] + Array(145...147))
    }

    /// The rows held have the kept messages' old ids, and more arrived than a short page holds: the
    /// page starts in kept messages whose new ids the held rows don't have.
    @Test(arguments: [4, 12, 22, 23, 24, 60, 300])
    func aLateCatchUpReachesBackPastTheKeptMessages(arrived: Int) {
        var chat = CompactedChat(rows: 400)
        var held = HeldRows()
        held.open(chat)
        let before = held.texts
        chat.compact()
        chat.add(arrived)
        held.catchUp(chat)
        // Everything from some row on, without a gap, and no less than was held.
        #expect(held.texts == chat.texts.suffix(held.rows.count))
        #expect(Set(before).isSubset(of: held.texts))
        #expect(held.hasEarlier)
    }

    /// The first messages get new ids too, higher than the rows after them.
    @Test func aShortChatKeepsItsFirstMessages() {
        var chat = CompactedChat(rows: 40)
        chat.compact()
        var held = HeldRows()
        held.open(chat)
        #expect(held.ids == [41, 42, 43] + Array(4...20) + Array(45...64) + [44])
        chat.add(1)
        held.catchUp(chat)
        #expect(held.ids == [41, 42, 43] + Array(4...20) + Array(45...64) + [44, 65])
        #expect(!held.hasEarlier)
    }

    /// Scrolled to the start, compacted (Compact Chat catches up like a reply does), and all of it
    /// once more.
    @Test func aSecondCompactionKeepsTheStartOfTheChat() async {
        var chat = CompactedChat(rows: 200)
        var held = HeldRows()
        held.open(chat)
        #expect(held.hasEarlier)
        await held.loadEarlier(chat)
        #expect(!held.hasEarlier)
        for _ in 1...2 {
            chat.compact()
            held.catchUp(chat)
            #expect(held.texts == chat.texts)
            #expect(!held.hasEarlier)
            chat.add(6)
            held.catchUp(chat)
            #expect(held.texts == chat.texts)
            #expect(!held.hasEarlier)
        }
    }

    /// Not scrolled to the start: the chat still offers what's above, and gets all of it.
    @Test func twoCompactionsLeaveEarlierMessagesToLoad() async {
        var chat = CompactedChat(rows: 400)
        var held = HeldRows()
        held.open(chat)
        for _ in 1...2 {
            chat.compact()
            held.catchUp(chat)
            #expect(held.hasEarlier)
            chat.add(6)
            held.catchUp(chat)
            #expect(held.hasEarlier)
        }
        while held.hasEarlier { await held.loadEarlier(chat) }
        #expect(held.texts == chat.texts)
    }

    /// Scrolling up in a chat opened after a compaction: the rows held start in the rows before the
    /// kept ones, in the kept ones, at the summary or after it, and rows can arrive meanwhile.
    @Test(arguments: [100, 129, 130, 140, 149, 150, 160], [0, 5])
    func earlierPagesMeetACompactedChat(sinceCompaction: Int, meanwhile: Int) async {
        var chat = CompactedChat(rows: 240)
        chat.compact()
        chat.add(sinceCompaction)
        var held = HeldRows()
        held.open(chat)
        let shown = chat.texts
        chat.add(meanwhile)
        while held.hasEarlier { await held.loadEarlier(chat, limit: 40) }
        #expect(held.texts == shown)
    }

    /// Compact Chat in a chat too long for one page, scrolled to its start: the first messages stay.
    @Test func compactChatKeepsWhatWasScrolledTo() async {
        var chat = CompactedChat(rows: 700)
        var held = HeldRows()
        held.open(chat)
        while held.hasEarlier { await held.loadEarlier(chat) }
        chat.compact()
        held.catchUp(chat)
        #expect(held.texts == chat.texts)
        #expect(!held.hasEarlier)
    }

    /// More rows arrived unseen than an earlier page holds (a long turn on another device): that
    /// page is below the first row held, and goes nowhere. The ones further back go above it.
    @Test(arguments: [199, 200, 201, 300, 650], [false, true])
    func earlierPagesGoAboveTheRowsHeldHoweverManyArrived(arrived: Int, compacted: Bool) async {
        var chat = CompactedChat(rows: 400)
        var held = HeldRows()
        held.open(chat)
        if compacted { chat.compact() }
        chat.add(arrived)
        while held.hasEarlier {
            let before = held.rows.count
            await held.loadEarlier(chat)
            #expect(held.texts == (401 - held.rows.count...400).map { "\($0)" })
            guard held.rows.count > before else { break }
        }
        #expect(held.rows.count == 400)
        held.catchUp(chat)
        #expect(held.texts == chat.texts)
        #expect(!held.hasEarlier)
    }

    /// The same with the whole chat held, offering more only because its rows filled the page.
    @Test(arguments: [201, 300], [false, true])
    func aWholeChatHeldKeepsItsStart(arrived: Int, compacted: Bool) async {
        var chat = CompactedChat(rows: 150)
        var held = HeldRows()
        held.open(chat)
        #expect(held.hasEarlier)
        if compacted { chat.compact() }
        chat.add(arrived)
        await held.loadEarlier(chat)
        #expect(held.texts == (1...150).map { "\($0)" })
        #expect(!held.hasEarlier)
        held.catchUp(chat)
        #expect(held.texts == chat.texts)
    }

    /// The first messages have new ids after a compaction. Rows held that start at one of them,
    /// under its old id, don't get it again from the page above.
    @Test(arguments: [150, 151, 152, 153, 154], [false, true])
    func theFirstMessagesDoNotRepeat(count: Int, caughtUpFirst: Bool) async {
        var chat = CompactedChat(rows: count)
        var held = HeldRows()
        held.open(chat)
        chat.compact()
        if caughtUpFirst { held.catchUp(chat) }
        chat.add(2)
        while held.hasEarlier { await held.loadEarlier(chat) }
        held.catchUp(chat)
        #expect(held.texts == chat.texts)
        #expect(!held.hasEarlier)
    }

    /// The first row held is no longer in the chat: the search for it ends at the chat's start, or
    /// where a server keeps sending the same page, with nothing put in a wrong place.
    @Test func aRowThatIsGoneEndsTheSearch() async {
        let gone = SessionMessage(id: 1, role: "user", content: .text("gone"))
        let chat = CompactedChat(rows: 500)
        let held = [gone] + chat.page(10).messages.dropFirst()
        var asked: [Int] = []
        let page = await SessionTranscript.above(held) { offset in
            asked.append(offset)
            return chat.page(200, offset: offset - 5)
        }
        #expect(page.messages.isEmpty)
        #expect(!page.hasEarlier)
        #expect(asked == [10, 210, 410])

        var rounds = 0
        let stuck = await SessionTranscript.above(held) { _ in
            rounds += 1
            return chat.page(200)
        }
        #expect(stuck.messages.isEmpty)
        #expect(!stuck.hasEarlier)
        #expect(rounds == 2)
    }

    /// What makes two rows the same message, as Hermes tells it.
    @Test func aCopyIsToldByTheMessage() {
        let time = Date(timeIntervalSince1970: 1_790_000_000.123456)
        func row(_ id: Int?, _ text: String = "ok", role: String = "user", at time: Date?, calls: [ToolCall] = [], result: String? = nil) -> SessionMessage {
            SessionMessage(id: id, role: role, content: .text(text), toolCalls: calls, toolCallID: result, timestamp: time)
        }
        let first = row(1, at: time)
        #expect(first.isSameMessage(as: row(9, at: time)))
        #expect(first.isSameMessage(as: row(1, "changed", at: nil)))
        #expect(!first.isSameMessage(as: row(9, at: time.addingTimeInterval(1))))
        #expect(!first.isSameMessage(as: row(9, "no", at: time)))
        #expect(!first.isSameMessage(as: row(9, role: "assistant", at: time)))
        #expect(!row(1, at: nil).isSameMessage(as: row(9, at: nil)))
        #expect(!row(nil, at: nil).isSameMessage(as: row(nil, at: nil)))
        #expect(!row(1, role: "tool", at: time, result: "a").isSameMessage(as: row(9, role: "tool", at: time, result: "b")))

        // Hermes shortens an old step's arguments, never its calls' ids.
        let step = row(2, role: "assistant", at: time, calls: [ToolCall(id: "a", name: "read", arguments: "{\"path\": \"long\"}")])
        #expect(step.isSameMessage(as: row(9, "", role: "assistant", at: time, calls: [ToolCall(id: "a", name: "read", arguments: "{}")])))
        #expect(!step.isSameMessage(as: row(9, role: "assistant", at: time, calls: [ToolCall(id: "b", name: "read", arguments: "{}")])))
    }

    /// A chat kept on the device finds its messages again: the time survives the file exactly.
    @Test func aKeptCopyIsStillTheSameMessage() throws {
        let sent = try JSONDecoder().decode(SessionMessage.self, from: Data(#"{"id": 7, "role": "user", "content": "hi", "timestamp": 1790000000.1234567}"#.utf8))
        var kept = try JSONDecoder().decode(SessionMessage.self, from: JSONEncoder().encode(sent))
        kept.id = 3
        #expect(kept.isSameMessage(as: sent))
    }

    /// A page that reaches further back than the rows held replaces them, with its own word on
    /// whether more is above it.
    @Test func aPageLongerThanTheRowsHeldReplacesThem() {
        var chat = CompactedChat(rows: 300)
        let held = Array(chat.page(10).messages)
        chat.add(2)
        let page = chat.page(SessionTranscript.catchUpPage)
        #expect(page.reaches(held))
        let merged = page.caughtUp(with: held, hasEarlier: false)
        #expect(merged.messages == page.messages)
        #expect(merged.hasEarlier)
    }

    /// Right after a compaction the last row is the summary, whose id is lower than the kept rows'.
    /// What a turn stores is told from the highest id, or the kept rows pass for the turn.
    @Test func theNewestIDIsTheHighest() {
        func row(_ id: Int, _ role: String) -> SessionMessage {
            SessionMessage(id: id, role: role, content: .text("\(id)"))
        }
        let rows = [row(100, "assistant")] + (125...144).map { row($0, $0.isMultiple(of: 2) ? "assistant" : "user") } + [row(124, "user")]
        #expect(SessionTranscript.newestID(rows) == 144)
        #expect(SessionTranscript.newestID([]) == nil)
        #expect(!TranscriptBuilder.holdsTurn(rows, after: SessionTranscript.newestID(rows)))

        let sent = rows + [row(145, "user")]
        #expect(TranscriptBuilder.newestBeforeTurn(sent, ask: "145", sentAt: nil) == 144)
        #expect(TranscriptBuilder.newestBeforeTurn(sent, ask: nil, sentAt: nil) == 144)
        #expect(TranscriptBuilder.newestBeforeTurn(rows, ask: "not stored yet", sentAt: nil) == 144)
    }
}
