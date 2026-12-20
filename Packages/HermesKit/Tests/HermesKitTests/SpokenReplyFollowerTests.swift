import Foundation
import Testing
@testable import HermesKit

@Suite("Which reply a call takes up")
struct SpokenReplyFollowerTests {
    private func turn(_ id: String, _ answer: String, _ state: AssistantTurn.State = .complete) -> AssistantTurn {
        AssistantTurn(id: id, answer: answer, state: state)
    }

    /// A look at the chat: `live` is also the newest reply while there is one.
    private func look(live: AssistantTurn? = nil, latest: AssistantTurn? = nil, working: Bool = false, sent: Int, redirects: Int = 0, before: String? = nil) -> SpokenReplyFollower.Look {
        SpokenReplyFollower.Look(live: live, latest: latest ?? live, isWorking: working, sentTurns: sent, redirects: redirects, latestBeforeSent: before)
    }

    @Test func aFastReplyThatSettlesBeforeAnyLiveLookIsRead() {
        // The turn started and finished between two looks: only its stored row is ever seen.
        var follower = SpokenReplyFollower(knownTurns: ["a1"])
        let step = follower.follow(look(latest: turn("r2", "It is 18 degrees."), sent: 1, before: "a1"))
        #expect(step.adopted)
        #expect(step.sentences.map(\.text) == ["It is 18 degrees."])
        #expect(step.finished)
        #expect(!follower.isAwaiting)
        // The same row on a later look isn't read again.
        #expect(follower.follow(look(latest: turn("r2", "It is 18 degrees."), sent: 1, before: "a1")).sentences.isEmpty)
    }

    @Test func aRowAlreadyThereIsNotTakenForTheReply() {
        // Sent, but the newest row is still the previous reply: wait for the new one.
        var follower = SpokenReplyFollower(knownTurns: ["a1"])
        let early = follower.follow(look(latest: turn("a1", "Old answer."), sent: 1, before: "a1"))
        #expect(!early.adopted)
        #expect(follower.expectedReplies == 1)
        let reply = follower.follow(look(live: turn("live-2", "New answer.", .streaming), working: true, sent: 1, before: "a1"))
        #expect(reply.adopted)
    }

    @Test func anEmptyLiveCompletionStillReadsTheSavedReply() {
        var follower = SpokenReplyFollower(knownTurns: ["previous"])
        let previous = turn("previous", "An earlier answer.")
        _ = follower.follow(look(live: turn("live-1", "", .streaming), working: true, sent: 1, before: previous.id))

        let empty = follower.follow(look(live: turn("live-1", ""), sent: 1, before: previous.id))
        #expect(empty.sentences.isEmpty)
        #expect(!empty.finished)
        #expect(!follower.isAwaiting)
        #expect(follower.follow(look(latest: previous, sent: 1, before: previous.id)).sentences.isEmpty)

        // The gateway can show the recovered answer as another live row before saving it.
        let replacement = follower.follow(look(live: turn("live-recovered", "Here is the saved reply."), sent: 1, before: previous.id))
        #expect(replacement.sentences.isEmpty)
        #expect(!replacement.finished)

        let saved = look(latest: turn("saved-1", "Here is the saved reply."), sent: 1, before: previous.id)
        let recovered = follower.follow(saved)
        #expect(recovered.sentences.map(\.text) == ["Here is the saved reply."])
        #expect(recovered.finished)
        #expect(follower.follow(saved).sentences.isEmpty)
    }

    @Test func anEmptyLiveCompletionKeepsTheSentencesAlreadyQueued() {
        var follower = SpokenReplyFollower()
        let streaming = follower.follow(look(live: turn("live-1", "Already read. The", .streaming), working: true, sent: 1))
        #expect(streaming.sentences.map(\.text) == ["Already read."])
        _ = follower.follow(look(live: turn("live-1", ""), sent: 1))
        let recovered = follower.follow(look(latest: turn("saved-1", "Already read. The rest."), sent: 1))
        #expect(recovered.sentences.map(\.text) == ["The rest."])
    }

