import Foundation
@testable import HermesKit
import Testing

/// A hidden Bot counts like a muted one: never on the app icon or Dock badge, never in the Bots
/// count, and not for the service extension or the plugin either (`docs/notifications.md` §2 Badge).
@Suite("Badge scope")
struct BadgeScopeTests {
    /// What the person saw: an icon saying 1 with no unread chat in the list. A Bot folded under
    /// "Hidden · 1" had news; the badge counted it, though only its folded row showed it.
    @Test func aHiddenBotsNewsStaysOffTheBadge() {
        let hidden: Set<String> = ["scout"]
        let rows = ["bot:scout", "bot:ops", "chat_a", "group:crew"]
        let counted = rows.filter { BadgeScope.counts($0, isUnread: true, open: nil, isMuted: false, hiddenBots: hidden) }
        #expect(counted == ["bot:ops", "chat_a", "group:crew"])
        // Shown in the roster again, it counts at the next update.
        #expect(BadgeScope.counts("bot:scout", isUnread: true, open: nil, isMuted: false, hiddenBots: []))
    }

    /// The rest of the rule as it was: read, on screen or muted rows never count.
    @Test func readOpenAndMutedRowsDontCount() {
        #expect(!BadgeScope.counts("chat_a", isUnread: false, open: nil, isMuted: false, hiddenBots: []))
        #expect(!BadgeScope.counts("chat_a", isUnread: true, open: "chat_a", isMuted: false, hiddenBots: []))
        #expect(!BadgeScope.counts("bot:ops", isUnread: true, open: nil, isMuted: true, hiddenBots: []))
        // A chat whose session id happens to look like a hidden Bot's name is no Bot.
        #expect(BadgeScope.counts("scout", isUnread: true, open: nil, isMuted: false, hiddenBots: ["scout"]))
    }

    /// What the person saw: on iPhone, a group chat they had opened and backed out of showed no
    /// count while its Bots talked on. Backed out of, it stays selected under the list but isn't
    /// open (no open key), so its row shows its news like every other row.
    @Test func aChatBackedOutOfShowsItsCount() {
        #expect(BadgeScope.rowBadge(.count(4), key: "group:crew", open: nil) == .count(4))
        #expect(BadgeScope.rowBadge(.count(2), key: "bot:ops", open: nil) == .count(2))
        #expect(BadgeScope.rowBadge(.dot, key: "chat_a", open: nil) == .dot)
        // Another chat open on iPad or the Mac leaves it alone too.
        #expect(BadgeScope.rowBadge(.count(4), key: "group:crew", open: "chat_a") == .count(4))
    }

    /// The open chat is read as it's shown, so its row never says it's new.
    @Test func theOpenChatsRowShowsNoBadge() {
        #expect(BadgeScope.rowBadge(.count(4), key: "group:crew", open: "group:crew") == .none)
        #expect(BadgeScope.rowBadge(.dot, key: "chat_a", open: "chat_a") == .none)
    }

    /// What the person saw: on iPhone, a reply that came after they went back to the list was read
    /// on arrival, so its chat's row never showed it. The transcript stays alive under the list;
    /// only the open chat's transcript reads.
    @Test func onlyTheOpenChatReadsWhatComesIn() {
        #expect(!BadgeScope.readsAsShown("chat_a", open: nil))
        #expect(!BadgeScope.readsAsShown("bot:ops", open: nil))
        #expect(!BadgeScope.readsAsShown("chat_a", open: "chat_b"))
        #expect(BadgeScope.readsAsShown("chat_a", open: "chat_a"))
        #expect(BadgeScope.readsAsShown("bot:ops", open: "bot:ops"))
        // The new-chat draft has no key and nothing to read.
        #expect(!BadgeScope.readsAsShown(nil, open: nil))
    }

    /// The extension and the plugin's away count never take a hidden Bot's chat: its replies are
    /// delivered as before, and count nowhere.
    @Test func aHiddenBotsChatIsntCountable() {
        let botChats = ["s_ops": "ops", "s_scout": "scout", "s_scout_root": "scout"]
        #expect(BadgeScope.countedBotChats(botChats, hiddenBots: ["scout"]) == ["s_ops": "ops"])
        #expect(BadgeScope.countedBotChats(botChats, hiddenBots: []) == botChats)
    }

