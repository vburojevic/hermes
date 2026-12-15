import HermesKit
import Testing

/// A chat list's rows each follow a box of their own: a change reaches only the rows it concerns,
/// boxes go with their rows, and nothing is written that didn't change (`docs/inbox.md` §2).
@Suite("Row slots")
struct RowSlotsTests {
    /// A row's box that counts its writes, as an observed box would redraw its row on each.
    final class Box {
        var line: String? { didSet { writes += 1 } }
        var isOpen = false { didSet { writes += 1 } }
        var isRunning = false
        private(set) var writes = 0

        init(line: String? = nil) { self.line = line }
    }

    @Test func aBoxIsMadeOnceAndKept() {
        var slots = RowSlots<String, Box>()
        var made = 0
        let first = slots.slot(for: "chat_a") { made += 1; return Box(line: "hi") }
        let again = slots.slot(for: "chat_a") { made += 1; return Box() }
        #expect(first === again)
        #expect(made == 1)
        #expect(slots.count == 1)
        #expect(slots["chat_b"] == nil)
    }

    @Test func rowsThatLeftLoseTheirBoxes() {
        var slots = RowSlots<String, Box>()
        for key in ["chat_a", "chat_b", "chat_c"] { _ = slots.slot(for: key) { Box() } }
        slots.prune(keeping: ["chat_a", "chat_b", "chat_x", "chat_y"])
        #expect(slots.count == 2)
        #expect(slots["chat_c"] == nil)
        #expect(slots["chat_a"] != nil)
    }

    @Test func aBoxStillShowingSomethingIsHeld() {
        var slots = RowSlots<String, Box>()
        _ = slots.slot(for: "chat_a") { Box() }
        _ = slots.slot(for: "chat_gone") { Box() }
        let running = slots.slot(for: "chat_running") { Box() }
        running.isRunning = true
        slots.prune(keeping: ["chat_a"]) { _, box in box.isRunning }
        #expect(slots.count == 2)
        #expect(slots["chat_running"] === running)
        #expect(slots["chat_gone"] == nil)
    }

    @Test func shortListsAreNotPruned() {
        #expect(!RowSlots<String, Box>.needsPruning(counts: [40, 12], loose: 64))
        #expect(RowSlots<String, Box>.needsPruning(counts: [40, 65], loose: 64))
        #expect(RowSlots<String, Box>.needsPruning(counts: [65, 0], loose: 64))
    }

    @Test func linesLandingTogetherWriteOnlyTheRowsThatChanged() {
        var slots = RowSlots<String, Box>()
        let same = slots.slot(for: "chat_same") { Box(line: "old") }
        let moved = slots.slot(for: "chat_moved") { Box(line: "old") }
        let lines = ["chat_same": "old", "chat_moved": "new", "chat_unseen": "news"]
        let changed = slots.update(\.line, for: ["chat_same", "chat_moved", "chat_unseen"]) { lines[$0] }
        #expect(changed == ["chat_moved"])
        #expect(moved.line == "new")
        #expect(moved.writes == 1)
        #expect(same.writes == 0)
        #expect(slots["chat_unseen"] == nil)

        // Kept lines coming back at launch go over every row that has a box.
        let kept = ["chat_same": "kept", "chat_moved": "new"]
        #expect(slots.update(\.line, for: slots.keys) { kept[$0] } == ["chat_same"])
        #expect(same.line == "kept")
    }

    @Test func pickingARowTouchesOnlyTheRowsItLeavesAndLights() {
        var slots = RowSlots<String, Box>()
        let a = slots.slot(for: "chat_a") { Box() }
        let b = slots.slot(for: "chat_b") { Box() }
        let c = slots.slot(for: "chat_c") { Box() }
        slots.move(\.isOpen, from: nil, to: "chat_a")
        slots.move(\.isOpen, from: "chat_a", to: "chat_b")
        #expect(!a.isOpen && b.isOpen && !c.isOpen)
        #expect(a.writes == 2)
        #expect(b.writes == 1)
        #expect(c.writes == 0)

        slots.move(\.isOpen, from: "chat_b", to: "chat_b")
        slots.move(\.isOpen, from: "chat_b", to: "chat_gone")
        #expect(!b.isOpen)
        #expect(b.writes == 2)
    }

    @Test func aRowWhoseBoxAlreadyAgreesIsNotWritten() {
        var slots = RowSlots<String, Box>()
        let a = slots.slot(for: "chat_a") { Box() }
        a.isOpen = true
        let before = a.writes
        slots.move(\.isOpen, from: "chat_x", to: "chat_a")
        #expect(a.writes == before)
    }

    /// The selection's "All Bots" row has no key of its own, so it's a key like any other.
    @Test func anOptionalKeyCanNameTheRowWithout() {
        var slots = RowSlots<String?, Box>()
        let all = slots.slot(for: nil) { Box() }
        let bot = slots.slot(for: "bot:ops") { Box() }
        all.isOpen = true
        slots.move(\.isOpen, from: .some(nil), to: .some("bot:ops"))
        #expect(!all.isOpen && bot.isOpen)
        slots.prune(keeping: []) { key, _ in key == nil }
        #expect(slots.count == 1)
        #expect(slots[nil] === all)
    }
}
