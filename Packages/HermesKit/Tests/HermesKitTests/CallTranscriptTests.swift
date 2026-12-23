import Foundation
import Testing
@testable import HermesKit

@Suite("Call captions and transcript")
struct CallTranscriptTests {
    // MARK: Words, never letters

    @Test func headingsAndListItemsEachEndTheirSentenceInACaption() {
        let caption = CallCaptions.joined(["The plan", "Turn on complete checking", "Replace any locking with a Mutex."])
        #expect(caption == "The plan. Turn on complete checking. Replace any locking with a Mutex.")
    }

    @Test func sentencesThatAlreadyEndKeepTheirOwnStop() {
        #expect(CallCaptions.joined(["Done!", "Ready?", "Three steps:", "He said \"go.\"", "(it’s safe.)"])
            == "Done! Ready? Three steps: He said \"go.\" (it’s safe.)")
        #expect(CallCaptions.joined(["  ", "", "Backups run nightly"]) == "Backups run nightly.")
        #expect(CallCaptions.joined([]) == "")
    }

    @Test func aStreamingReplyLeavesItsLastSentenceOpen() {
        #expect(CallCaptions.joined(["Where you are", "Your targets build with SWIFT_STRICT_CONCURRENCY ="], closesLast: false)
            == "Where you are. Your targets build with SWIFT_STRICT_CONCURRENCY =")
    }

    @Test func aDeltaEndingMidWordHoldsItsLastWordBack() {
        #expect(CaptionWords.whole("How full is the N", isFinal: false) == "How full is the")
        #expect(CaptionWords.whole("How full is the NAS", isFinal: false) == "How full is the")
    }

    @Test func aDeltaEndingAfterASpaceOrPunctuationShowsWhole() {
        #expect(CaptionWords.whole("How full is the ", isFinal: false) == "How full is the ")
        #expect(CaptionWords.whole("It's at 61%.", isFinal: false) == "It's at 61%.")
        #expect(CaptionWords.whole("Done,", isFinal: false) == "Done,")
    }

    @Test func theTurnsEndShowsEveryWord() {
        #expect(CaptionWords.whole("How full is the NAS", isFinal: true) == "How full is the NAS")
    }

    @Test func aSingleUnfinishedWordWaits() {
        #expect(CaptionWords.whole("Hel", isFinal: false) == "")
        #expect(CaptionWords.whole("", isFinal: false) == "")
    }

    @Test func languagesWithoutSpacesStillGoWordByWord() {
        let japanese = CaptionWords.whole("今日は天気がいい", isFinal: false, locale: Locale(identifier: "ja_JP"))
        #expect(!japanese.isEmpty)
        #expect("今日は天気がいい".hasPrefix(japanese))
        #expect(japanese.count < "今日は天気がいい".count)
    }

    // MARK: Which caption lines show

    private let history = [
        CallLine(id: "u1", isUser: true, text: "How full is the NAS?", offset: 2),
        CallLine(id: "a1", isUser: false, text: "It's at 61%.", offset: 9),
        CallLine(id: "u2", isUser: true, text: "Clean up old snapshots", offset: 20),
    ]

    @Test func theLiveLineComesLastAfterTheEarlierOnes() {
        let live = CaptionLine(id: "live", isUser: false, settled: "Removing 14 snapshots", isLive: true)
        let lines = CallCaptions.lines(history: history, live: live, limit: 3)
        #expect(lines.map(\.id) == ["a1", "u2", "live"])
        #expect(lines.last?.isLive == true)
    }

    @Test func theTurnBeingSaidShowsOnceAsTheLiveLine() {
        let replying = history + [CallLine(id: "a2", isUser: false, text: "Removing 14 snapshots older than 30 days. Done.", offset: 30)]
        let live = CaptionLine(id: "live", isUser: false, settled: "Removing 14 snapshots older than 30 days.", unsettled: " Done.", isLive: true)
        let lines = CallCaptions.lines(history: replying, live: live, limit: 4)
        #expect(lines.map(\.id) == ["u1", "a1", "u2", "live"])
    }

    @Test func theLiveLineNamedByItsTurnShowsOnceEvenWhenItsWordsDiffer() {
        let replying = history + [CallLine(id: "a2", isUser: false, text: "Removed fourteen snapshots.", offset: 30)]
        let live = CaptionLine(id: "a2", isUser: false, settled: "Removing 14 snapshots", isLive: true)
        let lines = CallCaptions.lines(history: replying, live: live, limit: 4)
        #expect(lines.map(\.id) == ["u1", "a1", "u2", "a2"])
        #expect(lines.last?.isLive == true)
    }

    @Test func theWordsBeingHeardReplaceTheirSentMessage() {
        let live = CaptionLine(id: "live", isUser: true, settled: "Clean up old snapshots", isLive: true)
        let lines = CallCaptions.lines(history: history, live: live, limit: 4)
        #expect(lines.map(\.id) == ["u1", "a1", "live"])
    }

    @Test func aNewTurnOfTheSameSideKeepsTheEarlierOne() {
        let live = CaptionLine(id: "live", isUser: true, settled: "And keep the weekly ones", isLive: true)
        let lines = CallCaptions.lines(history: history, live: live, limit: 4)
        #expect(lines.map(\.id) == ["u1", "a1", "u2", "live"])
    }

    @Test func thePanelShowsTheLatestOfEachSide() {
        let lines = CallCaptions.lines(history: history, live: nil, limit: 5)
        #expect(CallCaptions.latestOfEachSide(lines).map(\.id) == ["a1", "u2"])
    }

    @Test func linesWithoutWordsDontShow() {
        let withWork = history + [CallLine(id: "a2", isUser: false, text: "", work: CallWork(title: "Ran a command", symbol: "terminal", steps: 1, duration: 3))]
        #expect(CallCaptions.lines(history: withWork, live: nil, limit: 5).map(\.id) == ["u1", "a1", "u2"])
    }

    // MARK: The transcript as text

    @Test func copyGivesOneLinePerTurnWithItsTimeAndSteps() {
        let lines = [
            CallLine(id: "u1", isUser: true, text: "How full is the NAS?", offset: 12),
            CallLine(id: "a1", isUser: false, text: "It's at 61%.", offset: 62,
                     work: CallWork(title: "Ran a command", symbol: "terminal", steps: 2, duration: 14)),
        ]
        #expect(CallTranscript.text(lines, speaker: "Hermes") == """
        You (0:12): How full is the NAS?
        [Ran a command · 2 steps · 14 s]
        Hermes (1:02): It's at 61%.
        """)
    }

    @Test func lengthsReadInMinutesAndSeconds() {
        #expect(CallTranscript.length(14) == "14 s")
        #expect(CallTranscript.length(64) == "1 min 4 s")
        #expect(CallTranscript.length(372) == "6 min 12 s")
        #expect(CallTranscript.length(120) == "2 min")
    }

    /// A user row of the chat, `seconds` into a call that started at 1,000.
    private func said(_ id: String, _ text: String, at seconds: TimeInterval) -> UserEntry {
        UserEntry(id: id, text: text, timestamp: Date(timeIntervalSince1970: 1_000 + seconds))
    }

    private func answered(_ id: String, _ text: String, at seconds: TimeInterval) -> TranscriptItem {
        .assistant(AssistantTurn(id: id, answer: text, startedAt: Date(timeIntervalSince1970: 1_000 + seconds)))
    }

    private func callLines(_ rows: [TranscriptItem]) -> [CallLine] {
        let start = Date(timeIntervalSince1970: 1_000)
        return CallTranscript.lines(of: rows, since: start.addingTimeInterval(-2), callStart: start) { $0.answer }
    }

    @Test func aCallsLinesAreTheChatsRowsSinceItBegan() {
        let lines = callLines([
            .user(said("u0", "Before the call", at: -60)), answered("a0", "An old reply", at: -58),
            .user(said("u1", "How full is the NAS?", at: 4)), answered("a1", "It's at 61%.", at: 6),
        ])
        #expect(lines.map(\.id) == ["u1", "a1"])
        #expect(lines.map(\.isUser) == [true, false])
        #expect(lines.map(\.offset) == [4, 6])
    }

    @Test(arguments: [DeliverySource.routine("Daily digest"), .webhook("deploys"), .automation])
    func whatSomethingElseDeliversDuringACallIsNotALineOfIt(source: DeliverySource) {
        var digest = said("d1", "Digest #15: two new papers", at: 10)
        digest.delivery = source
        let lines = callLines([
            .user(said("u1", "How full is the NAS?", at: 4)), answered("a1", "It's at 61%.", at: 6),
            .user(digest), answered("a2", "Noted, two papers.", at: 12),
            .user(said("u2", "Thanks", at: 20)), answered("a3", "Any time.", at: 21),
        ])
        #expect(lines.map(\.id) == ["u1", "a1", "u2", "a3"])
    }

    @Test func anotherBotsMessageDuringACallIsNotYours() {
        var message = said("b1", "The build is green", at: 10)
        message.sender = AgentSender(name: "Engineer", handle: "engineer")
        // The person spoke before the Bot answered: that turn is theirs.
        let lines = callLines([.user(message), .user(said("u1", "What was that?", at: 11)), answered("a1", "Engineer wrote.", at: 12)])
        #expect(lines.map(\.id) == ["u1", "a1"])
        #expect(callLines([.user(message), answered("a1", "Good.", at: 12)]).isEmpty)
    }

    @Test func aRoutinesMessageAndTheTurnRightAfterItAreOutsiders() {
        var digest = said("d1", "Digest #15: two new papers", at: 10)
        digest.delivery = .routine("Daily digest")
        let rows: [TranscriptItem] = [
            .user(said("u1", "How full is the NAS?", at: 4)), answered("a1", "It's at 61%.", at: 6),
            .user(digest), answered("a2", "Noted, two papers.", at: 12), answered("a3", "One more thing.", at: 14),
        ]
        #expect(CallTranscript.outsiders(in: rows) == ["d1", "a2"])
        #expect(CallTranscript.outsiders(in: Array(rows.suffix(2)), after: .user(digest)) == ["a2"])
        #expect(CallTranscript.outsiders(in: Array(rows.prefix(2))).isEmpty)
    }

    @Test func offsetsCountFromTheCallsStart() {
        let start = Date(timeIntervalSince1970: 1_000)
        #expect(CallTranscript.offset(of: start.addingTimeInterval(62), in: start) == 62)
        #expect(CallTranscript.offset(of: start.addingTimeInterval(-1), in: start) == 0)
        #expect(CallTranscript.offset(of: nil, in: start) == nil)
        #expect(CallTranscript.time(62) == "1:02")
    }

    @Test func aTurnsWorkNamesItsToolOrAHammerForSeveral() throws {
        let one = AssistantTurn(id: "a", steps: [
            .tool(ToolActivity(id: "1", name: "terminal", status: .succeeded, duration: 4)),
            .tool(ToolActivity(id: "2", name: "terminal", status: .succeeded, duration: 10)),
        ])
        let work = try #require(CallWork.of(one))
        #expect(work.symbol == "terminal")
        #expect(work.title == "Ran a command")
        #expect(work.detail == "2 steps · 14 s")

        let several = AssistantTurn(id: "b", steps: [
            .tool(ToolActivity(id: "1", name: "web_search", status: .succeeded, duration: 2)),
            .tool(ToolActivity(id: "2", name: "terminal", status: .running, startedAt: .now)),
            .tool(ToolActivity(id: "3", name: "todo_list", status: .succeeded)),
        ])
        let mixed = try #require(CallWork.of(several))
        #expect(mixed.symbol == "hammer")
        #expect(mixed.title == "Running a command")
        #expect(mixed.isRunning)
        #expect(mixed.detail == "2 steps")

        #expect(CallWork.of(AssistantTurn(id: "c", answer: "Hi")) == nil)
    }

    @Test func aTurnWithWorkButNoWordsYetIsStillALine() {
        let turn = AssistantTurn(id: "a", steps: [.tool(ToolActivity(id: "1", name: "terminal", status: .running))], state: .streaming)
        #expect(CallLine.of(turn, spoken: "", callStart: nil)?.work?.isRunning == true)
        #expect(CallLine.of(AssistantTurn(id: "b"), spoken: "  ", callStart: nil) == nil)
    }

    @Test func workStillRunningWhenTheCallEndsIsKeptAsDone() throws {
        let start = Date(timeIntervalSince1970: 1_000)
        let turn = AssistantTurn(id: "a", steps: [
            .tool(ToolActivity(id: "1", name: "web_search", status: .succeeded, duration: 2)),
            .tool(ToolActivity(id: "2", name: "terminal", status: .running, startedAt: start)),
        ])
        let running = try #require(CallLine.of(turn, spoken: "", callStart: nil))
        let said = CallLine(id: "u1", isUser: true, text: "How full is the NAS?")
        let settled = CallTranscript.settled([said, running], at: start.addingTimeInterval(12))
        let work = try #require(settled[1].work)
        #expect(!work.isRunning)
        #expect(work.runningSince == nil)
        #expect(work.title == "Ran a command")
        #expect(work.detail == "2 steps · 14 s")
        #expect(settled[0] == said)
        // Settling twice, as on load, changes nothing more.
        #expect(CallTranscript.settled(settled, at: start.addingTimeInterval(60)) == settled)
    }

    @Test func linesSavedBeforeTheDoneTitleWasKeptStillDecode() throws {
        let json = #"{"title":"Running a command","symbol":"terminal","steps":1,"duration":0,"isRunning":true}"#
        let work = try JSONDecoder().decode(CallWork.self, from: Data(json.utf8))
        let settled = work.settled(at: .now)
        #expect(!settled.isRunning)
        #expect(settled.title == "Running a command")
    }

    @Test func linesSurviveTheCallRecord() throws {
        let line = CallLine(id: "a1", isUser: false, text: "It's at 61%.", offset: 9,
                            work: CallWork(title: "Ran a command", symbol: "terminal", steps: 1, duration: 3))
        let data = try JSONEncoder().encode([line])
        #expect(try JSONDecoder().decode([CallLine].self, from: data) == [line])
    }

    // MARK: Rings

    @Test func ringsRiseFasterThanTheyFall() {
        var rising = RingMotion()
        rising.follow(1, elapsed: 0.12)
        var falling = RingMotion(level: 1)
        falling.follow(0, elapsed: 0.12)
        #expect(rising.level > 0.6)
        #expect(falling.level > 0.6)
        #expect(1 - falling.level < rising.level)
    }

    @Test func ringsWithNothingToFollowComeToRestSoTheyCanStopDrawing() {
        var motion = RingMotion(level: 1)
        #expect(!RingMotion.isAtRest(motion.level))
        var frames = 0
        while !RingMotion.isAtRest(motion.level), frames < 300 {
            motion.follow(0, elapsed: RingMotion.frameInterval)
            frames += 1
        }
        // About two seconds at 30 frames a second, then nothing moves.
        #expect(motion.level == 0)
        #expect(frames < 90)
        #expect(RingMotion.isAtRest(nil))
    }

    @Test func theOuterRingGrowsMost() {
        #expect(RingMotion.scale(ring: 2, of: 3, level: 1) == 1.08)
        #expect(RingMotion.scale(ring: 0, of: 3, level: 1) < RingMotion.scale(ring: 2, of: 3, level: 1))
        #expect(RingMotion.scale(ring: 2, of: 3, level: 0) == 1)
        #expect(RingMotion.opacity(level: 0) == 0.10)
        #expect(abs(RingMotion.opacity(level: 1) - 0.28) < 0.0001)
    }

    // MARK: Scrubbing

    @Test func theThreeBarsNearestThePlayheadRise() {
        let count = 40
        let heights = (0..<count).map { WaveformScrub.height(bar: $0, of: count, own: 6, playhead: 0.5) }
        #expect(heights.filter { $0 > 6 }.sorted() == [18, 22, 24])
        #expect(WaveformScrub.height(bar: 20, of: count, own: 26, playhead: 0.5) == 26)
        #expect(WaveformScrub.height(bar: 0, of: count, own: 6, playhead: 0.5) == 6)
    }

    @Test func eachWholeSecondTicksAndTheEndsTickFirmer() {
        #expect(WaveformScrub.tick(from: 1.9, to: 2.1, duration: 10) == .second)
        #expect(WaveformScrub.tick(from: 2.1, to: 2.4, duration: 10) == .none)
        #expect(WaveformScrub.tick(from: 0.4, to: 0, duration: 10) == .end)
        #expect(WaveformScrub.tick(from: 9.6, to: 10, duration: 10) == .end)
        #expect(WaveformScrub.fraction(at: 150, width: 100) == 1)
    }

    // MARK: Listen

    @Test func listenCountsSentences() {
        #expect(ListenProgress.label(sentence: 3, count: 12) == "4 of 12")
        #expect(ListenProgress.label(sentence: nil, count: 12) == nil)
        #expect(ListenProgress.fraction(sentence: 3, count: 12) == 0.25)
        #expect(ListenProgress.sentence(at: 50, width: 100, count: 12) == 6)
        #expect(ListenProgress.sentence(at: 100, width: 100, count: 12) == 11)
    }

    @Test func theTranscriptKeepsTheLiveTurnsStepsAndLeavesItsWordsToTheLiveLine() {
        let work = CallWork(title: "Ran a command", symbol: "terminal", steps: 2, duration: 14)
        let history = [
            CallLine(id: "u1", isUser: true, text: "How full is the NAS?"),
            CallLine(id: "a1", isUser: false, text: "The NAS is at 61%.", work: work),
        ]
        let live = CaptionLine(id: "a1", isUser: false, settled: "The NAS is at 61%.", unsettled: " Want me to clean up?", isLive: true)
        let earlier = CallCaptions.earlier(history, live: live)
        #expect(earlier.map(\.id) == ["u1", "a1"])
        #expect(earlier.last?.text == "")
        #expect(earlier.last?.work == work)
        #expect(CallCaptions.earlier(history, live: nil) == history)
    }

    // MARK: Following the latest line

    private func follower(_ places: (offset: Double, content: Double, container: Double)...) -> LatestFollower {
        var follower = LatestFollower()
        for place in places {
            follower.moved(to: .init(offset: place.offset, content: place.content, container: place.container))
        }
        return follower
    }

    @Test func wordsArrivingNeverStopTheTranscriptFollowing() {
        #expect(follower((600, 1000, 400), (600, 1060, 400), (600, 1120, 400)).follows)
        // The sheet opens at the top, before it has gone to its end.
        #expect(follower((0, 1000, 400)).follows)
    }

    @Test func theSheetChangingSizeNeverStopsIt() {
        #expect(follower((600, 1000, 400), (600, 1000, 300)).follows)
        #expect(follower((600, 1000, 400), (560, 1000, 380)).follows)
        // Lazy rows measured again: shorter content pulls the offset back.
        #expect(follower((600, 1000, 400), (500, 940, 400)).follows)
    }

    @Test func scrollingUpStopsItAndTheEndStartsItAgain() {
        #expect(!follower((600, 1000, 400), (500, 1000, 400)).follows)
        #expect(!follower((600, 1000, 400), (500, 1040, 400), (500, 1100, 400)).follows)
        // Scrolling down again counts only at the end, give or take a line.
        #expect(!follower((600, 1000, 400), (400, 1000, 400), (500, 1000, 400)).follows)
        #expect(follower((600, 1000, 400), (400, 1000, 400), (580, 1000, 400)).follows)
    }

    // MARK: The call's card

    @Test func theCardShowsSixLinesThenFoldsTheRest() {
        let lines = (0..<18).map { CallLine(id: "l\($0)", isUser: $0.isMultiple(of: 2), text: "Line \($0)") }
        let folded = CallTranscript.preview(lines, showsAll: false)
        #expect(folded.lines.map(\.id) == ["l0", "l1", "l2", "l3", "l4", "l5"])
        #expect(folded.hidden == 12)
        let open = CallTranscript.preview(lines, showsAll: true)
        #expect(open.lines.count == 18)
        #expect(open.hidden == 0)
        let short = CallTranscript.preview(Array(lines.prefix(6)), showsAll: false)
        #expect(short.lines.count == 6)
        #expect(short.hidden == 0)
    }

    @Test func theEngineTagNamesBothEnginesWhenTheCallMoved() {
        #expect(CallTranscript.engineTag(started: nil, ended: nil, hermesVoice: "Hermes Voice") == "Hermes Voice")
        #expect(CallTranscript.engineTag(started: "GPT-Live", ended: "GPT-Live", hermesVoice: "Hermes Voice") == "GPT-Live")
        #expect(CallTranscript.engineTag(started: nil, ended: "GPT-Live", hermesVoice: "Hermes Voice") == "GPT-Live")
        #expect(CallTranscript.engineTag(started: "GPT-Live", ended: nil, hermesVoice: "Hermes Voice") == "GPT-Live → Hermes Voice")
        #expect(CallTranscript.engineTag(started: "GPT-Live", ended: "Grok Voice", hermesVoice: "Hermes Voice") == "GPT-Live → Grok Voice")
    }
}
