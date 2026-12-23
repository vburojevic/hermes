import Foundation
import Testing
@testable import HermesKit

/// What Archive and Start Fresh does with the messages on this device
/// (`docs/bots-groups-skills.md` §1.5).
struct FreshStartTests {
    private struct Item: Identifiable, Equatable {
        let id: String
        var note = ""

        init(_ id: String, note: String = "") {
            self.id = id
            self.note = note
        }
    }

    @Test("Edit and resend, answers and Up Next wait while the Bot Chat is archived")
    func holdsWhileArchiving() {
        #expect(FreshStart.holdsSends(isArchiving: true, isOtherChat: false, hasLetGo: false))
        // Before it starts, and after a refusal, the chat sends as usual.
        #expect(!FreshStart.holdsSends(isArchiving: false, isOtherChat: false, hasLetGo: false))
    }

    @Test("The Bot's other chats aren't archived, so they keep sending")
    func otherChatsGoOn() {
        #expect(!FreshStart.holdsSends(isArchiving: true, isOtherChat: true, hasLetGo: false))
    }

    @Test("A chat the new one replaced never sends again")
    func replacedChatStaysHeld() {
        #expect(FreshStart.holdsSends(isArchiving: false, isOtherChat: false, hasLetGo: true))
    }

    @Test("A paused queue moves whole, in order, and stays paused")
    func pausedQueueMoves() {
        let old = [Item("one", note: "spoken"), Item("two"), Item("three")]
        // The new chat read the copy kept on disk, which leaves out what only the old one knew.
        let moved = FreshStart.upNext(from: old, into: [Item("one"), Item("two"), Item("three")], isPaused: true)
        #expect(moved.queue == old)
        #expect(moved.isPaused)
        // Paused, nothing goes by itself in the new chat; the person's Resume sends the first.
        let chat = UpNext.Chat(turnHoldsChat: false, reachable: true, paused: moved.isPaused)
        #expect(UpNext.next(in: moved.queue, chat: chat, isHeld: { _ in false }) == nil)
        #expect(UpNext.resume(moved.queue, turnHoldsChat: false, reachable: true, waitsForChat: false,
                              isEditing: { _ in false }) == .send(old[0]))
    }

    @Test("A queue that wasn't paused goes on in the new chat")
    func runningQueueMoves() {
        let moved = FreshStart.upNext(from: [Item("one")], into: [], isPaused: false)
        #expect(!moved.isPaused)
        let chat = UpNext.Chat(turnHoldsChat: false, reachable: true, paused: moved.isPaused)
        #expect(UpNext.next(in: moved.queue, chat: chat, isHeld: { _ in false }) == Item("one"))
    }

    @Test("What the new chat was given meanwhile goes last, and a removed message stays removed")
    func mergesWhatTheNewChatHas() {
        let moved = FreshStart.upNext(from: [Item("two")], into: [Item("one"), Item("two"), Item("late")],
                                      removed: ["one"], isPaused: false)
        #expect(moved.queue == [Item("two"), Item("late")])
    }

    @Test("An empty queue leaves no pause behind to hold the new chat's messages")
    func emptyQueueIsNotPaused() {
        let moved = FreshStart.upNext(from: [Item](), into: [Item("late")], isPaused: true)
        #expect(moved.queue == [Item("late")])
        #expect(!moved.isPaused)
    }
}