    @Test func anUnrecoveredEmptyReplyDoesNotHoldUpTheNextTurn() {
        var follower = SpokenReplyFollower()
        _ = follower.follow(look(live: turn("live-1", ""), sent: 1))
        let next = follower.follow(look(latest: turn("saved-2", "A new reply."), sent: 2, before: "live-1"))
        #expect(next.adopted)
        #expect(next.sentences.map(\.text) == ["A new reply."])
        #expect(next.finished)
    }

    @Test func anEmptyStoppedTurnStillFinishes() {
        var follower = SpokenReplyFollower()
        let stopped = follower.follow(look(live: turn("live-1", "", .stopped), sent: 1))
        #expect(stopped.finished)
        #expect(stopped.sentences.isEmpty)
        #expect(!follower.isAwaiting)
    }

    @Test func consecutiveRepliesAreEachReadOnce() {
        var follower = SpokenReplyFollower(knownTurns: ["a0"])
        var said: [String] = []
        let looks = [
            look(live: turn("live-1", "One. Two", .streaming), working: true, sent: 1, before: "a0"),
            look(live: turn("live-1", "One. Two.", .complete), sent: 1, before: "a0"),
            // The finished reply settles as its stored row: the same reply, nothing new to read.
            look(latest: turn("s1", "One. Two."), sent: 1, before: "a0"),
            look(live: turn("live-2", "Three.", .streaming), working: true, sent: 2, before: "s1"),
            look(live: turn("live-2", "Three. Four.", .complete), sent: 2, before: "s1"),
            look(latest: turn("s2", "Three. Four."), sent: 2, before: "s1"),
        ]
        var starts: [String] = []
        for next in looks {
            let sentences = follower.follow(next).sentences
            said += sentences.map(\.text)
            starts += sentences.filter(\.startsReply).map(\.text)
        }
        #expect(said == ["One.", "Two.", "Three.", "Four."])
        #expect(starts == ["One.", "Three."])
        #expect(!follower.isAwaiting)
    }

    @Test func aRedirectMidReplyReadsTheNewTurnFromItsStart() {
        var follower = SpokenReplyFollower(knownTurns: [])
        let first = follower.follow(look(live: turn("live-1", "Looking at the NAS. It", .streaming), working: true, sent: 1))
        #expect(first.sentences.map(\.text) == ["Looking at the NAS."])
        // The person's follow-up redirected the turn: the reply goes on in a new live turn.
        let redirected = follower.follow(look(live: turn("live-2", "Checking the backups instead. The", .streaming), working: true, sent: 1, redirects: 1))
        #expect(!redirected.adopted)
        #expect(redirected.sentences.map(\.text) == ["Checking the backups instead."])
        #expect(redirected.sentences.first?.startsReply == true)
        #expect(follower.reply?.trackedTurnID == "live-2")
    }

    @Test func aRedirectWithNothingBeingReadIsReadAsAReply() {
        var follower = SpokenReplyFollower(knownTurns: ["a0"])
        _ = follower.follow(look(live: turn("live-1", "First. Second", .streaming), working: true, sent: 1, before: "a0"))
        follower.bargedIn()
        #expect(follower.expectedReplies == 0)
        let step = follower.follow(look(live: turn("live-2", "Here is the new plan. First", .streaming), working: true, sent: 1, redirects: 1, before: "a0"))
        #expect(step.adopted)
        #expect(step.sentences.map(\.text) == ["Here is the new plan."])
    }

    @Test func aReplyTalkedOverIsNeverReadWhenItsRowSettlesBeforeTheNextSend() {
        var follower = SpokenReplyFollower(knownTurns: ["a0"])
        _ = follower.follow(look(live: turn("live-1", "A long answer. That goes", .streaming), working: true, sent: 1, before: "a0"))
        follower.bargedIn()
        // The stopped turn is still the live row, then settles under its stored id.
        #expect(!follower.follow(look(live: turn("live-1", "A long answer. That goes", .stopped), sent: 1, before: "a0")).adopted)
        #expect(!follower.follow(look(latest: turn("s1", "A long answer. That goes", .stopped), sent: 1, before: "a0")).adopted)
        // The person's next turn: its reply, not the stopped one, is read.
        let next = follower.follow(look(live: turn("live-2", "Sure. One", .streaming), working: true, sent: 2, before: "s1"))
        #expect(next.adopted)
        #expect(next.sentences.map(\.text) == ["Sure."])
    }

