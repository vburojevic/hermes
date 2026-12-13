import Foundation
import Testing
@testable import HermesKit

@Suite("Talk's working sound")
struct WorkingCueTests {
    private let working = WorkingCue.Moment(isEnabled: true, isWorking: true)

    /// The sounds over `seconds`, checked every 0.1 s.
    private func sounds(_ cue: inout WorkingCue, _ moment: (TimeInterval) -> WorkingCue.Moment, from start: TimeInterval = 0, for seconds: TimeInterval) -> [(TimeInterval, WorkingCue.Sound)] {
        var played: [(TimeInterval, WorkingCue.Sound)] = []
        for step in 0...Int((seconds * 10).rounded()) {
            let time = start + Double(step) / 10
            if let sound = cue.update(moment(time), at: time) { played.append((time, sound)) }
        }
        return played
    }

    @Test func aQuickReplyStaysSilent() {
        var cue = WorkingCue()
        #expect(sounds(&cue, { _ in working }, for: 1.9).isEmpty)
        #expect(cue.update(WorkingCue.Moment(isEnabled: true, isWorking: false), at: 1.95) == nil)
        #expect(cue.quietSince == nil)
    }

    @Test func pulsesAfterTheGraceThenEveryPeriod() {
        var cue = WorkingCue()
        let played = sounds(&cue, { _ in working }, for: 10)
        #expect(played.map(\.1) == [.pulse, .pulse, .pulse])
        #expect(abs(played[0].0 - 2) < 0.15)
        #expect(abs(played[1].0 - 4.8) < 0.15)
        #expect(abs(played[2].0 - 7.6) < 0.15)
    }

    @Test func aNewStepTicksAndPushesThePulseBack() {
        var cue = WorkingCue()
        let played = sounds(&cue, { time in
            var moment = working
            moment.step = time < 3.5 ? "call-1" : "call-2"
            return moment
        }, for: 7)
        #expect(played.map(\.1) == [.pulse, .tick, .pulse])
        #expect(abs(played[1].0 - 3.5) < 0.15)
        #expect(abs(played[2].0 - 6.3) < 0.15)
    }

    @Test func aStepDuringTheGraceDoesNotTick() {
        var cue = WorkingCue()
        let played = sounds(&cue, { time in
            var moment = working
            moment.step = time < 1 ? nil : "call-1"
            return moment
        }, for: 2.5)
        #expect(played.map(\.1) == [.pulse])
    }

    @Test func aTickRightAfterAPulseWaits() {
        var cue = WorkingCue()
        #expect(cue.update(working, at: 0) == nil)
        #expect(cue.update(working, at: 2) == .pulse)
        var next = working
        next.step = "call-1"
        #expect(cue.update(next, at: 2.3) == nil)
        #expect(cue.update(next, at: 3) == nil)
        #expect(cue.update(next, at: 4.8) == .pulse)
    }

    @Test(arguments: ["bot", "person", "muted"])
    func anyoneSpeakingSilencesItAndTheGraceStartsAgain(_ who: String) {
        var cue = WorkingCue()
        #expect(cue.update(working, at: 0) == nil)
        #expect(cue.update(working, at: 2) == .pulse)
        var busy = working
        switch who {
        case "bot": busy.isBotSpeaking = true
        case "person": busy.isPersonSpeaking = true
        default: busy.isMuted = true
        }
        busy.step = "call-1"
        #expect(cue.update(busy, at: 4.8) == nil)
        #expect(cue.update(busy, at: 6) == nil)
        // Quiet again: a full grace before the next sound, and the step it already saw doesn't tick.
        var after = working
        after.step = "call-1"
        #expect(cue.update(after, at: 6.5) == nil)
        #expect(cue.update(after, at: 8.25) == nil)
        #expect(cue.update(after, at: 8.5) == .pulse)
    }

    @Test func turningItOffOrFinishingStopsAtOnce() {
        var cue = WorkingCue()
        #expect(cue.update(working, at: 0) == nil)
        #expect(cue.update(working, at: 2) == .pulse)
        #expect(cue.update(WorkingCue.Moment(isEnabled: false, isWorking: true), at: 4.8) == nil)
        #expect(cue.quietSince == nil)
        // On again: the grace again.
        #expect(cue.update(working, at: 5) == nil)
        #expect(cue.update(working, at: 6.9) == nil)
        #expect(cue.update(working, at: 7) == .pulse)
        #expect(cue.update(WorkingCue.Moment(isEnabled: true, isWorking: false), at: 9.8) == nil)
        #expect(!WorkingCue.isActive(WorkingCue.Moment(isEnabled: true, isWorking: false)))
        #expect(!WorkingCue.isActive(WorkingCue.Moment(isEnabled: false, isWorking: true)))
        #expect(WorkingCue.isActive(working))
    }
}
