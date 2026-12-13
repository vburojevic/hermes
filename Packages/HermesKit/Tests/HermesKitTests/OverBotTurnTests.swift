import Foundation
import Testing
@testable import HermesKit

/// Talk with the gateway's words (`docs/voice.md` §4.2): a near voice over the Bot opens a turn,
/// so "stop" reaches the gateway, and a turn the Bot carries on over is dropped.
struct OverBotTurnTests {
    typealias Replay = TalkEarsTests.Replay

    /// The steps a call takes for what the ears decided while the Bot spoke.
    static func steps(_ decisions: [TalkEars.Decision], _ turn: inout OverBotTurn) -> [OverBotTurn.Step] {
        decisions.compactMap { turn.decided($0.action, botSpeaking: true) }
    }

    /// The Bot goes quiet (stopped by the person or done): the steps for that.
    static func botStops(_ replay: inout Replay, _ turn: inout OverBotTurn) -> [OverBotTurn.Step] {
        let decisions = replay.ears.botStopped(at: replay.time)
        var steps = decisions.compactMap { turn.decided($0.action, botSpeaking: false) }
        if let step = turn.botStopped(keptWords: replay.ears.hasTurnWords, personTalking: replay.ears.isHearingPerson) {
            steps.append(step)
        }
        return steps
    }

    @Test func stopOverTheBotOpensATurnAndKeepsIt() throws {
        var replay = Replay()
        var turn = OverBotTurn()
        replay.botSpeaks()
        let start = replay.time + 1.5
        let end = start + 0.44
        replay.run(until: start + 2, level: { $0 >= start && $0 < end ? -23 : -58 }, bot: { _ in -20 },
                   words: [(end + 0.34, HeardWords(volatile: "Stop", runs: [TalkEarsTests.run("Stop", start + 0.08, end)]))])
        #expect(Self.steps(replay.decisions, &turn) == [.open])
        #expect(replay.first(.bargeIn) != nil)
        // The person stopped the Bot: the turn is theirs and ends as any other.
        #expect(Self.botStops(&replay, &turn) == [])
        #expect(replay.ears.hasTurnWords)
        #expect(!turn.isOpen)
    }

    @Test func aCoughOverTheBotOpensATurnAndDropsIt() {
        var replay = Replay()
        var turn = OverBotTurn()
        replay.botSpeaks()
        let start = replay.time + 1
        replay.run(until: start + 4, level: TalkEarsTests.syllables(-22, from: start, to: start + 1.2, quiet: -60), bot: { _ in -20 })
        #expect(Self.steps(replay.decisions, &turn) == [.open, .drop])
        #expect(!turn.isOpen)
    }

    @Test func aFanNeverOpensMoreThanOneTurn() {
        var replay = Replay()
        var turn = OverBotTurn()
        replay.botSpeaks()
        let start = replay.time
        replay.run(until: start + 10, level: { _ in -40 + Float.random(in: -1...1) }, bot: { _ in -20 })
        let steps = Self.steps(replay.decisions, &turn)
        #expect(steps.filter { $0 == .open }.count <= 1)
        _ = Self.botStops(&replay, &turn)
        #expect(!turn.isOpen)
    }

    @Test func aDuckOpensOnceAndARestoreDropsIt() {
        var turn = OverBotTurn()
        #expect(turn.decided(.duck, botSpeaking: true) == .open)
        #expect(turn.decided(.duck, botSpeaking: true) == nil)
        #expect(turn.isOpen)
        #expect(turn.decided(.restore, botSpeaking: true) == .drop)
        #expect(turn.decided(.restore, botSpeaking: true) == nil)
        #expect(!turn.isOpen)
    }

    @Test func whileListeningNothingOpensOrDrops() {
        var turn = OverBotTurn()
        #expect(turn.decided(.duck, botSpeaking: false) == nil)
        #expect(turn.decided(.endTurn, botSpeaking: false) == nil)
        #expect(turn.botStopped(keptWords: false, personTalking: false) == nil)
    }

    @Test func theRestoreAsTheBotStopsLeavesTheTurnToBotStopped() {
        var turn = OverBotTurn()
        _ = turn.decided(.duck, botSpeaking: true)
        // The ears lift the Bot as it goes quiet; whether the turn stays is botStopped's call.
        #expect(turn.decided(.restore, botSpeaking: false) == nil)
        #expect(turn.isOpen)
    }

    @Test func theBotGoingQuietDropsATurnWithoutWordsOrAVoice() {
        var quiet = OverBotTurn()
        _ = quiet.decided(.duck, botSpeaking: true)
        #expect(quiet.botStopped(keptWords: false, personTalking: false) == .drop)
        #expect(!quiet.isOpen)

        var words = OverBotTurn()
        _ = words.decided(.duck, botSpeaking: true)
        #expect(words.botStopped(keptWords: true, personTalking: false) == nil)

        var talking = OverBotTurn()
        _ = talking.decided(.duck, botSpeaking: true)
        #expect(talking.botStopped(keptWords: false, personTalking: true) == nil)
        #expect(!talking.isOpen)
    }

    @Test func discardedWordsCloseTheTurnWithoutASecondDrop() {
        var turn = OverBotTurn()
        _ = turn.decided(.duck, botSpeaking: true)
        #expect(turn.decided(.discardHeard, botSpeaking: false) == nil)
        #expect(!turn.isOpen)
        #expect(turn.botStopped(keptWords: false, personTalking: false) == nil)
    }
}