    @Test func aReplyTalkedOverIsNeverReadWhenItsRowSettlesWithTheNextSend() {
        // The stopped row settling and the next send land between the same two looks. The
        // stopped row was the newest when the turn went, so it never answers it, even when the
        // look has no live turn (the new turn ended without a row of its own).
        var follower = SpokenReplyFollower(knownTurns: ["a0"])
        _ = follower.follow(look(live: turn("live-1", "A long answer. That goes", .streaming), working: true, sent: 1, before: "a0"))
        follower.bargedIn()
        let stale = follower.follow(look(latest: turn("s1", "A long answer. That goes", .stopped), sent: 2, before: "s1"))
        #expect(!stale.adopted)
        #expect(stale.sentences.isEmpty)
        #expect(follower.expectedReplies == 1)
        let next = follower.follow(look(live: turn("live-2", "Sure.", .complete), sent: 2, before: "s1"))
        #expect(next.adopted)
        #expect(next.sentences.map(\.text) == ["Sure."])
    }

    @Test func aReplyTalkedOverWhileStillLiveWhenTheNextTurnGoesIsNeverRead() {
        // The next turn went while the stopped one was still the live row: its stored row
        // arrives behind the new turn, which is the newest reply from then on.
        var follower = SpokenReplyFollower(knownTurns: ["a0"])
        _ = follower.follow(look(live: turn("live-1", "A long answer. That goes", .streaming), working: true, sent: 1, before: "a0"))
        follower.bargedIn()
        var said: [String] = []
        for next in [
            look(live: turn("live-2", "Sure", .streaming), working: true, sent: 2, before: "live-1"),
            look(live: turn("live-2", "Sure.", .complete), sent: 2, before: "live-1"),
            look(latest: turn("s2", "Sure."), sent: 2, before: "live-1"),
        ] { said += follower.follow(next).sentences.map(\.text) }
        #expect(said == ["Sure."])
    }

    @Test func aRowThatSettlesWhileNothingIsAwaitedBecomesKnown() {
        var follower = SpokenReplyFollower(knownTurns: [])
        _ = follower.follow(look(latest: turn("s9", "Something from elsewhere."), sent: 0))
        #expect(follower.isKnown("s9"))
        #expect(!follower.isAwaiting)
    }

    @Test func aCallThatStartsWhileHermesWorksReadsThatReply() {
        let running = turn("live-1", "Almost done", .streaming)
        var follower = SpokenReplyFollower(knownTurns: ["a0"], live: running, isWorking: true, sentTurns: 3)
        #expect(follower.expectedReplies == 1)
        let step = follower.follow(look(live: turn("live-1", "Almost done. Here it is.", .complete), sent: 3))
        #expect(step.adopted)
        #expect(step.sentences.map(\.text) == ["Almost done.", "Here it is."])
    }

    @Test func aCallThatStartsAfterAReplyFinishedDoesNotReadIt() {
        let finished = turn("live-1", "Done already.", .complete)
        var follower = SpokenReplyFollower(knownTurns: ["a0"], live: finished, isWorking: false, sentTurns: 3)
        #expect(follower.isKnown("live-1"))
        #expect(!follower.follow(look(live: finished, sent: 3)).adopted)
        #expect(!follower.isAwaiting)
    }

    @Test func aFailedReplyReadsItsError() {
        var follower = SpokenReplyFollower(knownTurns: [])
        let step = follower.follow(look(latest: turn("s1", "", .failed("The model is overloaded.")), sent: 1))
        #expect(step.sentences.map(\.text) == ["The model is overloaded."])
        #expect(step.finished)
    }

    @Test func repliesRealtimeReadsAreNotAwaited() {
        var follower = SpokenReplyFollower(knownTurns: [])
        follower.countSends(look(live: turn("live-1", "Result.", .streaming), working: true, sent: 1))
        #expect(follower.expectedReplies == 1)
        follower.forgetExpected()
        follower.markKnown("live-1")
        #expect(!follower.follow(look(live: turn("live-1", "Result.", .complete), sent: 1)).adopted)
        #expect(!follower.isAwaiting)
    }
}
