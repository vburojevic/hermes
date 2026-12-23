import Foundation
import Testing
@testable import HermesKit

@Suite("Saved chats read off the main thread")
struct SavedChatsMergeTests {
    private func session(_ id: String) -> HermesSession { HermesSession(id: id) }

    private func waiting(_ key: String, title: String = "Plan the trip") -> WaitingChat {
        WaitingChat(title: title, sentAt: Date(timeIntervalSince1970: 1_792_000_000), key: key, requestedID: "api_\(key)")
    }

    // MARK: - Now or later

    @Test(.timeLimit(.minutes(1)))
    func aReadStillGoingHasNoContentsUntilItLands() async {
        let (gate, open) = AsyncStream<Void>.makeStream()
        let read = EarlyRead {
            for await _ in gate {}
            return ["a"]
        }
        #expect(read.contents == nil)
        open.finish()
        #expect(await read.value == ["a"])
        // Done now, so the next one to need it takes it at once.
        #expect(read.contents == ["a"])
    }

    @Test func aLateCopyIsForTheAddressItWasReadFor() throws {
        let home = try #require(URL(string: "http://127.0.0.1:18642"))
        let moved = try #require(URL(string: "http://127.0.0.1:18643"))
        #expect(SavedChatsMerge.applies(readFor: home, now: home))
        #expect(!SavedChatsMerge.applies(readFor: home, now: moved))
    }

    // MARK: - The chat list

    @Test func theSavedListShowsUntilTheGatewaysArrives() {
        let list = SavedChatsMerge.list([session("a"), session("b")], hasFetched: false, current: [])
        #expect(list?.sessions.map(\.id) == ["a", "b"])
        #expect(list?.nextOffset == 2)
    }

    @Test func emptyScheduledRunsAreLeftOutButCountForTheNextPage() {
        let emptyRun = HermesSession(id: "cron_1", source: "cron", messageCount: 0)
        #expect(emptyRun.isEmptyScheduledRun)
        let list = SavedChatsMerge.list([session("a"), emptyRun], hasFetched: false, current: [])
        #expect(list?.sessions.map(\.id) == ["a"])
        #expect(list?.nextOffset == 2)
    }

    @Test func aSavedListNeverReplacesANewerOne() {
        let saved = [session("old")]
        // The gateway's list is in, even an empty one.
        #expect(SavedChatsMerge.list(saved, hasFetched: true, current: []) == nil)
        #expect(SavedChatsMerge.list(saved, hasFetched: true, current: [session("new")]) == nil)
        // A chat started before the read landed.
        #expect(SavedChatsMerge.list(saved, hasFetched: false, current: [session("new")]) == nil)
    }

    @Test func noSavedListIsNotAnEmptyOne() {
        #expect(SavedChatsMerge.list(nil, hasFetched: false, current: []) == nil)
        #expect(SavedChatsMerge.list([], hasFetched: false, current: [])
                == SavedChatsMerge.List(sessions: [], nextOffset: 0))
    }

    // MARK: - Waiting chats

    @Test func everySavedWaitingChatJoinsAnEmptyList() {
        let saved = [waiting("waiting-1"), waiting("waiting-2")]
        #expect(SavedChatsMerge.joining(saved, current: []) == saved)
    }

    @Test func aChatStartedMeanwhileStaysAndTheSavedOnesJoinIt() {
        let started = waiting("waiting-new")
        let saved = [waiting("waiting-1"), waiting("waiting-2")]
        #expect(SavedChatsMerge.joining(saved, current: [started]) == saved)
    }

    @Test func aChatChangedMeanwhileIsntBroughtBackAsItWas() {
        // The copy was read after this run saved the chat, and before Hermes took its message.
        var current = waiting("waiting-1")
        current.left(in: "20261023_101500_abc123")
        let saved = [waiting("waiting-1"), waiting("waiting-2")]
        #expect(SavedChatsMerge.joining(saved, current: [current]).map(\.key) == ["waiting-2"])
    }
}
