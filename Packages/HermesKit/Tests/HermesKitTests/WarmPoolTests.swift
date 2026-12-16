import Testing
@testable import HermesKit

/// The chats a window keeps built but hidden (`docs/chat.md` §3c): the most recently shown ones
/// up to capacity, in a stable order, let go of on a memory warning, a deletion or another gateway.
@Suite("Warm pool")
struct WarmPoolTests {
    @Test func showingKeepsTheReplacedOneHidden() {
        var pool = WarmPool<String>(capacity: 3)
        #expect(pool.show("a").isEmpty)
        #expect(pool.show("b").isEmpty)
        #expect(pool.shown == "b")
        #expect(pool.keys == ["a", "b"])
        #expect(pool.hidden == ["a"])
    }

    @Test func theLeastRecentlyShownGoPastCapacity() {
        var pool = WarmPool<String>(capacity: 2)
        for key in ["a", "b", "c"] { pool.show(key) }
        #expect(pool.show("d") == ["a"])
        #expect(pool.keys == ["b", "c", "d"])
        // Showing b again makes c the oldest hidden one.
        pool.show("b")
        #expect(pool.show("e") == ["c"])
        #expect(pool.keys == ["b", "d", "e"])
        #expect(pool.hidden == ["d", "b"])
    }

    @Test func keysKeepTheirJoinOrderWhenShownAgain() {
        var pool = WarmPool<String>(capacity: 3)
        for key in ["a", "b", "c", "a", "c", "b"] { pool.show(key) }
        #expect(pool.keys == ["a", "b", "c"])
        #expect(pool.shown == "b")
    }

    @Test func noCapacityKeepsOnlyTheShownOne() {
        var pool = WarmPool<String>(capacity: 0)
        pool.show("a")
        #expect(pool.show("b") == ["a"])
        #expect(pool.keys == ["b"])
        #expect(pool.hidden.isEmpty)
        // A negative capacity reads as none.
        #expect(WarmPool<String>(capacity: -1).capacity == 0)
    }

    @Test func shrinkingLetsGoOfTheOldestHidden() {
        var pool = WarmPool<String>(capacity: 3)
        for key in ["a", "b", "c", "d"] { pool.show(key) }
        #expect(pool.setCapacity(1) == ["a", "b"])
        #expect(pool.keys == ["c", "d"])
        #expect(pool.setCapacity(3).isEmpty)
    }

    @Test func removingHiddenNeverRemovesTheShownOne() {
        var pool = WarmPool<String>(capacity: 3)
        for key in ["a", "b", "c"] { pool.show(key) }
        #expect(pool.removeHidden { $0 == "b" || $0 == "c" } == ["b"])
        #expect(pool.keys == ["a", "c"])
        #expect(pool.removeHidden() == ["a"])
        #expect(pool.keys == ["c"])
        #expect(pool.shown == "c")
    }

    @Test func removeAllForgetsTheShownOneToo() {
        var pool = WarmPool<String>(capacity: 3)
        for key in ["a", "b"] { pool.show(key) }
        pool.removeAll()
        #expect(pool.keys.isEmpty)
        #expect(pool.shown == nil)
        #expect(pool.show("c").isEmpty)
        #expect(pool.keys == ["c"])
    }

    @Test func capacityByPlatform() {
        // A Mac keeps none: its hidden chats laid out with the window and made switching slower.
        #expect(WarmPool<String>.capacity(isMac: true, isPad: false, isRegularWidth: true) == 0)
        #expect(WarmPool<String>.capacity(isMac: true, isPad: false, isRegularWidth: false) == 0)
        #expect(WarmPool<String>.capacity(isMac: false, isPad: true, isRegularWidth: true) == 1)
        #expect(WarmPool<String>.capacity(isMac: false, isPad: true, isRegularWidth: false) == 0)
        // A Plus or Pro Max iPhone in landscape is regular width, and still keeps none.
        #expect(WarmPool<String>.capacity(isMac: false, isPad: false, isRegularWidth: true) == 0)
        #expect(WarmPool<String>.capacity(isMac: false, isPad: false, isRegularWidth: false) == 0)
    }
}
