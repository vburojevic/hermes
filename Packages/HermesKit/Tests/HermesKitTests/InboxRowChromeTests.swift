import Testing
@testable import HermesKit

/// A chat row's hairline and running rail (`chatRow`, `chatRowLive`, `docs/inbox.md` §2).
@Suite("Inbox row chrome")
struct InboxRowChromeTests {
    /// The hairlines of a list of `count` rows with `lit` selected, the way the sidebar draws them.
    func separators(count: Int, lit: Int?) -> [Bool] {
        let keys = (0..<count).map { "s\($0)" }
        let litKey = lit.map { "s\($0)" }
        return InboxRowChrome.rowsBelow(keys) { $0 }.map { row, below in
            InboxRowChrome.showsSeparator(isLit: row == litKey, rowBelowIsLit: below != nil && below == litKey, isLast: below == nil)
        }
    }

    @Test("Every row but the last ends in a hairline")
    func plainList() {
        #expect(separators(count: 4, lit: nil) == [true, true, true, false])
    }

    @Test("The lit row and the row above it draw none")
    func aroundSelection() {
        #expect(separators(count: 5, lit: 2) == [true, false, false, true, false])
    }

    @Test("A lit first row draws none, and nothing above it changes")
    func firstRowLit() {
        #expect(separators(count: 3, lit: 0) == [false, true, false])
    }

    @Test("A lit last row hides the hairline of the row above it")
    func lastRowLit() {
        #expect(separators(count: 3, lit: 2) == [true, false, false])
    }

    @Test("A single row and an empty list draw none")
    func shortLists() {
        #expect(separators(count: 1, lit: nil) == [false])
        #expect(separators(count: 1, lit: 0) == [false])
        #expect(separators(count: 0, lit: nil).isEmpty)
    }

    @Test("A selection the list doesn't hold hides nothing")
    func selectionElsewhere() {
        let keys = ["a", "b", "c"]
        let shown = InboxRowChrome.rowsBelow(keys) { $0 }.map { row, below in
            InboxRowChrome.showsSeparator(isLit: row == "z", rowBelowIsLit: below == "z", isLast: below == nil)
        }
        #expect(shown == [true, true, false])
    }

    @Test("Each row knows the row under it")
    func rowsBelow() {
        let rows = InboxRowChrome.rowsBelow(["a", "b", "c"]) { $0 }
        #expect(rows.map(\.row) == ["a", "b", "c"])
        #expect(rows.map(\.below) == ["b", "c", nil])
    }

    @Test("A list cut for the first frame ends where the cut ends")
    func rowsBelowSlice() {
        // The sidebar's first frame lists a prefix of the chats, an ArraySlice.
        let firstFrame: ArraySlice<String> = ["a", "b", "c", "d"].prefix(2)
        let rows = InboxRowChrome.rowsBelow(firstFrame) { $0 }
        #expect(rows.map(\.row) == ["a", "b"])
        #expect(rows.map(\.below) == ["b", nil])
        #expect(InboxRowChrome.rowsBelow([String]()) { $0 }.isEmpty)
    }

    @Test("The rail marks a turn at work, and only that", arguments: [
        (ActivityLine.starting, true),
        (.thinking, true),
        (.writing("The socket reconnects"), true),
        (.tool(symbol: "terminal", title: "Running swift test", progress: nil), true),
        (.helpers(2), true),
        (.routine("Daily digest"), true),
        (.waiting(.approval), false),
        (.waiting(.question), false),
        (.waiting(.key), false),
        (.failed("No API key"), false),
        (.sending(gateway: "MacBook Pro"), false),
    ])
    func rail(line: ActivityLine, shows: Bool) {
        #expect(InboxRowChrome.showsRail(for: line) == shows)
    }

    @Test("A row with nothing happening has no rail")
    func noLine() {
        #expect(InboxRowChrome.showsRail(for: nil) == false)
    }
}
