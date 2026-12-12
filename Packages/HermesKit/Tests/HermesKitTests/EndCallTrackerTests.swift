import Testing
@testable import HermesKit

// The tracker's calls mutate it, and #expect can't call a mutating member, so each result is
// named before it's checked.
@Suite("A call ending by voice")
struct EndCallTrackerTests {
    @Test func aSettledClosingEndsTheCall() {
        var tracker = EndCallTracker()
        let starts = tracker.settled("Bye for now.", overBot: false, enabled: true)
        #expect(starts)
        #expect(tracker.isEnding)
        let ends = tracker.confirm(tracker.generation)
        #expect(ends)
    }

    @Test func theSettingOffNeverEndsIt() {
        var tracker = EndCallTracker()
        let starts = tracker.settled("Hang up.", overBot: false, enabled: false)
        #expect(!starts)
        #expect(!tracker.isEnding)
        let ends = tracker.confirm(tracker.generation)
        #expect(!ends)
    }

    @Test func wordsHeardWhileTheBotSpeaksNeverEndIt() {
        // Its own goodbye, echoed back, or a fragment said over it.
        var tracker = EndCallTracker()
        let starts = tracker.settled("Goodbye.", overBot: true, enabled: true)
        #expect(!starts)
        #expect(!tracker.isEnding)
    }

    @Test func aRequestIsNeverAClosing() {
        var tracker = EndCallTracker()
        let negation = tracker.settled("Don't hang up yet.", overBot: false, enabled: true)
        let question = tracker.settled("How do I end a call?", overBot: false, enabled: true)
        #expect(!negation)
        #expect(!question)
        #expect(!tracker.isEnding)
    }

    @Test func theRestOfALateTranscriptCallsItOff() {
        // GPT-Live started answering when only "Thanks, bye." had been transcribed.
        var tracker = EndCallTracker()
        let starts = tracker.settled("Thanks, bye.", overBot: false, enabled: true)
        #expect(starts)
        let generation = tracker.generation
        tracker.transcribed(" Actually wait,")
        tracker.transcribed(" check my calen")
        tracker.transcribed("dar first.")
        let ends = tracker.confirm(generation)
        #expect(!ends)
        #expect(!tracker.isEnding)
    }

    @Test func moreClosingWordsKeepIt() {
        var tracker = EndCallTracker()
        let starts = tracker.settled("Thanks, bye.", overBot: false, enabled: true)
        #expect(starts)
        tracker.transcribed(" Bye")
        tracker.transcribed(" bye.")
        let ends = tracker.confirm(tracker.generation)
        #expect(ends)
    }

    @Test func aRequestPassedOnWhileEndingCallsItOffAndGoesAhead() {
        var tracker = EndCallTracker()
        let starts = tracker.settled("Thanks, bye.", overBot: false, enabled: true)
        #expect(starts)
        let generation = tracker.generation
        let dropped = tracker.another("Thanks, bye. Actually wait, check my calendar first.")
        #expect(!dropped)
        #expect(!tracker.isEnding)
        let ends = tracker.confirm(generation)
        #expect(!ends)
    }

    @Test func aClosingPassedOnWhileEndingIsDropped() {
        var tracker = EndCallTracker()
        let starts = tracker.settled("Thanks, bye.", overBot: false, enabled: true)
        #expect(starts)
        let sameTurn = tracker.another("Thanks, bye.")
        let goodbye = tracker.another("Goodbye.")
        #expect(sameTurn)
        #expect(goodbye)
        let ends = tracker.confirm(tracker.generation)
        #expect(ends)
    }

    @Test func anotherTurnIsOrdinaryWhenNotEnding() {
        var tracker = EndCallTracker()
        let dropped = tracker.another("Bye.")
        #expect(!dropped)
        #expect(!tracker.isEnding)
    }

    @Test func anOldWaitEndsNothing() {
        var tracker = EndCallTracker()
        let first = tracker.settled("Bye.", overBot: false, enabled: true)
        #expect(first)
        let firstGeneration = tracker.generation
        tracker.cancel()
        let second = tracker.settled("Hang up.", overBot: false, enabled: true)
        #expect(second)
        let oldEnds = tracker.confirm(firstGeneration)
        #expect(!oldEnds)
        #expect(tracker.isEnding)
        let ends = tracker.confirm(tracker.generation)
        #expect(ends)
    }

    @Test func theBotsNameCanBeSaid() {
        var tracker = EndCallTracker(names: ["Nova"])
        let starts = tracker.settled("Bye, Nova.", overBot: false, enabled: true)
        #expect(starts)
    }
}