    /// What the person saw: a reply in the chat left open on the Mac behind other apps (or on the
    /// iPhone before it locked) never reached the Dock or the icon, and its row stayed clear. Only
    /// a chat someone can be reading is left out; the rest of the time it counts like any other.
    @Test func aChatLeftOpenOutOfFrontCountsItsNews() {
        let away = BadgeScope.reading(open: "chat_a", inFront: false)
        #expect(away == nil)
        #expect(BadgeScope.counts("chat_a", isUnread: true, open: away, isMuted: false, hiddenBots: []))
        #expect(BadgeScope.counts("bot:ops", isUnread: true, open: BadgeScope.reading(open: "bot:ops", inFront: false),
                                  isMuted: false, hiddenBots: []))

        let reading = BadgeScope.reading(open: "chat_a", inFront: true)
        #expect(reading == "chat_a")
        #expect(!BadgeScope.counts("chat_a", isUnread: true, open: reading, isMuted: false, hiddenBots: []))
        #expect(BadgeScope.counts("chat_b", isUnread: true, open: reading, isMuted: false, hiddenBots: []))
        #expect(BadgeScope.reading(open: nil, inFront: true) == nil)
    }

    /// What the person saw: a chat read with 3 new replies, then one more came; the row and the
    /// badge said 3 until it was counted again. A count stands only for the read mark it was
    /// counted from.
    @Test func aCountFromAnEarlierReadDoesntStand() {
        let read = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(BadgeScope.lastCount(3, countedSince: read.timeIntervalSince1970, readSince: read) == 3)
        #expect(BadgeScope.lastCount(0, countedSince: read.timeIntervalSince1970, readSince: read) == 0)
        #expect(BadgeScope.lastCount(3, countedSince: read.timeIntervalSince1970 - 60, readSince: read) == nil)
    }

    /// Grouping `botChats` by Bot name once produces the exact same sorted alias lists as the old
    /// per-Bot `botChats.filter { $0.value == name }.keys.sorted()` scan across empty rosters,
    /// single-alias Bots, multi-alias Bots, and missing Bots.
    @Test func botSessionIDsByBotMatchesPerBotFilterAndSortsAliases() {
        #expect(BadgeScope.botSessionIDsByBot([:]).isEmpty)

        let botChats: [String: String] = [
            "sess_z": "ops",
            "sess_2": "ops",
            "sess_10": "ops",
            "Sess_A": "ops",
            "sess_only": "solo",
            "conv_open_2": "research",
            "conv_root_1": "research",
            "conv_resolved_3": "research",
        ]
        let grouped = BadgeScope.botSessionIDsByBot(botChats)

        let botsToCheck = ["ops", "solo", "research", "missing"]
        for bot in botsToCheck {
            let expected = botChats.filter { $0.value == bot }.keys.sorted()
            #expect((grouped[bot] ?? []) == expected)
        }
        #expect(grouped["ops"] == ["Sess_A", "sess_10", "sess_2", "sess_z"])
        #expect(grouped["solo"] == ["sess_only"])
        #expect(grouped["research"] == ["conv_open_2", "conv_resolved_3", "conv_root_1"])
        #expect(grouped["missing"] == nil)
    }

    /// Snapshots with no accepted `bot:` keys never touch `botChats`; snapshots with any number of
    /// accepted `bot:` keys read and group `botChats` exactly once.
    @Test func botSessionIDsForAcceptedKeysSkipsWithoutBotKeysAndReadsOnceWithBotKeys() {
        let botChats: [String: String] = [
            "s_ops_b": "ops",
            "s_ops_a": "ops",
            "s_scout": "scout",
        ]

        // Empty snapshot: never reads `botChats`.
        var emptyFetches = 0
        let emptyResult = BadgeScope.botSessionIDsByBot(forAcceptedKeys: []) {
            emptyFetches += 1
            return botChats
        }
        #expect(emptyFetches == 0)
        #expect(emptyResult.isEmpty)

        // Direct chats and group rooms only (including keys containing "bot:" mid-string): never reads `botChats`.
        var nonBotFetches = 0
        let nonBotResult = BadgeScope.botSessionIDsByBot(
            forAcceptedKeys: ["chat_1", "chat_2", "group:crew", "group:bot:ops", "my-bot:chat", "robot:1"]
        ) {
            nonBotFetches += 1
            return botChats
        }
        #expect(nonBotFetches == 0)
        #expect(nonBotResult.isEmpty)

        // Mixed snapshot with multiple `bot:` keys: reads `botChats` exactly once.
        var mixedFetches = 0
        let mixedKeys = ["bot:missing", "bot:ops", "bot:scout", "chat_1", "group:crew"]
        let mixedResult = BadgeScope.botSessionIDsByBot(forAcceptedKeys: mixedKeys) {
            mixedFetches += 1
            return botChats
        }
        #expect(mixedFetches == 1)
        #expect(mixedResult["ops"] == ["s_ops_a", "s_ops_b"])
        #expect(mixedResult["scout"] == ["s_scout"])
        #expect(mixedResult["missing"] == nil)
    }

    /// Assembling unread badge lists for a large Bot roster scales linearly with roster size (one
    /// `botChats` pass + O(1) lookup per Bot key) rather than quadratically (`O(K * B)`).
    @Test func botSessionIDsByBotScalesLinearlyWithLargeRoster() {
        struct RosterFixture {
            let botChats: [String: String]
            let acceptedKeys: [String]
            let botCount: Int
        }

        func makeFixture(botCount: Int) -> RosterFixture {
            var botChats: [String: String] = [:]
            botChats.reserveCapacity(botCount * 3)
            var keys: [String] = []
            keys.reserveCapacity(botCount + botCount / 2)
            for i in 0..<botCount {
                let name = String(format: "bot-%04d", i)
                botChats["sess-root-\(i)"] = name
                botChats["sess-resolved-\(i)"] = name
                botChats["sess-open-\(i)"] = name
                keys.append("bot:\(name)")
            }
            for i in 0..<(botCount / 4) {
                keys.append("direct-\(i)")
                keys.append("group:room-\(i)")
            }
            keys.sort()
            return RosterFixture(botChats: botChats, acceptedKeys: keys, botCount: botCount)
        }

        // 1. Deterministic entry-visit linearity across proportional roster sizes (200, 400, 1000).
        func measureVisits(botCount: Int) -> Int {
            let fixture = makeFixture(botCount: botCount)
            var fetches = 0
            var visits = 0
            let grouped = BadgeScope.botSessionIDsByBot(
                forAcceptedKeys: fixture.acceptedKeys,
                botChats: {
                    fetches += 1
                    return fixture.botChats
                },
                visitedEntries: &visits
            )
            #expect(fetches == 1)
            #expect(grouped.count == botCount)
            for i in 0..<botCount {
                let name = String(format: "bot-%04d", i)
                #expect(grouped[name] == ["sess-open-\(i)", "sess-resolved-\(i)", "sess-root-\(i)"])
            }
            return visits
        }

        let visits200 = measureVisits(botCount: 200)
        let visits400 = measureVisits(botCount: 400)
        let visits1000 = measureVisits(botCount: 1_000)
        #expect(visits200 == 200 * 3)
        #expect(visits400 == visits200 * 2)
        #expect(visits1000 == visits200 * 5)

        // 2. Black-box public-API scaling bound: compare 16 snapshots of 100 Bots (1,600 Bots /
        // 4,800 session entries total) against 1 snapshot of 1,600 Bots (1,600 Bots / 4,800
        // session entries total). Linear grouping + O(1) lookup yields a ~1x–2x ratio, while
        // quadratic per-Bot filtering (`botChats.filter { $0.value == name }`) yields ~16x and
        // fails the < 6.0 bound.
        let smallFixture = makeFixture(botCount: 100)
        let largeFixture = makeFixture(botCount: 1_600)
        let scaleFactor = 16

        func assembleIDCount(_ fixture: RosterFixture) -> Int {
            let grouped = BadgeScope.botSessionIDsByBot(forAcceptedKeys: fixture.acceptedKeys) {
                fixture.botChats
            }
            var totalIDs = 0
            for key in fixture.acceptedKeys where key.hasPrefix("bot:") {
                let name = String(key.dropFirst(4))
                totalIDs += (grouped[name] ?? []).count
            }
            return totalIDs
        }

        // Warm caches/allocators before timing.
        #expect(assembleIDCount(smallFixture) == smallFixture.botCount * 3)
        #expect(assembleIDCount(largeFixture) == largeFixture.botCount * 3)

        let clock = ContinuousClock()
        var bestSmallBatch = Duration.seconds(60)
        var bestLargeSingle = Duration.seconds(60)
        for _ in 0..<5 {
            let smallElapsed = clock.measure {
                var total = 0
                for _ in 0..<scaleFactor {
                    total += assembleIDCount(smallFixture)
                }
                #expect(total == smallFixture.botCount * 3 * scaleFactor)
            }
            if smallElapsed < bestSmallBatch { bestSmallBatch = smallElapsed }

            let largeElapsed = clock.measure {
                #expect(assembleIDCount(largeFixture) == largeFixture.botCount * 3)
            }
            if largeElapsed < bestLargeSingle { bestLargeSingle = largeElapsed }
        }

        func nanoseconds(_ duration: Duration) -> Double {
            let (seconds, attoseconds) = duration.components
            return Double(seconds) * 1_000_000_000.0 + Double(attoseconds) / 1_000_000_000.0
        }
        let growthRatio = nanoseconds(bestLargeSingle) / max(1.0, nanoseconds(bestSmallBatch))
        #expect(growthRatio < 6.0)
    }
}
