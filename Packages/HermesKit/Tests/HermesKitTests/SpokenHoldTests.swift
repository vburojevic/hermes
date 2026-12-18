import HermesMarkdown
import Testing
@testable import HermesKit

@Suite("What waits while the player stops")
struct SpokenHoldTests {
    private func sentences(_ texts: String...) -> [SpokenSentence] {
        texts.map { SpokenSentence(text: $0, block: 0, range: 0..<0) }
    }

    @Test func sentencesAreReadAtOnceWhenNothingStops() {
        var hold = SpokenHold()
        let now = hold.enqueue(sentences("One."))
        let done = hold.finishInput()
        #expect(now.map(\.text) == ["One."])
        #expect(done && hold.inputDone)
    }

    /// A barge-in raises the hold before the session lets go of the reply: the next reply's first
    /// sentences, queued before the fade even starts, wait for it instead of being wiped with the
    /// reply talked over.
    @Test func aReplyQueuedBetweenABargeInAndItsFadeIsHeldNotWiped() {
        var hold = SpokenHold()
        _ = hold.enqueue(sentences("Old reply."))
        hold.beginStop()
        let now = hold.enqueue(sentences("New reply.", "Second."))
        #expect(now.isEmpty)
        #expect(hold.held.map(\.text) == ["New reply.", "Second."])
        let released = hold.endStop()
        #expect(released?.sentences.map(\.text) == ["New reply.", "Second."])
        #expect(released?.inputDone == false)
        #expect(hold.held.isEmpty && !hold.isHolding)
    }

    @Test func aStopForgetsThatTheOldReplyWasAllQueued() {
        var hold = SpokenHold()
        _ = hold.finishInput()
        hold.beginStop()
        #expect(!hold.inputDone)
        let released = hold.endStop()
        #expect(released?.sentences.isEmpty == true)
        #expect(!hold.inputDone)
    }

    @Test func aReplyFinishedDuringTheStopFinishesAfterIt() {
        var hold = SpokenHold()
        hold.beginStop()
        _ = hold.enqueue(sentences("Short."))
        let doneNow = hold.finishInput()
        #expect(!doneNow && !hold.inputDone)
        let released = hold.endStop()
        #expect(released?.sentences.map(\.text) == ["Short."])
        #expect(released?.inputDone == true && hold.inputDone)
    }

    @Test func sentencesAfterAHeldFinishReopenTheInput() {
        var hold = SpokenHold()
        hold.beginStop()
        _ = hold.finishInput()
        _ = hold.enqueue(sentences("More."))
        let released = hold.endStop()
        #expect(released?.inputDone == false)
    }

    @Test func nothingIsReadUntilTheLastStopIsDone() {
        var hold = SpokenHold()
        hold.beginStop()
        hold.beginStop()
        _ = hold.enqueue(sentences("Waits."))
        let first = hold.endStop()
        #expect(first == nil && hold.isHolding)
        let last = hold.endStop()
        #expect(last?.sentences.map(\.text) == ["Waits."])
    }

    /// An engine restart reads again from the sentence that was playing, ahead of what Talk
    /// queued meanwhile, and a reply already all queued still finishes.
    @Test func aRestartReadsTheRestAheadOfWhatCameMeanwhile() {
        var hold = SpokenHold()
        _ = hold.enqueue(sentences("A.", "B.", "C."))
        _ = hold.finishInput()
        let restarted = hold.restart(remaining: sentences("B.", "C."))
        #expect(restarted)
        #expect(!hold.inputDone)
        _ = hold.enqueue(sentences("Next reply."))
        _ = hold.finishInput()
        hold.beginStop() // the stop the restart runs
        #expect(hold.endStop() == nil)
        let released = hold.endStop()
        #expect(released?.sentences.map(\.text) == ["B.", "C.", "Next reply."])
        #expect(released?.inputDone == true)
    }

    @Test func aRestartOfAReplyStillBeingWrittenDoesNotFinishIt() {
        var hold = SpokenHold()
        _ = hold.enqueue(sentences("A.", "B."))
        let restarted = hold.restart(remaining: sentences("B."))
        #expect(restarted)
        let released = hold.endStop()
        #expect(released?.sentences.map(\.text) == ["B."])
        #expect(released?.inputDone == false)
    }

    /// A route change during a barge-in's fade-out must not put the reply being stopped back into
    /// the held queue: only what was queued for the next reply waits for the fade.
    @Test func aRestartDuringABargeInStopNeverResurrectsTheOldReply() {
        var hold = SpokenHold()
        _ = hold.enqueue(sentences("Old reply.", "Still old."))
        hold.beginStop()
        _ = hold.enqueue(sentences("New reply."))
        let restarted = hold.restart(remaining: sentences("Old reply.", "Still old."))
        #expect(!restarted)
        let released = hold.endStop()
        #expect(released?.sentences.map(\.text) == ["New reply."])
        #expect(released?.inputDone == false)
    }

    /// Two engine restarts firing before the first stop clears the queue only hold the remaining
    /// sentences once.
    @Test func backToBackRestartsNeverDuplicateSentences() {
        var hold = SpokenHold()
        _ = hold.enqueue(sentences("A.", "B.", "C."))
        _ = hold.finishInput()
        let first = hold.restart(remaining: sentences("B.", "C."))
        let second = hold.restart(remaining: sentences("B.", "C."))
        #expect(first && !second)
        hold.beginStop() // the stop the first restart runs
        #expect(hold.endStop() == nil)
        let released = hold.endStop()
        #expect(released?.sentences.map(\.text) == ["B.", "C."])
        #expect(released?.inputDone == true)
    }

    @Test func lettingThePlayerGoDropsWhatWaits() {
        var hold = SpokenHold()
        hold.beginStop()
        _ = hold.enqueue(sentences("Gone."))
        _ = hold.finishInput()
        hold.reset()
        let released = hold.endStop()
        #expect(released?.sentences.isEmpty == true)
        #expect(released?.inputDone == false)
    }

    @Test func finishingClearsTheInputDone() {
        var hold = SpokenHold()
        _ = hold.finishInput()
        hold.finished()
        #expect(!hold.inputDone)
    }
}
