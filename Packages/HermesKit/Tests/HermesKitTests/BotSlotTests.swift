import Foundation
import HermesKit
import Observation
import Synchronization
import Testing

@Observable
fileprivate final class ObservedBotSlot {
    var profile: BotProfile?
    var photo: String?
    var otherChats: [BotOtherChat] = []
    var active = false
    var working = false
    var unread = false
    var isMuted = false
}

@Observable
fileprivate final class ObservedConnection {
    private(set) var isConnected = false
    @ObservationIgnored private var version: String?

    func setOnline(connected: Bool, version: String?) {
        self.version = version
        if connected != isConnected { isConnected = connected }
    }
}

/// Each Bot's row and tile follow a box of their own (`BotRoster.botSlot`): a change to one Bot's
/// chats, read marks or open chat reaches that Bot's box and no other (`docs/inbox.md` §2).
@Suite("Bot slots")
struct BotSlotTests {
    /// A Bot's box, counting writes as an observed box would redraw its row on each.
    final class Box {
        var marks: [String: Date] = [:] { didSet { writes += 1 } }
        var openKey: String? { didSet { writes += 1 } }
        var writes = 0
    }

    private let t0 = Date(timeIntervalSince1970: 1_000)

    @Test func aBotsShareHoldsOnlyItsOwnChats() {
        let marks = [
            BotChats.key("ada", chatID: "1"): t0,
            BotChats.key("ada", chatID: "2"): t0,
            BotChats.key("adam", chatID: "3"): t0,
            BotChats.key("bob", chatID: "1"): t0,
            "chat:ada": t0,
        ]
        #expect(Set(BotChats.share(of: "ada", in: marks).keys) == [BotChats.key("ada", chatID: "1"), BotChats.key("ada", chatID: "2")])
        #expect(Set(BotChats.share(of: "adam", in: marks).keys) == [BotChats.key("adam", chatID: "3")])
        #expect(BotChats.share(of: "cy", in: marks).isEmpty)
    }

    @Test func onlyBotsWhoseMarksMovedAreNamed() {
        let old = [BotChats.key("ada", chatID: "1"): t0, BotChats.key("bob", chatID: "1"): t0]
        var new = old
        #expect(BotChats.bots(movedBetween: old, and: new).isEmpty)
        new[BotChats.key("ada", chatID: "1")] = t0.addingTimeInterval(5)
        #expect(BotChats.bots(movedBetween: old, and: new) == ["ada"])
        new[BotChats.key("cy", chatID: "9")] = t0
        new[BotChats.key("bob", chatID: "1")] = nil
        #expect(BotChats.bots(movedBetween: old, and: new) == ["ada", "bob", "cy"])
        // A new chat's key and keys that aren't a Bot's chats name no Bot.
        #expect(BotChats.bots(movedBetween: [:], and: [BotChats.key("ada", chatID: nil): t0, "chat:x": t0]).isEmpty)
    }

    @Test func theOpenChatBelongsToItsBotAlone() {
        let key = BotChats.key("ada", chatID: "1")
        #expect(BotChats.openKey(key, of: "ada") == key)
        #expect(BotChats.openKey(key, of: "adam") == nil)
        #expect(BotChats.openKey(key, of: "bob") == nil)
        #expect(BotChats.openKey(nil, of: "ada") == nil)
        #expect(BotChats.openKey(BotChats.key("ada", chatID: nil), of: "ada") == nil)
    }

    /// The roster's sync: a read mark moving for one Bot writes that Bot's box once and leaves the
    /// others untouched, and opening a chat moves the open key between two Bots' boxes only.
    @Test func aChangeWritesOnlyTheBoxesItConcerns() {
        var slots = RowSlots<String, Box>()
        var marks = [BotChats.key("ada", chatID: "1"): t0, BotChats.key("bob", chatID: "1"): t0]
        for name in ["ada", "bob", "cy"] {
            let box = slots.slot(for: name) { Box() }
            box.marks = BotChats.share(of: name, in: marks)
            box.writes = 0
        }
        let old = marks
        marks[BotChats.key("ada", chatID: "1")] = t0.addingTimeInterval(1)
        marks[BotChats.key("ada", chatID: "2")] = t0
        slots.update(\.marks, for: BotChats.bots(movedBetween: old, and: marks)) { BotChats.share(of: $0, in: marks) }
        #expect(slots["ada"]?.writes == 1)
        #expect(slots["ada"]?.marks.count == 2)
        #expect(slots["bob"]?.writes == 0)
        #expect(slots["cy"]?.writes == 0)

        var open: String? = nil
        func move(to key: String?) {
            let previous = open
            open = key
            let bots = [previous, key].compactMap { $0.flatMap(BotChats.parse(key:))?.bot }
            slots.update(\.openKey, for: bots) { BotChats.openKey(open, of: $0) }
        }
        move(to: BotChats.key("ada", chatID: "1"))
        #expect(slots["ada"]?.openKey == BotChats.key("ada", chatID: "1"))
        #expect(slots["bob"]?.writes == 0)
        move(to: BotChats.key("bob", chatID: "1"))
        #expect(slots["ada"]?.openKey == nil)
        #expect(slots["bob"]?.openKey == BotChats.key("bob", chatID: "1"))
        #expect(slots["cy"]?.writes == 0)
        // Another chat of the same Bot: one write, to that Bot.
        let bobWrites = slots["bob"]?.writes ?? 0
        let adaWrites = slots["ada"]?.writes ?? 0
        move(to: BotChats.key("bob", chatID: "2"))
        #expect(slots["bob"]?.writes == bobWrites + 1)
        #expect(slots["ada"]?.writes == adaWrites)
    }

