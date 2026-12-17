import Testing
@testable import HermesKit

/// What a chat works out once and keeps (`docs/chat.md` §3c.10): a value until its inputs change,
/// and drawn content per source up to a capacity.
@Suite("Recent cache")
struct RecentCacheTests {
    @Test func memoKeepsItsValueWhileTheKeyHolds() {
        var memo = Memo<Int, String>()
        var made = 0
        #expect(memo.value(for: 1) { made += 1; return "one" } == "one")
        #expect(memo.value(for: 1) { made += 1; return "again" } == "one")
        #expect(made == 1)
        #expect(memo.value(for: 2) { made += 1; return "two" } == "two")
        #expect(memo.value(for: 1) { made += 1; return "one more" } == "one more")
        #expect(made == 3)
    }

    @Test func cacheWorksAValueOutOncePerKey() {
        var cache = RecentCache<String, Int>(capacity: 4)
        var made = 0
        #expect(cache.value(for: "a") { made += 1; return 1 } == 1)
        #expect(cache.value(for: "a") { made += 1; return 2 } == 1)
        #expect(made == 1)
        #expect(cache.count == 1)
    }

    @Test func cacheLetsGoOfTheLeastRecentlyUsed() {
        var cache = RecentCache<String, Int>(capacity: 2)
        cache.insert(1, for: "a")
        cache.insert(2, for: "b")
        // Reading "a" makes "b" the least recently used.
        #expect(cache.value(for: "a") == 1)
        cache.insert(3, for: "c")
        #expect(cache.count == 2)
        #expect(cache.value(for: "b") == nil)
        #expect(cache.value(for: "a") == 1)
        #expect(cache.value(for: "c") == 3)
    }

    @Test func replacingAValueKeepsOneEntry() {
        var cache = RecentCache<String, Int>(capacity: 2)
        cache.insert(1, for: "a")
        cache.insert(2, for: "a")
        cache.insert(3, for: "b")
        #expect(cache.count == 2)
        #expect(cache.value(for: "a") == 2)
    }

    @Test func removingAValueFreesItsPlace() {
        var cache = RecentCache<String, Int>(capacity: 2)
        cache.insert(1, for: "a")
        cache.insert(2, for: "b")
        cache.removeValue(for: "a")
        cache.removeValue(for: "missing")
        #expect(cache.count == 1)
        #expect(cache.value(for: "a") == nil)
        cache.insert(3, for: "c")
        // "b" stays: removing "a" made room, so nothing was pushed out.
        #expect(cache.value(for: "b") == 2)
        #expect(cache.value(for: "c") == 3)
    }

    @Test func optionalValuesAreKeptToo() {
        // A source that doesn't draw (bad LaTeX, an unknown diagram) is remembered as nil, so it
        // isn't parsed again on every redraw.
        var cache = RecentCache<String, Int?>(capacity: 2)
        var made = 0
        #expect(cache.value(for: "bad") { made += 1; return nil } == nil)
        #expect(cache.value(for: "bad") { made += 1; return 1 } == nil)
        #expect(made == 1)
    }

    @Test func capacityIsAtLeastOne() {
        var cache = RecentCache<Int, Int>(capacity: 0)
        cache.insert(1, for: 1)
        #expect(cache.value(for: 1) == 1)
    }
}

/// Replies are parsed ahead from the end of the chat, where it opens (`docs/chat.md` §3c.10).
@Suite("Prewarm order")
struct PrewarmOrderTests {
    @Test func theNewestComeFirst() {
        let split = PrewarmOrder.split(Array(1...10), first: 3)
        #expect(split.now == [10, 9, 8])
        #expect(split.later == [7, 6, 5, 4, 3, 2, 1])
    }

    @Test func fewerThanTheCountAreAllAwaited() {
        let split = PrewarmOrder.split(["a", "b"], first: 8)
        #expect(split.now == ["b", "a"])
        #expect(split.later.isEmpty)
    }

    @Test func nothingToWarm() {
        let split = PrewarmOrder.split([String](), first: 8)
        #expect(split.now.isEmpty)
        #expect(split.later.isEmpty)
    }
}