    @Test func observableSlotIsolationCoversProfilePhotoChatsActivityMuteAndConnectivity() {
        var slots = RowSlots<String, ObservedBotSlot>()
        let ada = slots.slot(for: "ada") { ObservedBotSlot() }
        let bob = slots.slot(for: "bob") { ObservedBotSlot() }
        let connection = ObservedConnection()
        connection.setOnline(connected: true, version: nil)

        func observe(_ slot: ObservedBotSlot) -> () -> Int {
            let hits = Mutex(0)
            var lastRead = 0
            func arm() {
                withObservationTracking {
                    _ = slot.profile
                    _ = slot.photo
                    _ = slot.otherChats
                    _ = slot.active
                    _ = slot.working
                    _ = slot.unread
                    _ = slot.isMuted
                    _ = connection.isConnected
                } onChange: {
                    hits.withLock { $0 += 1 }
                }
            }
            arm()
            return {
                let current = hits.withLock { $0 }
                if current > lastRead {
                    lastRead = current
                    arm()
                }
                return current
            }
        }

        let adaHits = observe(ada)
        let bobHits = observe(bob)

        // 1. Profile change on ada hits ada only.
        let adaProfile = BotProfile(json: .object(["name": .string("ada"), "display_name": .string("Ada")]))
        slots.update(\.profile, for: ["ada"]) { _ in adaProfile }
        #expect(adaHits() == 1)
        #expect(bobHits() == 0)

        // 2. Photo change on ada hits ada only.
        slots.update(\.photo, for: ["ada"]) { _ in "avatar-1" }
        #expect(adaHits() == 2)
        #expect(bobHits() == 0)

        // 3. Other chats change on ada hits ada only.
        let chat = BotOtherChat(id: "c1", title: "Papers", startedAt: t0, lastActive: t0)
        slots.update(\.otherChats, for: ["ada"]) { _ in [chat] }
        #expect(adaHits() == 3)
        #expect(bobHits() == 0)

        // 4. Activity change on ada hits ada only.
        slots.update(\.active, for: ["ada"]) { _ in true }
        #expect(adaHits() == 4)
        #expect(bobHits() == 0)

        // 5. Per-key mute change on ada hits ada only.
        slots.update(\.isMuted, for: ["ada"]) { _ in true }
        #expect(adaHits() == 5)
        #expect(bobHits() == 0)

        // 6. Version-only connectivity update invalidates neither Bot.
        connection.setOnline(connected: true, version: "0.23.4")
        #expect(adaHits() == 5)
        #expect(bobHits() == 0)

        // 7. Actual disconnect invalidates both Bots once.
        connection.setOnline(connected: false, version: "0.23.4")
        #expect(adaHits() == 6)
        #expect(bobHits() == 1)
    }

    @Test func restoredTimedMuteSchedulesExpiryAndClearsOnlyExpiredSlot() {
        let relaunch = t0.addingTimeInterval(3_590)
        var restored = MuteList(ends: [
            "bot:ada": t0.addingTimeInterval(3_600), // 10 s remaining on relaunch
            "bot:bob": .distantFuture,
            "bot:expired": t0.addingTimeInterval(100), // already expired before relaunch
        ])
        // Relaunch prunes already-expired entries and still reports the next finite expiry.
        let prunedOnRelaunch = restored.prune(now: relaunch)
        #expect(prunedOnRelaunch)
        #expect(restored.nextEnd(after: relaunch) == t0.addingTimeInterval(3_600))
        #expect(restored.isMuted("bot:ada", now: relaunch))
        #expect(restored.end(of: "bot:ada", now: relaunch) == t0.addingTimeInterval(3_600))
        #expect(!restored.isMuted("bot:expired", now: relaunch))

        var slots = RowSlots<String, ObservedBotSlot>()
        let ada = slots.slot(for: "bot:ada") {
            let s = ObservedBotSlot(); s.isMuted = restored.isMuted("bot:ada", now: relaunch); return s
        }
        let bob = slots.slot(for: "bot:bob") {
            let s = ObservedBotSlot(); s.isMuted = restored.isMuted("bot:bob", now: relaunch); return s
        }
        #expect(ada.isMuted)
        #expect(bob.isMuted)

        // After expiry without another mute action: prune clears bot:ada, updates its slot and menu end, leaves bot:bob muted.
        let afterExpiry = t0.addingTimeInterval(3_601)
        let beforeKeys = Set(restored.ends.keys)
        let prunedOnExpiry = restored.prune(now: afterExpiry)
        #expect(prunedOnExpiry)
        let expired = beforeKeys.subtracting(restored.ends.keys)
        #expect(expired == ["bot:ada"])
        slots.update(\.isMuted, for: expired) { restored.isMuted($0, now: afterExpiry) }
        #expect(!ada.isMuted)
        #expect(restored.end(of: "bot:ada", now: afterExpiry) == nil)
        #expect(bob.isMuted)
        #expect(restored.end(of: "bot:bob", now: afterExpiry) == .distantFuture)
        #expect(restored.nextEnd(after: afterExpiry) == nil)
    }
}
